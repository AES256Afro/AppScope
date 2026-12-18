import Darwin
import Foundation

/// Where a process's output can be read from, worked out once up front.
public struct LogSourcePlan: Codable, Sendable {
    public var pid: Int32
    public var processName: String
    /// Evidence folder name: the outermost app ("Claude"), else the process name.
    public var appName: String
    public var executable: String
    /// `nil` when the unified log is excluded.
    public var unifiedPredicate: String?
    public var files: [LogSource]
    /// Folders whose new log files get picked up while following.
    public var logDirectories: [String]
    public var crashNames: [String]
    public var home: String?
    /// stdout/stderr going to a terminal: past output there can't be read back.
    public var terminal: String?
    public var notes: [String]
}

public final class LogCollector {
    public struct Options: Sendable {
        public var since: Date
        public var minLevel: LogLevel
        public var includeUnified: Bool
        public var includeFiles: Bool
        public var includeCrashes: Bool
        /// Unified log by executable name instead of PID (catches earlier instances).
        public var byName: Bool
        public var grep: NSRegularExpression?
        public var maxLinesPerFile: Int

        public init(since: Date, minLevel: LogLevel = .info, includeUnified: Bool = true, includeFiles: Bool = true,
                    includeCrashes: Bool = true, byName: Bool = false, grep: NSRegularExpression? = nil,
                    maxLinesPerFile: Int = 5000) {
            self.since = since; self.minLevel = minLevel; self.includeUnified = includeUnified
            self.includeFiles = includeFiles; self.includeCrashes = includeCrashes; self.byName = byName
            self.grep = grep; self.maxLinesPerFile = maxLinesPerFile
        }
    }

    public let plan: LogSourcePlan
    public let options: Options
    /// Problems reading a source (e.g. `log` refused); reported, not fatal.
    public private(set) var errors: [String] = []

    private let queue = DispatchQueue(label: "appscope.logs")
    private var stream: UnifiedLog.Stream?
    private var timer: DispatchSourceTimer?
    private var tailers: [String: FileTailer] = [:]
    private var seenCrashes = Set<String>()
    /// Where history stopped in each file, so `follow` neither drops nor repeats lines.
    private var resumePoints: [String: (offset: UInt64, inode: UInt64)] = [:]
    private var historyDone = false
    private var exitedAt: Date?

    public init(pid: Int32, options: Options) throws {
        self.options = options
        self.plan = try Self.makePlan(pid: pid, options: options)
    }

    // MARK: Planning

    static func makePlan(pid: Int32, options: Options) throws -> LogSourcePlan {
        guard let proc = ProcessSampler().sample(pids: [pid]).first else { throw ProfileError.noSuchProcess(pid) }
        guard let exe = proc.executablePath else { throw ProfileError.noExecutable(pid) }
        let home = LibProc.homeDirectory(uid: proc.uid)
        let appPath = proc.bundle.map { InstallSource.outermostApp(containing: $0.path) }
        var notes: [String] = []

        let open = OpenFiles.list(pid: pid)
        if open == nil { notes.append("Open files aren't visible for this process (\(HelperIdentity.hint)), so only known log locations are read.") }
        let launchd = Launchd.find(executable: exe, bundlePath: appPath, home: home, uid: proc.uid, pid: pid)
        let managed = proc.bundle?.identifier.map { InstallSource.managedPreferences(bundleID: $0, user: proc.user) } ?? []
        let links = FileLinks.gather(FileLinks.Input(
            executable: exe, bundle: proc.bundle, appPath: appPath, home: home, user: proc.user,
            cwd: nil, openFiles: open?.files ?? [], launchd: launchd, managedPreferences: managed)).links

        var files: [LogSource] = []
        var seen = Set<String>()
        func add(_ kind: LogSource.Kind, _ path: String) {
            guard FileTailer.stat(path)?.isRegular == true, seen.insert(path.resolvedPath).inserted else { return }
            files.append(LogSource(kind: kind, path: path))
        }
        var terminal: String?
        for link in links {
            switch link.kind {
            case .stdout, .stderr:
                if link.path.hasPrefix("/dev/ttys") { terminal = link.path }
                else if link.exists { add(link.kind == .stdout ? .stdout : .stderr, link.path) }
            case .launchdStdout where link.exists: add(.launchdStdout, link.path)
            case .launchdStderr where link.exists: add(.launchdStderr, link.path)
            case .openLog: add(.file, link.path)
            default: break
            }
        }
        // Recently written logs in the app's log folders, even if not open right now.
        let dirs = links.filter { $0.kind == .logDirectory }.map(\.path)
        for path in recentLogs(in: dirs, since: options.since).prefix(10) { add(.file, path) }

        if terminal != nil {
            notes.append("Output goes to a terminal (\((terminal! as NSString).lastPathComponent)); earlier output there can't be read back. `appscope run` (M4) captures it from launch.")
        }
        let exeName = (exe as NSString).lastPathComponent
        return LogSourcePlan(
            pid: pid, processName: proc.name, appName: EvidenceFolder.appName(bundle: proc.bundle, processName: proc.name),
            executable: exe,
            unifiedPredicate: options.includeUnified ? UnifiedLog.predicate(pid: pid, processName: options.byName ? exeName : nil) : nil,
            files: options.includeFiles ? files : [],
            logDirectories: options.includeFiles ? dirs : [],
            crashNames: [exeName, proc.bundle?.name].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            home: home, terminal: terminal, notes: notes)
    }

