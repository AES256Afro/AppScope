import Foundation

/// Everything about one install: what the package said it would do, how it ran, and what
/// actually changed on the Mac (registered items and every file written).
public struct InstallReport: Codable, Sendable {
    public enum Method: String, Codable, Sendable {
        /// `installer -pkg` as root.
        case installer
        /// Installer.app (the user authenticates).
        case gui
        /// App copied into /Applications from a disk image or zip.
        case copy
        /// Noticed by `watch`: something else ran the install.
        case observed
    }

    public var title: String
    public var source: String?
    public var method: Method
    public var startedAt: Date
    public var endedAt: Date
    public var succeeded: Bool
    public var exitStatus: Int32?
    public var installerOutput: [String]
    public var preflight: PackagePreflight?
    public var changes: InstallChanges
    /// File changes FSEvents saw (up to `maxFiles`), and the total.
    /// File changes that belong to this install (inside its apps, or naming its packages,
    /// bundle IDs, or vendor), up to `maxFiles`, and their total.
    public var files: [FileChangeRecorder.Entry]
    public var fileCount: Int
    /// Other file changes during the install, from whatever else was running (FSEvents can't
    /// say which process wrote a file).
    public var otherFiles: [FileChangeRecorder.Entry]
    public var otherFileCount: Int
    public var filesRecorded: Bool
    public var installLog: [String]
    /// Bundles PackageKit installed somewhere other than the package's path, because another
    /// copy with the same bundle ID was found ("bundle relocation").
    public var relocations: [Relocation] = []
    public var apps: [InstalledApp]
    public var host: String
    public var user: String
    public var macOS: String
    public var appscopeVersion: String
    public var notes: [String]

    public static let maxFiles = 50_000

    public var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }

    public struct Relocation: Codable, Sendable, Hashable {
        public var intended: String
        public var actual: String
    }

    public struct InstalledApp: Codable, Sendable {
        public var path: String
        public var name: String
        public var bundleID: String?
        public var version: String?
        public var change: String
        public var signer: String
        public var teamID: String?
        public var notarized: Bool?
        public var signatureValid: Bool
        public var architectures: [String]
        public var librariesLinked: Int?
        public var librariesMissing: [String]
        public var launchdLabel: String?
        /// Health check results for the installed copy.
        public var checks: [CheckResult]
        /// Folder (inside the report) with its .mobileconfig, .plist, deploy script, and check profile.
        public var deployFolder: String?
        public var deploySummary: [String]
    }
}

public final class InstallSession: @unchecked Sendable {
    public struct Options: Sendable {
        /// nil: pick (installer as root, else Installer.app; copy for apps).
        public var method: InstallReport.Method?
        public var recordFiles = true
        /// Seconds to keep recording after the installer finishes (postinstall work, launchd).
        public var settle: TimeInterval = 5
        public var applicationsFolder = "/Applications"
        public init(method: InstallReport.Method? = nil) { self.method = method }
    }

    public let path: String
    public let options: Options
    public var progress: (@Sendable (String) -> Void)?

    public init(path: String, options: Options = Options()) {
        self.path = CaptureRoot.absolute(path)
        self.options = options
    }

