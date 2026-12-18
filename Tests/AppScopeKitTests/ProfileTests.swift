import Foundation
import Testing
@testable import AppScopeKit

private func tempDir() throws -> URL {
    let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
    let dir = tmp.appendingPathComponent("ps-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// A minimal arm64 Mach-O executable containing only load commands.
private func fakeMachO(dylibs: [(String, UInt32)], rpaths: [String]) -> Data {
    func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)] }
    func padded(_ s: String, after header: Int) -> [UInt8] {
        var b = Array(s.utf8) + [0]
        while (header + b.count) % 8 != 0 { b.append(0) }
        return b
    }
    var cmds: [UInt8] = []
    for (name, cmd) in dylibs {
        let str = padded(name, after: 24)
        cmds += le(cmd) + le(UInt32(24 + str.count)) + le(24) + le(0) + le(0x10000) + le(0x10000) + str
    }
    for path in rpaths {
        let str = padded(path, after: 12)
        cmds += le(0x8000_001c) + le(UInt32(12 + str.count)) + le(12) + str
    }
    let header = le(0xfeed_facf) + le(0x0100_000c) + le(0) + le(2)
        + le(UInt32(dylibs.count + rpaths.count)) + le(UInt32(cmds.count)) + le(0) + le(0)
    return Data(header + cmds)
}

@Suite struct MachOTests {
    @Test func readsUniversalSystemBinary() throws {
        let ls = try #require(MachOFile.read(path: "/bin/ls"))
        #expect(ls.architectures.contains("x86_64"))
        #expect(ls.architectures.contains { $0.hasPrefix("arm64") })
        #expect(ls.dylibs.contains { $0.installName == "/usr/lib/libSystem.B.dylib" })
        let intel = try #require(MachOFile.read(path: "/bin/ls", preferredArch: "x86_64"))
        #expect(intel.slice == "x86_64")
    }

    @Test func rejectsNonMachO() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("script.sh")
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: file)
        #expect(MachOFile.read(path: file.path) == nil)
    }

    @Test func findsMissingAndWeakLibrariesThroughRpaths() throws {
        // Fake.app/Contents/MacOS/Fake linking a bundled lib, a missing lib, a missing weak lib, and libSystem.
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Fake.app")
        let macos = app.appendingPathComponent("Contents/MacOS")
        let frameworks = app.appendingPathComponent("Contents/Frameworks")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)

        // The bundled lib itself needs a library that isn't there (a transitive miss).
        try fakeMachO(dylibs: [("@rpath/libgrpc.dylib", 0xc)], rpaths: ["@loader_path"])
            .write(to: frameworks.appendingPathComponent("libcore.dylib"))
        let exe = macos.appendingPathComponent("Fake")
        try fakeMachO(dylibs: [("@rpath/libcore.dylib", 0xc), ("@rpath/libnope.dylib", 0xc),
                               ("@rpath/liboptional.dylib", 0x8000_0018), ("/usr/lib/libSystem.B.dylib", 0xc)],
                      rpaths: ["@executable_path/../Frameworks"]).write(to: exe)

        let report = try #require(DependencyScanner.scan(executable: exe.path, bundlePath: app.path, preferredArch: nil))
        func dep(_ name: String) -> Dependency? { report.libraries.first { $0.installName.hasSuffix(name) } }

        #expect(report.rpaths == ["@executable_path/../Frameworks"])
        #expect(dep("libcore.dylib")?.kind == .bundled)
        #expect(dep("libcore.dylib")?.depth == 1)
        #expect(dep("libnope.dylib")?.kind == .missing)
        #expect(dep("liboptional.dylib")?.kind == .missingWeak)
        #expect(dep("libSystem.B.dylib")?.kind == .system)
        let grpc = try #require(dep("libgrpc.dylib"))
        #expect(grpc.kind == .missing)
        #expect(grpc.depth == 2)
        #expect(grpc.requiredBy?.hasSuffix("libcore.dylib") == true)
        #expect(report.missing.count == 2)
    }

    @Test func pathSubstitution() {
        let c = DependencyScanner.candidates(for: "@rpath/A.framework/A", executableDir: "/App.app/Contents/MacOS",
                                             loaderDir: "/x", rpaths: ["/one", "/two"])
        #expect(c == ["/one/A.framework/A", "/two/A.framework/A"])
        let e = DependencyScanner.expand(["@executable_path/../Frameworks", "@loader_path/lib"],
                                         executableDir: "/App.app/Contents/MacOS", loaderDir: "/opt/x")
        #expect(e == ["/App.app/Contents/Frameworks", "/opt/x/lib"])
    }
}

