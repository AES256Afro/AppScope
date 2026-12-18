import Foundation

/// The standard pieces of an evidence folder.
public enum EvidenceContents {
    /// Largest tail of each raw log file copied in.
    public static let rawFileBytes = 10 << 20
    public static let maxCrashReports = 20

    /// First lines of every text file: what this is, who made it, where.
    public static func header(title: String, since: Date?, until: Date?) -> String {
        let host = EvidenceManifest.Host.current()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        var lines = [
            "\(AppScope.productName) \(AppScope.version) · \(AppScope.organization)",
            title,
            "Host: \(host.hostname) · \(host.model ?? "Mac") · macOS \(host.macOS)\(host.build.map { " (\($0))" } ?? "") · user \(host.user)",
            "Captured: \(f.string(from: Date()))",
        ]
        if let since { lines.append("Window: \(f.string(from: since)) → \(f.string(from: until ?? Date()))") }
        return lines.joined(separator: "\n")
    }

    /// `logs.txt` (readable) and `logs.ndjson` (one JSON event per line).
    public static func addLogs(_ events: [LogEvent], header: String, to folder: EvidenceFolder) throws {
        try folder.write(LogExport.text(events, withDate: true, header: header), to: "logs.txt",
                         note: "\(events.count) entries, merged and time-ordered")
        try folder.write(LogExport.ndjson(events), to: "logs.ndjson", note: "same entries as logs.txt, one JSON object per line")
    }

    /// Raw copies (tails) of the log files that were read, under `files/`.
    @discardableResult
    public static func addRawFiles(_ sources: [LogSource], to folder: EvidenceFolder) -> Int {
        var used = Set<String>()
        var copied = 0
        for source in sources {
            guard let path = source.path else { continue }
            var name = (path as NSString).lastPathComponent
            var n = 2
            while used.contains(name) { name = "\(n)-" + (path as NSString).lastPathComponent; n += 1 }
            used.insert(name)
            if folder.copy(file: path, to: "files/\(name)", maxBytes: rawFileBytes) { copied += 1 }
        }
        return copied
    }

    /// Crash, hang and resource reports for `names` modified since `since`, under `crash-reports/`.
    @discardableResult
    public static func addCrashReports(names: [String], home: String?, since: Date, to folder: EvidenceFolder) -> Int {
        let reports = CrashReports.find(names: names, home: home).filter { $0.date >= since }.prefix(maxCrashReports)
        for r in reports {
            folder.copy(file: r.path, to: "crash-reports/" + (r.path as NSString).lastPathComponent)
        }
        return reports.count
    }

    /// Specific reports (e.g. found by PID), under `crash-reports/`.
    public static func addCrashReports(_ reports: [CrashReport], to folder: EvidenceFolder) {
        for r in reports { folder.copy(file: r.path, to: "crash-reports/" + (r.path as NSString).lastPathComponent) }
    }

    /// launchd job plist and the app's Info.plist, under `config/`.
    public static func addConfig(launchdPlist: String?, bundlePath: String?, to folder: EvidenceFolder) {
        if let p = launchdPlist { folder.copy(file: p, to: "config/" + (p as NSString).lastPathComponent) }
        if let b = bundlePath { folder.copy(file: b + "/Contents/Info.plist", to: "config/Info.plist") }
    }
}

extension LogCollector {
    /// Home folder and crash-report names, for evidence builders.
    public var crashLookup: (names: [String], home: String?) { (plan.crashNames, plan.home) }
}
