import Foundation

struct ShellResult {
    var status: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var succeeded: Bool { status == 0 && !timedOut }
}

/// Runs system tools (pkgutil, lsof, launchctl) with a timeout. Isolated here so
/// each one can be swapped for a native API later without touching callers.
enum Shell {
    static func run(_ executable: String, _ arguments: [String], input: Data? = nil, timeout: TimeInterval = 10) -> ShellResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let inPipe = input.map { _ in Pipe() }
        process.standardInput = inPipe ?? FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Pipe I/O and the exit wait get their own threads, not Dispatch's global queues: callers
        // block here, and when enough of them do (a test run, several app tasks) work queued on
        // the shared pool never starts and every caller waits forever.
        func onThread(_ body: @escaping () -> Void) {
            let t = Thread(block: body)
            t.stackSize = 1 << 18
            t.start()
        }
        if let inPipe, let input {
            onThread {
                try? inPipe.fileHandleForWriting.write(contentsOf: input)
                try? inPipe.fileHandleForWriting.close()
            }
        }

        // Drain both pipes concurrently so a chatty tool can't fill a buffer and stall.
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            func append(_ d: Data) { lock.lock(); buffer.append(d); lock.unlock() }
            var data: Data { lock.lock(); defer { lock.unlock() }; return buffer }
        }
        let outBox = Box(), errBox = Box()
        let group = DispatchGroup()
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            group.enter()
            onThread {
                let handle = pipe.fileHandleForReading
                while case let chunk = handle.availableData, !chunk.isEmpty { box.append(chunk) }
                group.leave()
            }
        }

        let exited = DispatchSemaphore(value: 0)
        onThread { process.waitUntilExit(); exited.signal() }
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        // A background child that inherited the pipes (`agent &` in a postinstall script) keeps
        // them open after the tool exits. Take what arrived instead of waiting for it; the reader
        // threads end when that child does.
        _ = group.wait(timeout: .now() + 5)

        return ShellResult(status: process.terminationStatus,
                           stdout: String(decoding: outBox.data, as: UTF8.self),
                           stderr: String(decoding: errBox.data, as: UTF8.self),
                           timedOut: timedOut)
    }
}

extension String {
    /// Path with symlinks resolved, for comparing `/opt/homebrew/bin/x` to its Cellar target.
    var resolvedPath: String { (self as NSString).resolvingSymlinksInPath }
}
