import Foundation
import AppScopeKit

struct InstallCommand {
    static let usage = """
    USAGE: appscope install <file.pkg | file.dmg | file.zip | App.app> [options]
           appscope install --preflight <file>

    Install something while recording exactly what it does, then write a report: what the
    package said it would do (signature, notarization, components, scripts), and what changed
    on the Mac (package receipts, apps, launchd jobs, helpers, extensions, profiles, every file
    written). For each installed app it also exports a .mobileconfig / .plist for Jamf or
    Intune and a check profile, so other Macs can be set up and checked the same way.

    Reports go to <captures>/<app>/Install/<date_time>/ (report.html, report.txt, report.json,
    files-changed.txt, install.log, scripts/, apps/, check-profiles/).

    OPTIONS:
          --preflight      Only inspect the file: signature, Gatekeeper, components, scripts. Installs nothing.
          --gui            Install with Installer.app (you authenticate there) instead of installer -pkg
          --json           Print the report as JSON
      -o, --out <dir>      Write the report here instead
          --no-files       Don't record individual file changes (FSEvents)
          --no-export      Don't export configuration profiles for the installed apps
          --to <folder>    Where apps are copied (default /Applications; e.g. ~/Applications for a test)
          --settle <sec>   Keep recording this long after the installer finishes (default 5)
      -h, --help           Show this help

    HOW IT INSTALLS:
      .pkg          as root: installer -pkg <file> -target /    otherwise (or --gui): Installer.app
      .dmg          mounts it (read-only), then installs the .pkg inside, or copies the .app to /Applications
      .zip / .app   copies the app to /Applications (an older copy goes to the Trash)

    EXAMPLES:
      appscope install --preflight ~/Downloads/Claude.pkg
      sudo appscope install ~/Downloads/Claude.pkg
      appscope install ~/Downloads/LM-Studio.dmg

    Run with sudo to install packages without Installer.app and to see every system change.
    For installs AppScope doesn't start (Self Service, an MDM push), use `appscope watch`.
    """

    var file: String
    var preflightOnly = false
    var json = false
    var out: String?
    var options = InstallSession.Options()
    var export = true

    init(_ args: inout Arguments) throws {
        preflightOnly = args.flag("--preflight")
        if args.flag("--gui") { options.method = .gui }
        json = args.flag("--json")
        out = try args.option("-o", "--out")
        options.recordFiles = !args.flag("--no-files")
        export = !args.flag("--no-export")
        if let s = try args.number("--settle") { options.settle = s }
        if let to = try args.option("--to") { options.applicationsFolder = CaptureRoot.absolute(to) }
        guard let f = args.popCommand() else { throw UsageError("give a .pkg, .dmg, .zip, or .app to install") }
        file = f
        try args.finish()
    }

    func run() throws -> Int32 {
        let s = Style.terminal
        if preflightOnly {
            let p = try PackagePreflight.inspect(file)
            if json {
                FileHandle.standardOutput.write(try LogExport.encoder(pretty: true).encode(p))
                FileHandle.standardOutput.write(Data("\n".utf8))
            } else {
                var lines: [String] = []
                InstallReportWriter.preflightText(p, style: s, into: &lines)
                print(lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
                if p.warnings.isEmpty { print("  \(s.ok) Nothing unusual.") }
            }
            return p.gatekeeperAccepted == false ? 1 : 0
        }

        let session = InstallSession(path: file, options: options)
        if !json { session.progress = { msg in FileHandle.standardError.write(Data((Style.terminal.dim("… " + msg) + "\n").utf8)) } }
        var report = try session.run()
        let folder = try out.map { URL(fileURLWithPath: CaptureRoot.absolute($0)) } ?? InstallReportWriter.defaultFolder(for: report)
        if !json { FileHandle.standardError.write(Data((s.dim("… Writing the report…") + "\n").utf8)) }
        report = try InstallReportWriter.write(report, to: folder, exportConfig: export)
        if json {
            FileHandle.standardOutput.write(try LogExport.encoder(pretty: true).encode(report))
            FileHandle.standardOutput.write(Data("\n".utf8))
        } else {
            print(InstallReportWriter.text(report, style: s))
            print(s.bold("Report: ") + folder.path.abbreviatingHome + "/report.html")
        }
        return report.succeeded ? 0 : 1
    }
}

struct WatchCommand {
    static let usage = """
    USAGE: appscope watch [options]

    Watch for installs AppScope didn't start (Self Service, Munki, an MDM push, an app dragged
    into /Applications, an auto-update). When one finishes, write the same before/after
    report as `appscope install`, with configuration profiles for the installed apps.
    Press Ctrl-C to stop.

    OPTIONS:
          --quiet <sec>    Seconds without activity before an install counts as finished (default 15)
          --no-export      Don't export configuration profiles for installed apps
      -o, --out <dir>      Write reports here (one subfolder each) instead of the captures folder
      -h, --help           Show this help

    Run with sudo to see every system change.
    """

    var quiet: TimeInterval = 15
    var export = true
    var out: String?

    init(_ args: inout Arguments) throws {
        if let q = try args.number("--quiet") { quiet = q }
        export = !args.flag("--no-export")
        out = try args.option("-o", "--out")
        try args.finish()
    }

    func run() throws -> Int32 {
        let s = Style.terminal
        let watcher = InstallWatcher()
        watcher.quietPeriod = quiet
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let export = self.export, out = self.out
        watcher.onEvent = { msg in print(s.dim(df.string(from: Date())) + " " + msg) }
        watcher.onReport = { report in
            do {
                let folder: URL
                if let out {
                    folder = try EvidenceFolder(app: report.title, root: URL(fileURLWithPath: CaptureRoot.absolute(out)), date: report.startedAt).url
                } else {
                    folder = try InstallReportWriter.defaultFolder(for: report)
                }
                let written = try InstallReportWriter.write(report, to: folder, exportConfig: export)
                print(s.dim(df.string(from: Date())) + " " + s.bold("Install finished: \(report.title)") + "  \(written.changes.count) changes, \(written.fileCount) files")
                for a in written.apps { print("    \(a.name) \(a.version ?? "") (\(a.change))") }
                print("    Report: " + folder.path.abbreviatingHome + "/report.html")
            } catch {
                print(s.red("Couldn't write the report: \(error)"))
            }
        }
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { watcher.stop(); print(""); exit(0) }
        sigint.resume()
        watcher.start()
        dispatchMain()
    }
}
