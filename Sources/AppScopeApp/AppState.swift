import AppKit
import AppScopeKit
import Combine
import SwiftUI

/// A process-list row with non-optional sort keys (SwiftUI's Table sorts by key path).
/// Equality covers only what the list shows, so a refresh where nothing visible changed
/// leaves the Table alone (diffing and re-laying out ~750 rows every 2 s is the app's main
/// idle cost).
struct ProcessRow: Identifiable, Hashable {
    let snapshot: ProcessSnapshot
    /// CPU % at the one decimal the list shows (-1 when restricted). Sorting on the raw value
    /// reshuffled hundreds of idle "0.0" rows on every refresh.
    let cpu: Double
    let memoryText: String
    /// What this process is for inside its app (nil for an app's own process or a lone process).
    let role: Role?
    /// The app's own process with helpers running: the one Export Configuration works on.
    let isAppRoot: Bool

    init(_ snapshot: ProcessSnapshot, role: Role? = nil, isAppRoot: Bool = false) {
        self.snapshot = snapshot
        cpu = snapshot.cpuPercent.map { ($0 * 10).rounded() / 10 } ?? -1
        memoryText = Format.bytes(snapshot.memoryBytes)
        self.role = role
        self.isAppRoot = isAppRoot
    }

    var id: Int32 { snapshot.pid }
    var name: String { snapshot.name }
    var pid: Int32 { snapshot.pid }
    var memory: UInt64 { snapshot.memoryBytes ?? 0 }
    var user: String { snapshot.user }

    static func == (a: ProcessRow, b: ProcessRow) -> Bool {
        a.pid == b.pid && a.cpu == b.cpu && a.memoryText == b.memoryText && a.name == b.name
            && a.user == b.user && a.snapshot.executablePath == b.snapshot.executablePath
            && a.snapshot.bundle?.path == b.snapshot.bundle?.path
            && a.snapshot.isRestricted == b.snapshot.isRestricted
            && a.snapshot.isTranslated == b.snapshot.isTranslated
            && a.role == b.role && a.isAppRoot == b.isAppRoot
    }

    func hash(into hasher: inout Hasher) { hasher.combine(pid) }
}

/// A row of the list grouped by app: an app (or lone process), or one of an app's processes
/// shown under it. Flat rather than an outline Table, which needs macOS 14 for selection.
struct GroupRow: Identifiable, Hashable {
    /// The process's PID; for an app whose own process isn't running, a negative number
    /// that selects nothing.
    let id: Int32
    let row: ProcessRow
    /// AppGroup.key, for expanding and collapsing.
    let groupKey: String
    /// Processes under this app row (0 on member rows).
    let memberCount: Int
    let isMember: Bool
    let isLastMember: Bool
    let isExpanded: Bool
    /// The whole group's CPU on an app row, the process's own on a member row.
    let cpu: Double
    /// For an app whose own process isn't running, its lowest running PID, so it sorts among
    /// the rest instead of first.
    var sortPID: Int32? = nil
    var name: String { row.name }
    var pid: Int32 { sortPID ?? id }
    var memory: UInt64 { row.memory }
}

/// The list's data, published apart from `AppState` so the 2-second refresh re-renders only
/// the list, not the whole window, toolbar and menus (which all observe `AppState`).
@MainActor
final class ProcessListModel: ObservableObject {
    @Published fileprivate(set) var rows: [ProcessRow] = []
    @Published fileprivate(set) var totalCount = 0
    @Published fileprivate(set) var restrictedCount = 0
    @Published fileprivate(set) var groups: [GroupRow] = []
}

@MainActor
final class AppState: ObservableObject {
    let list = ProcessListModel()
    /// Diagnostics (and screenshots): `-AppScopeFilter <text>` starts with the list filtered.
    @Published var filter = UserDefaults.standard.string(forKey: "AppScopeFilter") ?? ""
    @Published var onlyMine = false
    @Published var listSort = ListSort(rawValue: UserDefaults.standard.string(forKey: "AppScopeSort") ?? "") ?? .cpu
    @Published var sortAscending = UserDefaults.standard.object(forKey: "AppScopeSortAscending") as? Bool ?? false
    /// Rows stay where they are; values still update. New processes go at the bottom.
    @Published var keepRowsInPlace = false
    /// Rows also stay put while the pointer is over the list, so a row doesn't move out from
    /// under a click. On unless turned off.
    @Published var holdWhilePointing = UserDefaults.standard.object(forKey: "AppScopeHoldWhilePointing") as? Bool ?? true
    @Published var pointerInList = false
    /// Diagnostics: `-AppScopeGroupByApp YES` starts grouped.
    @Published var groupByApp = UserDefaults.standard.bool(forKey: "AppScopeGroupByApp")
    /// Apps open in the grouped list, by AppGroup.key. All open while the filter has text.
    private var expandedApps: Set<String> = []
    /// The group each running process belongs to, by PID (root and members).
    @Published private(set) var groupOf: [Int32: AppGroup] = [:]
    @Published var selection: Int32?
    @Published private(set) var detail: DetailModel?
    @Published var toast: Toast?
    @Published var busy: String?
    @Published var showingAllChecks = false
    @Published var showingDeploy = false
    /// The file Install & Monitor is working on.
    @Published var installRequest: InstallRequest?
    /// Worst check result for processes inspected this session (the list's dots).
    @Published var health: [Int32: CheckResult.Status] = [:]

