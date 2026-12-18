import Foundation
import AppScopeKit

struct LogsCommand {
    static let usage = """
    USAGE: appscope logs <pid | name> [options]

    One merged, time-ordered view of everything a process logs: the unified log
    (os_log/NSLog), where its stdout/stderr go, its launchd log paths, log files
    it has open or recently wrote in its log folders, and new crash reports.

    OPTIONS:
      -f, --follow          Keep streaming new entries (Ctrl-C to stop). Ends 30s after the
                            process exits, after catching any crash report.
          --since <when>    Start of history: 30s, 10m, 2h, 1d, '2026-10-28 07:00', or 07:00
                            (default: 10m; with --follow: 5m)
      -n, --lines <N>       Show at most the last N history entries (default: 500;
                            with --follow: 20; 0 = all)
      -l, --level <level>   Minimum level: debug | info | notice | warning | error | fault
                            (default: info)
      -g, --grep <regex>    Only entries matching (case-insensitive; message, subsystem, category)
          --source <list>   Comma list of: unified, files, crash (default: all)
          --no-apple        Hide unified-log entries from Apple frameworks (com.apple.* subsystems)
          --by-name         Unified log for every process with this executable name, not just
                            this PID (includes earlier instances that crashed or restarted)
          --json            One JSON object per line (NDJSON), for scripts and export
          --sources         Show which sources would be read, then exit
      -h, --help            Show this help

    EXPORT:
      -o, --export <file>   Also write entries to a file; format from the extension:
                            .txt/.log (as shown), .json (array), .ndjson, .zip (logs + manifest)
                            With --follow: .txt, .log, or .ndjson, written as entries arrive.
          --save            Save to the evidence folder (~/AppScope/Captures/<app>/<time>/):
                            logs.txt, logs.ndjson, crash reports, manifest.json, and a .zip
          --out <dir>       Evidence folder root for --save (default: see `appscope config`)
          --no-zip          With --save, skip the .zip
          --copy            Copy the entries (as shown) to the clipboard

    Lines marked ~ had no timestamp of their own; the time shown is inferred.
    """

    var target: String
    var follow = false
    var limit: Int?
    var json = false
    var listSources = false
    var noApple = false
    var exportPath: String?
    var exportFormat: ExportFormat?
    var save = false
    var outRoot: URL?
    var zip = true
    var copy = false
    var options: LogCollector.Options

