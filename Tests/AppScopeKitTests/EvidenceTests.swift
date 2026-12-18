import Darwin
import Foundation
import Testing
@testable import AppScopeKit

private func tempRoot() throws -> URL {
    let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
    let dir = tmp.appendingPathComponent("ps-ev-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Pseudo-terminals are refused inside some sandboxes; PTY tests skip there.
private let ptyAvailable: Bool = {
    var m: Int32 = 0, s: Int32 = 0
    guard openpty(&m, &s, nil, nil, nil) == 0 else { return false }
    close(m); close(s)
    return true
}()

@Suite struct EvidenceFolderTests {
    @Test func namesAndUniqueness() throws {
        #expect(EvidenceFolder.safeName("Microsoft Outlook") == "Microsoft Outlook")
        #expect(EvidenceFolder.safeName("a/b:c") == "a-b-c")
        #expect(EvidenceFolder.safeName("  ..") == "unnamed")

        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try EvidenceFolder(app: "Demo", root: root, date: date)
        let b = try EvidenceFolder(app: "Demo", root: root, date: date)
        #expect(a.url != b.url)
        #expect(b.url.lastPathComponent.hasSuffix("-2"))
        #expect(a.url.deletingLastPathComponent().lastPathComponent == "Demo")
    }

    @Test func manifestHashesEveryFileAndZipIsClean() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = try EvidenceFolder(app: "Demo", root: root)
        try f.write(Data("hello\n".utf8), to: "logs.txt", note: "greeting")
        try f.write(Data("x".utf8), to: "crash-reports/Demo-1.ips")

        let big = root.appendingPathComponent("big.log")
        try Data(repeating: 0x41, count: 5000).write(to: big)
        #expect(f.copy(file: big.path, to: "files/big.log", maxBytes: 1000))
        #expect(!f.copy(file: "/nonexistent/file", to: "files/none.log"))

        let m = try f.finalize(EvidenceManifest(kind: "bundle", target: .init(pid: 1, name: "Demo", executable: nil)))
        #expect(m.files.map(\.path) == ["crash-reports/Demo-1.ips", "files/big.log", "logs.txt"])
        // sha256("hello\n")
        #expect(m.files.last?.sha256 == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
        #expect(m.files.last?.note == "greeting")
        #expect(m.files[1].bytes == 1000)
        #expect(m.files[1].note?.hasPrefix("last ") == true)
        #expect(m.tool.product == AppScope.productName)
        #expect(m.tool.organization == AppScope.organization)
        #expect(FileManager.default.fileExists(atPath: f.url.appendingPathComponent("manifest.json").path))

        let zip = try f.zip()
        let listing = Shell.run("/usr/bin/unzip", ["-Z1", zip.path])?.stdout ?? ""
        #expect(listing.contains("logs.txt"))
        #expect(listing.contains("manifest.json"))
        #expect(!listing.contains("._"))
        #expect(!listing.contains("__MACOSX"))
    }
}

@Suite struct ExportTests {
    @Test func formatsFromExtension() {
        #expect(ExportFormat(path: "a.txt") == .text)
        #expect(ExportFormat(path: "a.LOG") == .text)
        #expect(ExportFormat(path: "a.json") == .json)
        #expect(ExportFormat(path: "a.jsonl") == .ndjson)
        #expect(ExportFormat(path: "a.zip") == .zip)
        #expect(ExportFormat(path: "a.pdf") == nil)
    }

    @Test func textAndJSONRoundTrip() throws {
        let e = LogEvent(timestamp: Date(timeIntervalSince1970: 1_800_000_000), timestampInferred: true, level: .error,
                         source: LogSource(kind: .file, path: "/x/app.log"), message: "boom\n  at frame 1")
        let line = LogFormatter(withDate: true).line(e)
        #expect(line.hasPrefix("~"))
        #expect(line.contains("ERROR"))
        #expect(line.contains("app.log"))
        #expect(line.contains("\n") && line.hasSuffix("at frame 1"))

        let text = String(decoding: LogExport.text([e], header: "HEADER"), as: UTF8.self)
        #expect(text.hasPrefix("HEADER\n\n"))

        let nd = LogExport.ndjson([e, e])
        #expect(nd.split(separator: 0x0A).count == 2)
        let arr = try JSONSerialization.jsonObject(with: LogExport.json([e])) as? [[String: Any]]
        #expect(arr?.first?["level"] as? String == "error")
        #expect((arr?.first?["timestamp"] as? String)?.contains(".000") == true)
    }
}

@Suite struct TerminalTextTests {
    @Test func stripsEscapesAndAppliesCarriageReturns() {
        #expect(TerminalText.clean("\u{1B}[1;31mERROR\u{1B}[0m disk full\r") == "ERROR disk full")
        #expect(TerminalText.clean("Downloading 10%\rDownloading 55%\rDownloading 100%") == "Downloading 100%")
        #expect(TerminalText.clean("\u{1B}]0;window title\u{07}prompt$ ls") == "prompt$ ls")
        #expect(TerminalText.clean("abc\u{08}\u{08}XY") == "aXY")
        #expect(TerminalText.clean("tab\there\u{07}") == "tab\there")
        #expect(TerminalText.clean("\u{1B}(Bplain") == "plain")
    }

    @Test func assemblesLinesAcrossChunks() {
        let a = LineAssembler(source: LogSource(kind: .terminal))
        #expect(a.feed(Data("hel".utf8)).isEmpty)
        let e = a.feed(Data("lo\r\n\u{1B}[33mwarning: low\u{1B}[0m\r\n\r\npart".utf8))
        #expect(e.map(\.message) == ["hello", "warning: low"]) // blank lines dropped
        #expect(e.last?.level == .warning)
        #expect(a.flush().map(\.message) == ["part"])
        #expect(a.flush().isEmpty)
    }
}

@Suite struct LaunchInfoTests {
    @Test func readsOwnArgumentsAndEnvironment() throws {
        let info = try #require(LaunchInfo.of(pid: getpid()))
        #expect(info.arguments == CommandLine.arguments)
        #expect(info.environment.contains { $0.hasPrefix("PATH=") || $0.hasPrefix("HOME=") })
        #expect(info.executable == LibProc.path(pid: getpid()))
    }

    @Test func resolvesCommandsOnPath() {
        #expect(PTYSession.resolve("ls", path: "/usr/bin:/bin", cwd: nil) == "/bin/ls")
        #expect(PTYSession.resolve("/bin/ls", path: nil, cwd: nil) == "/bin/ls")
        #expect(PTYSession.resolve("no-such-command-xyz", path: "/usr/bin:/bin", cwd: nil) == nil)
    }
}

@Suite(.enabled(if: ptyAvailable, "pseudo-terminals aren't allowed here")) struct PTYTests {
    private func capture(_ args: [String], input: String? = nil) throws -> (output: String, exit: PTYSession.Exit) {
        let s = PTYSession(.init(arguments: args, size: (80, 24)))
        try s.start()
        if let input { s.write(Data(input.utf8)) }
        let lock = NSLock()
        var out = Data()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            s.readLoop { d in lock.lock(); out.append(d); lock.unlock() }
            done.signal()
        }
        let exit = s.wait()
        _ = done.wait(timeout: .now() + 2)
        s.close()
        _ = done.wait(timeout: .now() + 1)
        lock.lock(); defer { lock.unlock() }
        return (String(decoding: out, as: UTF8.self), exit)
    }

    @Test func childSeesATerminalAndStatusIsReported() throws {
        let r = try capture(["/bin/sh", "-c", "[ -t 1 ] && echo is-a-tty; stty size; echo to-stderr >&2; exit 3"])
        #expect(r.output.contains("is-a-tty"))
        #expect(r.output.contains("24 80"))
        #expect(r.output.contains("to-stderr"))
        guard case .status(3) = r.exit else { Issue.record("expected exit status 3, got \(r.exit)"); return }
    }

    @Test func signalsAreReported() throws {
        let r = try capture(["/bin/sh", "-c", "kill -SEGV $$"])
        guard case .signal(let s) = r.exit else { Issue.record("expected a signal, got \(r.exit)"); return }
        #expect(s == SIGSEGV)
    }

    @Test func inputReachesTheCommand() throws {
        let r = try capture(["/bin/sh", "-c", "read line; echo got:$line"], input: "hello\n")
        #expect(r.output.contains("got:hello"))
    }

    @Test func missingCommandFailsBeforeForking() {
        #expect(throws: PTYError.self) { try PTYSession(.init(arguments: ["no-such-command-xyz"])).start() }
    }
}

