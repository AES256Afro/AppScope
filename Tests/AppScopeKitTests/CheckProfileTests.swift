import Foundation
import Testing
@testable import AppScopeKit

@Suite struct YAMLTests {
    @Test func nestedMapsListsAndComments() throws {
        let y = try YAML.parse("""
        # a profile
        name: "Druva inSync"   # quoted
        match:
          bundle_id: com.druva.inSync
        expect:
          listening: [7010, udp/5353]
          launchd: { label: com.druva.agent, running: true }
          files:
            - /tmp/a
            - "/tmp/b # not a comment"
        skip:
        - hardened
        """)
        #expect(y["name"]?.string == "Druva inSync")
        #expect(y["match"]?["bundle_id"]?.string == "com.druva.inSync")
        #expect(y["expect"]?["listening"]?.items.compactMap(\.string) == ["7010", "udp/5353"])
        #expect(y["expect"]?["launchd"]?["running"]?.bool == true)
        #expect(y["expect"]?["files"]?.items.compactMap(\.string) == ["/tmp/a", "/tmp/b # not a comment"])
        #expect(y["skip"]?.items.compactMap(\.string) == ["hardened"])
    }

    @Test func listOfMaps() throws {
        let y = try YAML.parse("""
        apps:
          - name: a
            port: 1
          - name: b
        """)
        let items = y["apps"]?.items ?? []
        #expect(items.count == 2)
        #expect(items[0]["port"]?.string == "1")
        #expect(items[1]["name"]?.string == "b")
    }

    @Test func errorsHaveLineNumbers() {
        #expect(throws: YAMLError(line: 3, message: "'a' appears twice")) { try YAML.parse("a: 1\nb: 2\na: 3") }
        #expect(throws: YAMLError.self) { try YAML.parse("a:\n\tb: 1") }
        #expect(throws: YAMLError(line: 1, message: "unclosed '['")) { try YAML.parse("a: [1, 2") }
        #expect(throws: YAMLError.self) { try YAML.parse("a: 1\n   b: 2") }
    }
}

@Suite struct CheckProfileParsingTests {
    @Test func parsesEveryKey() throws {
        let p = try CheckProfile.parse("""
        name: Everything
        match: { bundle_id: com.example.app }
        expect:
          running: true
          version: ">= 8.1, < 9"
          build: "2310"
          bundle_id: com.example.app
          team_id: [ABCDE12345, FGHIJ67890]
          signer: developer_id
          signed: true
          notarized: true
          hardened_runtime: true
          location: /Applications/Example.app
          installed_by: [package, homebrew]
          package: com.example.*
          launchd: com.example.agent
          listening: [7010, tcp/443]
          architecture: native
          libraries_resolve: true
          user: root
          entitlements: [com.apple.security.device.camera]
          files: [~/Library/Preferences/com.example.app.plist]
          managed_preferences: true
        prefer:
          no_crashes_within: 24h
          max_memory: 1.5G
          max_cpu: 50%
        """)
        #expect(p.rules.count == CheckProfile.keys.count)
        #expect(p.rules.filter(\.required).count == CheckProfile.keys.count - 3)
        #expect(Set(CheckProfile.keys.map(\.key)).count == CheckProfile.keys.count)
    }

    @Test func nameDefaultsToFileName() throws {
        let p = try CheckProfile.parse("match:\n  name: zoom.us\nexpect:\n  running: true", file: "/x/zoom.yaml")
        #expect(p.name == "zoom")
        #expect(p.match.processName == "zoom.us")
    }