    /// Preflight → before → install (recording files) → after → report.
    public func run() throws -> InstallReport {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("appscope-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        say("Checking \((path as NSString).lastPathComponent)…")
        let preflight = try PackagePreflight.inspect(path, scratch: scratch)

        // Decide how before taking the baseline, so a mount isn't recorded as a change.
        var mount: String?
        defer { if let mount { DiskImage.detach(mount) } }
        var target = path
        var method = options.method
        switch preflight.kind {
        case .pkg: break
        case .dmg:
            say("Mounting the disk image…")
            let m = try DiskImage.attach(path)
            mount = m
            let items = DiskImage.installables(in: m)
            guard let item = items.first(where: { $0.hasSuffix(".pkg") || $0.hasSuffix(".mpkg") }) ?? items.first(where: { $0.hasSuffix(".app") }) else {
                throw InstallError.nothingToInstall(path)
            }
            target = item
        case .zip:
            let out = scratch.appendingPathComponent("unzipped")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            guard Shell.run("/usr/bin/ditto", ["-x", "-k", path, out.path], timeout: 600)?.succeeded == true,
                  let app = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).first(where: { $0.hasSuffix(".app") }) else {
                throw InstallError.nothingToInstall(path)
            }
            target = out.appendingPathComponent(app).path
        case .app: break
        }
        let isPackage = target.hasSuffix(".pkg") || target.hasSuffix(".mpkg")
        if method == nil { method = isPackage ? (getuid() == 0 ? .installer : .gui) : .copy }
        if method == .installer, getuid() != 0 { throw InstallError.needsRoot }
        if !isPackage, method != .copy { method = .copy }

        say("Taking the before snapshot…")
        let before = SystemSnapshot.take()
        let logOffset = Self.logSize()
        let recorder = FileChangeRecorder()
        let recording = options.recordFiles && recorder.start(ignoring: (mount.map { [$0 + "/"] } ?? []) + [scratch.path + "/"])
        let started = Date()

        var output: [String] = []
        var status: Int32?
        var succeeded = false
        switch method! {
        case .installer:
            say("Installing with installer (as root)…")
            let r = Shell.run("/usr/sbin/installer", ["-pkg", target, "-target", "/", "-verboseR"], timeout: 7_200)
            output = ((r?.stdout ?? "") + (r?.stderr ?? "")).split(separator: "\n").map(String.init).filter { !$0.hasPrefix("installer:%") }
            status = r?.status
            succeeded = r?.succeeded == true
        case .gui:
            say("Opening Installer. Finish the install there; AppScope is recording.")
            let r = Shell.run("/usr/bin/open", ["-W", "-n", "-a", "/System/Library/CoreServices/Installer.app", target], timeout: 14_400)
            status = r?.status
            succeeded = r?.status == 0
        case .copy:
            let dest = options.applicationsFolder + "/" + (target as NSString).lastPathComponent
            say("Copying \((target as NSString).lastPathComponent) to \(options.applicationsFolder)…")
            // Copy beside the destination first; the old copy goes to the Trash only once the new
            // one is complete, so a failed copy leaves the installed app in place.
            let staging = options.applicationsFolder + "/.appscope-\(UUID().uuidString.prefix(8))-" + (target as NSString).lastPathComponent
            let r = Shell.run("/usr/bin/ditto", [target, staging], timeout: 3_600)
            output += ((r?.stdout ?? "") + (r?.stderr ?? "")).split(separator: "\n").map(String.init)
            status = r?.status
            succeeded = r?.succeeded == true
            if succeeded {
                var trashed: NSURL?
                do {
                    if FileManager.default.fileExists(atPath: dest) {
                        try FileManager.default.trashItem(at: URL(fileURLWithPath: dest), resultingItemURL: &trashed)
                        output.append("Moved the old copy of \(dest) to the Trash.")
                    }
                    try FileManager.default.moveItem(atPath: staging, toPath: dest)
                } catch {
                    try? FileManager.default.removeItem(atPath: staging)
                    if let trashed = trashed as URL?, !FileManager.default.fileExists(atPath: dest) {
                        try? FileManager.default.moveItem(at: trashed, to: URL(fileURLWithPath: dest))
                    }
                    recorder.stop(); throw InstallError.failed("couldn't replace \(dest): \(error.localizedDescription)")
                }
            } else {
                try? FileManager.default.removeItem(atPath: staging)
            }
        case .observed:
            break
        }

        say("Waiting \(Int(options.settle)) s for post-install work…")
        Thread.sleep(forTimeInterval: options.settle)
        recorder.stop()
        say("Taking the after snapshot…")
        let after = SystemSnapshot.take()
        let changes = InstallChanges(before: before, after: after)
        if method == .gui {
            // Installer.app doesn't report a status; a new or updated receipt means it worked.
            succeeded = !changes.receiptsAdded.isEmpty || !changes.receiptsUpdated.isEmpty
        }
        let title = preflight.title ?? preflight.name
        return InstallSession.report(title: title, source: path, method: method!, started: started, ended: Date(), succeeded: succeeded,
                                     status: status, output: output, preflight: preflight, changes: changes,
                                     recorder: recording ? recorder : nil, logOffset: logOffset,
                                     notes: (before.notes + (recording ? [] : ["File changes weren't recorded (FSEvents unavailable here)."])).uniqued(),
                                     progress: progress)
    }

