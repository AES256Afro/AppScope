import Foundation
import AppScopeKit

struct ProfileCommand {
    static let usage = """
    USAGE: appscope profile <pid | name> [options]
           appscope profile --path <app or executable> [options]

    Show where a program is installed, how it got there, who signed it, what it
    links against, how launchd runs it, its network sockets, and where its logs are.

    TARGET:
      <pid>                 A process ID
      <name>                Name, bundle ID, or path text (like 'list --filter'); must pick one app
          --path <path>     Profile an installed .app or executable without it running

    OPTIONS:
          --json            Machine-readable output (all fields)
          --all-deps        List every library, including system ones and indirect dependencies
          --deep-verify     Also verify every sealed resource in the bundle (slow on large apps)
          --no-files        Skip lsof (open files, sockets, stdout/stderr targets)
      -o, --export <file>   Also write it to a file: .txt (as shown) or .json
          --copy            Copy it (as shown) to the clipboard
      -h, --help            Show this help

    For a full evidence folder (profile + logs + crash reports + zip), use `appscope bundle`.

    NOTES:
      Run with sudo to see arguments, open files, and sockets of other users' processes.
    """

    enum Target { case pid(Int32), search(String), path(String) }

    var target: Target
    var json = false
    var allDeps = false
    var exportPath: String?
    var copy = false
    var options = Profiler.Options()

    init(_ args: inout Arguments) throws {
        let path = try args.option("--path")
        json = args.flag("--json")
        allDeps = args.flag("--all-deps")
        options.deepVerify = args.flag("--deep-verify")
        options.includeOpenFiles = !args.flag("--no-files")
        exportPath = try args.option("-o", "--export")
        copy = args.flag("--copy")
        if let p = exportPath, ![ExportFormat.text, .json].contains(ExportFormat(path: p)) {
            throw UsageError("--export needs a .txt or .json file name")
        }
        let positional = args.popCommand()
        try args.finish()

        switch (path, positional) {
        case let (p?, nil): target = .path(p)
        case let (nil, t?): target = Int32(t).map(Target.pid) ?? .search(t)
        case (nil, nil): throw UsageError("give a PID, a process name, or --path")
        case (_?, _?): throw UsageError("give either a process or --path, not both")
        }
    }

    func run() throws -> Int32 {
        let profile: InstallProfile
        switch target {
        case .pid(let pid): profile = try Profiler.profile(pid: pid, options: options)
        case .path(let path): profile = try Profiler.profile(path: path, options: options)
        case .search(let text): profile = try Profiler.profile(pid: try Targets.resolve(text), options: options)
        }

        let encoder = LogExport.encoder(pretty: true)
        if json {
            FileHandle.standardOutput.write(try encoder.encode(profile))
            FileHandle.standardOutput.write(Data("\n".utf8))
        } else {
            print(ProfileRenderer(profile: profile, style: .terminal, allDeps: allDeps).render())
        }

        let plain = { ProfileRenderer(profile: profile, style: Style(enabled: false), allDeps: allDeps).render() }
        if let exportPath {
            let url = URL(fileURLWithPath: (exportPath as NSString).expandingTildeInPath)
            if ExportFormat(path: exportPath) == .json {
                try encoder.encode(profile).write(to: url)
            } else {
                let header = EvidenceContents.header(title: "Install profile · \(profile.executable)", since: nil, until: nil)
                try Data((header + "\n\n" + plain() + "\n").utf8).write(to: url)
            }
            FileHandle.standardError.write(Data("Exported to \(url.path.abbreviatingHome)\n".utf8))
        }
        if copy {
            let ok = Clipboard.copy(plain())
            FileHandle.standardError.write(Data((ok ? "Copied to the clipboard.\n" : "! Couldn't copy to the clipboard (no GUI session?)\n").utf8))
        }
        return 0
    }
}
