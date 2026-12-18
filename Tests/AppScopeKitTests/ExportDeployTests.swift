import Foundation
import Testing
@testable import AppScopeKit

@Suite struct ExportSafetyTests {
    @Test func homePathsAndIDsAreThisMacsState() {
        func kind(_ k: String, _ v: PlistValue) -> AppSettings.Kind { AppSettings.classify(key: k, value: v, home: "/Users/alex").0 }
        #expect(kind("Folders", .array([.string("/Users/alex/Work")])) == .state)
        #expect(kind("Recent", .dict(["/Users/alex/Projects/A": .bool(true)])) == .state)
        #expect(kind("Folders", .array([.string("/Users/alexandra/Work")])) == .setting) // another user's folder isn't this home
        #expect(kind("Owner", .string("0F2B5C1E-1111-2222-3333-444455556666")) == .state)
        #expect(kind("Scratch", .string("/var/folders/xy/T/thing")) == .state)
        #expect(kind("Day", .string("2026-12-14")) == .state)
        #expect(kind("Theme", .string("dark")) == .setting)
        #expect(kind("accountId", .string("acct_7f3a9c2e1b5d")) == .state)
        #expect(kind("Ref", .string("sub_1116114caaf3c86c")) == .state)
        #expect(kind("accountName", .string("Team Handbook")) == .setting)
        #expect(kind("workspace", .string("/Volumes/Work/0F2B5C1E-1111-2222-3333-444455556666/Site")) == .setting)
    }

    @Test func jsonRuntimeValuesAreState() {
        let obj: [String: Any] = [
            "theme": "dark", "window_shown": 1797622402669 as Int64, "parts": [Any](), "folder": [String: Any](),
            "owners": ["8e9a6ae3-18d9-4f14-b7d4-3a9063bc2af8": ["a", "b"]],
            "sub_1116114caaf3c86c870fbfc14821ff96": ["goodUntil": 1], "roots": ["/tmp/claude-501"],
        ]
        let k = AppSettings.jsonKeys(of: obj)
        #expect(k.settings == 1) // theme
        #expect(Set(k.state).isSuperset(of: ["window_shown", "owners.8e9a6ae3-18d9-4f14-b7d4-3a9063bc2af8", "sub_1116114caaf3c86c870fbfc14821ff96"]))
        #expect(AppSettings.jsonKeys(of: ["v": 3, "owners": ["8e9a6ae3-18d9-4f14-b7d4-3a9063bc2af8": [1]]]).settings == 0) // a version number alone
        #expect(AppSettings.jsonKeys(of: ["sk-ant-abcdefghijklmnopqrstuvwxyz0123"]).secret == [AppSettings.wholeFile])
    }

    @Test func runtimeFilesAreNamed() {
        for name in ["last-run-marks.json", "downloads-under-way/last-save-folder.json", "git-shadow/cli-temp-roots.json",
                     "remote-file-download-parts.json", "ant-device-registry.json", "buddy-tokens.json"] {
            #expect(AppSettings.runtimeReason(relative: name) != nil, "\(name)")
        }
        for name in ["config.json", "claude_desktop_config.json", "settings.yaml", "templates.json", "keybindings.json"] {
            #expect(AppSettings.runtimeReason(relative: name) == nil, "\(name)")
        }
    }

    @Test func wholeFileSecretIsNeverDeployed() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("sites.json").path
        try Data(#"["sk-ant-abcdefghijklmnopqrstuvwxyz0123"]"#.utf8).write(to: URL(fileURLWithPath: path))
        let k = try #require(AppSettings.jsonKeys(in: path, format: "JSON"))
        let file = AppSettings.ConfigFile(path: path, size: 10, format: "JSON", secretKeys: k.secret, stateKeys: k.state, settingCount: k.settings)
        #expect(AppSettings.deployableContents(of: file) == nil)
    }