@Suite struct InstallSourceTests {
    @Test func parsesPkgutilBlocks() {
        let text = """
        volume: /
        path: Applications/zoom.us.app/Contents/MacOS/zoom.us

        pkgid: us.zoom.pkg.videomeeting
        pkg-version: 6.2.5.41870
        install-time: 1729500000
        uid: 0
        volume: /
        path: Applications/zoom.us.app/Contents/MacOS/zoom.us

        pkgid: us.zoom.pkg.extra
        pkg-version: 1.0
        install-time: 1729600000
        """
        let r = InstallSource.parsePkgutil(text)
        #expect(r.map(\.identifier) == ["us.zoom.pkg.videomeeting", "us.zoom.pkg.extra"])
        #expect(r.first?.version == "6.2.5.41870")
        #expect(r.first?.installDate == Date(timeIntervalSince1970: 1_729_500_000))
    }

    @Test func receiptPrefixes() {
        #expect(InstallSource.relativePath("/Applications/Druva inSync.app", prefix: "Applications") == "Druva inSync.app")
        #expect(InstallSource.relativePath("/Library/Application Support/com.haivision.helper/Haivision Helper.app",
                                           prefix: "Library/Application Support/com.haivision.helper/") == "Haivision Helper.app")
        #expect(InstallSource.relativePath("/usr/local/bin/tool", prefix: "/") == "usr/local/bin/tool")
        #expect(InstallSource.relativePath("/Applications/X.app", prefix: "Library") == nil)
    }

    @Test func parsesQuarantine() {
        let q = InstallSource.parseQuarantine("0083;6720f1a2;Safari;F1A2B3C4-0000-0000-0000-000000000000")
        #expect(q.agent == "Safari")
        #expect(q.date == Date(timeIntervalSince1970: TimeInterval(0x6720f1a2)))
        #expect(q.userApproved == false)
        #expect(InstallSource.parseQuarantine("00c3;6720f1a2;Google Chrome;").userApproved)
        #expect(InstallSource.parseQuarantine("0081;6720f1a2;;").agent == nil)
    }

    @Test func homebrewFormulaFromCellarPath() {
        let f = Homebrew.formula(forPath: "/opt/homebrew/Cellar/nginx/1.27.2/bin/nginx")
        #expect(f?.name == "nginx")
        #expect(f?.version == "1.27.2")
        #expect(f?.kind == .formula)
        #expect(Homebrew.formula(forPath: "/usr/local/Cellar/python@3.12/3.12.6/Frameworks/Python")?.name == "python@3.12")
        #expect(Homebrew.formula(forPath: "/Applications/Foo.app/Contents/MacOS/Foo") == nil)
    }

    @Test func outermostApp() {
        #expect(InstallSource.outermostApp(containing: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app") == "/Applications/Slack.app")
        #expect(InstallSource.outermostApp(containing: "/Applications/Slack.app") == "/Applications/Slack.app")
    }

    @Test func systemBinaryIsPartOfMacOS() throws {
        let p = try Profiler.profile(path: "/bin/ls", options: .init(cpuInterval: 0, includeOpenFiles: false))
        #expect(p.install.kind == .system)
        #expect(p.process == nil)
        #expect(p.dependencies?.missing.isEmpty == true)
        #expect(p.signature.identifier == "com.apple.ls")
    }
}

@Suite struct ParserTests {
    @Test func lsofFields() {
        let text = """
        p912
        fcwd
        tDIR
        n/
        f1
        aw
        tREG
        n/opt/homebrew/var/log/nginx/access.log
        f2
        tCHR
        n/dev/null
        f6
        tIPv4
        PTCP
        n*:8080
        TST=LISTEN
        TQR=0
        f7
        tIPv4
        PTCP
        n127.0.0.1:8080->127.0.0.1:61022
        TST=ESTABLISHED
        f8
        tIPv6
        PUDP
        n*:5353
        """
        let (files, sockets) = OpenFiles.parse(text)
        #expect(files.map(\.fd) == ["cwd", "1", "2"])
        #expect(files[1].path == "/opt/homebrew/var/log/nginx/access.log")
        #expect(files[1].isWritten)
        #expect(!files[0].isWritten)
        #expect(sockets.count == 3)
        #expect(sockets[0].isListening)
        #expect(sockets[1].remote == "127.0.0.1:61022")
        #expect(sockets[1].state == "ESTABLISHED")
        #expect(sockets[2].proto == "UDP" && sockets[2].isListening)
    }

    @Test func lsofTagsSocketsWithTheirProcess() {
        // One lsof call for an app's main process and a helper (`lsof -a -i -p 100,200`).
        let text = """
        p100
        f12
        tIPv4
        PTCP
        n10.0.0.5:52000->1.2.3.4:443
        TST=ESTABLISHED
        p200
        f12
        tIPv4
        PTCP
        n10.0.0.5:52000->1.2.3.4:443
        TST=ESTABLISHED
        f13
        tIPv6
        PTCP
        n[::1]:8080
        TST=LISTEN
        """
        let sockets = OpenFiles.parse(text).sockets
        #expect(sockets.map(\.pid) == [100, 200, 200])
        #expect(sockets[2].isListening)
        // Same fd and addresses in two processes must still be distinct table rows.
        #expect(Set(sockets.map(\.id)).count == 3)
    }

