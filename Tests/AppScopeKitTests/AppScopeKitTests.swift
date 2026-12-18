import Foundation
import Testing
@testable import AppScopeKit

private func proc(_ pid: Int32, ppid: Int32 = 1, name: String, user: String = "alice",
                  path: String? = nil, cpu: Double? = nil, mem: UInt64? = nil,
                  bundleID: String? = nil) -> ProcessSnapshot {
    ProcessSnapshot(pid: pid, ppid: ppid, uid: 501, user: user, name: name,
                    executablePath: path,
                    bundle: bundleID.map { BundleInfo(path: "/Applications/X.app", identifier: $0) },
                    cpuPercent: cpu, residentBytes: mem)
}

@Suite struct FormatTests {
    @Test func bytes() {
        #expect(Format.bytes(nil) == "-")
        #expect(Format.bytes(512) == "512B")
        #expect(Format.bytes(2048) == "2K")
        #expect(Format.bytes(18 * 1 << 20) == "18M")
        #expect(Format.bytes(UInt64(1.25 * Double(1 << 30))) == "1.2G")
    }

    @Test func duration() {
        #expect(Format.duration(45) == "45s")
        #expect(Format.duration(12 * 60) == "12m")
        #expect(Format.duration(2 * 3600 + 14 * 60) == "2h14m")
        #expect(Format.duration(3 * 86400 + 4 * 3600) == "3d04h")
        #expect(Format.duration(nil) == "-")
    }

    @Test func truncateMiddle() {
        #expect(Format.truncateMiddle("short", to: 10) == "short")
        let t = Format.truncateMiddle("/Applications/zoom.us.app/Contents/MacOS/zoom.us", to: 20)
        #expect(t.count == 20)
        #expect(t.hasPrefix("/Applicat"))
        #expect(t.hasSuffix("zoom.us"))
    }

    @Test func tableFitsWidth() {
        var table = TextTable(columns: [.init("PID", align: .right), .init("PATH", flexible: true)])
        table.add(["1", String(repeating: "x", count: 200)])
        for line in table.render(maxWidth: 40) { #expect(line.count <= 40) }
    }
}

@Suite struct QueryTests {
    let procs = [
        proc(10, name: "zoom.us", path: "/Applications/zoom.us.app/Contents/MacOS/zoom.us", cpu: 6, mem: 400, bundleID: "us.zoom.xos"),
        proc(20, name: "nginx", user: "_www", path: "/opt/homebrew/bin/nginx", cpu: 0.3, mem: 18),
        proc(30, name: "kernel_task", user: "root", cpu: nil, mem: nil),
        proc(40, name: "Claude", cpu: 12, mem: 300, bundleID: "com.anthropic.claudefordesktop"),
    ]

    @Test func filterMatchesNamePathBundleUserAndPID() {
        #expect(ProcessQuery(text: "ZOOM").apply(procs).map(\.pid) == [10])
        #expect(ProcessQuery(text: "homebrew").apply(procs).map(\.pid) == [20])
        #expect(ProcessQuery(text: "anthropic").apply(procs).map(\.pid) == [40])
        #expect(ProcessQuery(text: "_www").apply(procs).map(\.pid) == [20])
        #expect(ProcessQuery(text: "30").apply(procs).map(\.pid) == [30])
        #expect(ProcessQuery(user: "root").apply(procs).map(\.pid) == [30])
    }

    @Test func cpuSortsDescendingWithUnknownLast() {
        #expect(ProcessQuery(sort: .cpu).apply(procs).map(\.pid) == [40, 10, 20, 30])
    }

    @Test func nameSortsAscendingAndHonorsOverride() {
        #expect(ProcessQuery(sort: .name).apply(procs).map(\.name) == ["Claude", "kernel_task", "nginx", "zoom.us"])
        #expect(ProcessQuery(sort: .pid, descending: true).apply(procs).map(\.pid) == [40, 30, 20, 10])
    }