    @Test func homeBecomesAToken() {
        let json = #"{"a":"/Users/alex/Work","b":"/Users/alexandra/x","c":"\/Users\/alex\/y","/Users/alex":1,"d":"/Users/alex"}"#
        let out = String(decoding: AppSettings.tokenizeHome(Data(json.utf8), home: "/Users/alex"), as: UTF8.self)
        #expect(out.contains(#""a":"@@APPSCOPE_HOME@@/Work""#))
        #expect(out.contains("/Users/alexandra/x"))
        #expect(out.contains(#""@@APPSCOPE_HOME@@":1"#))
        #expect(out.contains(#""d":"@@APPSCOPE_HOME@@""#))
        #expect(!out.contains("/Users/alex/") && !out.contains(#"\/Users\/alex\/"#))
    }
}

@Suite(.serialized) struct ExportOutputTests {
    /// A plan whose one config file sits under a made-up source home, with no preferences in the
    /// script (so running it never touches this user's real preferences).
    func plan(sourceHome: URL) throws -> DeployPlan {
        let profile = try Profiler.profile(path: "/System/Applications/TextEdit.app", options: .init(cpuInterval: 0, includeOpenFiles: false))
        var p = try DeployPlan.make(from: profile, home: sourceHome.path)
        let dir = sourceHome.appendingPathComponent("Library/Application Support/Sample")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("settings.json").path
        let json = #"{"theme":"dark","workspace":"\#(sourceHome.path)/Projects/Site","seenAt":1797622402669,"apiKey":"sk-ant-abcdefghijklmnopqrstuvwxyz"}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        let k = try #require(AppSettings.jsonKeys(in: path, format: "JSON"))
        var file = AppSettings.ConfigFile(path: path, size: json.count, format: "JSON", secretKeys: k.secret, stateKeys: k.state, settingCount: k.settings)
        file.homePathCount = AppSettings.homeMentions(in: path, home: sourceHome.path)
        p.settings.files = [file]
        p.selectedFiles = [path]
        p.settings.domains = []
        p.selectedKeys = [:]
        p.options.preferencesInScript = false
        return p
    }

    func run(_ script: URL, _ args: [String], targetHome: URL) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + args
        process.environment = ProcessInfo.processInfo.environment.merging(["APPSCOPE_TARGET_HOME": targetHome.path]) { $1 }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func scriptWritesTargetUsersPathsOnce() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source"), target = dir.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let p = try plan(sourceHome: source)
        let text = try #require(p.deployScript(home: source.path))
        #expect(!text.contains(source.path))
        let script = dir.appendingPathComponent("apply-settings.sh")
        try Data(text.utf8).write(to: script)