    func say(_ s: String) { progress?(s) }

    static func logSize() -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: "/var/log/install.log"))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Words that tie a path to this install: its apps' paths and names, package and bundle IDs,
    /// and the vendor part of those IDs (com.druva.inSync → druva).
    static func relatedTokens(changes: InstallChanges, preflight: PackagePreflight?) -> (prefixes: [String], words: [String]) {
        var prefixes = changes.touchedApps.map(\.path) + changes.launchdAdded.map(\.path) + changes.launchdChanged.map(\.after.path)
            + changes.filesAdded.map(\.path) + changes.filesChanged.map(\.after.path)
        var ids = changes.receiptsAdded.map(\.id) + changes.receiptsUpdated.map(\.after.id) + changes.touchedApps.compactMap(\.bundleID)
            + changes.launchdAdded.compactMap(\.label)
        var names = changes.touchedApps.map(\.name)
        for c in (preflight.map { $0.components + $0.nested.flatMap(\.components) } ?? []) {
            ids.append(c.identifier)
            let base = c.installLocation == "/" ? "" : c.installLocation
            prefixes += c.topLevelItems.map { base + "/" + $0 }.filter { $0.split(separator: "/").count >= 2 && !["/Applications", "/Library", "/usr", "/private", "/opt", "/Users", "/System"].contains($0) }
            names += c.bundles.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        }
        let generic: Set<String> = ["com", "org", "net", "io", "app", "apple", "pkg", "mac", "macos", "us", "gov", "edu", "co", "de", "uk"]
        let vendors = ids.compactMap { id -> String? in
            let parts = id.lowercased().split(separator: ".").map(String.init)
            return parts.first { !generic.contains($0) && $0.count >= 4 }
        }
        return (prefixes.uniqued(), (ids + names + vendors).map { $0.lowercased() }.filter { $0.count >= 4 }.uniqued())
    }

    static func isRelated(_ path: String, tokens: (prefixes: [String], words: [String])) -> Bool {
        if tokens.prefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        let lower = path.lowercased()
        return tokens.words.contains { lower.contains($0) }
    }

    static func attribute(_ entries: [FileChangeRecorder.Entry], changes: InstallChanges, preflight: PackagePreflight?)
        -> ([FileChangeRecorder.Entry], [FileChangeRecorder.Entry]) {
        let tokens = relatedTokens(changes: changes, preflight: preflight)
        var mine: [FileChangeRecorder.Entry] = [], other: [FileChangeRecorder.Entry] = []
        for e in entries { if isRelated(e.path, tokens: tokens) { mine.append(e) } else { other.append(e) } }
        return (mine, other)
    }

    /// install.log lines written since `offset`, from installer processes.
    static func installLog(since offset: UInt64) -> [String] {
        guard let h = FileHandle(forReadingAtPath: "/var/log/install.log") else { return [] }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        guard end > offset else { return [] }
        try? h.seek(toOffset: max(offset, end > 8 << 20 ? end - (8 << 20) : 0))
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        let keep = ["installer[", "Installer[", "package_script_service", "installd[", "system_installd", "PackageKit", "shove[", "softwareupdated"]
        let lines = text.split(separator: "\n").map(String.init).filter { l in keep.contains { l.contains($0) } && !l.contains("softwareupdated") }
        // installer writes many lines twice in a row.
        var unique: [String] = []
        for l in lines where l != unique.last { unique.append(l) }
        return Array(unique.suffix(5_000))
    }

    /// "PackageKit: Applications/X.app relocated to Users/me/Downloads/X.app".
    static func relocations(in log: [String]) -> [InstallReport.Relocation] {
        log.compactMap { line -> InstallReport.Relocation? in
            guard let r = line.range(of: "PackageKit: "), let mid = line.range(of: " relocated to ", range: r.upperBound..<line.endIndex) else { return nil }
            let from = "/" + line[r.upperBound..<mid.lowerBound].trimmingCharacters(in: .whitespaces)
            let to = "/" + line[mid.upperBound...].trimmingCharacters(in: .whitespaces)
            return InstallReport.Relocation(intended: from, actual: to)
        }.uniqued()
    }

    /// Builds the report; profiles the apps the install touched.
    static func report(title: String, source: String?, method: InstallReport.Method, started: Date, ended: Date, succeeded: Bool,
                       status: Int32?, output: [String], preflight: PackagePreflight?, changes: InstallChanges,
                       recorder: FileChangeRecorder?, logOffset: UInt64, notes: [String],
                       progress: (@Sendable (String) -> Void)?) -> InstallReport {
        progress?("Profiling what was installed…")
        let all = recorder?.entries ?? []
        let (entries, others) = attribute(all, changes: changes, preflight: preflight)
        var changes = changes
        let tokens = relatedTokens(changes: changes, preflight: preflight)
        let otherPrefs = changes.preferencesChanged.filter { !isRelated($0, tokens: tokens) }
        changes.preferencesChanged.removeAll { otherPrefs.contains($0) }
        // Jobs that happened to load meanwhile (Spotlight workers, other apps' agents).
        changes.labelsLoaded = changes.labelsLoaded.filter { isRelated($0, tokens: tokens) }
        changes.labelsUnloaded = changes.labelsUnloaded.filter { isRelated($0, tokens: tokens) }
        let log = installLog(since: logOffset)
        let moved = relocations(in: log)
        var touched = changes.touchedApps
        // Relocated bundles land outside the app folders the snapshot watches: profile them too.
        for m in moved where m.actual.hasSuffix(".app") && !touched.contains(where: { $0.path == m.actual }) {
            let info = NSDictionary(contentsOfFile: m.actual + "/Contents/Info.plist") as? [String: Any] ?? [:]
            touched.append(SystemSnapshot.App(path: m.actual, bundleID: info["CFBundleIdentifier"] as? String,
                                              name: ((m.actual as NSString).lastPathComponent as NSString).deletingPathExtension,
                                              version: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String, modified: nil))
        }
        var apps: [InstallReport.InstalledApp] = []
        for app in touched {
            let change = moved.contains { $0.actual == app.path } ? "relocated here instead of \(moved.first { $0.actual == app.path }!.intended)"
                : changes.appsAdded.contains { $0.path == app.path } ? "added"
                : changes.appsUpdated.first { $0.after.path == app.path }.map { "updated \($0.before.version ?? "?") → \($0.after.version ?? "?")" } ?? "changed"
            guard let p = try? Profiler.profile(path: app.path, options: .init(cpuInterval: 0, includeOpenFiles: false)) else { continue }
            apps.append(InstallReport.InstalledApp(
                path: app.path, name: app.name, bundleID: app.bundleID, version: app.version, change: change,
                signer: p.signature.signer.rawValue, teamID: p.signature.teamID, notarized: p.signature.isNotarized,
                signatureValid: p.signature.isValid, architectures: p.dependencies?.architectures ?? [],
                librariesLinked: p.dependencies?.libraries.count,
                librariesMissing: p.dependencies?.missing.map { ($0.installName as NSString).lastPathComponent } ?? [],
                launchdLabel: p.launchd?.label, checks: BuiltInChecks.evaluate(p), deployFolder: nil, deploySummary: []))
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return InstallReport(title: title, source: source, method: method, startedAt: started, endedAt: ended, succeeded: succeeded,
                             exitStatus: status, installerOutput: Array(output.suffix(400)), preflight: preflight, changes: changes,
                             files: Array(entries.prefix(InstallReport.maxFiles)), fileCount: entries.count,
                             otherFiles: Array((others + otherPrefs.map { FileChangeRecorder.Entry(path: $0, action: .modified, isDirectory: false) })
                                .uniqued().prefix(InstallReport.maxFiles)),
                             otherFileCount: others.count, filesRecorded: recorder != nil,
                             installLog: log, relocations: moved, apps: apps, host: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                             user: NSUserName(), macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                             appscopeVersion: AppScope.version, notes: notes)
    }
}