    private let sampler = ProcessSampler()
    private let queue = DispatchQueue(label: "appscope.sampler")
    private var timer: Timer?
    private var all: [ProcessSnapshot] = []
    private var groups: [AppGroup] = []
    private let grouper = Grouper()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        queue.async { [sampler] in sampler.prime() }
        refresh()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Re-filter immediately when the filter or sort changes.
        Publishers.CombineLatest4($filter, $onlyMine, $listSort, $sortAscending)
            .dropFirst()
            .sink { [weak self] _, _, sort, ascending in
                UserDefaults.standard.set(sort.rawValue, forKey: "AppScopeSort")
                UserDefaults.standard.set(ascending, forKey: "AppScopeSortAscending")
                Task { @MainActor in self?.applyFilter() }
            }
            .store(in: &cancellables)
        // Releasing a hold (or moving the pointer off the list) re-sorts at once.
        Publishers.CombineLatest3($keepRowsInPlace, $holdWhilePointing, $pointerInList)
            .dropFirst()
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] _, pointing, _ in
                UserDefaults.standard.set(pointing, forKey: "AppScopeHoldWhilePointing")
                Task { @MainActor in self?.applyFilter() }
            }
            .store(in: &cancellables)
        $groupByApp
            .dropFirst()
            .sink { [weak self] on in
                UserDefaults.standard.set(on, forKey: "AppScopeGroupByApp")
                Task { @MainActor in self?.applyFilter() }
            }
            .store(in: &cancellables)
        // Arrowing down the list would otherwise start a profile and a `log show` per row passed.
        $selection
            .removeDuplicates()
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] pid in Task { @MainActor in self?.select(pid) } }
            .store(in: &cancellables)
    }

    func refresh() {
        queue.async { [weak self, sampler, grouper] in
            let snaps = sampler.sample()
            let groups = grouper.groups(snaps)
            Task { @MainActor in
                guard let self else { return }
                self.all = snaps
                self.groups = groups
                var byPID: [Int32: AppGroup] = [:]
                for g in groups where !g.members.isEmpty { for p in g.all { byPID[p.pid] = g } }
                if byPID != self.groupOf { self.groupOf = byPID }
                // Assign only on change: each @Published write re-renders the list.
                if self.list.totalCount != snaps.count { self.list.totalCount = snaps.count }
                let restricted = snaps.filter(\.isRestricted).count
                if self.list.restrictedCount != restricted { self.list.restrictedCount = restricted }
                self.applyFilter()
                self.preselectIfAsked()
                if let pid = self.selection, let s = snaps.first(where: { $0.pid == pid }) {
                    self.detail?.update(snapshot: s)
                } else if let d = self.detail, !snaps.contains(where: { $0.pid == d.pid }) {
                    d.markExited()
                }
            }
        }
    }

    private func applyFilter() {
        let q = ProcessQuery(text: filter.isEmpty ? nil : filter, user: onlyMine ? NSUserName() : nil)
        func row(_ s: ProcessSnapshot) -> ProcessRow {
            guard let g = groupOf[s.pid] else { return ProcessRow(s) }
            if s.pid == g.root?.pid { return ProcessRow(s, isAppRoot: true) }
            return ProcessRow(s, role: g.members.first { $0.process.pid == s.pid }?.role)
        }
        // In PID order first: the sort is stable, so rows that show the same value (hundreds at
        // 0.0 % CPU) keep their places between refreshes instead of reshuffling the table.
        // A new sort always shows its order: a header click happens with the pointer on the list.
        let sortKey = "\(listSort.rawValue)\(sortAscending)"
        let holding = isHolding && sortKey == lastSortKey
        lastSortKey = sortKey
        let rowOrder: (ProcessRow, ProcessRow) -> Bool = listSort.order(
            ascending: sortAscending, name: { $0.name }, pid: { $0.pid }, cpu: { $0.cpu }, memory: { $0.memory })
        var new = all.filter(q.matches).map(row).sorted(by: rowOrder)
        if holding { new = ListSort.held(new, rank: rowRank, key: \.pid) }
        rowRank = ListSort.ranks(new, key: \.pid)
        if new != list.rows { list.rows = new }
        guard groupByApp else { if !list.groups.isEmpty { list.groups = [] }; return }

        // A group is shown whole when any of its processes matches, so a filter for "Claude"
        // also shows the helpers that don't have "Claude" in their names.
        var heads: [(GroupRow, AppGroup)] = []
        var synthetic: Int32 = -1
        for g in groups where g.all.contains(where: q.matches) {
            let cpu = (g.cpuPercent.map { ($0 * 10).rounded() / 10 }) ?? -1
            let open = expandedApps.contains(g.key) || !filter.isEmpty
            let head: ProcessRow
            let id: Int32
            if let r = g.root {
                var s = r
                s.cpuPercent = g.cpuPercent
                if !g.members.isEmpty { s.footprintBytes = g.memoryBytes; s.residentBytes = nil }
                head = ProcessRow(s, isAppRoot: !g.members.isEmpty)
                id = r.pid
            } else {
                head = ProcessRow(ProcessSnapshot(pid: synthetic, ppid: 0, uid: 0, user: "", name: g.name, executablePath: g.key,
                                                  cpuPercent: g.cpuPercent, footprintBytes: g.memoryBytes))
                id = synthetic
                synthetic -= 1
            }
            heads.append((GroupRow(id: id, row: head, groupKey: g.key, memberCount: g.members.count, isMember: false,
                                   isLastMember: false, isExpanded: open, cpu: cpu,
                                   sortPID: g.root == nil ? g.members.map(\.process.pid).min() : nil), g))
        }
        // Apps sort by their group's totals; each app's processes sort among themselves, so a
        // sort never splits an app from its helpers.
        let groupOrder: (GroupRow, GroupRow) -> Bool = listSort.order(
            ascending: sortAscending, name: { $0.name }, pid: { $0.pid }, cpu: { $0.cpu }, memory: { $0.memory })
        heads.sort { groupOrder($0.0, $1.0) }
        if holding { heads = ListSort.held(heads, rank: groupRank, key: \.0.groupKey) }
        groupRank = ListSort.ranks(heads, key: \.0.groupKey)
        var out: [GroupRow] = []
        for (head, g) in heads {
            out.append(head)
            guard head.isExpanded else { continue }
            var kids = g.members.map { m -> GroupRow in
                let r = ProcessRow(m.process, role: m.role)
                return GroupRow(id: m.process.pid, row: r, groupKey: g.key, memberCount: 0, isMember: true,
                                isLastMember: false, isExpanded: false, cpu: r.cpu)
            }.sorted(by: groupOrder)
            if holding { kids = ListSort.held(kids, rank: memberRank, key: \.id) }
            for (i, k) in kids.enumerated() {
                memberRank[k.id] = i
                out.append(GroupRow(id: k.id, row: k.row, groupKey: k.groupKey, memberCount: 0, isMember: true,
                                    isLastMember: i == kids.count - 1, isExpanded: false, cpu: k.cpu))
            }
        }
        if out != list.groups { list.groups = out }
    }

    /// The order of the last list shown, for holding rows in place.
    private var rowRank: [Int32: Int] = [:]
    private var lastSortKey = ""
    private var groupRank: [String: Int] = [:]
    private var memberRank: [Int32: Int] = [:]
    var isHolding: Bool { keepRowsInPlace || (holdWhilePointing && pointerInList) }


    /// Choosing a sort lets go of a hold: asking for an order means wanting to see it.
    func sort(by key: ListSort, ascending: Bool? = nil) {
        keepRowsInPlace = false
        if listSort == key, ascending == nil { sortAscending.toggle(); return }
        listSort = key
        sortAscending = ascending ?? key.naturalAscending
    }

    /// The Table's sort binding: a header click picks the column or flips its direction.
    func tableSort<Row>(_ paths: [ListSort: PartialKeyPath<Row>], make: @escaping (ListSort, SortOrder) -> KeyPathComparator<Row>) -> Binding<[KeyPathComparator<Row>]> {
        Binding(
            get: { [make(self.listSort, self.sortAscending ? .forward : .reverse)] },
            set: { new in
                guard let c = new.first, let key = paths.first(where: { $0.value == c.keyPath })?.key else { return }
                self.keepRowsInPlace = false
                self.listSort = key
                self.sortAscending = c.order == .forward
            })
    }

    func toggleExpanded(_ key: String) {
        if expandedApps.contains(key) { expandedApps.remove(key) } else { expandedApps.insert(key) }
        applyFilter()
    }


    private func select(_ pid: Int32?) {
        guard pid != detail?.pid else { return }
        detail?.stop()
        guard let pid, let snap = all.first(where: { $0.pid == pid }) else { detail = nil; return }
        let d = DetailModel(snapshot: snap) { [weak self] status in self?.health[pid] = status }
        detail = d
        d.start()
    }

    /// Diagnostics: launch with `-AppScopeSelect <pid>` to open with that process selected.
    private var preselectPending = UserDefaults.standard.integer(forKey: "AppScopeSelect") > 0
    private func preselectIfAsked() {
        guard preselectPending else { return }
        preselectPending = false
        let pid = Int32(UserDefaults.standard.integer(forKey: "AppScopeSelect"))
        if all.contains(where: { $0.pid == pid }) { selection = pid }
    }

    // MARK: Actions

    func show(_ message: String, actionTitle: String? = nil, isError: Bool = false, action: (() -> Void)? = nil) {
        toast = Toast(message: message, actionTitle: actionTitle, action: action, isError: isError)
        let current = toast
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? 4 : 10)) { [weak self] in
            if self?.toast == current { self?.toast = nil }
        }
    }

    /// Full evidence capture (same as `appscope snapshot`), off the main thread.
    func snapshot(pid: Int32, profile: InstallProfile? = nil) {
        guard busy == nil else { return }
        busy = "Snapshot: starting…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r = try EvidenceBundle.create(pid: pid, profile: profile, options: .init(kind: "snapshot")) { step in
                    Task { @MainActor in self.busy = "Snapshot: \(step.lowercased())…" }
                }
                Task { @MainActor in
                    self.busy = nil
                    self.show("Saved \(r.name) snapshot: \(r.manifest.files.count) files, \(Format.bytes(UInt64(r.totalBytes)))",
                              actionTitle: "Show in Finder") { Actions.reveal((r.zip ?? r.folder).path) }
                }
            } catch {
                Task { @MainActor in
                    self.busy = nil
                    self.show("Snapshot failed: \(error)", isError: true)
                }
            }
        }
    }

    func snapshotSelected() {
        guard let d = detail else { show("Select a process first.", isError: true); return }
        snapshot(pid: d.pid, profile: d.profile)
    }

    /// Counts down so you can switch to the app you want, then captures whatever is in front.
    func snapshotFrontmost(after seconds: Int = 3) {
        guard busy == nil else { return }
        func tick(_ n: Int) {
            if n > 0 {
                busy = "Switch to the app to capture… \(n)"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tick(n - 1) }
                return
            }
            busy = nil
            guard let app = NSWorkspace.shared.frontmostApplication else {
                show("Couldn't tell which app is in front.", isError: true); return
            }
            if app.processIdentifier == getpid() {
                show("This app was still in front. Switch to the other app during the countdown.", isError: true)
            } else if app.bundleIdentifier == "com.apple.loginwindow" {
                show("No app has focus (is the screen locked?).", isError: true)
            } else {
                snapshot(pid: app.processIdentifier)
            }
        }
        tick(seconds)
    }
}

struct InstallRequest: Identifiable, Equatable {
    var path: String
    var id: String { path }
}

extension AppState {
    /// Install & Monitor…: pick a .pkg, .dmg, .zip, or .app.
    func chooseInstaller() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "pkg")!, .init(filenameExtension: "mpkg")!, .diskImage, .zip, .applicationBundle]
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        panel.message = "Choose a package, disk image, zip, or app to install while AppScope records every change"
        panel.prompt = "Inspect"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installRequest = InstallRequest(path: url.path)
    }
}

/// Groups processes by app on the sampler queue (and only there), reading each helper's argv
/// once: a helper's role doesn't change while it runs, and reading argv costs a 1 MB buffer.
private final class Grouper: @unchecked Sendable {
    private var args: [Int32: [String]?] = [:]

    func groups(_ snaps: [ProcessSnapshot]) -> [AppGroup] {
        let live = Set(snaps.map(\.pid))
        args = args.filter { live.contains($0.key) }
        return AppGroups.group(snaps) { [self] pid in
            if let cached = args[pid] { return cached }
            let a = AppGroups.processArguments(pid)
            args[pid] = .some(a)
            return a
        }
    }
}