        let (status, out) = try run(script, ["--once"], targetHome: target)
        #expect(status == 0, "\(out)")
        let written = try String(contentsOf: target.appendingPathComponent("Library/Application Support/Sample/settings.json"), encoding: .utf8)
        #expect(written.contains("\(target.path)/Projects/Site"), "\(written)\n\(text.suffix(600))")
        #expect(!written.contains("APPSCOPE_HOME") && !written.contains("apiKey") && !written.contains("seenAt"))
        let again = try run(script, ["--once"], targetHome: target)
        #expect(again.1.contains("Already applied"))
        // Jamf's own arguments (volume, computer, user, then parameter 4) are understood.
        let jamf = try run(script, ["/", "mac-01", NSUserName(), "--once"], targetHome: target)
        #expect(jamf.0 == 0 && jamf.1.contains("Already applied"), "\(jamf.1)")
    }

    @Test func checkScriptsReportInBothFormats() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = try plan(sourceHome: dir.appendingPathComponent("source"))
        for format in [DeployPlan.CheckFormat.jamf, .intune] {
            let text = p.checkScript(for: format)
            #expect(text.hasPrefix("#!/bin/bash"))
            #expect(text.contains(format == .jamf ? "<result>" : "Custom attributes"))
            let url = dir.appendingPathComponent("\(format).sh")
            try Data(text.utf8).write(to: url)
            #expect(Shell.run("/bin/bash", ["-n", url.path])?.succeeded == true)
        }
        p.appPath = "/Applications/Not There \(UUID().uuidString).app"
        let url = dir.appendingPathComponent("missing.sh")
        try Data(p.checkScript(for: .jamf).utf8).write(to: url)
        #expect(Shell.run("/bin/bash", [url.path], timeout: 30)?.stdout == "<result>NOT INSTALLED</result>\n")
    }

    @Test func packageInstallsScriptAndLoginAgent() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = try plan(sourceHome: dir.appendingPathComponent("source"))
        let result = try DeployPackage.build(plan: p, exportFolder: dir, request: .init(unsigned: true))
        #expect(result.signedBy == nil)
        let expanded = dir.appendingPathComponent("expanded")
        #expect(Shell.run("/usr/sbin/pkgutil", ["--expand-full", result.url.path, expanded.path], timeout: 60)?.succeeded == true)
        let payload = expanded.appendingPathComponent("config.pkg/Payload")
        let agent = payload.appendingPathComponent("Library/LaunchAgents/\(p.agentLabel).plist")
        let plist = try #require(NSDictionary(contentsOf: agent))
        #expect((plist["ProgramArguments"] as? [String])?.last == "--once")
        #expect(FileManager.default.fileExists(atPath: payload.appendingPathComponent(String(p.packageFolder.dropFirst()) + "/apply-settings.sh").path))
        let post = try String(contentsOf: expanded.appendingPathComponent("config.pkg/Scripts/postinstall"), encoding: .utf8)
        #expect(post.contains("--once"))
        // The profile then lists the agent, so users don't get a background-item alert for it.
        var packaged = p
        packaged.options.package = true
        let profile = try PropertyListSerialization.propertyList(from: try packaged.mobileconfig(), format: nil) as? [String: Any]
        let rules = (profile?["PayloadContent"] as? [[String: Any]])?.first { $0["PayloadType"] as? String == "com.apple.servicemanagement" }?["Rules"] as? [[String: Any]]
        #expect(rules?.contains { $0["RuleValue"] as? String == p.agentLabel } == true)
    }

    @Test func packageCanCarryTheApp() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = try plan(sourceHome: dir.appendingPathComponent("source"))
        // A small app of our own: system apps are sealed and can't be copied into a package.
        let app = dir.appendingPathComponent("Sample.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: app.appendingPathComponent("Sample"))
        try PlistValue.xml(["CFBundleIdentifier": "com.example.sample", "CFBundleExecutable": "Sample", "CFBundleShortVersionString": "1.0"])
            .write(to: dir.appendingPathComponent("Sample.app/Contents/Info.plist"))
        p.appPath = dir.appendingPathComponent("Sample.app").path
        let result = try DeployPackage.build(plan: p, exportFolder: dir, request: .init(unsigned: true, includeApp: true))
        #expect(result.includesApp)
        let files = Shell.run("/usr/sbin/pkgutil", ["--payload-files", result.url.path], timeout: 60)?.stdout ?? ""
        let expanded = dir.appendingPathComponent("x")
        #expect(Shell.run("/usr/sbin/pkgutil", ["--expand", result.url.path, expanded.path], timeout: 60)?.succeeded == true)
        let dist = try String(contentsOf: expanded.appendingPathComponent("Distribution"), encoding: .utf8)
        #expect(dist.contains("app.pkg") && dist.contains("config.pkg"), "\(files)")
    }

    @Test func exportFolderHasGuideAndNoHomePath() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        var p = try plan(sourceHome: source)
        p.appName = "Sample <App>"
        let profile = try Profiler.profile(path: "/System/Applications/TextEdit.app", options: .init(cpuInterval: 0, includeOpenFiles: false))
        let out = dir.appendingPathComponent("export")
        let files = try p.write(to: out, profile: profile, home: source.path).map(\.lastPathComponent)
        for name in [DeployPlan.FileName.guide, DeployPlan.FileName.readme, DeployPlan.FileName.jamfCheck, DeployPlan.FileName.intuneCheck, DeployPlan.FileName.checkProfile] {
            #expect(files.contains(name), "\(name)")
        }
        let guide = try String(contentsOf: out.appendingPathComponent(DeployPlan.FileName.guide), encoding: .utf8)
        #expect(guide.contains("Sample &lt;App&gt;") && !guide.contains("Sample <App>"))
        #expect(guide.contains("Deployment steps") && guide.contains("Not included in any export"))
        let readme = try String(contentsOf: out.appendingPathComponent(DeployPlan.FileName.readme), encoding: .utf8)
        #expect(readme.contains("Jamf Pro:") && readme.contains("Intune:"))
        #expect(!readme.contains(Host.current().localizedName ?? "\u{0}"))
        for name in files {
            let text = String(decoding: (try? Data(contentsOf: out.appendingPathComponent(name))) ?? Data(), as: UTF8.self)
            #expect(!text.contains(source.path + "/"), "\(name) names the source home")
            if name != "apply-settings.sh" { #expect(!text.contains(AppSettings.home + "/"), "\(name) names this user's home") }
        }
    }

    @Test func exportWithoutGuide() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        let p = try plan(sourceHome: source)
        let profile = try Profiler.profile(path: "/System/Applications/TextEdit.app", options: .init(cpuInterval: 0, includeOpenFiles: false))
        let out = dir.appendingPathComponent("export")
        let files = try p.write(to: out, profile: profile, guide: false, home: source.path).map(\.lastPathComponent)
        #expect(!files.contains(DeployPlan.FileName.guide))
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent(DeployPlan.FileName.guide).path))
        #expect(files.contains(DeployPlan.FileName.readme))
        let readme = try String(contentsOf: out.appendingPathComponent(DeployPlan.FileName.readme), encoding: .utf8)
        #expect(!readme.contains("guide.html"))
    }

    @Test func artifactsExplainEachFile() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = try plan(sourceHome: dir.appendingPathComponent("source"))
        let all = ExportArtifact.all(for: p)
        #expect(all.first?.file == "\(p.bundleID).mobileconfig")
        for a in all where !a.howTo.isEmpty {
            #expect(!a.what.isEmpty && !a.useFor.isEmpty, "\(a.file)")
        }
        #expect(ExportArtifact.limits(for: p).contains { $0.contains("Camera") })
    }
}

