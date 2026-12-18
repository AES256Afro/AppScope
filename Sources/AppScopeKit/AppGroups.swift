import Foundation

/// Running processes grouped by the app they belong to: the app's own process as the root, its
/// helpers under it with what each one is for. Electron and Chromium apps run 5 to 30 processes
/// with near-identical names; grouping shows which one is the app (the one Export Configuration
/// works on) and what the rest do.
public struct AppGroup: Sendable, Identifiable, Equatable {
    /// The outermost .app bundle, or the executable path for a process outside any app.
    public var key: String
    public var name: String
    /// The app's own process: its executable is the outer bundle's main executable.
    /// nil when only helpers are running (the app quit and left an agent, say).
    public var root: ProcessSnapshot?
    public var members: [Member]
    public var id: String { key }

    public struct Member: Sendable, Equatable {
        public var process: ProcessSnapshot
        public var role: Role
    }

    /// Processes in the group, the root first.
    public var all: [ProcessSnapshot] { (root.map { [$0] } ?? []) + members.map(\.process) }
    public var cpuPercent: Double? {
        let v = all.compactMap(\.cpuPercent)
        return v.isEmpty ? nil : v.reduce(0, +)
    }
    public var memoryBytes: UInt64? {
        let v = all.compactMap(\.memoryBytes)
        return v.isEmpty ? nil : v.reduce(0, +)
    }
    /// Members per role, in Role order, for the diagram.
    public var roleCounts: [(role: Role, count: Int)] {
        Role.allCases.compactMap { r in
            let n = members.filter { $0.role == r }.count
            return n > 0 ? (r, n) : nil
        }
    }

    public static func == (a: AppGroup, b: AppGroup) -> Bool {
        a.key == b.key && a.root == b.root && a.members == b.members
    }
}

public enum Role: String, Sendable, CaseIterable, Codable {
    case renderer = "Renderer"
    case gpu = "GPU"
    case network = "Network"
    case audio = "Audio"
    case utility = "Utility"
    case plugin = "Plugin"
    case crashReporter = "Crash reporter"
    case xpcService = "XPC service"
    case loginItem = "Login item"
    case appExtension = "Extension"
    case helperTool = "Helper tool"
    case helper = "Helper"
    case instance = "Another instance"
    case child = "Child process"

    /// One line on what this kind of process does, for tooltips and the diagram.
    public var meaning: String {
        switch self {
        case .renderer: return "Draws one window or web view; Chromium runs one per page so a crash takes down only that page"
        case .gpu: return "Talks to the graphics card for every window of the app"
        case .network: return "Makes the app's network connections (its sockets show here, not in the app)"
        case .audio: return "Plays and records sound"
        case .utility: return "Background work Chromium moves out of the app: storage, decoding, spell check"
        case .plugin: return "Runs plugins or extensions apart from the app"
        case .crashReporter: return "Waits to write a crash report if another process of the app crashes"
        case .xpcService: return "A small service inside the app that macOS starts on demand (.xpc)"
        case .loginItem: return "Starts at login, often a menu bar agent or updater (Contents/Library/LoginItems)"
        case .appExtension: return "An app extension macOS loads: share, Finder sync, widget (.appex)"
        case .helperTool: return "A tool inside the app bundle (Contents/Helpers, LaunchServices)"
        case .helper: return "A helper app inside the bundle"
        case .instance: return "Another copy of the same program running"
        case .child: return "Started by the app, from outside its bundle (a shell, node, git)"
        }
    }
}

