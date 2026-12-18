import Darwin
import Foundation

/// Runs a command on a pseudo-terminal, so it behaves as it would in Terminal
/// (line-buffered output, colors, prompts) while every byte is captured.
/// stdout and stderr share the terminal, so they arrive interleaved.
public final class PTYSession {
    public struct Config {
        /// argv; `arguments[0]` is looked up on PATH unless it contains a `/`.
        public var arguments: [String]
        /// `KEY=value` strings; `nil` = inherit this process's environment.
        public var environment: [String]?
        public var workingDirectory: String?
        /// Initial terminal size (columns, rows).
        public var size: (columns: UInt16, rows: UInt16)
        /// Run this file instead of looking up `arguments[0]` (which is still passed as argv[0]).
        public var executablePath: String?
        /// Echo typed input back. Off for piped input, so it (and the closing ^D)
        /// isn't printed into the captured output. Set at creation: changing the
        /// terminal after the command starts races with it.
        public var echo = true

        public init(arguments: [String], environment: [String]? = nil, workingDirectory: String? = nil,
                    size: (columns: UInt16, rows: UInt16) = (120, 40), executablePath: String? = nil) {
            self.arguments = arguments; self.environment = environment
            self.workingDirectory = workingDirectory; self.size = size; self.executablePath = executablePath
        }
    }

    public enum Exit: Sendable {
        case status(Int32)
        case signal(Int32)
    }

    public let config: Config
    public private(set) var pid: Int32 = 0
    public private(set) var masterFD: Int32 = -1
    public private(set) var executable = ""

    public init(_ config: Config) { self.config = config }

    /// Resolves the command on PATH like a shell would.
    public static func resolve(_ command: String, path: String?, cwd: String?) -> String? {
        let fm = FileManager.default
        if command.contains("/") {
            let full = command.hasPrefix("/") ? command : ((cwd ?? fm.currentDirectoryPath) as NSString).appendingPathComponent(command)
            return fm.isExecutableFile(atPath: full) ? (full as NSString).standardizingPath : nil
        }
        for dir in (path ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":") {
            let candidate = "\(dir)/\(command)"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public func start() throws {
        guard let first = config.arguments.first else { throw PTYError.noCommand }
        let env = config.environment ?? ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let pathVar = env.first { $0.hasPrefix("PATH=") }.map { String($0.dropFirst(5)) }
        guard let exe = config.executablePath ?? Self.resolve(first, path: pathVar, cwd: config.workingDirectory) else {
            throw PTYError.notFound(first)
        }
        if let cwd = config.workingDirectory, !FileManager.default.fileExists(atPath: cwd) {
            throw PTYError.badDirectory(cwd)
        }
        executable = exe

        // Everything the child needs is built before forking: after fork it may
        // only call async-signal-safe functions (chdir, execve, _exit).
        let cArgs = config.arguments.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup($0) } + [nil]
        let cExe = strdup(exe)
        let cCwd = config.workingDirectory.map { strdup($0) }
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
            free(cExe)
            cCwd.map { free($0) }
        }

        var ws = winsize(ws_row: config.size.rows, ws_col: config.size.columns, ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1
        var settings = Self.defaultSettings()
        if !config.echo, settings != nil {
            settings!.c_lflag &= ~tcflag_t(ECHO | ECHOE | ECHOK | ECHONL | ECHOCTL)
        }
        // forkpty: new session, the pty as controlling terminal, and fds 0-2 on it.
        let child: pid_t
        if config.echo || settings == nil {
            child = forkpty(&master, nil, nil, &ws)
        } else {
            child = forkpty(&master, nil, &settings!, &ws)
        }
        if child < 0 { throw PTYError.forkFailed(errno) }
        if child == 0 {
            if let cCwd, chdir(cCwd) != 0 { _exit(126) }
            cArgs.withUnsafeBufferPointer { argv in
                cEnv.withUnsafeBufferPointer { envp in
                    _ = execve(cExe, UnsafeMutablePointer(mutating: argv.baseAddress), UnsafeMutablePointer(mutating: envp.baseAddress))
                }
            }
            _exit(127)
        }
        pid = child
        masterFD = master
    }

    /// Reads output until the command closes the terminal. Blocks; call on a background thread.
    public func readLoop(_ onData: (Data) -> Void) {
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(masterFD, &buf, buf.count)
            if n > 0 { onData(Data(buf[0..<n])); continue }
            if n < 0, errno == EINTR { continue }
            break // EOF, or EIO once the last writer on the slave side has gone
        }
    }

    /// Sends keystrokes or text to the command.
    public func write(_ data: Data) {
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(masterFD, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { if errno == EINTR { continue }; return }
                off += n
            }
        }
    }

    /// The settings a new pseudo-terminal starts with (read from a throwaway one).
    static func defaultSettings() -> termios? {
        var m: Int32 = -1, sl: Int32 = -1
        guard openpty(&m, &sl, nil, nil, nil) == 0 else { return nil }
        defer { Darwin.close(m); Darwin.close(sl) }
        var t = termios()
        return tcgetattr(sl, &t) == 0 ? t : nil
    }

    public func resize(columns: UInt16, rows: UInt16) {
        var ws = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, TIOCSWINSZ, &ws)
    }

    /// Signals the command's whole process group (it leads its own session).
    public func signal(_ sig: Int32) { if pid > 0 { kill(-pid, sig) } }

    /// Closes the terminal, which also ends a pending `readLoop`.
    public func close() {
        if masterFD >= 0 { Darwin.close(masterFD); masterFD = -1 }
    }

    /// Waits for the command to exit. The terminal stays open so remaining output can be read; then `close()`.
    public func wait() -> Exit {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        // WIFEXITED / WEXITSTATUS / WTERMSIG are C macros, so decode by hand.
        let sig = status & 0x7f
        return sig == 0 ? .status((status >> 8) & 0xff) : .signal(sig)
    }
}

public enum PTYError: Error, CustomStringConvertible {
    case noCommand
    case notFound(String)
    case badDirectory(String)
    case forkFailed(Int32)

    public var description: String {
        switch self {
        case .noCommand: return "no command given"
        case .notFound(let c): return "command not found or not executable: \(c)"
        case .badDirectory(let d): return "working directory doesn't exist: \(d)"
        case .forkFailed(let e): return "couldn't create a pseudo-terminal: \(String(cString: strerror(e)))"
        }
    }
}