@Suite struct AppGuideTests {
    @Test func everyExportChoiceHasHelp() {
        let ids = ExportHelp.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for t in ExportHelp.all {
            #expect(!t.summary.isEmpty && !t.useFor.isEmpty && !t.choose.isEmpty, "\(t.id)")
            // GuideWebView puts the id into a script to scroll to it.
            #expect(t.id.allSatisfy { $0.isLetter || $0 == "-" }, "\(t.id)")
            for l in t.links { #expect(l.url.hasPrefix("https://"), "\(l.url)") }
        }
    }

    @Test func guideCoversChoicesKindsAndSigning() {
        let html = AppGuide.html()
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        for t in ExportHelp.all { #expect(html.contains("id=\"\(t.id)\""), "\(t.id)") }
        for k in AppGuide.kinds { #expect(html.contains(ExportGuide.e(k.title)), "\(k.title)") }
        for anchor in ["stops", "choices", "kinds", "example", "signing"] { #expect(html.contains("id=\"\(anchor)\"") && html.contains("href=\"#\(anchor)\"")) }
        #expect(html.contains("Developer ID Installer"))
        // Self-contained: no scripts, nothing fetched.
        #expect(!html.contains("<script") && !html.contains("<link") && !html.contains("src=\"http"))
        #expect(!html.contains("\u{2014}") && !html.contains("\u{2013}"))
    }
}