// MARK: Watching

/// Notices installs nobody told AppScope about (Self Service, Munki, an MDM push, a
/// drag-install): it watches receipts, app folders, launchd folders, and installer processes,
/// and when activity stops it writes a before/after report.
public final class InstallWatcher: @unchecked Sendable {
    public var quietPeriod: TimeInterval = 15
    public var pollInterval: TimeInterval = 3
    /// "Install activity: …", "Report written: …".
    public var onEvent: (@Sendable (String) -> Void)?
    public var onReport: (@Sendable (InstallReport) -> Void)?

    private var running = false
    private let lock = NSLock()

    public init() {}

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    public func stop() { lock.lock(); running = false; lock.unlock() }

    /// Runs until `stop()`, on its own thread.
    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        let t = Thread { [weak self] in self?.loop() }
        t.name = "appscope.watch"
        t.start()
    }

    /// Processes that only run while an install is in progress (not PackageKit's XPC services,
    /// which linger long after).
    static let installerProcesses: Set<String> = ["Installer", "installer", "Installer Progress"]

    private func loop() {
        var baseline = SystemSnapshot.take()
        var recorder = FileChangeRecorder()
        var recording = recorder.start()
        var logOffset = InstallSession.logSize()
        var fingerprint = Self.fingerprint()
        var activeSince: Date?
        var lastActivity = Date.distantPast
        onEvent?("Watching for installs" + (recording ? "" : " (file changes can't be recorded here)") + ".")
        while isRunning {
            Thread.sleep(forTimeInterval: pollInterval)
            let now = Self.fingerprint()
            let installing = Self.installerRunning()
            if now != fingerprint || installing {
                if activeSince == nil {
                    activeSince = Date()
                    onEvent?(installing ? "Installer running: recording." : "Install activity: recording.")
                }
                lastActivity = Date()
                fingerprint = now
            }
            guard let since = activeSince, !installing, Date().timeIntervalSince(lastActivity) >= quietPeriod else { continue }
            recorder.stop()
            let after = SystemSnapshot.take()
            let changes = InstallChanges(before: baseline, after: after)
            if !changes.isEmpty {
                let title = changes.receiptsAdded.first?.id ?? changes.appsAdded.first?.name ?? changes.appsUpdated.first?.after.name
                    ?? changes.receiptsUpdated.first?.after.id ?? changes.launchdAdded.first?.label ?? "Install"
                let report = InstallSession.report(title: title, source: nil, method: .observed, started: since, ended: Date(), succeeded: true,
                                                   status: nil, output: [], preflight: nil, changes: changes,
                                                   recorder: recording ? recorder : nil, logOffset: logOffset,
                                                   notes: baseline.notes, progress: nil)
                onReport?(report)
            } else {
                onEvent?("Activity ended with no installed changes.")
            }
            baseline = after
            recorder = FileChangeRecorder()
            recording = recorder.start()
            logOffset = InstallSession.logSize()
            fingerprint = Self.fingerprint()
            activeSince = nil
        }
        recorder.stop()
        onEvent?("Stopped watching.")
    }

    static func installerRunning() -> Bool {
        ProcessSampler.snapshot(interval: 0).contains { installerProcesses.contains($0.name) }
    }

    /// Cheap change detector: modification dates and entry counts of the watched folders.
    static func fingerprint() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/var/db/receipts"] + SystemSnapshot.appFolders(home: home) + SystemSnapshot.launchdFolders(home: home)
            + SystemSnapshot.hashedFolders(home: home).map(\.0)
        return dirs.map { d in
            let attrs = try? FileManager.default.attributesOfItem(atPath: d)
            let count = (try? FileManager.default.contentsOfDirectory(atPath: d).count) ?? -1
            return "\(d)|\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(count)"
        }
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}