    @Test func identicalSocketsFoldInText() {
        func udp(_ fd: String, pid: Int32) -> NetworkSocket {
            NetworkSocket(fd: fd, family: "IPv4", proto: "UDP", local: "*:5353", remote: nil, state: nil, pid: pid)
        }
        let tcp = NetworkSocket(fd: "9", family: "IPv4", proto: "TCP", local: "10.0.0.5:5000", remote: "1.2.3.4:443",
                                state: "ESTABLISHED", pid: 1)
        let g = ProfileRenderer.grouped([tcp, udp("3", pid: 1), udp("4", pid: 1), udp("5", pid: 2)])
        #expect(g.map(\.1) == [2, 1, 1]) // two identical sockets in PID 1 fold; PID 2's stays separate; listening first
        #expect(g.last?.0.proto == "TCP")
    }

    @Test func helperDiscoveryFindsOwnAppOnly() {
        // This test binary isn't inside an .app, and no process lives under a made-up app path.
        #expect(AppNetwork.helperPIDs(appPath: "/Applications/NoSuchApp-\(UUID().uuidString).app", excluding: getpid()).isEmpty)
        #expect(AppNetwork.sockets(pids: []).isEmpty)
    }

    @Test func launchctlPrint() {
        let text = "gui/501/homebrew.mxcl.nginx = {\n\tactive count = 1\n\tpath = /Users/a/Library/LaunchAgents/homebrew.mxcl.nginx.plist\n\tstate = running\n\n\tprogram = /opt/homebrew/opt/nginx/bin/nginx\n\tstdout path = /opt/homebrew/var/log/nginx.log\n\tpid = 912\n\tlast exit code = (never exited)\n\tenvironment = {\n\t\tstate = nested\n\t}\n}"
        let f = Launchd.parsePrint(text)
        #expect(f["state"] == "running")
        #expect(f["pid"] == "912")
        #expect(f["stdout path"] == "/opt/homebrew/var/log/nginx.log")
        #expect(f["last exit code"] == "(never exited)")
    }

    @Test func logHeuristic() {
        #expect(FileLinks.looksLikeLog("/Users/a/Library/Logs/Claude/main.log"))
        #expect(FileLinks.looksLikeLog("/var/log/system.log"))
        #expect(FileLinks.looksLikeLog("/Library/Logs/Acme/agent.err"))
        #expect(!FileLinks.looksLikeLog("/Users/a/Library/Application Support/X/Local Storage/leveldb/000028.log"))
        #expect(!FileLinks.looksLikeLog("/Applications/X.app/Contents/Resources/app.asar"))
        #expect(!FileLinks.looksLikeLog("/Users/a/Library/Application Support/Logs/sc-tfw/SkypeRT/ecs.conf"))
        #expect(FileLinks.looksLikeLog("/Users/a/Library/Logs/App/TeamsSwitcher.log_2026-10-27_09-14-56.log"))
        #expect(FileLinks.looksLikeLog("/var/log/install.log.0"))
    }
}

@Suite struct LiveProfileTests {
    @Test func profilesThisProcess() throws {
        let p = try Profiler.profile(pid: getpid(), options: .init(cpuInterval: 0.1))
        #expect(p.process?.pid == getpid())
        #expect(p.executable == ProcessSampler().sample(pids: [getpid()]).first?.executablePath)
        #expect(p.dependencies != nil)
        #expect(p.arguments?.isEmpty == false)
        #expect(p.links.contains { $0.kind == .executable })
    }

    @Test func missingPID() {
        #expect(throws: ProfileError.self) { try Profiler.profile(pid: 999_999) }
    }
}

@Suite struct HealthCheckTests {
    @Test func systemBinaryChecks() throws {
        let p = try Profiler.profile(path: "/bin/ls", options: .init(cpuInterval: 0, includeOpenFiles: false))
        let checks = BuiltInChecks.evaluate(p)
        let ids = Set(checks.map(\.id))
        #expect(ids.isSuperset(of: ["signature", "libraries", "location", "crashes", "install-source"]))
        // Not applicable to Apple platform binaries (inside some sandboxes trust checks fail and the signer reads as other).
        if p.signature.signer == .apple { #expect(!ids.contains("hardened")) }
        #expect(!ids.contains("architecture")) // not running
        #expect(checks.first { $0.id == "libraries" }?.status == .pass)
        #expect(checks.first { $0.id == "location" }?.status == .pass)
        #expect(checks.first { $0.id == "install-source" }?.status == .info)
    }

    @Test func worstStatusWins() {
        let r = [CheckResult(id: "a", title: "", status: .pass, detail: ""),
                 CheckResult(id: "b", title: "", status: .warn, detail: ""),
                 CheckResult(id: "c", title: "", status: .info, detail: "")]
        #expect(BuiltInChecks.worst(r) == .warn)
        #expect(BuiltInChecks.worst([]) == .pass)
    }
}