    @Test func helpfulErrors() {
        func message(_ text: String) -> String? {
            do { _ = try CheckProfile.parse(text, file: "/x/t.yaml"); return nil } catch { return "\(error)" }
        }
        #expect(message("name: A\nmatch:\n  bundle_id: x\nexpect:\n  verison: 1") == "t.yaml line 5: unknown check 'verison' (did you mean 'version'?); run 'appscope check --keys' for the list")
        #expect(message("name: A\nexpect:\n  running: true")?.contains("'match' is required") == true)
        #expect(message("name: A\nmatch:\n  bundle: x\nexpect:\n  running: true")?.contains("did you mean 'bundle_id'") == true)
        #expect(message("name: A\nmatch: { bundle_id: x }\nexpect:\n  running: maybe")?.contains("line 4: 'running' should be true or false") == true)
        #expect(message("name: A\nmatch: { bundle_id: x }\nexpect:\n  version: banana!")?.contains("version requirement") == true)
        #expect(message("name: A\nmatch: { bundle_id: x }\nexpect:\n  listening: [http]")?.contains("as a port") == true)
        #expect(message("name: A\nmatch: { bundle_id: x }\nexpect:\n  running: true\nskip: [hardend]")?.contains("did you mean 'hardened'") == true)
        #expect(message("name: A\nmatch: { bundle_id: x }") != nil) // no checks
    }

    @Test func versionRequirements() throws {
        func ok(_ req: String, _ v: String) -> Bool { VersionRequirement(req)!.isSatisfied(by: v) }
        #expect(ok(">= 8.1", "8.10"))
        #expect(!ok(">= 8.10", "8.9.3"))
        #expect(ok("8.1", "8.1.0"))
        #expect(ok("= 8.1.2", "8.1.2"))
        #expect(ok(">= 8, < 9", "8.4"))
        #expect(!ok(">= 8, < 9", "9.0"))
        #expect(ok("8.1.*", "8.1.7"))
        #expect(!ok("8.1.*", "8.10.1"))
        #expect(ok("!= 6.0.3", "6.0.4"))
        #expect(ok("> 6.0.3", "6.0.3 (12345)") == false)
        #expect(ok("> 6.0.2", "6.0.3 (12345)"))
        #expect(VersionRequirement(">= ") == nil)
        #expect(VersionRequirement(">= 8.*") == nil)
    }

    @Test func durationsSizesPorts() {
        #expect(CheckProfile.parseDuration("24h") == 86_400)
        #expect(CheckProfile.parseDuration("7d") == 604_800)
        #expect(CheckProfile.parseDuration("90s") == 90)
        #expect(CheckProfile.parseDuration("soon") == nil)
        #expect(CheckProfile.parseBytes("1G") == 1 << 30)
        #expect(CheckProfile.parseBytes("512MB") == 512 << 20)
        #expect(CheckProfile.parseBytes("1.5GiB") == 3 << 29)
        #expect(CheckProfile.parseBytes("lots") == nil)
        #expect(CheckProfile.parsePort("7010") == CheckProfile.Port(number: 7010, proto: nil))
        #expect(CheckProfile.parsePort("udp/5353") == CheckProfile.Port(number: 5353, proto: "UDP"))
        #expect(CheckProfile.parsePort("70000") == nil)
        #expect(CheckProfile.portNumber("[::1]:7010") == 7010)
        #expect(CheckProfile.portNumber("*:443") == 443)
    }

    @Test func pathPatterns() {
        #expect(CheckProfile.pathMatches("/Applications/Zoom.app/Contents/MacOS/zoom.us", pattern: "/Applications/Zoom.app"))
        #expect(!CheckProfile.pathMatches("/Applications/Zoom.app.old", pattern: "/Applications/Zoom.app"))
        #expect(CheckProfile.pathMatches("/Applications/Microsoft Teams.app", pattern: "/Applications/Microsoft*.app"))
        #expect(CheckProfile.pathMatches("/applications/zoom.app", pattern: "/Applications/Zoom.app"))
    }
}

@Suite struct CheckEvaluationTests {
    /// TextEdit ships with every Mac; tweak its profile to test each outcome. Profiled once and
    /// shared: profiling blocks on system tools, and a test per profile can starve the test pool.
    static let textEditProfile = Result {
        try Profiler.profile(path: "/System/Applications/TextEdit.app", options: .init(cpuInterval: 0, includeOpenFiles: false))
    }
    func textEdit() throws -> InstallProfile { try Self.textEditProfile.get() }

    func results(_ yaml: String, _ p: InstallProfile?) throws -> [CheckResult] {
        try CheckProfile.parse("name: T\nmatch: { bundle_id: com.apple.TextEdit }\n" + yaml).evaluate(p)
    }

