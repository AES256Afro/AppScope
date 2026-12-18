import CryptoKit
import Foundation

/// What's installed on the Mac at one moment, in the places installers touch: package receipts,
/// apps, launchd jobs, privileged helpers, system and kernel extensions, configuration profiles,
/// command-line tools, and preference files. Two snapshots diff into an `InstallChanges`.
public struct SystemSnapshot: Codable, Sendable {
    public var takenAt: Date
    public var receipts: [String: Receipt]
    public var apps: [String: App]
    /// Keyed by plist path.
    public var launchdJobs: [String: Job]
    /// path → SHA-256 (helpers, CLI tools, kexts: small sets where content changes matter).
    public var files: [String: FileEntry]
    public var systemExtensions: [String]
    public var profiles: [String]
    /// Loaded launchd labels in the user's GUI domain.
    public var loadedLabels: [String]
    /// Preference files: path → modification date.
    public var preferenceFiles: [String: Date]
    /// What couldn't be read (needs root, or blocked).
    public var notes: [String]

    public struct Receipt: Codable, Sendable, Equatable {
        public var id: String
        public var version: String?
        public var installDate: Date?
        public var installPrefix: String?
    }

    public struct App: Codable, Sendable, Equatable {
        public var path: String
        public var bundleID: String?
        public var name: String
        public var version: String?
        public var build: String?
        public var modified: Date?
    }

    public struct Job: Codable, Sendable, Equatable {
        public var path: String
        public var label: String?
        public var program: String?
        public var runAtLoad: Bool?
        public var keepAlive: Bool?
        public var sha256: String?
    }

    public struct FileEntry: Codable, Sendable, Equatable {
        public var path: String
        public var kind: String
        public var sha256: String?
        public var size: UInt64
    }

    /// Where apps are looked for (top level and one folder deep, like /Applications/Utilities).
    public static func appFolders(home: String) -> [String] { ["/Applications", "\(home)/Applications"] }

    static func launchdFolders(home: String) -> [String] {
        ["/Library/LaunchAgents", "/Library/LaunchDaemons", "\(home)/Library/LaunchAgents"]
    }

    /// Folders where every file is hashed (small, and a change in them matters).
    static func hashedFolders(home: String) -> [(String, String)] {
        [("/Library/PrivilegedHelperTools", "privileged helper"), ("/usr/local/bin", "command-line tool"),
         ("/opt/homebrew/bin", "command-line tool"), ("/Library/Extensions", "kernel extension"),
         ("/etc/paths.d", "PATH entry"), ("/Library/Security/SecurityAgentPlugins", "authorization plug-in"),
         ("/Library/Application Support/com.apple.TCC", "privacy database")]
    }

    public static func take(home: String = FileManager.default.homeDirectoryForCurrentUser.path, includeHashes: Bool = true) -> SystemSnapshot {
        var notes: [String] = []
        let fm = FileManager.default

        var receipts: [String: Receipt] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: "/var/db/receipts")) ?? [] where name.hasSuffix(".plist") {
            guard let d = NSDictionary(contentsOfFile: "/var/db/receipts/\(name)") as? [String: Any],
                  let id = d["PackageIdentifier"] as? String else { continue }
            receipts[id] = Receipt(id: id, version: d["PackageVersion"] as? String, installDate: d["InstallDate"] as? Date,
                                   installPrefix: d["InstallPrefixPath"] as? String)
        }

        var apps: [String: App] = [:]
        func addApp(_ path: String) {
            let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? [:]
            let modified = (try? fm.attributesOfItem(atPath: path + "/Contents/Info.plist"))?[.modificationDate] as? Date
            apps[path] = App(path: path, bundleID: info["CFBundleIdentifier"] as? String,
                             name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
                             version: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String, modified: modified)
        }
        for root in appFolders(home: home) {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
                let path = root + "/" + name
                if name.hasSuffix(".app") { addApp(path); continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, !name.hasPrefix(".") else { continue }
                for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where sub.hasSuffix(".app") { addApp(path + "/" + sub) }
            }
        }

        var jobs: [String: Job] = [:]
        for dir in launchdFolders(home: home) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".plist") {
                let path = dir + "/" + name
                let d = NSDictionary(contentsOfFile: path) as? [String: Any] ?? [:]
                let program = d["Program"] as? String ?? (d["ProgramArguments"] as? [String])?.first
                let keepAlive = d["KeepAlive"].map { ($0 as? Bool) ?? true }
                jobs[path] = Job(path: path, label: d["Label"] as? String, program: program, runAtLoad: d["RunAtLoad"] as? Bool,
                                 keepAlive: keepAlive, sha256: includeHashes ? sha256(path) : nil)
            }
        }

        var files: [String: FileEntry] = [:]
        for (dir, kind) in hashedFolders(home: home) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !name.hasPrefix(".") {
                let path = dir + "/" + name
                let attrs = try? fm.attributesOfItem(atPath: path)
                let isFile = attrs?[.type] as? FileAttributeType == .typeRegular
                files[path] = FileEntry(path: path, kind: kind, sha256: includeHashes && isFile ? sha256(path) : nil,
                                        size: (attrs?[.size] as? NSNumber)?.uint64Value ?? 0)
            }
        }

        var sysext: [String] = []
        if let r = Shell.run("/usr/bin/systemextensionsctl", ["list"], timeout: 10), r.succeeded {
            // "*\t*\tTEAMID\tcom.vendor.ext (1.0/1)\tName\t[activated enabled]"
            sysext = r.stdout.split(separator: "\n").compactMap { line in
                let cols = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
                guard cols.count >= 5, cols[2].count == 10 || cols[2] == "-" else { return nil }
                return cols[2...].joined(separator: " ")
            }
        } else {
            notes.append("System extensions couldn't be listed (systemextensionsctl).")
        }

        var profiles: [String] = []
        if let r = Shell.run("/usr/bin/profiles", ["list", "-all"], timeout: 10), r.succeeded {
            profiles = r.stdout.split(separator: "\n").compactMap { line in
                // "_computerlevel[1] attribute: profileIdentifier: com.example.profile"
                guard let range = line.range(of: "profileIdentifier: ") else { return nil }
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }.sorted()
        } else {
            notes.append("Configuration profiles need sudo to list.")
        }

        var loaded: [String] = []
        if let r = Shell.run("/bin/launchctl", ["list"], timeout: 10), r.succeeded {
            loaded = r.stdout.split(separator: "\n").dropFirst().compactMap { $0.split(separator: "\t").last.map(String.init) }.sorted()
        }

        var prefs: [String: Date] = [:]
        for dir in ["/Library/Preferences", "\(home)/Library/Preferences"] {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".plist") {
                if let d = (try? fm.attributesOfItem(atPath: dir + "/" + name))?[.modificationDate] as? Date { prefs[dir + "/" + name] = d }
            }
        }
        if getuid() != 0 { notes.append("Run as root (sudo) to see everything installers change in system locations.") }

        return SystemSnapshot(takenAt: Date(), receipts: receipts, apps: apps, launchdJobs: jobs, files: files,
                              systemExtensions: sysext.sorted(), profiles: profiles, loadedLabels: loaded,
                              preferenceFiles: prefs, notes: notes)
    }

    static func sha256(_ path: String) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              (attrs[.size] as? NSNumber)?.intValue ?? 0 < 64 << 20, let data = FileManager.default.contents(atPath: path) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The difference between two snapshots.
