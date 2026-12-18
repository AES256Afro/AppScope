import Foundation

public enum LogLevel: String, Codable, CaseIterable, Comparable, Sendable {
    case debug, info, notice, warning, error, fault

    var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rank < b.rank }

    /// Accepts the usual spellings: `warn`, `default` (the unified log's name for notice), `err`.
    public init?(name: String) {
        switch name.lowercased() {
        case "debug", "trace", "verbose": self = .debug
        case "info": self = .info
        case "notice", "default": self = .notice
        case "warn", "warning": self = .warning
        case "error", "err": self = .error
        case "fault", "fatal", "critical", "crit", "panic": self = .fault
        default: return nil
        }
    }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .warning: return "WARN"
        case .error: return "ERROR"
        case .fault: return "FAULT"
        }
    }
}

public struct LogSource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case unified, stdout, stderr, launchdStdout, launchdStderr, file, crashReport, appscope
        /// Output captured from a pseudo-terminal by `appscope run` (stdout and stderr together).
        case terminal
    }
    public var kind: Kind
    public var path: String?

    public init(kind: Kind, path: String? = nil) { self.kind = kind; self.path = path }

    /// Short label shown on every line: `unified`, `stderr`, `main.log`, `crash`.
    public var tag: String {
        switch kind {
        case .unified: return "unified"
        case .stdout: return "stdout"
        case .stderr: return "stderr"
        case .launchdStdout: return "launchd:out"
        case .launchdStderr: return "launchd:err"
        case .file: return ((path ?? "file") as NSString).lastPathComponent
        case .crashReport: return "crash"
        case .appscope: return "appscope"
        case .terminal: return "tty"
        }
    }
}

public struct LogEvent: Codable, Sendable {
    public var timestamp: Date
    /// True when the line had no timestamp of its own and one was inferred
    /// (from the previous line, or the file's modification time).
    public var timestampInferred: Bool
    public var level: LogLevel
    public var source: LogSource
    public var message: String
    public var subsystem: String?
    public var category: String?
    public var pid: Int32?

    public init(timestamp: Date, timestampInferred: Bool = false, level: LogLevel, source: LogSource,
                message: String, subsystem: String? = nil, category: String? = nil, pid: Int32? = nil) {
        self.timestamp = timestamp; self.timestampInferred = timestampInferred; self.level = level
        self.source = source; self.message = message; self.subsystem = subsystem
        self.category = category; self.pid = pid
    }
}