    init(_ args: inout Arguments) throws {
        follow = args.flag("-f", "--follow")
        json = args.flag("--json")
        listSources = args.flag("--sources")
        noApple = args.flag("--no-apple")
        let byName = args.flag("--by-name")
        let sinceText = try args.option("--since")
        let lines = try args.number("-n", "--lines")
        let levelText = try args.option("-l", "--level")
        let grepText = try args.option("-g", "--grep")
        let sourceText = try args.option("--source")
        exportPath = try args.option("-o", "--export")
        save = args.flag("--save")
        outRoot = try args.option("--out").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        zip = !args.flag("--no-zip")
        copy = args.flag("--copy")
        guard let t = args.popCommand() else { throw UsageError("give a PID or process name") }
        target = t
        try args.finish()

        let now = Date()
        let since: Date
        if let sinceText {
            guard let d = LogLineParser.parseSince(sinceText, now: now) else {
                throw UsageError("can't read --since '\(sinceText)' (try 10m, 2h, 1d, or '2026-10-28 07:00')")
            }
            since = d
        } else {
            since = now.addingTimeInterval(follow ? -300 : -600)
        }

        var level = LogLevel.info
        if let levelText {
            guard let l = LogLevel(name: levelText) else { throw UsageError("unknown level '\(levelText)'") }
            level = l
        }

        var grep: NSRegularExpression?
        if let grepText {
            do { grep = try NSRegularExpression(pattern: grepText, options: .caseInsensitive) }
            catch { throw UsageError("invalid --grep regex '\(grepText)'") }
        }

        var sources: Set<String> = ["unified", "files", "crash"]
        if let sourceText {
            sources = Set(sourceText.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            if let bad = sources.first(where: { !["unified", "files", "crash"].contains($0) }) {
                throw UsageError("unknown source '\(bad)' (use unified, files, crash)")
            }
        }

        if let exportPath {
            guard let f = ExportFormat(path: exportPath) else {
                throw UsageError("--export needs a .txt, .log, .json, .ndjson, or .zip file name")
            }
            if follow, f == .json || f == .zip { throw UsageError("with --follow, export to .txt, .log, or .ndjson") }
            exportFormat = f
        }
        if outRoot != nil, !save { throw UsageError("--out goes with --save") }
        if copy, follow { throw UsageError("--copy can't be combined with --follow") }

        let n = lines.map { Int($0) } ?? (follow ? 20 : 500)
        limit = n == 0 ? nil : n
        options = LogCollector.Options(since: since, minLevel: level, includeUnified: sources.contains("unified"),
                                       includeFiles: sources.contains("files"), includeCrashes: sources.contains("crash"),
                                       byName: byName, grep: grep)
    }

    func run() throws -> Int32 {
        let pid = try Int32(target) ?? Targets.resolve(target)
        let collector = try LogCollector(pid: pid, options: options)
        let withDate = Date().timeIntervalSince(options.since) > 20 * 3600

        if listSources {
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                FileHandle.standardOutput.write(try encoder.encode(collector.plan))
                FileHandle.standardOutput.write(Data("\n".utf8))
            } else {
                printHeader(collector.plan, to: .standardOutput)
            }
            return 0
        }

        printHeader(collector.plan, to: .standardError)
        setlinebuf(stdout)

        var history = collector.history().filter(keep)
        let total = history.count
        // The display limit applies to the screen and clipboard; saved and exported copies get everything.
        let shown = limit.map { history.count > $0 ? Array(history.suffix($0)) : history } ?? history
        let out = Outputs(command: self, collector: collector, withDate: withDate)
        try out.open(history: history)
        for e in shown { out.printer.print(e) }

        for error in collector.errors { Self.stderr(Style(enabled: Terminal.useColor).yellow("! " + error)) }
        if total > shown.count {
            Self.stderr(Style.terminal.dim("(showed the last \(shown.count) of \(total) entries; -n 0 for all)"))
        } else if total == 0 {
            Self.stderr(Style.terminal.dim("No entries at level \(options.minLevel.rawValue) or above since \(Self.time(options.since))."))
        }
        if copy {
            let text = shown.map { LogFormatter(withDate: withDate).line($0) }.joined(separator: "\n")
            Self.stderr(Clipboard.copy(text) ? "Copied \(shown.count) entries to the clipboard."
                                              : Style.terminal.yellow("! Couldn't copy to the clipboard (no GUI session?)"))
        }
        history.removeAll()
        guard follow else {
            try out.close()
            return 0
        }

        Self.stderr(Style.terminal.dim("── following (Ctrl-C to stop) ──"))
        let finish: () -> Never = {
            collector.stop()
            do { try out.close() } catch { Self.stderr("error: \(error)") }
            exit(0)
        }
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { finish() }
        sigint.resume()
        collector.follow(emit: { e in if keep(e) { out.emit(e) } },
                         finished: { DispatchQueue.main.async { finish() } })
        withExtendedLifetime(sigint) { dispatchMain() }
    }

    /// Screen, export file, and evidence folder, fed through one serial queue so a
    /// Ctrl-C mid-follow finishes cleanly.
    final class Outputs {
        let command: LogsCommand
        let collector: LogCollector
        let printer: LogPrinter
        private let queue = DispatchQueue(label: "appscope.logs.outputs")
        private var exportHandle: FileHandle?
        private var folder: EvidenceFolder?
        private var savedText: FileHandle?
        private var savedJSON: FileHandle?
        private var count = 0
        private var closed = false
        private let formatter: LogFormatter

        init(command: LogsCommand, collector: LogCollector, withDate: Bool) {
            self.command = command
            self.collector = collector
            printer = LogPrinter(json: command.json, style: Style.terminal, withDate: withDate)
            formatter = LogFormatter(withDate: true)
        }

        var header: String {
            EvidenceContents.header(title: "Logs for \(collector.plan.processName) (PID \(collector.plan.pid)) · \(collector.plan.executable)",
                                    since: command.options.since, until: nil)
        }

        func open(history: [LogEvent]) throws {
            count = history.count
            if let path = command.exportPath, let format = command.exportFormat {
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                switch format {
                case .json: try LogExport.json(history).write(to: url)
                case .zip: try writeZip(history, to: url)
                case .text, .ndjson:
                    let h = try EvidenceFolder.createForWriting(url)
                    if format == .text { h.write(Data((header + "\n\n").utf8)) }
                    for e in history { h.write(format == .text ? Data((formatter.line(e) + "\n").utf8) : LogExport.ndjsonLine(e)) }
                    exportHandle = h
                }
                if !command.follow { LogsCommand.stderr("Exported \(history.count) entries to \(url.path.abbreviatingHome)") }
            }
            if command.save {
                let f = try EvidenceFolder(app: collector.plan.appName, root: command.outRoot)
                let text = try f.handle(for: "logs.txt")
                let nd = try f.handle(for: "logs.ndjson")
                text.write(Data((header + "\n\n").utf8))
                for e in history {
                    text.write(Data((formatter.line(e) + "\n").utf8))
                    nd.write(LogExport.ndjsonLine(e))
                }
                folder = f; savedText = text; savedJSON = nd
            }
        }