@Suite struct CaptureRootTests {
    @Test func absolutePaths() {
        #expect(CaptureRoot.absolute("caps", cwd: "/Users/a/proj") == "/Users/a/proj/caps")
        #expect(CaptureRoot.absolute("./x/../caps", cwd: "/Users/a/proj") == "/Users/a/proj/caps")
        #expect(CaptureRoot.absolute("/Volumes/Evidence") == "/Volumes/Evidence")
        #expect(CaptureRoot.absolute("~/Caps").hasPrefix("/"))
        #expect(!CaptureRoot.absolute("~/Caps").contains("~"))
    }

    @Test func flagWinsThenEnvironment() {
        #expect(CaptureRoot.resolve(flag: URL(fileURLWithPath: "/tmp/flag")).source == .flag)
        let old = getenv("APPSCOPE_CAPTURES").map { String(cString: $0) }
        setenv("APPSCOPE_CAPTURES", "/tmp/from-env", 1)
        defer { if let old { setenv("APPSCOPE_CAPTURES", old, 1) } else { unsetenv("APPSCOPE_CAPTURES") } }
        let r = CaptureRoot.resolve()
        #expect(r.source == .environment)
        #expect(r.url.path == "/tmp/from-env")
        #expect(CaptureRoot.resolve(flag: URL(fileURLWithPath: "/tmp/flag")).url.path == "/tmp/flag")
    }

