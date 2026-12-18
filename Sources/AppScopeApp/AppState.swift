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

    init(_ snapshot: ProcessSnapshot) {
        self.snapshot = snapshot
        cpu = snapshot.cpuPercent.map { ($0 * 10).rounded() / 10 } ?? -1
        memoryText = Format.bytes(snapshot.memoryBytes)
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
    }

    func hash(into hasher: inout Hasher) { hasher.combine(pid) }
}

/// The list's data, published apart from `AppState` so the 2-second refresh re-renders only
/// the list, not the whole window, toolbar and menus (which all observe `AppState`).
@MainActor
final class ProcessListModel: ObservableObject {
    @Published fileprivate(set) var rows: [ProcessRow] = []
    @Published fileprivate(set) var totalCount = 0
    @Published fileprivate(set) var restrictedCount = 0
}

@MainActor
final class AppState: ObservableObject {
    let list = ProcessListModel()
    /// Diagnostics (and screenshots): `-AppScopeFilter <text>` starts with the list filtered.
    @Published var filter = UserDefaults.standard.string(forKey: "AppScopeFilter") ?? ""
    @Published var onlyMine = false
    @Published var sortOrder = [KeyPathComparator(\ProcessRow.cpu, order: .reverse)]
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
        Publishers.CombineLatest3($filter, $onlyMine, $sortOrder)
            .dropFirst()
            .sink { [weak self] _, _, _ in Task { @MainActor in self?.applyFilter() } }
            .store(in: &cancellables)
        // Arrowing down the list would otherwise start a profile and a `log show` per row passed.
        $selection
            .removeDuplicates()
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] pid in Task { @MainActor in self?.select(pid) } }
            .store(in: &cancellables)
    }

    func refresh() {
        queue.async { [weak self, sampler] in
            let snaps = sampler.sample()
            Task { @MainActor in
                guard let self else { return }
                self.all = snaps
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
        // In PID order first: the sort is stable, so rows that show the same value (hundreds at
        // 0.0 % CPU) keep their places between refreshes instead of reshuffling the table.
        let new = all.filter(q.matches).sorted { $0.pid < $1.pid }.map(ProcessRow.init)
            .sorted(by: Self.areInIncreasingOrder(sortOrder))
        if new != list.rows { list.rows = new }
    }

    /// `sortOrder` as a plain comparison, with direct reads for the numeric columns:
    /// `sorted(using:)` goes through key paths, which was the list's biggest cost per refresh.
    private static func areInIncreasingOrder(_ order: [KeyPathComparator<ProcessRow>]) -> (ProcessRow, ProcessRow) -> Bool {
        if order.count == 1, let c = order.first {
            func by<T: Comparable>(_ key: @escaping (ProcessRow) -> T) -> (ProcessRow, ProcessRow) -> Bool {
                c.order == .reverse ? { key($1) < key($0) } : { key($0) < key($1) }
            }
            let path = c.keyPath
            if path == \ProcessRow.cpu { return by { $0.cpu } }
            if path == \ProcessRow.memory { return by { $0.memory } }
            if path == \ProcessRow.pid { return by { $0.pid } }
        }
        return { a, b in
            for c in order {
                let r = c.compare(a, b)
                if r != .orderedSame { return r == .orderedAscending }
            }
            return false
        }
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
