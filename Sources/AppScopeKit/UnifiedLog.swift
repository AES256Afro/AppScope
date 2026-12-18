import Foundation

/// The macOS unified log (os_log / NSLog / Logger), via `/usr/bin/log`.
/// Always the absolute path: in zsh, `log` is a different built-in command.
enum UnifiedLog {
    static let tool = "/usr/bin/log"

    /// `processID == 873`, or `process == "Claude"` to include earlier
    /// (e.g. crashed) instances of the same executable.
    static func predicate(pid: Int32, processName: String?) -> String {
        if let name = processName {
            return "process == \"\(name.replacingOccurrences(of: "\"", with: "\\\""))\""
        }
        return "processID == \(pid)"
    }

    static func showArguments(predicate: String, since: Date, minLevel: LogLevel) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
        var args = ["show", "--style", "ndjson", "--predicate", predicate, "--start", f.string(from: since)]
        if minLevel <= .info { args.append("--info") }
        if minLevel <= .debug { args.append("--debug") }
        return args
    }

    static func streamArguments(predicate: String, minLevel: LogLevel) -> [String] {
        let level = minLevel <= .debug ? "debug" : minLevel <= .info ? "info" : "default"
        return ["stream", "--style", "ndjson", "--predicate", predicate, "--level", level]
    }

    /// One NDJSON line → event. Skips banners, trailers, and non-log events (activities, signposts).
    static func parse(line: some StringProtocol) -> LogEvent? {
        guard line.first == "{",
              let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              (obj["eventType"] as? String) == "logEvent",
              let message = obj["eventMessage"] as? String,
              let ts = (obj["timestamp"] as? String).flatMap({ LogLineParser.timestamp(in: $0) })
        else { return nil }
        let level: LogLevel
        switch obj["messageType"] as? String {
        case "Debug": level = .debug
        case "Info": level = .info
        case "Error": level = .error
        case "Fault": level = .fault
        default: level = .notice
        }
        func nonEmpty(_ key: String) -> String? { (obj[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return LogEvent(timestamp: ts, level: level, source: LogSource(kind: .unified), message: message,
                        subsystem: nonEmpty("subsystem"), category: nonEmpty("category"),
                        pid: (obj["processID"] as? NSNumber)?.int32Value)
    }

    /// Past entries. The error string explains failures (e.g. not an admin, sandboxed).
    static func history(predicate: String, since: Date, minLevel: LogLevel) -> (events: [LogEvent], error: String?) {
        guard let result = Shell.run(tool, showArguments(predicate: predicate, since: since, minLevel: minLevel), timeout: 180) else {
            return ([], "couldn't run \(tool)")
        }
        let events = result.stdout.split(separator: "\n").compactMap { parse(line: $0) }
        if result.timedOut { return (events, "log show timed out; try a shorter --since") }
        if !result.succeeded, events.isEmpty {
            let reason = (result.stderr + result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            return ([], reason.isEmpty ? "log show exited with status \(result.status)" : reason)
        }
        return (events, nil)
    }

    /// `log stream` running in the background, one callback per event.
    final class Stream {
        private let process = Process()
        private var buffer = Data()

        init(predicate: String, minLevel: LogLevel) {
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = streamArguments(predicate: predicate, minLevel: minLevel)
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        /// `onEvent` is called on a background thread; `onError` if the stream can't start or dies.
        func start(onEvent: @escaping (LogEvent) -> Void, onError: @escaping (String) -> Void) {
            let pipe = Pipe()
            process.standardOutput = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                guard let self else { return }
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil; return }
                self.buffer.append(chunk)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let line = self.buffer[self.buffer.startIndex..<nl]
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                    if let event = UnifiedLog.parse(line: String(decoding: line, as: UTF8.self)) { onEvent(event) }
                }
            }
            process.terminationHandler = { p in
                if p.terminationReason == .exit, p.terminationStatus != 0 {
                    onError("log stream exited with status \(p.terminationStatus)")
                }
            }
            do { try process.run() } catch { onError("couldn't run \(tool): \(error.localizedDescription)") }
        }

        func stop() { if process.isRunning { process.terminate() } }
    }
}

/// Public entry point for one PID's past unified-log entries (used by `run` after the command exits).
public enum UnifiedLogHistory {
    public static func forPID(_ pid: Int32, since: Date, minLevel: LogLevel = .info) -> (events: [LogEvent], error: String?) {
        UnifiedLog.history(predicate: UnifiedLog.predicate(pid: pid, processName: nil), since: since, minLevel: minLevel)
    }
}
