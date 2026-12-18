import Foundation

public struct FileLink: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case executable, bundle, workingDirectory
        case stdout, stderr, openLog
        case launchdPlist, launchdStdout, launchdStderr
        case logDirectory, crashReport
        case preferences, managedPreferences, container, applicationSupport, caches
    }
    public var kind: Kind
    public var path: String
    public var exists: Bool
    /// Extra context, e.g. a crash report's date or "terminal (ttys003)".
    public var detail: String?
}

public struct CrashSummary: Codable, Sendable {
    public var total: Int
    public var last24Hours: Int
    public var latest: Date?
}

enum FileLinks {
    struct Input {
        var executable: String
        var bundle: BundleInfo?
        var appPath: String?
        var home: String?
        var user: String?
        var cwd: String?
        var openFiles: [OpenFile]
        var launchd: LaunchdJob?
        var managedPreferences: [String]
    }

    static func gather(_ input: Input, now: Date = Date()) -> (links: [FileLink], crashes: CrashSummary) {
        let fm = FileManager.default
        var links: [FileLink] = []
        func add(_ kind: FileLink.Kind, _ path: String?, detail: String? = nil, onlyIfExists: Bool = true) {
            guard let path, !path.isEmpty else { return }
            let exists = fm.fileExists(atPath: path)
            guard exists || !onlyIfExists, !links.contains(where: { $0.path == path && $0.kind == kind }) else { return }
            links.append(FileLink(kind: kind, path: path, exists: exists, detail: detail))
        }

        add(.executable, input.executable)
        add(.bundle, input.appPath)
        add(.workingDirectory, input.cwd)

        // Where stdout/stderr actually go.
        for file in input.openFiles where file.fd == "1" || file.fd == "2" {
            let kind: FileLink.Kind = file.fd == "1" ? .stdout : .stderr
            switch file.path {
            case "/dev/null": links.append(FileLink(kind: kind, path: file.path, exists: true, detail: "discarded"))
            case let p where p.hasPrefix("/dev/ttys"):
                links.append(FileLink(kind: kind, path: p, exists: true, detail: "terminal (\((p as NSString).lastPathComponent))"))
            case let p where file.type == "REG": add(kind, p)
            default: links.append(FileLink(kind: kind, path: file.path, exists: true, detail: file.type.lowercased()))
            }
        }

        // Log-like files it has open for writing (read-only opens are someone else's logs).
        for file in input.openFiles where file.type == "REG" && Int(file.fd) != nil && file.isWritten && looksLikeLog(file.path) {
            add(.openLog, file.path)
        }

        if let job = input.launchd {
            add(.launchdPlist, job.plistPath)
            // Show configured log paths even if missing: launchd can't create parent folders.
            add(.launchdStdout, job.standardOutPath, detail: "from launchd job", onlyIfExists: false)
            add(.launchdStderr, job.standardErrorPath, detail: "from launchd job", onlyIfExists: false)
        }

        let exeName = (input.executable as NSString).lastPathComponent
        let names = orderedUnique([input.bundle?.name, input.bundle?.identifier, exeName])
        let libraries = [input.home.map { $0 + "/Library" }, "/Library"].compactMap { $0 }
        for lib in libraries {
            for name in names { add(.logDirectory, "\(lib)/Logs/\(name)") }
        }

        if let id = input.bundle?.identifier, let home = input.home {
            add(.preferences, "\(home)/Library/Preferences/\(id).plist")
            add(.container, "\(home)/Library/Containers/\(id)")
            add(.caches, "\(home)/Library/Caches/\(id)")
        }
        if let home = input.home {
            for name in names { add(.applicationSupport, "\(home)/Library/Application Support/\(name)") }
        }
        for path in input.managedPreferences { add(.managedPreferences, path) }

        // Crash, hang, and spin reports.
        let reports = CrashReports.find(names: orderedUnique([exeName, input.bundle?.name]), home: input.home)
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        for r in reports.prefix(5) { add(.crashReport, r.path, detail: iso.string(from: r.date)) }
        let crashes = CrashSummary(total: reports.count,
                                   last24Hours: reports.filter { now.timeIntervalSince($0.date) < 86_400 }.count,
                                   latest: reports.first?.date)
        return (links, crashes)
    }

    static let logExtensions: Set<String> = ["log", "out", "err", "txt"]

    static func looksLikeLog(_ path: String) -> Bool {
        let lower = path.lowercased()
        let base = (lower as NSString).lastPathComponent
        let ext = (base as NSString).pathExtension
        // LevelDB/IndexedDB write-ahead files ("000003.log") are databases, not logs.
        if ext == "log", base.dropLast(4).allSatisfy(\.isNumber) { return false }
        if ext == "log" || ext == "out" || ext == "err" || base.contains(".log.") || base.contains(".log_") { return true }
        // In a log folder, accept plain text and extensionless files; not configs or databases.
        let inLogFolder = lower.contains("/logs/") || lower.hasPrefix("/var/log/") || lower.hasPrefix("/private/var/log/")
        return inLogFolder && (ext.isEmpty || logExtensions.contains(ext))
    }

    private static func orderedUnique(_ items: [String?]) -> [String] {
        var seen = Set<String>()
        return items.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
