import Foundation
import Testing
@testable import AppScopeKit

/// Regression tests for the review of 0.1.0 (docs/ROADMAP.md, M6.2).
@Suite struct ReviewFixTests {
    @Test func pkgutilListsEveryPackageUnderOneHeader() {
        // What macOS 26 prints for a folder several packages own: one header, then a block each.
        let text = """
        volume: /
        path: /usr/local

        pkgid: com.apple.files.data-template
        pkg-version: 27.3
        install-time: 1797214470

        pkgid: org.nodejs.npm.pkg
        pkg-version: v11.16.0
        install-time: 1785417321
        """
        let r = InstallSource.parsePkgutil(text)
        #expect(r.map(\.identifier) == ["com.apple.files.data-template", "org.nodejs.npm.pkg"])
        #expect(r.map(\.volume) == ["/", "/"])
        #expect(r.last?.version == "v11.16.0")
    }

    @Test func parseBytesRejectsOverflow() {
        #expect(CheckProfile.parseBytes("inf") == nil)
        #expect(CheckProfile.parseBytes("99999999T") == nil)
        #expect(CheckProfile.parseBytes("1G") == 1 << 30)
    }

    @Test func yamlCommentsAroundQuotes() throws {
        #expect(YAML.stripComment("location: /Applications/Bob's Tool.app  # main") == "location: /Applications/Bob's Tool.app  ")
        #expect(YAML.stripComment(#"name: "a \" # b"  # c"#) == #"name: "a \" # b"  "#)
        #expect(YAML.stripComment("name: x\t# c") == "name: x\t")
        #expect(YAML.stripComment("name: 'it''s # here'  # c") == "name: 'it''s # here'  ")
        let y = try YAML.parse("name: 'it''s'\n")
        #expect(y["name"]?.string == "it's")
    }

    @Test func nestedSecretsAreSecret() {
        let accounts = PlistValue.dict(["work": .dict(["token": .string("abc")])])
        #expect(AppSettings.classify(key: "Accounts", value: accounts).0 == .secret)
        #expect(AppSettings.classify(key: "Servers", value: .array([.string("sk-ant-abcdefghijklmnopqrstuvwxyz")])).0 == .secret)
        #expect(AppSettings.classify(key: "Theme", value: .dict(["name": .string("dark")])).0 == .setting)
    }

    @Test func nonJSONSecretsAreFoundAndWithheld() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.yaml").path
        try Data("theme: dark\napi_key: sk-live-0123456789abcdefghij\n# password: old\n".utf8).write(to: URL(fileURLWithPath: path))
        let keys = AppSettings.textSecretKeys(in: path)
        #expect(keys.contains("api_key"))
        let file = AppSettings.ConfigFile(path: path, size: 10, format: "YAML", secretKeys: keys)
        #expect(AppSettings.deployableContents(of: file) == nil)
        #expect(AppSettings.deployableContents(of: file, includeSecrets: true) != nil)

        let ini = dir.appendingPathComponent("app.ini").path
        try Data("[server]\nhost = example.test\n".utf8).write(to: URL(fileURLWithPath: ini))
        #expect(AppSettings.textSecretKeys(in: ini).isEmpty)
    }

    @Test func logLinesCannotDriveTheTerminal() {
        let e = LogEvent(timestamp: Date(), level: .info, source: LogSource(kind: .unified),
                         message: "hi \u{1B}]52;c;ZXZpbA==\u{07} there\nnext\tline")
        let line = LogFormatter(withDate: false).line(e)
        #expect(!line.contains("\u{1B}"))
        #expect(!line.contains("\u{07}"))
        #expect(line.contains("␛]52"))
        #expect(line.contains("next\tline"))
    }

    @Test func shellReturnsWhenABackgroundChildKeepsThePipe() {
        let start = Date()
        let r = Shell.run("/bin/sh", ["-c", "sleep 30 & echo started"], timeout: 10)
        #expect(Date().timeIntervalSince(start) < 9)
        #expect(r?.stdout.contains("started") == true)
        #expect(r?.timedOut == false)
    }
}

@Suite struct ReviewFixCheckTests {
    func results(_ yaml: String, _ p: InstallProfile?) throws -> [CheckResult] {
        try CheckProfile.parse("name: T\nmatch: { bundle_id: com.apple.TextEdit }\n" + yaml).evaluate(p)
    }

    @Test func requiredChecksThatCannotRunFail() throws {
        var p = try CheckEvaluationTests.textEditProfile.get()
        p.signature.signer = .developerID
        p.signature.isNotarized = nil
        let r = try results("expect:\n  notarized: true\nprefer:\n  notarized: true", p)
        #expect(r.map(\.status) == [.fail, .info])
        #expect(r[0].detail.hasPrefix("couldn't check"))
    }

    @Test func adhocCodeIsNeverNotarized() throws {
        var p = try CheckEvaluationTests.textEditProfile.get()
        p.signature.signer = .adhoc
        p.signature.isNotarized = nil
        let r = try results("expect:\n  notarized: true", p)
        #expect(r.map(\.status) == [.fail])
        #expect(r[0].detail == "not notarized")
    }

    @Test func deployScriptNeverWritesAsRoot() throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("settings.json").path
        try Data(#"{"a":1}"#.utf8).write(to: URL(fileURLWithPath: path))
        let profile = try CheckEvaluationTests.textEditProfile.get()
        var p = try DeployPlan.make(from: profile, options: .init(), home: "/nonexistent-home")
        p.settings.files = [AppSettings.ConfigFile(path: path, size: 7, format: "JSON", secretKeys: [], settingCount: 1)]
        p.selectedFiles = [path]
        let script = try #require(p.deployScript())
        #expect(script.contains(#"/usr/bin/sudo -H -u "$TARGET_USER" /bin/bash "$COPY""#))
        // The only file root hands over is its own temporary copy of the script, never one in the user's home.
        #expect(script.components(separatedBy: "chown").count == 2 && script.contains(#"chown "$TARGET_USER" "$COPY""#))

        let yaml = dir.appendingPathComponent("config.yaml").path
        try Data("token: sk-live-0123456789abcdefghij\n".utf8).write(to: URL(fileURLWithPath: yaml))
        p.settings.files = [AppSettings.ConfigFile(path: yaml, size: 10, format: "YAML", secretKeys: ["token"])]
        p.selectedFiles = [yaml]
        let withheld = try #require(p.deployScript())
        #expect(withheld.contains("# Skipped"))
        #expect(!withheld.contains("write_file '"))
    }
}
