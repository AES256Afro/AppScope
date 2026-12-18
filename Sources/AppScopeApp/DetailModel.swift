import AppScopeKit
import Foundation
import SwiftUI

struct LogLine: Identifiable {
    let id: Int
    let event: LogEvent
}

/// Live CPU/memory/uptime of the selected process, refreshed every 2 s. Its own object so
/// only the views that show these numbers redraw (a redraw dismisses any tooltip under it).
@MainActor
final class LiveStats: ObservableObject {
    @Published var snapshot: ProcessSnapshot
    init(_ s: ProcessSnapshot) { snapshot = s }
}

/// Log lines for the Output tab, flushed up to 4 times a second; watched only by that tab.
@MainActor
final class LogStore: ObservableObject {
    @Published var lines: [LogLine] = []
    @Published var sources: [LogSource] = []
    @Published var notes: [String] = []
    @Published var loading = true
    /// While paused, new entries are kept but not shown.
    @Published var paused = false { didSet { if !paused { onResume?() } } }
    var onResume: (() -> Void)?
}

/// Everything shown for the selected process: its profile, checks, and live logs.
/// Published here: only things that change rarely (profile, checks, exit, network), so the
/// tabs, badges and buttons don't redraw (and drop their tooltips) with every update.
@MainActor
final class DetailModel: ObservableObject {
    let pid: Int32
    /// The process as first seen: name, path, user, architecture (fixed for its lifetime).
    let base: ProcessSnapshot
    let live: LiveStats
    let logs = LogStore()
    @Published private(set) var profile: InstallProfile?
    /// Built-in checks (minus those a matching check profile skips or replaces).
    @Published private(set) var checks: [CheckResult] = []
    /// One per check profile in the checks folder that matches this process.
    @Published private(set) var profileReports: [CheckReport] = []
    /// Profiles in the checks folder that couldn't be read.
    @Published private(set) var profileErrors: [String] = []
    @Published private(set) var profileError: String?
    @Published private(set) var exited = false
    /// Sockets for this process and the app's helpers; from the profile, then from Refresh.
    @Published private(set) var network: NetworkState?
    @Published private(set) var networkRefreshing = false

    /// History window loaded when the process is selected.
    static let historyWindow: TimeInterval = 600
    /// Most entries kept in memory; older ones drop off the top.
    nonisolated static let maxLines = 5000

    private var collector: LogCollector?
    private nonisolated let pending = EventBuffer()
    private var flushTimer: Timer?
    private var nextID = 0
    private var stopped = false
    private let onHealth: (CheckResult.Status) -> Void
    private(set) var since = Date()

    init(snapshot: ProcessSnapshot, onHealth: @escaping (CheckResult.Status) -> Void) {
        self.pid = snapshot.pid
        self.base = snapshot
        self.live = LiveStats(snapshot)
        self.onHealth = onHealth
        logs.onResume = { [weak self] in self?.flush() }
    }

    /// Every result: built-in, then each profile's own.
    var allChecks: [CheckResult] { checks + profileReports.flatMap(\.results) }

    /// Evaluates the check profiles that match this process against its profile and the latest
    /// live sample (memory, CPU). Cheap: no new profiling, so the Health tab re-runs it on show.
    func runProfileChecks() {
        guard var p = profile else { return }
        if !exited { p.process = live.snapshot }
        let (profiles, errors) = CheckFolder.resolve().load()
        let matching = profiles.filter { $0.match.matches(base) }
        checks = CheckProfile.builtIn(p, for: matching)
        profileReports = matching.map { CheckRunner.run($0, target: p, includeBuiltIn: false) }
        profileErrors = errors.map(\.description)
        onHealth(BuiltInChecks.worst(allChecks))
    }

    /// The latest sample (not observed: views that show live numbers watch `live`).
    var snapshot: ProcessSnapshot { live.snapshot }
    var logNotes: [String] { logs.notes }