    @Test func limit() {
        #expect(ProcessQuery(sort: .mem, limit: 2).apply(procs).map(\.pid) == [10, 40])
    }
}

@Suite struct TreeTests {
    let procs = [
        proc(1, ppid: 0, name: "launchd"),
        proc(100, ppid: 1, name: "Terminal"),
        proc(200, ppid: 100, name: "zsh"),
        proc(300, ppid: 200, name: "python3"),
        proc(101, ppid: 1, name: "Finder"),
    ]

    @Test func fullTreePrefixes() {
        let rows = ProcessTree.rows(from: procs, query: ProcessQuery(sort: .pid))
        #expect(rows.map { $0.prefix + $0.process.name } == [
            "launchd",
            "├─ Terminal",
            "│  └─ zsh",
            "│     └─ python3",
            "└─ Finder",
        ])
    }

    @Test func filterKeepsAncestors() {
        let rows = ProcessTree.rows(from: procs, query: ProcessQuery(text: "python"))
        #expect(rows.map(\.process.name) == ["launchd", "Terminal", "zsh", "python3"])
        #expect(rows.map(\.isMatch) == [false, false, false, true])
    }
}

@Suite struct BundleTests {
    @Test func innermostBundleWins() {
        let helper = "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper"
        #expect(BundleResolver.bundlePath(forExecutable: helper) == "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app")
        #expect(BundleResolver.bundlePath(forExecutable: "/opt/homebrew/bin/nginx") == nil)
        #expect(BundleResolver.bundlePath(forExecutable: "/System/Library/Foo.xpc/Contents/MacOS/Foo") == "/System/Library/Foo.xpc")
    }

    @Test func readsInfoPlist() throws {
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let root = tmp.appendingPathComponent("ps-\(UUID().uuidString)/Demo.app")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.demo", "CFBundleName": "Demo",
                                    "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let info = BundleResolver().resolve(executablePath: root.path + "/Contents/MacOS/Demo")
        #expect(info?.identifier == "com.example.demo")
        #expect(info?.version == "1.2.3")
        #expect(info?.build == "45")
        #expect(info?.name == "Demo")
    }
}

@Suite struct NameTests {
    @Test func prefersUntruncatedFileName() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper (Aperitif).app/Contents/MacOS/Google Chrome Helper (Aperitif)"
        #expect(ProcessSampler.displayName(procName: "Google Chrome Helper (Aperitif", path: path, comm: "Google Chrome He") == "Google Chrome Helper (Aperitif)")
        // A process that renamed itself keeps its own name.
        #expect(ProcessSampler.displayName(procName: "AdobeReader", path: "/x/Adobe Acrobat Reader Helper", comm: "AdobeReader") == "AdobeReader")
        #expect(ProcessSampler.displayName(procName: nil, path: nil, comm: "kernel_task") == "kernel_task")
    }
}

@Suite struct LiveSystemTests {
    @Test func listsLaunchdAndOurselves() throws {
        let procs = ProcessSampler.snapshot(interval: 0.2)
        #expect(procs.count > 10)

        let launchd = try #require(procs.first { $0.pid == 1 })
        #expect(launchd.name == "launchd")
        #expect(launchd.user == "root")
        #expect(launchd.executablePath == "/sbin/launchd")

        let me = try #require(procs.first { $0.pid == getpid() })
        #expect(me.ppid == getppid())
        #expect(me.uid == getuid())
        #expect(me.isRestricted == false)
        #expect(me.cpuPercent != nil)
        #expect((me.memoryBytes ?? 0) > 0)
        #expect((me.threadCount ?? 0) >= 1)
        #expect(me.startTime.map { $0 < Date() } == true)
    }

    @Test func secondSampleReportsCPUForBusyProcess() {
        let sampler = ProcessSampler()
        sampler.prime()
        let deadline = Date().addingTimeInterval(0.3)
        var x = 0.0
        while Date() < deadline { x += sin(x) } // burn CPU on this thread
        let me = sampler.sample().first { $0.pid == getpid() }
        #expect((me?.cpuPercent ?? 0) > 20, "busy loop should register CPU (x=\(x))")
    }
}