public enum AppGroups {
    /// Groups every process. Apps with more than one process come first (then the rest by name),
    /// so a sort by CPU or memory inside the list does not break a group apart.
    /// `arguments` is asked only for helpers whose bundle and name don't tell their role.
    public static func group(_ all: [ProcessSnapshot], arguments: ((Int32) -> [String]?)? = nil) -> [AppGroup] {
        let arguments = arguments ?? processArguments
        let byPID = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var keyOf: [Int32: String] = [:]
        for p in all { if let k = outerApp(of: p) { keyOf[p.pid] = k } }

        // A process outside any bundle joins the app that started it (node or a shell under an
        // Electron app), but not launchd's children, which would put everything in one group.
        func inherited(_ p: ProcessSnapshot) -> String? {
            var cur = p.ppid
            var hops = 0
            while cur > 1, hops < 8, let parent = byPID[cur] {
                if let k = keyOf[parent.pid] { return k }
                cur = parent.ppid
                hops += 1
            }
            return nil
        }

        var buckets: [String: [ProcessSnapshot]] = [:]
        var inheritedPIDs: Set<Int32> = []
        for p in all {
            if let k = keyOf[p.pid] { buckets[k, default: []].append(p) }
            else if let k = inherited(p) { buckets[k, default: []].append(p); inheritedPIDs.insert(p.pid) }
            else { buckets[p.executablePath ?? "pid:\(p.pid)", default: []].append(p) }
        }

        var groups: [AppGroup] = []
        for (key, procs) in buckets {
            let isApp = key.hasSuffix(".app")
            // The app's own executable sits in Contents/MacOS; tools such as crashpad or a
            // Contents/Helpers binary share the bundle but are not the app.
            let main = key + "/Contents/MacOS/"
            let rootCandidates = procs.filter { p in
                guard isApp else { return true }
                guard let exe = p.executablePath else { return p.bundle?.path == key }
                return exe.hasPrefix(main) && !exe.dropFirst(main.count).contains("/")
            }.sorted { a, b in
                // Prefer the executable named like the app (Contents/MacOS/Claude for Claude.app).
                let an = a.executablePath.map { ($0 as NSString).lastPathComponent } == ((key as NSString).lastPathComponent as NSString).deletingPathExtension
                let bn = b.executablePath.map { ($0 as NSString).lastPathComponent } == ((key as NSString).lastPathComponent as NSString).deletingPathExtension
                return an != bn ? an : a.pid < b.pid
            }
            let root = rootCandidates.first
            let members = procs.filter { $0.pid != root?.pid }.sorted { $0.pid < $1.pid }.map { p -> AppGroup.Member in
                let r: Role
                if inheritedPIDs.contains(p.pid) { r = .child }
                else if p.executablePath != nil, p.executablePath == root?.executablePath { r = .instance }
                else { r = role(of: p, appPath: key, arguments: arguments) }
                return AppGroup.Member(process: p, role: r)
            }
            let name = isApp ? ((key as NSString).lastPathComponent as NSString).deletingPathExtension : (root?.name ?? procs[0].name)
            groups.append(AppGroup(key: key, name: name, root: root, members: members))
        }
        return groups.sorted { a, b in
            let am = !a.members.isEmpty, bm = !b.members.isEmpty
            if am != bm { return am }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// argv of a process (your own processes; all of them as root).
    public static func processArguments(_ pid: Int32) -> [String]? { LibProc.arguments(pid: pid) }

    /// The outermost `.app` in the process's executable or bundle path:
    /// `/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/…` → `/Applications/Claude.app`.
    public static func outerApp(of p: ProcessSnapshot) -> String? {
        guard let path = p.executablePath ?? p.bundle?.path else { return nil }
        var built = ""
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            built += "/" + part
            if part.hasSuffix(".app") { return built }
        }
        return nil
    }

    /// What a process inside an app's bundle is for, from where it sits in the bundle, Chromium's
    /// `--type=` argument, and the "(Renderer)" style suffix Electron gives helper names.
    public static func role(of p: ProcessSnapshot, appPath: String, arguments: (Int32) -> [String]?) -> Role {
        let path = p.executablePath ?? p.bundle?.path ?? ""
        let inner = path.hasPrefix(appPath) ? String(path.dropFirst(appPath.count)) : path
        if inner.contains(".xpc/") { return .xpcService }
        if inner.contains(".appex/") { return .appExtension }
        if inner.contains("/Library/LoginItems/") { return .loginItem }
        if inner.contains("chrome_crashpad_handler") || inner.lowercased().contains("crashpad") { return .crashReporter }
        let name = p.bundle?.name ?? p.name
        if let r = suffixRole(name) { return r }
        if let args = arguments(p.pid), let r = chromiumRole(args) { return r }
        if inner.contains("/Contents/Helpers/") || inner.contains("/Library/LaunchServices/") { return .helperTool }
        return .helper
    }

    static func suffixRole(_ name: String) -> Role? {
        guard let open = name.lastIndex(of: "("), name.hasSuffix(")") else { return nil }
        switch name[name.index(after: open)..<name.index(before: name.endIndex)].lowercased() {
        case "renderer": return .renderer
        case "gpu": return .gpu
        case "plugin": return .plugin
        case "alerts": return .helper
        default: return nil
        }
    }

    public static func chromiumRole(_ args: [String]) -> Role? {
        guard let type = args.first(where: { $0.hasPrefix("--type=") })?.dropFirst("--type=".count) else { return nil }
        switch type {
        case "renderer": return .renderer
        case "gpu-process": return .gpu
        case "crashpad-handler": return .crashReporter
        case "ppapi", "ppapi-broker": return .plugin
        case "utility":
            let sub = args.first { $0.hasPrefix("--utility-sub-type=") } ?? ""
            if sub.contains("network") { return .network }
            if sub.contains("audio") { return .audio }
            return .utility
        default: return .utility
        }
    }
}
