import Foundation

public struct CrashReport: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case crash, hang, resource, other }
    public var path: String
    public var date: Date
    public var kind: Kind
    /// "EXC_BAD_ACCESS (SIGSEGV) · Namespace SIGNAL, Code 11"
    public var summary: String?
    /// PID of the process that crashed (tells this instance from earlier ones).
    public var pid: Int32?
}

/// Crash, hang, and resource reports written by ReportCrash / spindump.
public enum CrashReports {
    static let extensions: Set<String> = ["ips", "crash", "hang", "spin", "diag"]

    static func directories(home: String?) -> [String] {
        [home.map { $0 + "/Library/Logs/DiagnosticReports" }, "/Library/Logs/DiagnosticReports"].compactMap { $0 }
    }

    /// Reports whose file name starts with one of `names` ("Claude-2026-…", "inSync_2026-…"), newest first.
    static func find(names: [String], home: String?, directories: [String]) -> [(path: String, date: Date)] {
        let fm = FileManager.default
        var found: [(String, Date)] = []
        for dir in directories {
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                guard extensions.contains((file as NSString).pathExtension),
                      names.contains(where: { file.hasPrefix($0 + "-") || file.hasPrefix($0 + "_") || file.hasPrefix($0 + ".") })
                else { continue }
                let path = "\(dir)/\(file)"
                let date = FileTailer.stat(path)?.mtime ?? .distantPast
                found.append((path, date))
            }
        }
        return found.sorted { $0.1 > $1.1 }
    }

    public static func summarize(path: String, date: Date) -> CrashReport {
        let name = (path as NSString).lastPathComponent
        var kind: CrashReport.Kind = .other
        if name.contains("_resource") { kind = .resource }
        else if name.hasSuffix(".hang") || name.hasSuffix(".spin") { kind = .hang }
        else if name.hasSuffix(".crash") { kind = .crash }
        var report = CrashReport(path: path, date: date, kind: kind)

        guard let fh = FileHandle(forReadingAtPath: path) else { return report }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 8 << 20) else { return report }
        let text = String(decoding: data, as: UTF8.self)

        if name.hasSuffix(".ips"), let nl = text.firstIndex(of: "\n") {
            // .ips = one-line JSON header + JSON body.
            let header = (try? JSONSerialization.jsonObject(with: Data(text[..<nl].utf8))) as? [String: Any] ?? [:]
            let body = (try? JSONSerialization.jsonObject(with: Data(text[text.index(after: nl)...].utf8))) as? [String: Any] ?? [:]
            switch header["bug_type"] as? String {
            case "309", "109": report.kind = .crash
            case "298", "288", "211": report.kind = .hang
            case "385", "202", "142": report.kind = .resource
            default: break
            }
            report.pid = (body["pid"] as? NSNumber)?.int32Value
            var parts: [String] = []
            if let ex = body["exception"] as? [String: Any], let type = ex["type"] as? String {
                parts.append(type + ((ex["signal"] as? String).map { " (\($0))" } ?? ""))
            }
            if let term = body["termination"] as? [String: Any] {
                if let indicator = term["indicator"] as? String { parts.append(indicator) }
                else if let ns = term["namespace"] as? String { parts.append("terminated by \(ns)") }
            }
            if let asi = body["asi"] as? [String: [String]], let first = asi.values.first?.first {
                parts.append(String(first.prefix(160)))
            }
            report.summary = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else {
            // Text formats (.crash, .diag, .hang): pick the telling lines.
            let keys = ["Exception Type:", "Termination Reason:", "Event:", "Action taken:", "Crashed Thread:"]
            let lines = text.split(separator: "\n").prefix(400)
            let picked = keys.compactMap { key in
                lines.first { $0.trimmingCharacters(in: .whitespaces).hasPrefix(key) }?
                    .trimmingCharacters(in: .whitespaces)
            }
            report.summary = picked.prefix(2).joined(separator: " · ").nilIfEmpty
            if let pidLine = lines.first(where: { $0.hasPrefix("PID:") || $0.hasPrefix("Process:") }),
               let open = pidLine.lastIndex(of: "["), let close = pidLine.lastIndex(of: "]"), open < close {
                report.pid = Int32(pidLine[pidLine.index(after: open)..<close])
            }
            if text.contains("Event:") && text.contains("cpu") { report.kind = .resource }
        }
        return report
    }

    public static func event(for report: CrashReport, currentPID: Int32?) -> LogEvent {
        let what: String
        switch report.kind {
        case .crash: what = "Crashed"
        case .hang: what = "Hang report"
        case .resource: what = "Resource report"
        case .other: what = "Diagnostic report"
        }
        var message = what
        if let pid = report.pid { message += " (PID \(pid)\(pid == currentPID ? ", this process" : ""))" }
        if let s = report.summary { message += ": \(s)" }
        message += "\n  " + report.path
        return LogEvent(timestamp: report.date, level: report.kind == .crash ? .fault : .warning,
                        source: LogSource(kind: .crashReport, path: report.path), message: message, pid: report.pid)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension CrashReports {
    /// True once a report for `names` newer than `since` exists (for waiting after a crash).
    public static func hasReport(names: [String], home: String?, since: Date) -> Bool {
        find(names: names, home: home).contains { $0.date >= since }
    }

    public static func find(names: [String], home: String?) -> [(path: String, date: Date)] {
        find(names: names, home: home, directories: directories(home: home))
    }
}

extension CrashReports {
    /// Reports written since `since` for a specific PID, whatever the file is named
    /// (`/bin/sh` crashes are filed as `bash-…`, wrappers under their real binary's name).
    public static func reports(forPID pid: Int32, since: Date, home: String?) -> [CrashReport] {
        let fm = FileManager.default
        var found: [CrashReport] = []
        for dir in directories(home: home) {
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where extensions.contains((file as NSString).pathExtension) {
                let path = "\(dir)/\(file)"
                guard let date = FileTailer.stat(path)?.mtime, date >= since else { continue }
                let report = summarize(path: path, date: date)
                if report.pid == pid { found.append(report) }
            }
        }
        return found.sorted { $0.date < $1.date }
    }
}