public struct InstallChanges: Codable, Sendable {
    public var receiptsAdded: [SystemSnapshot.Receipt]
    public var receiptsUpdated: [Change<SystemSnapshot.Receipt>]
    public var receiptsRemoved: [SystemSnapshot.Receipt]
    public var appsAdded: [SystemSnapshot.App]
    public var appsUpdated: [Change<SystemSnapshot.App>]
    public var appsRemoved: [SystemSnapshot.App]
    public var launchdAdded: [SystemSnapshot.Job]
    public var launchdChanged: [Change<SystemSnapshot.Job>]
    public var launchdRemoved: [SystemSnapshot.Job]
    public var filesAdded: [SystemSnapshot.FileEntry]
    public var filesChanged: [Change<SystemSnapshot.FileEntry>]
    public var filesRemoved: [SystemSnapshot.FileEntry]
    public var systemExtensionsAdded: [String]
    public var systemExtensionsRemoved: [String]
    public var profilesAdded: [String]
    public var profilesRemoved: [String]
    public var labelsLoaded: [String]
    public var labelsUnloaded: [String]
    public var preferencesChanged: [String]

    public struct Change<T: Codable & Sendable & Equatable>: Codable, Sendable {
        public var before: T
        public var after: T
    }

    public var isEmpty: Bool { count == 0 }

    public var count: Int {
        receiptsAdded.count + receiptsUpdated.count + receiptsRemoved.count + appsAdded.count + appsUpdated.count + appsRemoved.count
            + launchdAdded.count + launchdChanged.count + launchdRemoved.count + filesAdded.count + filesChanged.count + filesRemoved.count
            + systemExtensionsAdded.count + systemExtensionsRemoved.count + profilesAdded.count + profilesRemoved.count
    }

    public init(before a: SystemSnapshot, after b: SystemSnapshot) {
        func diff<T: Equatable>(_ x: [String: T], _ y: [String: T]) -> (added: [T], changed: [Change<T>], removed: [T]) where T: Codable & Sendable {
            let added = y.keys.filter { x[$0] == nil }.sorted().map { y[$0]! }
            let removed = x.keys.filter { y[$0] == nil }.sorted().map { x[$0]! }
            let changed = y.keys.filter { x[$0] != nil && x[$0] != y[$0] }.sorted().map { Change(before: x[$0]!, after: y[$0]!) }
            return (added, changed, removed)
        }
        let r = diff(a.receipts, b.receipts)
        receiptsAdded = r.added; receiptsUpdated = r.changed; receiptsRemoved = r.removed
        let ap = diff(a.apps, b.apps)
        appsAdded = ap.added; appsRemoved = ap.removed
        // An app counts as updated when its version or build changed, or its Info.plist was rewritten.
        appsUpdated = ap.changed
        let j = diff(a.launchdJobs, b.launchdJobs)
        launchdAdded = j.added; launchdChanged = j.changed; launchdRemoved = j.removed
        let f = diff(a.files, b.files)
        filesAdded = f.added; filesChanged = f.changed; filesRemoved = f.removed
        systemExtensionsAdded = Array(Set(b.systemExtensions).subtracting(a.systemExtensions)).sorted()
        systemExtensionsRemoved = Array(Set(a.systemExtensions).subtracting(b.systemExtensions)).sorted()
        profilesAdded = Array(Set(b.profiles).subtracting(a.profiles)).sorted()
        profilesRemoved = Array(Set(a.profiles).subtracting(b.profiles)).sorted()
        labelsLoaded = Array(Set(b.loadedLabels).subtracting(a.loadedLabels)).sorted()
        labelsUnloaded = Array(Set(a.loadedLabels).subtracting(b.loadedLabels)).sorted()
        preferencesChanged = b.preferenceFiles.keys.filter { a.preferenceFiles[$0] != b.preferenceFiles[$0] }.sorted()
    }

    /// Apps the install added or updated (what to profile, check, and export settings for).
    public var touchedApps: [SystemSnapshot.App] { appsAdded + appsUpdated.map(\.after) }
}
