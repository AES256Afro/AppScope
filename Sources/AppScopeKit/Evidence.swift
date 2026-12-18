import CryptoKit
import Darwin
import Foundation

/// What a capture contains and where it came from. Written as `manifest.json`
/// so whoever receives an evidence zip can verify it and see its context.
public struct EvidenceManifest: Codable, Sendable {
    public struct Tool: Codable, Sendable {
        public var name = "appscope"
        public var product = AppScope.productName
        public var organization = AppScope.organization
        public var version = AppScope.version
    }

    public struct Host: Codable, Sendable {
        public var hostname: String
        public var model: String?
        public var macOS: String
        public var build: String?
        public var architecture: String
        public var user: String

        public static func current() -> Host {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            #if arch(arm64)
            let arch = "arm64"
            #else
            let arch = "x86_64"
            #endif
            return Host(hostname: ProcessInfo.processInfo.hostName, model: sysctlString("hw.model"),
                        macOS: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                        build: sysctlString("kern.osversion"), architecture: arch, user: NSUserName())
        }

        static func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
            return String(cString: buf)
        }
    }

    public struct Target: Codable, Sendable {
        public var pid: Int32?
        public var name: String
        public var executable: String?
        public var bundleID: String?
        public var version: String?

        public init(pid: Int32?, name: String, executable: String?, bundleID: String? = nil, version: String? = nil) {
            self.pid = pid; self.name = name; self.executable = executable
            self.bundleID = bundleID; self.version = version
        }
    }

    public struct Run: Codable, Sendable {
        public var command: [String]
        public var workingDirectory: String
        public var startedAt: Date
        public var endedAt: Date?
        public var exitStatus: Int32?
        /// Set when the command was killed by a signal (e.g. 2 = SIGINT, 11 = SIGSEGV).
        public var signal: Int32?
        /// PID that was stopped and relaunched under capture (`run --relaunch`).
        public var relaunchedFromPID: Int32?

        public init(command: [String], workingDirectory: String, startedAt: Date, endedAt: Date? = nil,
                    exitStatus: Int32? = nil, signal: Int32? = nil, relaunchedFromPID: Int32? = nil) {
            self.command = command; self.workingDirectory = workingDirectory; self.startedAt = startedAt
            self.endedAt = endedAt; self.exitStatus = exitStatus; self.signal = signal
            self.relaunchedFromPID = relaunchedFromPID
        }
    }

    public struct File: Codable, Sendable {
        public var path: String
        public var bytes: Int
        public var sha256: String
        public var note: String?
    }

    /// `bundle`, `logs`, or `run`.
    public var kind: String
    public var tool = Tool()
    public var createdAt: Date
    public var host = Host.current()
    /// The appscope command line that made this capture.
    public var invocation: [String]
    public var target: Target
    public var since: Date?
    public var until: Date?
    public var run: Run?
    public var files: [File] = []
    public var notes: [String] = []

    public init(kind: String, invocation: [String] = CommandLine.arguments, target: Target,
                since: Date? = nil, until: Date? = nil, createdAt: Date = Date()) {
        self.kind = kind; self.invocation = invocation; self.target = target
        self.since = since; self.until = until; self.createdAt = createdAt
    }
}

/// A capture folder: `~/AppScope/Captures/<app>/<timestamp>/`, plus an optional zip of it.
public final class EvidenceFolder {
    public let url: URL
    private var notes: [String: String] = [:]

    /// See `CaptureRoot.resolve`: `$APPSCOPE_CAPTURES`, the saved setting, or `~/AppScope/Captures`.
    public static var defaultRoot: URL { CaptureRoot.resolve().url }

    /// Folder name for an app: the outermost `.app` ("Claude Helper (Renderer)" → "Claude"),
    /// else the process name.
    public static func appName(bundle: BundleInfo?, processName: String) -> String {
        guard let b = bundle else { return processName }
        let app = InstallSource.outermostApp(containing: b.path)
        let base = (app as NSString).lastPathComponent
        return base.hasSuffix(".app") ? String(base.dropLast(4)) : (b.name ?? processName)
    }

