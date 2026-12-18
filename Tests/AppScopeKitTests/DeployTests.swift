import Foundation
import Testing
@testable import AppScopeKit

@Suite struct AppSettingsTests {
    @Test func classifiesSecretsStateAndSettings() {
        func kind(_ k: String, _ v: PlistValue) -> AppSettings.Kind { AppSettings.classify(key: k, value: v).0 }
        #expect(kind("ServerURL", .string("https://x.example")) == .setting)
        #expect(kind("AutoUpdate", .bool(false)) == .setting)
        #expect(kind("apiToken", .string("abc")) == .secret)
        #expect(kind("Password", .string("x")) == .secret)
        #expect(kind("theme", .string("sk-ant-0123456789abcdefghij")) == .secret)
        #expect(kind("NSWindow Frame main", .string("0 0 800 600")) == .state)
        #expect(kind("NSAutoFillHeuristicsEnabled", .bool(false)) == .state)
        #expect(kind("SUHasLaunchedBefore", .bool(true)) == .state)
        #expect(kind("lastCheckTime", .integer(5)) == .state)
        #expect(kind("installID", .string("1")) == .state)
        #expect(kind("Opened", .date(Date())) == .state)
        #expect(kind("id", .string("0F2B5C1E-1111-2222-3333-444455556666")) == .state)
        #expect(kind("AuthorName", .string("x")) == .setting) // "auth" inside "author" isn't a secret
        #expect(kind("SSOEnabled", .bool(true)) == .setting)
    }

    @Test func jsonConfigDropsStateAndSecrets() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.json").path
        let json = #"{"locale":"en-US","updaterLastSeenVersion":"1.2","first_launch_at":5,"prefs":{"webSearch":true,"deviceName":"mac1","apiKey":"sk-ant-abcdefghijklmnopqrstuvwxyz"},"updaterRunningInstance":{"pid":4}}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        let keys = try #require(AppSettings.jsonKeys(in: path, format: "JSON"))
        #expect(keys.secret == ["prefs.apiKey"])
        #expect(Set(keys.state) == ["updaterLastSeenVersion", "first_launch_at", "prefs.deviceName", "updaterRunningInstance"])
        #expect(keys.settings == 2)
        let file = AppSettings.ConfigFile(path: path, size: json.count, format: "JSON", secretKeys: keys.secret, stateKeys: keys.state, settingCount: keys.settings)
        let out = try JSONSerialization.jsonObject(with: try #require(AppSettings.deployableContents(of: file))) as? [String: Any]
        #expect(out?["locale"] as? String == "en-US")
        #expect((out?["prefs"] as? [String: Any])?.keys.sorted() == ["webSearch"])
        #expect(out?["updaterRunningInstance"] == nil)
        let withSecrets = try JSONSerialization.jsonObject(with: try #require(AppSettings.deployableContents(of: file, includeSecrets: true))) as? [String: Any]
        #expect((withSecrets?["prefs"] as? [String: Any])?["apiKey"] != nil)
    }

    @Test func plistValueRoundTrips() throws {
        let original: [String: Any] = ["s": "x", "i": 3, "r": 1.5, "b": true, "a": [1, "two"], "d": ["k": false], "data": Data([1, 2])]
        guard case .dict(let d)? = PlistValue(original) else { Issue.record("not a dict"); return }
        #expect(d["b"] == .bool(true))
        #expect(d["i"] == .integer(3))
        #expect(d["r"] == .real(1.5))
        let back = try PropertyListSerialization.propertyList(from: try PlistValue.xml(PlistValue.dict(d).object), format: nil) as? [String: Any]
        #expect(back?["s"] as? String == "x")
        #expect((back?["d"] as? [String: Any])?["k"] as? Bool == false)
    }
}

@Suite struct DeployPlanTests {
    func plan(_ options: DeployPlan.Options = DeployPlan.Options()) throws -> DeployPlan {
        let profile = try Profiler.profile(path: "/System/Applications/TextEdit.app", options: .init(cpuInterval: 0, includeOpenFiles: false))
        var p = try DeployPlan.make(from: profile, options: options, home: "/nonexistent-home")
        // A known domain so the payloads are predictable.
        p.settings.domains = [AppSettings.Domain(name: p.bundleID, scope: .user, path: "/x.plist", items: [
            AppSettings.Item(key: "RichText", value: .bool(false), kind: .setting, reason: nil),
            AppSettings.Item(key: "Token", value: .string("abc"), kind: .secret, reason: "looks like a credential"),
        ])]
        p.selectedKeys = [p.bundleID: ["RichText", "Token"]]
        return p
    }

    func payloads(_ data: Data) throws -> [[String: Any]] {
        let top = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(top["PayloadType"] as? String == "Configuration")
        #expect(top["PayloadScope"] as? String == "System")
        return top["PayloadContent"] as? [[String: Any]] ?? []
    }

