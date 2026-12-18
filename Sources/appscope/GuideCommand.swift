import Foundation
import AppScopeKit

struct GuideCommand {
    static let usage = """
    USAGE: appscope guide [options]

    Write the AppScope guide: what each stop of the tool does, what each export choice is for,
    how different kinds of apps (native, Electron, App Store, security agents, menu bar agents,
    command-line tools) export and deploy with Jamf Pro and Intune, and how signing works.
    One self-contained HTML page; the app shows the same page from Help › AppScope Guide.

    Each export also writes its own guide.html about that one app.

    OPTIONS:
      -o, --out <file>   Write here (default: <captures>/AppScope guide.html)
          --open         Open it in the default browser afterwards
          --stdout       Print the HTML instead of writing a file
      -h, --help         Show this help
    """

    var out: String?
    var open: Bool
    var stdout: Bool

    init(_ args: inout Arguments) throws {
        out = try args.option("-o", "--out")
        open = args.flag("--open")
        stdout = args.flag("--stdout")
        try args.finish()
        if stdout, out != nil || open { throw UsageError("--stdout goes alone") }
    }

    func run() throws -> Int32 {
        let html = AppGuide.html()
        if stdout { print(html, terminator: ""); return 0 }
        let url: URL
        if let out { url = URL(fileURLWithPath: CaptureRoot.absolute(out)) }
        else {
            let root = CaptureRoot.resolve().url
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            url = root.appendingPathComponent("AppScope guide.html")
        }
        try Data(html.utf8).write(to: url, options: .atomic)
        print("Wrote \(url.path.abbreviatingHome)")
        if open {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [url.path]
            try p.run()
            p.waitUntilExit()
        }
        return 0
    }
}
