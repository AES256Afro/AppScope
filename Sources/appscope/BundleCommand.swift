import Foundation
import AppScopeKit

struct BundleCommand {
    static let snapshotUsage = """
    USAGE: appscope snapshot [<pid | name>] [options]

    Capture the app you're focused on: with no target, the frontmost app. Saves the
    same evidence as `appscope bundle` (profile, logs, raw log files, crash reports,
    config, manifest, zip) under <captures dir>/<app>/<yyyy-MM-dd_HHmmss>/, where
    <app> is the app's name ("Claude Helper (Renderer)" is filed under Claude/).

    OPTIONS:
          --delay <sec>     Wait first, so you can switch to the app you want (frontmost only)
      plus every `appscope bundle` option: --since, -l, --out, --no-zip, --no-unified, --json

    The captures directory comes from --out, $APPSCOPE_CAPTURES, the saved setting
    (`appscope config captures-dir <path>`), or ~/AppScope/Captures, in that order.
    """

    static let usage = """
    USAGE: appscope bundle <pid | name> [options]

    Save everything about a process to one evidence folder and zip, ready to attach
    to a ticket: its install profile, merged logs, raw log files, crash reports,
    launchd plist and Info.plist, with a manifest of SHA-256 hashes.

      <captures dir>/<app>/<yyyy-MM-dd_HHmmss>/
        summary.txt         the profile as shown by `appscope profile`
        profile.json        the same, all fields
        logs.txt            merged logs (unified log, stdout/stderr, log files, crashes)
        logs.ndjson         the same, one JSON object per line
        files/              raw copies of each log file read (last 10 MB of each)
        crash-reports/      crash, hang and resource reports in the window
        config/             launchd job plist, Info.plist
        manifest.json       what's here, sizes, SHA-256, host, and how it was made
      <captures dir>/<app>/<yyyy-MM-dd_HHmmss>.zip

    OPTIONS:
          --since <when>    Log and crash-report window: 30m, 2h, 1d, '2026-10-28 07:00'
                            (default: 1h; crash reports: at least the last 7 days)
      -l, --level <level>   Minimum log level (default: info)
          --out <dir>       Evidence root (default: see `appscope config`)
          --no-zip          Skip the .zip
          --no-unified      Skip the unified log (faster; needed where `log` can't run)
          --json            Print the manifest instead of a summary
      -h, --help            Show this help
    """

    /// `nil` = the frontmost app (snapshot).
    var target: String?
    var snapshot = false
    var delay: TimeInterval = 0
    var since: Date
    var level = LogLevel.info
    var outRoot: URL?
    var zip = true
    var unified = true
    var json = false

    init(_ args: inout Arguments, snapshot: Bool = false) throws {
        self.snapshot = snapshot
        if snapshot, let d = try args.number("--delay") { delay = d }
        let sinceText = try args.option("--since")
        let levelText = try args.option("-l", "--level")
        outRoot = try args.option("--out").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        zip = !args.flag("--no-zip")
        unified = !args.flag("--no-unified")
        json = args.flag("--json")
        target = args.popCommand()
        if target == nil, !snapshot { throw UsageError("give a PID or process name (or use `appscope snapshot` for the frontmost app)") }
        if target != nil, delay > 0 { throw UsageError("--delay is for the frontmost app; drop it or the target") }
        try args.finish()

        if let sinceText {
            guard let d = LogLineParser.parseSince(sinceText) else { throw UsageError("can't read --since '\(sinceText)'") }
            since = d
        } else {
            since = Date().addingTimeInterval(-3600)
        }
        if let levelText {
            guard let l = LogLevel(name: levelText) else { throw UsageError("unknown level '\(levelText)'") }
            level = l
        }
    }

    func run() throws -> Int32 {
        let pid: Int32
        if let target {
            pid = try Int32(target) ?? Targets.resolve(target)
        } else {
            pid = try Frontmost.pick(delay: delay)
        }
        let status = Status()
        let result = try EvidenceBundle.create(
            pid: pid,
            options: .init(since: since, minLevel: level, includeUnified: unified, root: outRoot, zip: zip,
                           kind: snapshot ? "snapshot" : "bundle"),
            progress: { status.step($0) })
        status.done()
        let manifest = result.manifest
        let name = result.name

        if json {
            FileHandle.standardOutput.write(try LogExport.encoder(pretty: true).encode(manifest))
            FileHandle.standardOutput.write(Data("\n".utf8))
            return 0
        }
        let s = Style.terminal
        print(s.bold("\(snapshot ? "Snapshot" : "Evidence") for \(name) (PID \(pid))"))
        print("  Folder   \(result.folder.path.abbreviatingHome)/")
        if let zip = result.zip { print("  Zip      \(zip.path.abbreviatingHome)") }
        print("  Contents \(manifest.files.count) files, \(Format.bytes(UInt64(result.totalBytes)))  ·  \(Self.count(result.logEntries, "log entry", "log entries")) · \(Self.count(result.rawFiles, "raw log file")) · \(Self.count(result.crashReports, "crash report"))")
        for note in manifest.notes { print("  " + s.yellow("! ") + s.dim(note)) }
        return 0
    }
}

extension BundleCommand {
    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) " + (n == 1 ? one : (many ?? one + "s"))
    }
}

/// Progress on stderr, overwritten in place in a terminal.
struct Status {
    private let tty = isatty(STDERR_FILENO) == 1

    func step(_ text: String) {
        guard tty else { return }
        FileHandle.standardError.write(Data("\r\u{1B}[2K\u{1B}[2m\(text)…\u{1B}[0m".utf8))
    }

    func done() {
        guard tty else { return }
        FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8))
    }
}
