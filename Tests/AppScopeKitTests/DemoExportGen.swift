import Foundation
import Testing
@testable import AppScopeKit

// The sample export on appscope.getnerp.com: a made-up app ("Harbor Notes") with a made-up home, run
// through the real export so the demo shows real output and nothing from this Mac. Skipped unless
// APPSCOPE_DEMO_OUT is set. The fake home can't be under /tmp (temp paths are classed as state):
//
//   APPSCOPE_DEMO_HOME=$PWD/.build/demo APPSCOPE_DEMO_OUT=<out> swift test --filter DemoExportGen
@Suite struct DemoExportGen {
    @Test func writeDemoExport() throws {
        guard let outPath = ProcessInfo.processInfo.environment["APPSCOPE_DEMO_OUT"] else { return }
        let fm = FileManager.default
        // Not under /tmp: temp paths are classed as this Mac's state, and a real home folder isn't one.
        let work = URL(fileURLWithPath: ProcessInfo.processInfo.environment["APPSCOPE_DEMO_HOME"] ?? outPath).appendingPathComponent("work")
        try? fm.removeItem(at: work)
        let home = work.appendingPathComponent("home")
        let app = work.appendingPathComponent("Harbor Notes.app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Harbor Notes").path)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.harbornotes", "CFBundleName": "Harbor Notes", "CFBundleExecutable": "Harbor Notes",
            "CFBundleShortVersionString": "3.4.1", "CFBundleVersion": "3410", "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "13.0",
            "NSDesktopFolderUsageDescription": "Harbor Notes saves exports to the Desktop.",
            "NSDocumentsFolderUsageDescription": "Harbor Notes keeps notebooks in Documents.",
            "NSCalendarsFullAccessUsageDescription": "Harbor Notes links notes to meetings.",
            "NSMicrophoneUsageDescription": "Harbor Notes records voice memos.",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))

        let prefs = home.appendingPathComponent("Library/Preferences")
        try fm.createDirectory(at: prefs, withIntermediateDirectories: true)
        let h = home.path
        let plist: [String: Any] = [
            "EditorFont": "SF Mono", "EditorFontSize": 14, "Theme": "dark", "SpellCheck": true, "SyncEnabled": true,
            "SyncServer": "https://sync.example.com", "DefaultNotebook": "Team Handbook", "AutoUpdate": false,
            "NSWindow Frame Main": "120 80 1280 800 0 0 1728 1079", "LastOpenedAt": Date(timeIntervalSince1970: 1797622402),
            "DeviceID": "4C1F8E2A-7B3D-4E59-9A10-2F6C8D3B5E71", "RecentNotebooks": ["\(h)/Documents/Notebooks/Team Handbook"],
            "SUEnableAutomaticChecks": true, "SyncToken": "hn_live_5f2c9a1e7b3d4e6f8a0b1c2d3e4f5a6b",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: prefs.appendingPathComponent("com.example.harbornotes.plist"))

        let support = home.appendingPathComponent("Library/Application Support/Harbor Notes")
        try fm.createDirectory(at: support.appendingPathComponent("cache"), withIntermediateDirectories: true)
        func json(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: support.appendingPathComponent(name)) }
        try json("settings.json", #"{"editor":{"font":"SF Mono","size":14,"wrap":true},"notebooksFolder":"\#(h)/Documents/Notebooks","exportFolder":"\#(h)/Desktop/Exports","templates":["Meeting","Incident review","Change request"],"plugins":{"markdown-tables":true,"mermaid":true},"windowShownAt":1797622402669,"accountId":"acct_7f3a9c2e1b5d","licenseKey":"HN-4F2C-9A1E-7B3D-4E6F-8A0B"}"#)
        try json("keybindings.json", #"[{"key":"cmd+shift+n","command":"notebook.new"},{"key":"cmd+k","command":"search.open"}]"#)
        try json("last-run-marks.json", #"{"lastRun":1797622402669,"lastSync":1797622399120}"#)
        try json("sync-queue.json", #"{"pending":["0F2B5C1E-1111-2222-3333-444455556666"]}"#)
        try json("cache/thumbnails.json", #"{"0F2B5C1E-1111-2222-3333-444455556666":"\#(h)/Library/Caches/Harbor Notes/t1.png"}"#)

        var profile = try Profiler.profile(path: app.path, options: .init(cpuInterval: 0, includeOpenFiles: false))
        profile.signature.signer = .developerID
        profile.signature.isValid = true
        profile.signature.teamID = "H4RB0R7N3S"
        profile.signature.isNotarized = true
        profile.signature.authorities = ["Developer ID Application: Example Harbor Ltd (H4RB0R7N3S)", "Developer ID Certification Authority", "Apple Root CA"]
        profile.install.kind = .downloaded
        profile.install.summary = "Downloaded from harbornotes.example.com and dragged to /Applications"
        profile.install.location = "/Applications/Harbor Notes.app"

        var plan = try DeployPlan.make(from: profile, home: h)
        profile.appPath = "/Applications/Harbor Notes.app"
        profile.bundle?.path = "/Applications/Harbor Notes.app"
        plan.appPath = "/Applications/Harbor Notes.app"
        plan.teamID = "H4RB0R7N3S"
        plan.codeRequirement = #"identifier "com.example.harbornotes" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = H4RB0R7N3S"#
        plan.privacy = DeployPlan.privacyServices(info: info, entitlements: [])
        plan.backgroundItems = [DeployPlan.BackgroundItem(ruleType: "TeamIdentifier", value: "H4RB0R7N3S", comment: "Harbor Notes sync helper")]
        plan.requirements.signer = "Developer ID (Example Harbor Ltd)"
        plan.requirements.teamID = "H4RB0R7N3S"
        plan.requirements.notarized = true
        plan.requirements.installKind = "downloaded"
        plan.requirements.installSummary = "Downloaded from harbornotes.example.com and dragged to /Applications"
        plan.requirements.downloadedFrom = "harbornotes.example.com"
        plan.requirements.architectures = ["arm64", "x86_64"]
        plan.requirements.version = "3.4.1"
        plan.requirements.build = "3410"
        plan.requirements.minimumMacOS = "13.0"
        plan.requirements.launchdLabel = "com.example.harbornotes.sync"
        plan.requirements.bundledHelpers = ["Harbor Notes Sync.app"]
        plan.options.package = true
        plan.exportID = "20261218-101500"
        // The guide prints this in local time: keep it matching the export ID wherever it's built.
        plan.exportedAt = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 15))!

        let out = URL(fileURLWithPath: outPath).appendingPathComponent("export")
        try? fm.removeItem(at: out)
        let files = try plan.write(to: out, profile: profile, home: h)
        try JSONEncoder().encode(plan).write(to: URL(fileURLWithPath: outPath).appendingPathComponent("plan.json"))
        print("DEMO", files.map(\.lastPathComponent))
        print("DEMO notes", plan.settings.notes)
        for f in plan.settings.files { print("DEMO file", f.path.replacingOccurrences(of: h, with: "~"), f.settingCount, f.skipReason ?? "-", f.homePathCount, f.secretKeys, f.stateKeys) }
        for d in plan.settings.domains { for i in d.items { print("DEMO pref", i.key, i.kind, i.reason ?? "") } }
    }
}