    /// Creates `<root>/<app>/<yyyy-MM-dd_HHmmss>/` (with `-2`, `-3`… if taken).
    public init(app: String, root: URL? = nil, date: Date = Date()) throws {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let parent = (root ?? Self.defaultRoot).appendingPathComponent(Self.safeName(app))
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var candidate = parent.appendingPathComponent(f.string(from: date))
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(f.string(from: date))-\(n)")
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        url = candidate
    }

    /// File-system-safe folder name: `Microsoft Outlook` stays, `a/b:c` → `a-b-c`.
    public static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\\0").union(.controlCharacters)
        let cleaned = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
        return cleaned.isEmpty ? "unnamed" : String(cleaned.prefix(80))
    }

    @discardableResult
    public func write(_ data: Data, to relative: String, note: String? = nil) throws -> URL {
        let dest = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: dest) // non-atomic on purpose: atomic writes stage in a temp dir some sandboxes block
        if let note { notes[relative] = note }
        return dest
    }

    public func writeJSON<T: Encodable>(_ value: T, to relative: String) throws {
        try write(try LogExport.encoder(pretty: true).encode(value), to: relative)
    }

    /// An open handle for streaming writes (`--follow --save`, `run`).
    public func handle(for relative: String) throws -> FileHandle {
        let dest = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try EvidenceFolder.createForWriting(dest)
    }

    /// Copies a file in, keeping only the last `maxBytes` of large logs. Returns false if unreadable.
    @discardableResult
    public func copy(file path: String, to relative: String, maxBytes: Int? = nil) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        var note: String?
        var start: UInt64 = 0
        if let maxBytes, size > UInt64(maxBytes) {
            start = size - UInt64(maxBytes)
            note = "last \(Format.bytes(UInt64(maxBytes))) of \(Format.bytes(size)) from \(path)"
        } else {
            note = "copy of \(path)"
        }
        guard (try? fh.seek(toOffset: start)) != nil, let data = try? fh.readToEnd() else { return false }
        return (try? write(data, to: relative, note: note)) != nil
    }

    public func note(_ relative: String, _ text: String) { notes[relative] = text }

    /// Hashes every file and writes `manifest.json` last, so it describes the final contents.
    public func finalize(_ manifest: EvidenceManifest) throws -> EvidenceManifest {
        var m = manifest
        m.files = []
        let fm = FileManager.default
        let base = url.path + "/"
        if let walker = fm.enumerator(atPath: url.path) {
            while let rel = walker.nextObject() as? String {
                let full = base + rel
                guard rel != "manifest.json", FileTailer.stat(full)?.isRegular == true,
                      let data = fm.contents(atPath: full) else { continue }
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                m.files.append(.init(path: rel, bytes: data.count, sha256: hash, note: notes[rel]))
            }
        }
        m.files.sort { $0.path < $1.path }
        try writeJSON(m, to: "manifest.json")
        return m
    }

    /// `<folder>.zip` beside the folder, without macOS-only metadata (`._` files, xattrs).
    public func zip() throws -> URL {
        let dest = url.appendingPathExtension("zip")
        try? FileManager.default.removeItem(at: dest)
        guard let r = Shell.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", url.path, dest.path], timeout: 300),
              r.succeeded else {
            throw EvidenceError.zipFailed
        }
        return dest
    }
}

extension EvidenceFolder {
    /// Creates (or truncates) a file and opens it for writing. Not `createFile`, which
    /// writes atomically through a temp directory that some sandboxes block.
    public static func createForWriting(_ url: URL) throws -> FileHandle {
        try Data().write(to: url)
        return try FileHandle(forWritingTo: url)
    }
}

public enum EvidenceError: Error, CustomStringConvertible {
    case zipFailed
    public var description: String { "couldn't create the zip with /usr/bin/ditto" }
}