    @Test func expectFailsPreferWarns() throws {
        var p = try textEdit()
        p.bundle?.version = "1.20"
        let r = try results("expect:\n  version: \">= 2\"\nprefer:\n  version: \">= 3\"\n  bundle_id: com.apple.TextEdit", p)
        #expect(r.map(\.status) == [.fail, .warn, .pass])
        #expect(r[0].detail == "1.20")
        #expect(r.allSatisfy { $0.source == "T" && $0.id.hasPrefix("profile.") })
    }

    @Test func notInstalledFailsUnlessExpectedAbsent() throws {
        #expect(try results("expect:\n  running: true", nil).map(\.status) == [.fail])
        #expect(try results("expect:\n  running: false", nil).map(\.status) == [.pass])
    }

    @Test func processChecksAreUnknownWhenNotRunning() throws {
        let r = try results("expect:\n  running: true\n  max_memory: 1G\n  listening: [7010]", try textEdit())
        #expect(r.map(\.status) == [.fail, .info, .info])
    }

    @Test func signingAndInstall() throws {
        var p = try textEdit()
        p.signature.teamID = "ABCDE12345"
        p.signature.signer = .developerID
        p.signature.isNotarized = false
        p.install.kind = .package
        p.install.packageReceipts = [PackageReceipt(identifier: "com.example.pkg", version: "2.0", installDate: nil, volume: "/", matchedBy: "file", installedTo: nil)]
        let r = try results("""
        expect:
          team_id: [ZZZ, ABCDE12345]
          notarized: true
          installed_by: package
          package: com.example.*
          location: /System/Applications/*.app
          signer: [apple, developer_id]
        """, p)
        #expect(r.map(\.status) == [.pass, .fail, .pass, .pass, .pass, .pass])
        #expect(r[3].detail == "com.example.pkg 2.0")
    }

    @Test func crashesWindow() throws {
        var p = try textEdit()
        let now = Date()
        p.crashes = CrashSummary(total: 2, last24Hours: 1, latest: now.addingTimeInterval(-3_600))
        let profile = try CheckProfile.parse("name: T\nmatch: { bundle_id: x }\nprefer:\n  no_crashes_within: 30m\nexpect:\n  no_crashes_within: 2h")
        #expect(profile.evaluate(p, now: now).map(\.status) == [.fail, .pass])
    }

    @Test func profileReplacesAndSkipsBuiltIns() throws {
        let p = try textEdit()
        let profile = try CheckProfile.parse("name: T\nmatch: { bundle_id: x }\nexpect:\n  libraries_resolve: true\nskip: [crashes]")
        let ids = profile.results(p).map(\.id)
        #expect(!ids.contains("libraries") && !ids.contains("crashes"))
        #expect(ids.contains("profile.libraries"))
        #expect(ids.contains("location"))
        #expect(profile.results(p, includeBuiltIn: false).map(\.id) == ["profile.libraries"])
    }

    @Test func baselineRoundTrips() throws {
        let p = try textEdit()
        let text = CheckProfile.baseline(from: p)
        let profile = try CheckProfile.parse(text)
        #expect(profile.name == "TextEdit")
        #expect(profile.match.bundleID == "com.apple.TextEdit")
        // A fresh baseline passes against the install it came from (except signing, which some sandboxes can't verify).
        let failing = profile.evaluate(p).filter { $0.status == .fail && !["profile.signer", "profile.signed", "profile.team-id"].contains($0.id) }
        #expect(failing.isEmpty, "\(failing)")
    }

