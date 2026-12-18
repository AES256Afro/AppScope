import Foundation
import AppScopeKit

/// `appscope tui`: a full-screen process list with a profile and log view per process. State and
/// drawing live in AppScopeKit (`TUIState`, `TUIScreen`); this file owns the terminal.
struct TUICommand {
    static let usage = """
    USAGE: appscope tui [options]

    Full-screen process list for terminals and SSH sessions. Select a process for its install
    profile or its recent logs.

    OPTIONS:
      -s, --sort <key>      cpu | mem | pid | name | user | uptime   (default: cpu)
      -f, --filter <text>   Start with this filter
          --mine            Start with only your processes
          --every <sec>     Refresh interval (default: 2)
      -h, --help            Show this help

    KEYS:
      ↑ ↓ j k, PgUp PgDn, g G   move            Enter or p   profile
      /                         filter          l            logs (last 10 minutes)
      s / r                     sort / reverse  m            only your processes
      Esc                       back            q, Ctrl-C    quit
    """

    var state = TUIState()
    var every: TimeInterval = 2

    init(_ args: inout Arguments) throws {
        if let raw = try args.option("-s", "--sort") {
            guard let key = SortKey(rawValue: raw.lowercased()) else {
                throw UsageError("unknown sort key '\(raw)' (use: \(SortKey.allCases.map(\.rawValue).joined(separator: ", ")))")
            }
            state.query.sort = key
        }
        state.query.text = try args.option("-f", "--filter")
        state.onlyMine = args.flag("--mine")
        if let s = try args.number("--every") {
            guard s >= 0.5 else { throw UsageError("--every must be at least 0.5 seconds") }
            every = s
        }
        try args.finish()
    }

    func run() throws -> Int32 {
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
            throw UsageError("tui needs a terminal; use 'appscope list' in scripts")
        }
        let session = TUISession(state: state, every: every)
        return session.run()
    }
}

/// Raw mode, the alternate screen, and a loop that waits on stdin with a timeout. Background
/// work (sampling, profiling, reading logs) posts results to `inbox`; the loop applies them.
private final class TUISession: @unchecked Sendable {
    private var state: TUIState
    private let every: TimeInterval
    private let sampler = ProcessSampler()
    private let lock = NSLock()
    private var inbox: [(inout TUIState) -> Void] = []
    private var sampling = false

    init(state: TUIState, every: TimeInterval) {
        self.state = state
        self.every = every
    }

    private func post(_ change: @escaping (inout TUIState) -> Void) {
        lock.lock(); inbox.append(change); lock.unlock()
    }

    private func drain() -> Bool {
        lock.lock(); let changes = inbox; inbox.removeAll(); lock.unlock()
        for c in changes { c(&state) }
        return !changes.isEmpty
    }

    func run() -> Int32 {
        guard let restoreMode = Terminal.enterRawMode() else { return 1 }
        let restore = {
            restoreMode()
            // Show the cursor, leave the alternate screen.
            FileHandle.standardOutput.write(Data("\u{1B}[?25h\u{1B}[?1049l".utf8))
        }
        TUISignals.install(restore: restore)
        FileHandle.standardOutput.write(Data("\u{1B}[?1049h\u{1B}[?25l".utf8))
        defer { restore(); TUISignals.remove() }

        sampler.prime()
        Thread.sleep(forTimeInterval: 0.3)
        state.update(sampler.sample())
        var lastSample = Date()
        draw()

        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fds, 1, 200)
            var redraw = drain()
            if TUISignals.resized { TUISignals.resized = false; redraw = true }
            if ready > 0 {
                let n = read(STDIN_FILENO, &buffer, buffer.count)
                if n <= 0 { return 0 }
                for key in TUIKey.decode(Array(buffer[0..<n])) {
                    let rows = TUIScreen.listHeight(Terminal.size()?.rows ?? 24)
                    switch state.handle(key, pageSize: rows) {
                    case .quit: return 0
                    case .load(let pid, let page): load(pid, page)
                    case .none: break
                    }
                }
                redraw = true
            }
            if Date().timeIntervalSince(lastSample) >= every, !sampling {
                lastSample = Date()
                sampling = true
                DispatchQueue.global(qos: .userInitiated).async { [sampler] in
                    let snaps = sampler.sample()
                    self.post { $0.update(snaps) }
                    self.post { _ in self.sampling = false }
                }
            }
            if redraw { draw() }
        }
    }

    private func draw() {
        let size = Terminal.size() ?? (80, 24)
        let lines = TUIScreen.render(&state, width: size.columns, height: size.rows, color: getenv("NO_COLOR") == nil)
        // Home, then each line followed by "erase to end of line", then erase below: no flicker.
        var out = "\u{1B}[H"
        out += lines.map { $0 + "\u{1B}[K" }.joined(separator: "\r\n")
        out += "\u{1B}[J"
        FileHandle.standardOutput.write(Data(out.utf8))
    }

    private func load(_ pid: Int32, _ page: TUIState.DetailPage) {
        DispatchQueue.global(qos: .userInitiated).async {
            let lines: [String]
            switch page {
            case .profile:
                do {
                    let p = try Profiler.profile(pid: pid, options: .init(cpuInterval: 0.3))
                    lines = ProfileRenderer(profile: p, style: Style(enabled: getenv("NO_COLOR") == nil), allDeps: false)
                        .render().components(separatedBy: "\n")
                } catch {
                    lines = ["Couldn't profile PID \(pid): \(error)"]
                }
            case .logs:
                do {
                    let c = try LogCollector(pid: pid, options: .init(since: Date().addingTimeInterval(-600), minLevel: .info))
                    var f = LogFormatter(withDate: false)
                    if getenv("NO_COLOR") == nil {
                        f.dim = { "\u{1B}[2m\($0)\u{1B}[0m" }
                        f.red = { "\u{1B}[31m\($0)\u{1B}[0m" }
                        f.yellow = { "\u{1B}[33m\($0)\u{1B}[0m" }
                    }
                    let events = c.history().suffix(2000)
                    lines = c.plan.notes.map { "note: \($0)" } + events.flatMap { f.line($0).components(separatedBy: "\n") }
                } catch {
                    lines = ["Couldn't read logs for PID \(pid): \(error)"]
                }
            }
            self.post { $0.loaded(lines, pid: pid, page: page) }
        }
    }
}

/// Puts the terminal back on SIGTERM, SIGHUP and SIGQUIT (Ctrl-C arrives as a key in raw mode),
/// and notes SIGWINCH so the loop redraws at the new size.
private enum TUISignals {
    nonisolated(unsafe) static var resized = false
    nonisolated(unsafe) static var restore: (() -> Void)?

    static func install(restore: @escaping () -> Void) {
        Self.restore = restore
        signal(SIGWINCH) { _ in TUISignals.resized = true }
        for s in [SIGTERM, SIGHUP, SIGQUIT] {
            signal(s) { sig in
                TUISignals.restore?()
                signal(sig, SIG_DFL)
                raise(sig)
            }
        }
    }

    static func remove() {
        for s in [SIGWINCH, SIGTERM, SIGHUP, SIGQUIT] { signal(s, SIG_DFL) }
        restore = nil
    }
}