    @Test func managedPreferencesPayloadLeavesSecretsOut() throws {
        let p = try plan()
        let content = try payloads(try p.mobileconfig())
        let prefs = try #require(content.first { $0["PayloadType"] as? String == "com.apple.TextEdit" })
        #expect(prefs["RichText"] as? Bool == false)
        #expect(prefs["Token"] == nil)
        #expect(Set(content.compactMap { $0["PayloadUUID"] as? String }).count == content.count)
        let plist = try PropertyListSerialization.propertyList(from: try p.plist(), format: nil) as? [String: Any]
        #expect(plist?.keys.sorted() == ["RichText"])
    }

    @Test func setOnceUsesManagedClient() throws {
        var o = DeployPlan.Options(); o.preferenceMode = .setOnce
        let content = try payloads(try plan(o).mobileconfig())
        let mcx = try #require(content.first { $0["PayloadType"] as? String == "com.apple.ManagedClient.preferences" })
        let domain = (mcx["PayloadContent"] as? [String: Any])?["com.apple.TextEdit"] as? [String: Any]
        let once = (domain?["Set-Once"] as? [[String: Any]])?.first?["mcx_preference_settings"] as? [String: Any]
        #expect(once?["RichText"] as? Bool == false)
    }

    @Test func privacyPayloadPinsCodeRequirement() throws {
        var p = try plan()
        p.privacy = [DeployPlan.PrivacyService(service: "SystemPolicyDesktopFolder", title: "Desktop", evidence: "test", mdmLimit: nil, included: true),
                     DeployPlan.PrivacyService(service: "Camera", title: "Camera", evidence: "test", mdmLimit: "deny only", included: true),
                     DeployPlan.PrivacyService(service: "Accessibility", title: "Accessibility", evidence: "test", mdmLimit: nil, included: false)]
        p.codeRequirement = "identifier \"com.apple.TextEdit\" and anchor apple"
        let content = try payloads(try p.mobileconfig())
        let tcc = try #require(content.first { $0["PayloadType"] as? String == "com.apple.TCC.configuration-profile-policy" })
        let services = try #require(tcc["Services"] as? [String: [[String: Any]]])
        #expect(services.keys.sorted() == ["Camera", "SystemPolicyDesktopFolder"])
        #expect(services["SystemPolicyDesktopFolder"]?.first?["Authorization"] as? String == "Allow")
        #expect(services["Camera"]?.first?["Authorization"] as? String == "Deny")
        #expect(services["SystemPolicyDesktopFolder"]?.first?["CodeRequirement"] as? String == p.codeRequirement)
    }

    @Test func backgroundItemsAndNotifications() throws {
        var p = try plan()
        p.backgroundItems = [DeployPlan.BackgroundItem(ruleType: "TeamIdentifier", value: "ABCDE12345", comment: "team")]
        p.options.includeNotifications = true
        let types = try payloads(try p.mobileconfig()).compactMap { $0["PayloadType"] as? String }
        #expect(types.contains("com.apple.servicemanagement"))
        #expect(types.contains("com.apple.notificationsettings"))
    }

    @Test func usageDescriptionsMapToServices() {
        let s = DeployPlan.privacyServices(info: ["NSDesktopFolderUsageDescription": "x", "NSCameraUsageDescription": "y"], entitlements: [])
        #expect(s.first { $0.service == "SystemPolicyDesktopFolder" }?.included == true)
        #expect(s.first { $0.service == "Camera" }?.included == false) // MDM can only deny it
        #expect(s.first { $0.service == "SystemPolicyAllFiles" }?.included == false)
    }