    @Test func matchingProcesses() {
        let base = ProcessSnapshot.fixture(pid: 10, ppid: 1, name: "inSync", bundleID: "com.druva.inSync", path: "/Applications/Druva inSync.app/Contents/MacOS/inSync")
        let helper = ProcessSnapshot.fixture(pid: 11, ppid: 10, name: "inSync Helper", bundleID: "com.druva.inSync", path: "/Applications/Druva inSync.app/Contents/Frameworks/h")
        let other = ProcessSnapshot.fixture(pid: 5, ppid: 1, name: "zoom.us", bundleID: "us.zoom.xos", path: "/Applications/zoom.us.app/Contents/MacOS/zoom.us")
        let byID = CheckProfile.Match(bundleID: "com.druva.insync")
        #expect(CheckRunner.mainProcess(for: byID, in: [other, helper, base]) == 10)
        #expect(CheckRunner.mainProcess(for: CheckProfile.Match(path: "/Applications/zoom.us.app"), in: [other, base]) == 5)
        #expect(CheckRunner.mainProcess(for: CheckProfile.Match(processName: "nothing"), in: [other, base]) == nil)
    }

    @Test func exitStatus() {
        func report(_ s: CheckResult.Status, error: String? = nil) -> CheckReport {
            CheckReport(profile: "p", file: nil, pid: nil, path: nil, appName: nil,
                        results: [CheckResult(id: "x", title: "x", status: s, detail: "")], error: error, checkedAt: Date(), seconds: 0)
        }
        #expect(CheckRunner.exitStatus([report(.pass), report(.info)]) == 0)
        #expect(CheckRunner.exitStatus([report(.warn)]) == 0)
        #expect(CheckRunner.exitStatus([report(.warn)], strict: true) == 1)
        #expect(CheckRunner.exitStatus([report(.pass), report(.fail)]) == 1)
        #expect(CheckRunner.exitStatus([report(.fail), report(.pass, error: "bad")]) == 2)
    }

    @Test func junitCountsFailures() {
        let r = CheckReport(profile: "Zoom & Co", file: "/x/zoom.yaml", pid: 1, path: nil, appName: nil,
                            results: [CheckResult(id: "a", title: "A", status: .pass, detail: ""),
                                      CheckResult(id: "b", title: "B <1>", status: .fail, detail: "bad \"x\""),
                                      CheckResult(id: "c", title: "C", status: .warn, detail: "meh"),
                                      CheckResult(id: "d", title: "D", status: .info, detail: "n/a")],
                            error: nil, checkedAt: Date(), seconds: 0.5)
        let xml = CheckReportFormat.junit([r])
        #expect(xml.contains("tests=\"4\" failures=\"1\""))
        #expect(xml.contains("name=\"Zoom &amp; Co\""))
        #expect(xml.contains("<failure message=\"bad &quot;x&quot;\""))
        #expect(xml.contains("<skipped"))
        #expect(CheckReportFormat.junit([r], strict: true).contains("failures=\"2\""))
    }

    @Test func folderLoadsAndNamesFiles() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("name: A\nmatch: { name: a }\nexpect:\n  running: true\n".utf8).write(to: dir.appendingPathComponent("a.yaml"))
        try Data("name: B\nmatch:\n".utf8).write(to: dir.appendingPathComponent("b.yml"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        let folder = CheckFolder(url: dir, source: .flag)
        let (profiles, errors) = folder.load()
        #expect(profiles.map(\.name) == ["A"])
        #expect(errors.count == 1 && errors[0].description.hasPrefix("b.yml"))
        #expect(folder.newFileURL(for: "A").lastPathComponent == "a-2.yaml")
        #expect(folder.newFileURL(for: "Druva inSync").lastPathComponent == "druva-insync.yaml")
    }
}

extension ProcessSnapshot {
    static func fixture(pid: Int32, ppid: Int32, name: String, bundleID: String?, path: String) -> ProcessSnapshot {
        var s = ProcessSnapshot(pid: pid, ppid: ppid, uid: 501, user: "me", name: name, executablePath: path, bundle: nil,
                                startTime: nil, state: .running, isTranslated: false, cpuPercent: nil, cpuTimeNanos: nil,
                                residentBytes: nil, footprintBytes: nil, threadCount: nil, isRestricted: false)
        if let bundleID {
            let app = path.components(separatedBy: ".app/").first.map { $0 + ".app" } ?? path
            s.bundle = BundleInfo(path: app, identifier: bundleID, name: name, version: nil, build: nil)
        }
        return s
    }
}
