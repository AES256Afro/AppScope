import Testing
@testable import AppScopeKit

@Suite struct AppGroupsTests {
    let app = "/Applications/Harbor.app"

    func proc(_ pid: Int32, _ ppid: Int32, _ name: String, _ exe: String, bundle: String? = nil, cpu: Double? = nil) -> ProcessSnapshot {
        ProcessSnapshot(pid: pid, ppid: ppid, uid: 501, user: "u", name: name, executablePath: exe,
                        bundle: bundle.map { BundleInfo(path: $0) }, cpuPercent: cpu)
    }

    var electron: [ProcessSnapshot] {
        let fw = app + "/Contents/Frameworks"
        return [
            proc(100, 1, "Harbor", app + "/Contents/MacOS/Harbor", bundle: app, cpu: 5),
            proc(101, 1, "chrome_crashpad_handler", fw + "/Electron Framework.framework/Helpers/chrome_crashpad_handler", bundle: app),
            proc(102, 100, "Harbor Helper (GPU)", fw + "/Harbor Helper (GPU).app/Contents/MacOS/Harbor Helper (GPU)", bundle: fw + "/Harbor Helper (GPU).app", cpu: 2),
            proc(103, 100, "Harbor Helper (Renderer)", fw + "/Harbor Helper (Renderer).app/Contents/MacOS/Harbor Helper (Renderer)", bundle: fw + "/Harbor Helper (Renderer).app", cpu: 1),
            proc(104, 100, "Harbor Helper", fw + "/Harbor Helper.app/Contents/MacOS/Harbor Helper", bundle: fw + "/Harbor Helper.app"),
            proc(105, 100, "Harbor Helper", fw + "/Harbor Helper.app/Contents/MacOS/Harbor Helper", bundle: fw + "/Harbor Helper.app"),
            proc(106, 1, "HarborSync", app + "/Contents/Library/LoginItems/HarborSync.app/Contents/MacOS/HarborSync"),
            proc(107, 1, "com.harbor.indexer", app + "/Contents/XPCServices/com.harbor.indexer.xpc/Contents/MacOS/com.harbor.indexer"),
            proc(108, 100, "zsh", "/bin/zsh"),
            proc(109, 108, "node", "/usr/local/bin/node"),
            proc(200, 1, "Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", bundle: "/System/Library/CoreServices/Finder.app"),
            proc(300, 1, "launchd-child", "/usr/sbin/cfprefsd"),
        ]
    }

    let args: (Int32) -> [String]? = { pid in
        switch pid {
        case 104: return ["Harbor Helper", "--type=utility", "--utility-sub-type=network.mojom.NetworkService"]
        case 105: return ["Harbor Helper", "--type=utility", "--utility-sub-type=audio.mojom.AudioService"]
        default: return nil
        }
    }

    @Test func electronAppIsOneGroupWithRoles() throws {
        let groups = AppGroups.group(electron, arguments: args)
        let g = try #require(groups.first { $0.key == app })
        #expect(g.root?.pid == 100)
        #expect(g.name == "Harbor")
        let role = Dictionary(uniqueKeysWithValues: g.members.map { ($0.process.pid, $0.role) })
        #expect(role[101] == .crashReporter)
        #expect(role[102] == .gpu)
        #expect(role[103] == .renderer)
        #expect(role[104] == .network)
        #expect(role[105] == .audio)
        #expect(role[106] == .loginItem)
        #expect(role[107] == .xpcService)
        #expect(role[108] == .child)
        #expect(role[109] == .child)
        #expect(g.cpuPercent == 8)
        // Apps with processes under them come first.
        #expect(groups.first?.key == app)
    }

    @Test func launchdChildrenStayApart() {
        let groups = AppGroups.group(electron, arguments: args)
        #expect(groups.contains { $0.key == "/usr/sbin/cfprefsd" && $0.members.isEmpty })
        #expect(groups.contains { $0.name == "Finder" && $0.members.isEmpty })
    }

    @Test func helpersWithoutTheAppHaveNoRoot() throws {
        let only = electron.filter { $0.pid == 106 || $0.pid == 107 }
        let g = try #require(AppGroups.group(only, arguments: args).first { $0.key == app })
        #expect(g.root == nil)
        #expect(g.members.count == 2)
    }

    @Test func sameExecutableTwiceIsAnotherInstance() throws {
        let exe = "/usr/libexec/worker"
        let g = try #require(AppGroups.group([proc(10, 1, "worker", exe), proc(11, 1, "worker", exe)], arguments: { _ in nil }).first)
        #expect(g.root?.pid == 10)
        #expect(g.members.map(\.role) == [.instance])
    }

    @Test func outerAppOfNestedHelper() {
        let p = proc(1, 1, "x", "/Applications/A.app/Contents/Frameworks/A Helper.app/Contents/MacOS/A Helper")
        #expect(AppGroups.outerApp(of: p) == "/Applications/A.app")
        #expect(AppGroups.outerApp(of: proc(2, 1, "y", "/bin/zsh")) == nil)
    }

    @Test func chromiumTypes() {
        #expect(AppGroups.chromiumRole(["x", "--type=renderer"]) == .renderer)
        #expect(AppGroups.chromiumRole(["x", "--type=gpu-process"]) == .gpu)
        #expect(AppGroups.chromiumRole(["x", "--type=utility", "--utility-sub-type=storage.mojom.StorageService"]) == .utility)
        #expect(AppGroups.chromiumRole(["x"]) == nil)
    }

    @Test func everyRoleExplainsItself() {
        for r in Role.allCases {
            #expect(r.meaning.count > 20)
            #expect(!r.meaning.contains("\u{2014}") && !r.meaning.contains("\u{2013}"))
        }
    }
}