    @Test func folderNamedForOutermostApp() {
        let helper = BundleInfo(path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app", name: "Claude Helper (Renderer)")
        #expect(EvidenceFolder.appName(bundle: helper, processName: "Claude Helper (Renderer)") == "Claude")
        let outlook = BundleInfo(path: "/Applications/Microsoft Outlook.app", name: "Microsoft Outlook")
        #expect(EvidenceFolder.appName(bundle: outlook, processName: "Microsoft Outlook") == "Microsoft Outlook")
        #expect(EvidenceFolder.appName(bundle: nil, processName: "nginx") == "nginx")
    }
}

@Suite struct CrashByPIDTests {
    @Test func findsReportsByPIDWhateverTheirName() throws {
        let home = try tempRoot()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("Library/Logs/DiagnosticReports")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let header = #"{"bug_type":"309","name":"bash"}"#
        try Data((header + "\n" + #"{"pid":4242,"exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV"}}"#).utf8)
            .write(to: dir.appendingPathComponent("bash-2026-10-28-080856.ips"))
        try Data((header + "\n" + #"{"pid":9999}"#).utf8).write(to: dir.appendingPathComponent("bash-2026-10-28-080857.ips"))

        let found = CrashReports.reports(forPID: 4242, since: Date().addingTimeInterval(-60), home: home.path)
        #expect(found.count == 1)
        #expect(found.first?.summary == "EXC_BAD_ACCESS (SIGSEGV)")
        #expect(CrashReports.reports(forPID: 4242, since: Date().addingTimeInterval(60), home: home.path).isEmpty)
    }
}

@Suite(.enabled(if: ptyAvailable, "pseudo-terminals aren't allowed here")) struct PTYEchoTests {
    /// Regression: input that ends at once (stdin = /dev/null) used to hang `run`
    /// when echo was turned off after the command had started.
    @Test func immediateEndOfInputWithEchoOff() throws {
        var config = PTYSession.Config(arguments: ["/bin/sh", "-c", "echo about; exit 3"], size: (80, 24))
        config.echo = false
        let s = PTYSession(config)
        try s.start()
        s.write(Data([0x04])) // what `run` sends when stdin is already at EOF
        let lock = NSLock()
        var out = Data()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            s.readLoop { d in lock.lock(); out.append(d); lock.unlock() }
            done.signal()
        }
        let exited = DispatchSemaphore(value: 0)
        var exit: PTYSession.Exit?
        Thread.detachNewThread { exit = s.wait(); exited.signal() }
        #expect(exited.wait(timeout: .now() + 10) == .success, "command didn't finish: hang")
        _ = done.wait(timeout: .now() + 2)
        s.close()
        lock.lock(); defer { lock.unlock() }
        let text = String(decoding: out, as: UTF8.self)
        #expect(text.contains("about"))
        #expect(!text.contains("^D"))
        if case .status(let code)? = exit { #expect(code == 3) } else { Issue.record("exit: \(String(describing: exit))") }
    }
}

@Suite struct BrandingTests {
    @Test func hexColors() {
        #expect(Branding.normalizedHex("1e3a5f") == "#1E3A5F")
        #expect(Branding.normalizedHex("#03f") == "#0033FF")
        #expect(Branding.normalizedHex("blue") == nil)
        #expect(Branding.normalizedHex("#12345") == nil)
        let c = Branding.rgb("#FF8000")
        #expect(c.r == 1 && abs(c.g - 128.0 / 255) < 1e-9 && c.b == 0)
    }

    @Test func readableTextOnBrandColors() {
        #expect(Branding.prefersLightText(on: "#1E3A5F")) // brand blue: white text
        #expect(!Branding.prefersLightText(on: "#F5D547")) // yellow: black text
        #expect(Branding.prefersLightText(on: "#000000"))
        #expect(!Branding.prefersLightText(on: "#FFFFFF"))
    }

    @Test func defaultsAndKeys() {
        let d = Branding.defaults
        #expect(d.productName == AppScope.defaultProductName)
        #expect(d.primaryHex == "#1E3A5F")
        #expect(d.accentHex == "#E8590C")
        #expect(d.appearance == .system)
        #expect(Branding.Key(cliName: "brand.color") == .primaryColor)
        #expect(Branding.Key(cliName: "nope") == nil)
        #expect(Set(Branding.Key.allCases.map(\.cliName)).count == Branding.Key.allCases.count)
    }

    @Test func rejectsBadValues() {
        #expect(throws: BrandingError.self) { try Branding.set(.primaryColor, "not-a-color") }
        #expect(throws: BrandingError.self) { try Branding.set(.appearance, "sepia") }
        #expect(throws: BrandingError.self) { try Branding.set(.logoPath, "/no/such/logo.png") }
        #expect(throws: BrandingError.self) { try Branding.set(.productName, String(repeating: "x", count: 81)) }
    }
}
