import Foundation

/// A full evidence capture of one process: what `appscope bundle` / `snapshot` and
/// the app's "Save to Evidence Folder" write.
public enum EvidenceBundle {
    public struct Options: Sendable {
        public var since: Date
        public var minLevel: LogLevel
        public var includeUnified: Bool
        /// `nil` = the configured captures directory (`CaptureRoot.resolve()`).
        public var root: URL?
        public var zip: Bool
        /// `bundle` or `snapshot`, recorded in the manifest.
        public var kind: String

        public init(since: Date = Date().addingTimeInterval(-3600), minLevel: LogLevel = .info, includeUnified: Bool = true,
                    root: URL? = nil, zip: Bool = true, kind: String = "bundle") {
            self.since = since; self.minLevel = minLevel; self.includeUnified = includeUnified
            self.root = root; self.zip = zip; self.kind = kind
        }
    }

    public struct Result: Sendable {
        public var name: String
        public var folder: URL
        public var zip: URL?
        public var manifest: EvidenceManifest
        public var logEntries: Int
        public var rawFiles: Int
        public var crashReports: Int
        public var totalBytes: Int { manifest.files.reduce(0) { $0 + $1.bytes } }
    }

    /// `progress` gets short step names ("Reading logs"). Pass `profile` if you already have one.
    public static func create(pid: Int32, profile existing: InstallProfile? = nil, options: Options,
                              progress: (String) -> Void = { _ in }) throws -> Result {
        progress("Profiling")
        let profile = try existing ?? Profiler.profile(pid: pid)
        let name = EvidenceFolder.appName(bundle: profile.bundle,
                                          processName: profile.process?.name ?? (profile.executable as NSString).lastPathComponent)

        progress("Reading logs")
        let collector = try LogCollector(pid: pid, options: .init(since: options.since, minLevel: options.minLevel,
                                                                  includeUnified: options.includeUnified))
        let events = collector.history()

        progress("Writing evidence")
        let folder = try EvidenceFolder(app: name, root: options.root)
        let header = EvidenceContents.header(title: "\(name) (PID \(pid)) · \(profile.executable)", since: options.since, until: Date())
        let summary = ProfileRenderer(profile: profile, style: Style(enabled: false), allDeps: true).render()
        try folder.write(Data((header + "\n\n" + summary + "\n").utf8), to: "summary.txt",
                         note: "install profile, as shown by appscope profile --all-deps")
        try folder.writeJSON(profile, to: "profile.json")
        try EvidenceContents.addLogs(events, header: header, to: folder)
        let raw = EvidenceContents.addRawFiles(collector.plan.files, to: folder)
        let lookup = collector.crashLookup
        let crashSince = min(options.since, Date().addingTimeInterval(-7 * 86_400))
        let crashes = EvidenceContents.addCrashReports(names: lookup.names, home: lookup.home, since: crashSince, to: folder)
        EvidenceContents.addConfig(launchdPlist: profile.launchd?.plistPath, bundlePath: profile.bundle?.path, to: folder)

        var manifest = EvidenceManifest(
            kind: options.kind,
            target: .init(pid: pid, name: name, executable: profile.executable,
                          bundleID: profile.bundle?.identifier, version: profile.bundle?.version),
            since: options.since, until: Date())
        manifest.notes = profile.notes + collector.plan.notes + collector.errors
        manifest = try folder.finalize(manifest)
        progress("Zipping")
        let zip = options.zip ? try folder.zip() : nil
        return Result(name: name, folder: folder.url, zip: zip, manifest: manifest,
                      logEntries: events.count, rawFiles: raw, crashReports: crashes)
    }
}