    func start() {
        let pid = self.pid
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let p = try Profiler.profile(pid: pid, options: .init(cpuInterval: 0))
                let c = BuiltInChecks.evaluate(p)
                Task { @MainActor in
                    guard !self.stopped else { return }
                    self.profile = p
                    self.checks = c
                    self.network = NetworkState(main: p.network, helpers: p.helperNetwork ?? [],
                                                helperPIDs: p.helperPIDs ?? [], asOf: p.generatedAt)
                    self.runProfileChecks()
                }
            } catch {
                Task { @MainActor in self.profileError = "\(error)" }
            }
        }

        since = Date().addingTimeInterval(-Self.historyWindow)
        let since = self.since
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let collector = try LogCollector(pid: pid, options: .init(since: since, minLevel: .info))
                let history = collector.history()
                Task { @MainActor in
                    guard !self.stopped else { return }
                    self.collector = collector
                    self.logs.sources = (collector.plan.unifiedPredicate != nil ? [LogSource(kind: .unified)] : []) + collector.plan.files
                        + [LogSource(kind: .crashReport)]
                    self.logs.notes = collector.plan.notes + collector.errors
                    self.append(history)
                    self.logs.loading = false
                    // follow() starts `log stream`, opens every tailed file and scans the crash
                    // report folders: off the main thread. If the selection moved on meanwhile, stop it.
                    DispatchQueue.global(qos: .userInitiated).async {
                        collector.follow(emit: { [weak self] e in self?.enqueue(e) }, finished: {})
                        Task { @MainActor in if self.stopped { collector.stop() } }
                    }
                    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                        Task { @MainActor in self?.flush() }
                    }
                    // .common, so the log keeps flowing while the user scrolls or holds a menu open.
                    RunLoop.main.add(timer, forMode: .common)
                    self.flushTimer = timer
                }
            } catch {
                Task { @MainActor in
                    self.logs.notes = ["Logs: \(error)"]
                    self.logs.loading = false
                }
            }
        }
    }

    /// Re-reads sockets now, rediscovering helpers (Chromium starts and stops them often).
    func refreshNetwork() {
        guard !networkRefreshing else { return }
        networkRefreshing = true
        let pid = self.pid
        let appPath = profile?.appPath
        let mainVisible = network?.main != nil
        DispatchQueue.global(qos: .userInitiated).async {
            let helpers = appPath.map { AppNetwork.helperPIDs(appPath: $0, excluding: pid) } ?? []
            let all = AppNetwork.sockets(pids: [pid] + helpers)
            let main = all.filter { $0.pid == pid }
            let state = NetworkState(main: main.isEmpty && !mainVisible ? nil : main,
                                     helpers: all.filter { $0.pid != pid }, helperPIDs: helpers, asOf: Date())
            Task { @MainActor in
                self.network = state
                self.networkRefreshing = false
            }
        }
    }

    func stop() {
        stopped = true
        collector?.stop()
        flushTimer?.invalidate()
    }

    func update(snapshot: ProcessSnapshot) { live.snapshot = snapshot }

    func markExited() {
        guard !exited else { return }
        exited = true
    }

    /// Called from the collector's background queue.
    nonisolated func enqueue(_ e: LogEvent) { pending.append(e, cap: Self.maxLines) }

    private func flush() {
        guard !logs.paused else { return }
        let batch = pending.drain()
        if !batch.isEmpty { append(batch) }
    }

    private func append(_ events: [LogEvent]) {
        var new = logs.lines
        for e in events {
            new.append(LogLine(id: nextID, event: e))
            nextID += 1
        }
        if new.count > Self.maxLines { new.removeFirst(new.count - Self.maxLines) }
        logs.lines = new
    }

    var target: EvidenceManifest.Target {
        .init(pid: pid, name: base.name, executable: base.executablePath,
              bundleID: base.bundle?.identifier, version: base.bundle?.version)
    }

    var header: String {
        EvidenceContents.header(title: "Logs for \(base.name) (PID \(pid)) · \(base.executablePath ?? "")",
                                since: since, until: nil)
    }
}

/// Events from the collector's background queue, waiting for the next UI flush.
final class EventBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [LogEvent] = []

    /// Keeps at most about `cap` events: while the view is paused nothing drains this, and a
    /// chatty daemon would otherwise fill memory. The oldest go first, as they would on screen.
    func append(_ e: LogEvent, cap: Int) {
        lock.lock(); defer { lock.unlock() }
        events.append(e)
        if events.count > cap * 2 { events.removeFirst(events.count - cap) }
    }

    func drain() -> [LogEvent] {
        lock.lock(); defer { lock.unlock() }
        let out = events
        events.removeAll()
        return out
    }
}

/// Network sockets of the selected process and its app's other processes.
struct NetworkState {
    /// `nil` when the selected process's sockets aren't visible (another user's process).
    var main: [NetworkSocket]?
    var helpers: [NetworkSocket]
    var helperPIDs: [Int32]
    var asOf: Date

    var hasHelpers: Bool { !helperPIDs.isEmpty }
    var all: [NetworkSocket] { (main ?? []) + helpers }
}