        func emit(_ e: LogEvent) {
            queue.async { [self] in
                guard !closed else { return }
                printer.print(e)
                count += 1
                if let h = exportHandle {
                    h.write(command.exportFormat == .ndjson ? LogExport.ndjsonLine(e) : Data((formatter.line(e) + "\n").utf8))
                }
                savedText?.write(Data((formatter.line(e) + "\n").utf8))
                savedJSON?.write(LogExport.ndjsonLine(e))
            }
        }

        func close() throws {
            try queue.sync { [self] in
                guard !closed else { return }
                closed = true
                try exportHandle?.close()
                if command.follow, let path = command.exportPath {
                    LogsCommand.stderr("Exported \(count) entries to \(path.abbreviatingHome)")
                }
                guard let folder else { return }
                try savedText?.close()
                try savedJSON?.close()
                folder.note("logs.txt", "\(count) entries, merged and time-ordered")
                folder.note("logs.ndjson", "same entries as logs.txt, one JSON object per line")
                let lookup = collector.crashLookup
                let crashes = EvidenceContents.addCrashReports(names: lookup.names, home: lookup.home,
                                                               since: command.options.since, to: folder)
                var m = EvidenceManifest(kind: "logs", target: target(), since: command.options.since, until: Date())
                m.notes = collector.plan.notes + collector.errors
                m = try folder.finalize(m)
                LogsCommand.stderr("Saved \(count) entries\(crashes > 0 ? " and \(crashes) crash reports" : "") to \(folder.url.path.abbreviatingHome)/")
                if command.zip { LogsCommand.stderr("Zip: \(try folder.zip().path.abbreviatingHome)") }
            }
        }

        private func target() -> EvidenceManifest.Target {
            .init(pid: collector.plan.pid, name: collector.plan.processName, executable: collector.plan.executable)
        }

        private func writeZip(_ events: [LogEvent], to url: URL) throws {
            try LogExport.writeZip(events, header: header, target: target(), since: command.options.since,
                                   notes: collector.plan.notes + collector.errors, to: url)
        }
    }

    private func keep(_ e: LogEvent) -> Bool {
        !(noApple && e.source.kind == .unified && (e.subsystem?.hasPrefix("com.apple.") ?? false))
    }

    private func printHeader(_ plan: LogSourcePlan, to handle: FileHandle) {
        let s = handle === FileHandle.standardOutput ? Style.terminal : Style(enabled: isatty(STDERR_FILENO) == 1 && getenv("NO_COLOR") == nil)
        var lines = [s.bold("Logs for \(plan.processName) (PID \(plan.pid))") + s.dim("  since \(Self.time(options.since)) · level ≥ \(options.minLevel.rawValue)")]
        if let p = plan.unifiedPredicate { lines.append("  " + "unified log".padding(toLength: 14, withPad: " ", startingAt: 0) + s.dim(p)) }
        for f in plan.files.prefix(12) {
            let kind: String
            switch f.kind {
            case .stdout: kind = "stdout"
            case .stderr: kind = "stderr"
            case .launchdStdout: kind = "launchd out"
            case .launchdStderr: kind = "launchd err"
            default: kind = "log file"
            }
            lines.append("  " + kind.padding(toLength: 14, withPad: " ", startingAt: 0) + s.dim(f.path!.abbreviatingHome))
        }
        if plan.files.count > 12 { lines.append("  " + s.dim("+ \(plan.files.count - 12) more files (--sources --json lists all)")) }
        if options.includeCrashes {
            lines.append("  " + "crash reports".padding(toLength: 14, withPad: " ", startingAt: 0) + s.dim("DiagnosticReports: \(plan.crashNames.joined(separator: ", "))"))
        }
        if plan.files.isEmpty && options.includeFiles { lines.append("  " + s.dim("(no log files found for this process)")) }
        for n in plan.notes { lines.append("  " + s.yellow("! ") + s.dim(n)) }
        handle.write(Data((lines.joined(separator: "\n") + "\n\n").utf8))
    }

    static func stderr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm:ss" : "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }
}

/// Prints events to the terminal: the shared `LogFormatter` layout plus color, or NDJSON.
struct LogPrinter {
    let json: Bool
    private let formatter: LogFormatter

    init(json: Bool, style: Style, withDate: Bool) {
        self.json = json
        var f = LogFormatter(withDate: withDate)
        f.dim = style.dim
        f.red = style.red
        f.yellow = style.yellow
        formatter = f
    }

    func print(_ e: LogEvent) {
        if json { FileHandle.standardOutput.write(LogExport.ndjsonLine(e)) }
        else { Swift.print(formatter.line(e)) }
    }
}