    /// Log-like files in `dirs` (and one level of subfolders) modified since `since`, newest first.
    static func recentLogs(in dirs: [String], since: Date) -> [String] {
        let fm = FileManager.default
        var found: [(String, Date)] = []
        for dir in dirs {
            let entries = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            var candidates = entries.map { "\(dir)/\($0)" }
            for e in entries where FileTailer.stat("\(dir)/\(e)")?.isRegular == false {
                candidates += ((try? fm.contentsOfDirectory(atPath: "\(dir)/\(e)")) ?? []).map { "\(dir)/\(e)/\($0)" }
            }
            for path in candidates where FileLinks.looksLikeLog(path) {
                if let st = FileTailer.stat(path), st.isRegular, st.mtime >= since { found.append((path, st.mtime)) }
            }
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    // MARK: History

    /// Everything since `options.since`, merged in time order.
    public func history() -> [LogEvent] {
        var events: [LogEvent] = []
        if let predicate = plan.unifiedPredicate {
            let (unified, error) = UnifiedLog.history(predicate: predicate, since: options.since, minLevel: options.minLevel)
            events += unified
            if let error { errors.append("Unified log: \(error)") }
        }
        for source in plan.files {
            let h = FileTailer.historyWithOffset(path: source.path!, source: source, since: options.since,
                                                 maxLines: options.maxLinesPerFile)
            events += h.events
            if let offset = h.endOffset, let inode = h.inode { resumePoints[source.path!] = (offset, inode) }
        }
        let crashes = CrashReports.find(names: plan.crashNames, home: plan.home)
        seenCrashes = Set(crashes.map(\.path))
        if options.includeCrashes {
            for r in crashes where r.date >= options.since {
                events.append(CrashReports.event(for: CrashReports.summarize(path: r.path, date: r.date), currentPID: plan.pid))
            }
        }
        historyDone = true
        // Stable sort: equal timestamps keep each file's line order.
        return events.enumerated()
            .sorted { $0.element.timestamp != $1.element.timestamp ? $0.element.timestamp < $1.element.timestamp : $0.offset < $1.offset }
            .map(\.element)
            .filter(passes)
    }

    public func passes(_ event: LogEvent) -> Bool {
        guard event.level >= options.minLevel || event.source.kind == .appscope else { return false }
        guard let grep = options.grep else { return true }
        let text = event.message + " " + (event.subsystem ?? "") + " " + (event.category ?? "")
        return grep.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    // MARK: Follow

    /// Streams new events to `emit` (on a background queue) until `stop()`, or
    /// until `linger` seconds after the process exits (time for a crash report).
    public func follow(linger: TimeInterval = 30, emit: @escaping (LogEvent) -> Void, finished: @escaping () -> Void) {
        let send: (LogEvent) -> Void = { [weak self] e in if self?.passes(e) == true { emit(e) } }

        if let predicate = plan.unifiedPredicate {
            let s = UnifiedLog.Stream(predicate: predicate, minLevel: options.minLevel)
            s.start(onEvent: { [weak self] e in self?.queue.async { send(e) } },
                    onError: { [weak self] msg in self?.queue.async { send(Self.notice("Unified log: \(msg)")) } })
            stream = s
        }

        queue.sync {
            for source in plan.files {
                let t = FileTailer(path: source.path!, source: source)
                if let r = resumePoints[source.path!] { t.seek(to: r.offset, inode: r.inode) } else { t.seekToEnd() }
                tailers[source.path!] = t
            }
            if !historyDone { seenCrashes = Set(CrashReports.find(names: plan.crashNames, home: plan.home).map(\.path)) }
        }

        var ticks = 0
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            ticks += 1
            let now = Date()
            for t in self.tailers.values { t.poll(now: now).forEach(send) }
            guard ticks % 8 == 0 else { return } // every 2 s
            if self.options.includeCrashes { self.newCrashes().forEach(send) }
            if ticks % 20 == 0 { self.pickUpNewLogFiles() } // every 5 s
            if self.exitedAt == nil, !Self.isAlive(self.plan.pid) {
                self.exitedAt = now
                send(Self.notice("Process \(self.plan.pid) exited; watching \(Int(linger))s more for a crash report"))
            }
            if let exited = self.exitedAt, now.timeIntervalSince(exited) >= linger {
                self.stop()
                finished()
            }
        }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        stream?.stop()
        stream = nil
        timer?.cancel()
        timer = nil
    }

    private func newCrashes() -> [LogEvent] {
        CrashReports.find(names: plan.crashNames, home: plan.home)
            .filter { seenCrashes.insert($0.path).inserted }
            .map { CrashReports.event(for: CrashReports.summarize(path: $0.path, date: $0.date), currentPID: plan.pid) }
    }

    private func pickUpNewLogFiles() {
        for path in Self.recentLogs(in: plan.logDirectories, since: Date().addingTimeInterval(-10))
        where tailers[path] == nil && !tailers.keys.contains(where: { $0.resolvedPath == path.resolvedPath }) {
            let t = FileTailer(path: path, source: LogSource(kind: .file, path: path))
            t.seekToStart()
            tailers[path] = t
        }
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    static func notice(_ message: String) -> LogEvent {
        LogEvent(timestamp: Date(), level: .notice, source: LogSource(kind: .appscope), message: message)
    }
}