    @Test func deployScriptMergesJSON() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("settings.json").path
        try Data(#"{"a":1,"apiKey":"sk-ant-abcdefghijklmnopqrstuvwxyz"}"#.utf8).write(to: URL(fileURLWithPath: path))
        var p = try plan()
        let keys = AppSettings.jsonKeys(in: path, format: "JSON")!
        p.settings.files = [AppSettings.ConfigFile(path: path, size: 10, format: "JSON", secretKeys: keys.secret, stateKeys: keys.state, settingCount: keys.settings)]
        p.selectedFiles = [path]
        let script = try #require(p.deployScript())
        #expect(script.hasPrefix("#!/bin/bash"))
        #expect(script.contains("merge_json "))
        #expect(script.contains("Secrets left out"))
        #expect(!script.contains(Data("sk-ant-abcdefghijklmnopqrstuvwxyz".utf8).base64EncodedString()))
    }
}

@Suite struct InstallChangeTests {
    func snapshot(apps: [String: String] = [:], receipts: [String: String] = [:], jobs: [String] = [], prefs: [String: Date] = [:]) -> SystemSnapshot {
        SystemSnapshot(takenAt: Date(),
                       receipts: receipts.reduce(into: [:]) { $0[$1.key] = .init(id: $1.key, version: $1.value, installDate: nil, installPrefix: nil) },
                       apps: apps.reduce(into: [:]) { $0[$1.key] = .init(path: $1.key, bundleID: "com.vendor." + (($1.key as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased(), name: (($1.key as NSString).lastPathComponent as NSString).deletingPathExtension, version: $1.value, build: nil, modified: nil) },
                       launchdJobs: jobs.reduce(into: [:]) { $0[$1] = .init(path: $1, label: ($1 as NSString).lastPathComponent, program: nil, runAtLoad: nil, keepAlive: nil, sha256: nil) },
                       files: [:], systemExtensions: [], profiles: [], loadedLabels: [], preferenceFiles: prefs, notes: [])
    }

    @Test func diffsAddedUpdatedRemoved() {
        let a = snapshot(apps: ["/Applications/Old.app": "1", "/Applications/Keep.app": "2"], receipts: ["com.vendor.keep": "2"])
        let b = snapshot(apps: ["/Applications/Keep.app": "3", "/Applications/New.app": "1"], receipts: ["com.vendor.keep": "3", "com.vendor.new": "1"],
                         jobs: ["/Library/LaunchDaemons/com.vendor.new.plist"])
        let c = InstallChanges(before: a, after: b)
        #expect(c.appsAdded.map(\.name) == ["New"])
        #expect(c.appsRemoved.map(\.name) == ["Old"])
        #expect(c.appsUpdated.map { "\($0.before.version!)→\($0.after.version!)" } == ["2→3"])
        #expect(c.receiptsAdded.map(\.id) == ["com.vendor.new"])
        #expect(c.receiptsUpdated.count == 1)
        #expect(c.launchdAdded.count == 1)
        #expect(c.touchedApps.map(\.name).sorted() == ["Keep", "New"])
        #expect(!c.isEmpty)
        #expect(InstallChanges(before: a, after: a).isEmpty)
    }

    @Test func attributesFilesToTheInstall() {
        let before = snapshot()
        let after = snapshot(apps: ["/Applications/Druva inSync.app": "8"], receipts: ["com.druva.inSync.pkg": "8"])
        let changes = InstallChanges(before: before, after: after)
        let entries = ["/Applications/Druva inSync.app/Contents/Info.plist", "/Library/Application Support/Druva/config.ini",
                       "/Users/x/Library/Containers/com.microsoft.teams2/Data/x", "/Library/Preferences/com.apple.dock.plist"]
            .map { FileChangeRecorder.Entry(path: $0, action: .created, isDirectory: false) }
        let (mine, other) = InstallSession.attribute(entries, changes: changes, preflight: nil)
        #expect(mine.map(\.path) == Array(entries.prefix(2).map(\.path)))
        #expect(other.count == 2)
    }

    @Test func findsBundleRelocation() {
        let log = ["2026-10-29 07:59:04-05 host installd[1182]: PackageKit: Applications/AppScope Sample.app relocated to Users/me/build/AppScope Sample.app",
                   "2026-10-29 07:59:04-05 host installd[1182]: PackageKit: Touched bundle /Users/me/build/AppScope Sample.app"]
        #expect(InstallSession.relocations(in: log) == [InstallReport.Relocation(intended: "/Applications/AppScope Sample.app", actual: "/Users/me/build/AppScope Sample.app")])
    }

    @Test func groupsFilesByApp() {
        let e = ["/Applications/A.app/Contents/MacOS/a", "/Applications/A.app/Contents/Info.plist", "/Library/LaunchDaemons/x.plist"]
            .map { FileChangeRecorder.Entry(path: $0, action: .created, isDirectory: false) }
        let g = FileChangeRecorder.Entry.grouped(e)
        #expect(g.map(\.group) == ["/Applications/A.app", "/Library/LaunchDaemons/x.plist"])
        #expect(g[0].entries.count == 2)
    }

    @Test func snapshotReadsThisMac() {
        let s = SystemSnapshot.take(includeHashes: false)
        #expect(!s.apps.isEmpty)
        #expect(s.apps.values.contains { $0.bundleID != nil })
    }

    @Test func reportRendersTextAndHTML() {
        let changes = InstallChanges(before: snapshot(), after: snapshot(apps: ["/Applications/New.app": "1.0"]))
        let report = InstallReport(title: "New <1>", source: "/tmp/new.pkg", method: .installer, startedAt: Date(), endedAt: Date().addingTimeInterval(5),
                                   succeeded: true, exitStatus: 0, installerOutput: ["installer: done"], preflight: nil, changes: changes,
                                   files: [], fileCount: 0, otherFiles: [], otherFileCount: 0, filesRecorded: true, installLog: [], apps: [],
                                   host: "h", user: "u", macOS: "26.0", appscopeVersion: AppScope.version, notes: [])
        let text = InstallReportWriter.text(report, style: Style(enabled: false))
        #expect(text.contains("Apps added (1)"))
        #expect(text.contains("/Applications/New.app  1.0"))
        let html = InstallReportWriter.html(report)
        #expect(html.contains("New &lt;1&gt;"))
        #expect(!html.contains("New <1>"))
    }
}

func scratchDir() throws -> URL {
    // The project's build folder: some sandboxes block the system temp directory.
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/test-tmp/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
}
