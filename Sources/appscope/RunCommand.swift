import Foundation
import AppScopeKit

struct RunCommand {
    static let usage = """
    USAGE: appscope run [options] [--] <command> [args...]
           appscope run --relaunch <pid | name> [options]

    Run a command on a pseudo-terminal and capture everything it prints, as it
    would appear in Terminal (colors, prompts, progress bars), while you watch and
    type as usual. When it exits, its output, unified log, and any crash report are
    saved to the evidence folder with a manifest, and appscope exits with the
    command's exit status.

      ~/AppScope/Captures/<name>/<yyyy-MM-dd_HHmmss>/
        output.txt          what it printed, one timestamped line each (escape codes removed)
        output.raw          the exact bytes, escape codes included (replay: cat output.raw)
        output.ndjson       the lines as JSON
        logs.txt / .ndjson  output + unified log + crash reports, merged in time order
        crash-reports/      if it crashed
        manifest.json       command, directory, start/end, exit status, hashes

    OPTIONS:
          --relaunch <pid>  Stop a running process and start it again, same arguments,
                            environment, and directory, under capture (asks first)
      -y, --yes             Don't ask before stopping the process (--relaunch)
          --force           If it doesn't stop within 10s, kill it (SIGKILL)
          --name <name>     Folder name under Captures (default: the command's name)
          --cwd <dir>       Working directory for the command
          --out <dir>       Evidence root (default: see `appscope config`)
          --no-zip          Skip the .zip
          --no-unified      Don't collect the unified log afterwards
      -q, --quiet           Capture without echoing output to this terminal
      -h, --help            Show this help

    NOTES:
      stdout and stderr share the terminal, so they're captured together (tag `tty`).
      Only the command's own PID is read from the unified log, not its child processes.
      Output already written by a running process can't be recovered; --relaunch
      captures from the restart on.
    """

    var command: [String] = []
    var relaunchTarget: String?
    var yes = false
    var force = false
    var name: String?
    var cwd: String?
    var outRoot: URL?
    var zip = true
    var unified = true
    var quiet = false

    init(_ args: inout Arguments) throws {
        // Options come first; the first other word (or everything after `--`) is the command.
        var tokens = args.takeAll()[...]
        func value(_ flag: String) throws -> String {
            guard let v = tokens.popFirst() else { throw UsageError("\(flag) needs a value") }
            return v
        }
        while let t = tokens.first {
            if t == "--" { tokens.removeFirst(); break }
            guard t.hasPrefix("-") else { break }
            tokens.removeFirst()
            switch t {
            case "--relaunch": relaunchTarget = try value(t)
            case "-y", "--yes": yes = true
            case "--force": force = true
            case "--name": name = try value(t)
            case "--cwd": cwd = (try value(t) as NSString).expandingTildeInPath
            case "--out": outRoot = URL(fileURLWithPath: (try value(t) as NSString).expandingTildeInPath)
            case "--no-zip": zip = false
            case "--no-unified": unified = false
            case "-q", "--quiet": quiet = true
            default: throw UsageError("unknown option '\(t)' (put the command after --)")
            }
        }
        command = Array(tokens)
        if relaunchTarget != nil, !command.isEmpty { throw UsageError("give either --relaunch or a command, not both") }
        if relaunchTarget == nil, command.isEmpty { throw UsageError("give a command to run, e.g. appscope run -- ./server --port 8080") }
        if relaunchTarget != nil, cwd != nil { throw UsageError("--relaunch reuses the process's own directory; drop --cwd") }
    }

    func run() throws -> Int32 {
        var config: PTYSession.Config
        var label: String
        var relaunchedFrom: Int32?

        if let relaunchTarget {
            let pid = try Int32(relaunchTarget) ?? Targets.resolve(relaunchTarget)
            let (info, appName) = try prepareRelaunch(pid)
            config = PTYSession.Config(arguments: info.arguments, environment: info.environment,
                                       workingDirectory: info.workingDirectory, executablePath: info.executable)
            label = name ?? appName
            relaunchedFrom = pid
        } else {
            config = PTYSession.Config(arguments: command, workingDirectory: cwd)
            label = name ?? (command[0] as NSString).lastPathComponent
        }
        if let size = Terminal.size() { config.size = (UInt16(size.columns), UInt16(size.rows)) }
        config.echo = isatty(STDIN_FILENO) == 1

        let session = PTYSession(config)
        let folder = try EvidenceFolder(app: label, root: outRoot)
        let raw = try EvidenceFolder.createForWriting(folder.url.appendingPathComponent("output.raw"))
        let text = try EvidenceFolder.createForWriting(folder.url.appendingPathComponent("output.txt"))
        let nd = try EvidenceFolder.createForWriting(folder.url.appendingPathComponent("output.ndjson"))
        let formatter = LogFormatter(withDate: true)
        let assembler = LineAssembler(source: LogSource(kind: .terminal))
        var captured: [LogEvent] = []
        let lock = NSLock()

        func record(_ events: [LogEvent]) {
            for e in events {
                text.write(Data((formatter.line(e) + "\n").utf8))
                nd.write(LogExport.ndjsonLine(e))
            }
            lock.lock(); captured += events; lock.unlock()
        }

        let started = Date()
        try session.start()
        let workingDir = config.workingDirectory ?? FileManager.default.currentDirectoryPath
        text.write(Data((EvidenceContents.header(
            title: "appscope run: \(config.arguments.joined(separator: " "))\nDirectory: \(workingDir) · PID \(session.pid)",
            since: nil, until: nil) + "\n\n").utf8))
        if !quiet {
            RunCommand.stderr(Style(enabled: isatty(STDERR_FILENO) == 1).dim(
                "── appscope: capturing PID \(session.pid) → \(folder.url.path.abbreviatingHome)/ ──"))
        }

        // Output: terminal → screen + files.
        let readerDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            session.readLoop { chunk in
                if !quiet { FileHandle.standardOutput.write(chunk) }
                raw.write(chunk)
                record(assembler.feed(chunk))
            }
            readerDone.signal()
        }

        // Input: keystrokes (raw mode) or piped stdin, then end-of-input (^D).
        let restoreTerminal = Terminal.enterRawMode()
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(STDIN_FILENO, &buf, buf.count)
                if n > 0 { session.write(Data(buf[0..<n])); continue }
                if n < 0, errno == EINTR { continue }
                if restoreTerminal == nil { session.write(Data([0x04])) }
                return
            }
        }

        // Signals to appscope go to the command instead (in raw mode Ctrl-C reaches it directly).
        // Escalation for a command that won't stop: 1st signal is passed on, 2nd kills it,
        // 3rd gives up waiting (what was captured so far stays in the folder).
        var sources: [DispatchSourceSignal] = []
        var received = 0
        let signalQueue = DispatchQueue(label: "appscope.run.signals")
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            src.setEventHandler {
                received += 1
                switch received {
                case 1: session.signal(sig)
                case 2:
                    RunCommand.stderr("\r\n── appscope: killing PID \(session.pid) (signal again to stop waiting) ──")
                    session.signal(SIGKILL)
                default:
                    restoreTerminal?()
                    RunCommand.stderr("\r\n── appscope: stopped waiting for PID \(session.pid); partial capture in \(folder.url.path.abbreviatingHome)/ ──")
                    Darwin.exit(130)
                }
            }
            src.resume()
            sources.append(src)
        }
        signal(SIGWINCH, SIG_IGN)
        let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .global())
        winch.setEventHandler {
            if let s = Terminal.size() { session.resize(columns: UInt16(s.columns), rows: UInt16(s.rows)) }
        }
        winch.resume()

        let exit = session.wait()
        // Let the reader drain what's still buffered; background children may hold the terminal open.
        _ = readerDone.wait(timeout: .now() + 2)
        session.close()
        _ = readerDone.wait(timeout: .now() + 1)
        restoreTerminal?()
        sources.forEach { $0.cancel() }
        winch.cancel()
        record(assembler.flush())
        let ended = Date()
        try raw.close(); try text.close(); try nd.close()

        // Afterwards: crash report (if it died from a signal), unified log, merged logs, manifest.
        let status = Style(enabled: isatty(STDERR_FILENO) == 1)
        let exe = (session.executable as NSString).lastPathComponent
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var exitStatus: Int32?
        var exitSignal: Int32?
        switch exit {
        case .status(let s): exitStatus = s
        case .signal(let s): exitSignal = s
        }
        if exitSignal != nil {
            RunCommand.stderr(status.dim("── appscope: waiting up to 10s for a crash report… ──"))
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, CrashReports.reports(forPID: session.pid, since: started, home: home).isEmpty {
                Thread.sleep(forTimeInterval: 0.5)
            }
        }

        var events = captured
        var notes: [String] = []
        if unified {
            let (u, error) = UnifiedLogHistory.forPID(session.pid, since: started.addingTimeInterval(-1))
            events += u
            if let error { notes.append("Unified log: \(error)") }
        }
        let crashReports = CrashReports.reports(forPID: session.pid, since: started, home: home)
        for r in crashReports { events.append(CrashReports.event(for: r, currentPID: session.pid)) }
        events.sort { $0.timestamp < $1.timestamp }
        let header = EvidenceContents.header(title: "appscope run: \(config.arguments.joined(separator: " ")) (PID \(session.pid))",
                                             since: started, until: ended)
        try EvidenceContents.addLogs(events, header: header, to: folder)
        EvidenceContents.addCrashReports(crashReports, to: folder)
        let crashes = crashReports.count
        folder.note("output.raw", "exact terminal output including escape codes; view with: cat output.raw")
        folder.note("output.txt", "\(captured.count) lines as printed, escape codes removed, timestamped on arrival")
        folder.note("output.ndjson", "the same lines as JSON")

        var manifest = EvidenceManifest(
            kind: "run",
            target: .init(pid: session.pid, name: label, executable: session.executable),
            since: started, until: ended)
        manifest.run = .init(command: config.arguments, workingDirectory: workingDir, startedAt: started, endedAt: ended,
                             exitStatus: exitStatus, signal: exitSignal, relaunchedFromPID: relaunchedFrom)
        manifest.notes = notes
        manifest = try folder.finalize(manifest)
        let zipURL = zip ? try? folder.zip() : nil

        let how = exitSignal.map { "was killed by signal \($0) (\(Self.signalName($0)))" } ?? "exited with status \(exitStatus ?? 0)"
        let colored = (exitStatus == 0 && exitSignal == nil) ? status.green(how) : status.red(how)
        RunCommand.stderr("\r\n── appscope: \(exe) \(colored) after \(Format.duration(ended.timeIntervalSince(started))) · \(captured.count) lines"
            + (crashes > 0 ? " · \(crashes) crash report\(crashes == 1 ? "" : "s")" : "") + " ──")
        RunCommand.stderr("   Saved to \(folder.url.path.abbreviatingHome)/" + (zipURL.map { "  (+ \($0.lastPathComponent))" } ?? ""))
        for n in notes { RunCommand.stderr("   " + status.yellow("! ") + status.dim(n)) }
        return exitSignal.map { 128 + $0 } ?? exitStatus ?? 0
    }

    /// Checks the process can be relaunched, confirms, and stops it.
    private func prepareRelaunch(_ pid: Int32) throws -> (LaunchInfo, String) {
        let profile = try Profiler.profile(pid: pid, options: .init(cpuInterval: 0, includeOpenFiles: false))
        let name = EvidenceFolder.appName(bundle: profile.bundle, processName: profile.process?.name ?? "process")
        guard let info = LaunchInfo.of(pid: pid) else {
            throw UsageError("can't read how PID \(pid) was started (owned by another user?); try sudo")
        }
        if let job = profile.launchd, job.isThisProcess == true || job.keepAlive == true {
            throw UsageError("""
                PID \(pid) is run by launchd job \(job.label)\(job.keepAlive == true ? " (KeepAlive)" : ""); launchd would restart it.
                Stop the job first:  launchctl bootout \(job.domain)/\(job.label)
                then capture it:     appscope run -- \(info.arguments.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))
                """)
        }

        let commandLine = info.arguments.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
        RunCommand.stderr("Relaunch \(name) (PID \(pid)) under capture:")
        RunCommand.stderr("  command    \(commandLine)")
        RunCommand.stderr("  directory  \(info.workingDirectory ?? "(unknown, using current)")")
        RunCommand.stderr("  environment \(info.environment.count) variables from the running process")
        if !yes {
            guard isatty(STDIN_FILENO) == 1 else { throw UsageError("add --yes to stop PID \(pid) without asking") }
            FileHandle.standardError.write(Data("Stop PID \(pid) and start it again? [y/N] ".utf8))
            guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else {
                throw UsageError("cancelled; PID \(pid) is still running")
            }
        }

        kill(pid, SIGTERM)
        if !waitForExit(pid, seconds: 10) {
            guard force else { throw UsageError("PID \(pid) didn't stop within 10s; add --force to kill it") }
            kill(pid, SIGKILL)
            guard waitForExit(pid, seconds: 3) else { throw UsageError("PID \(pid) is still running after SIGKILL") }
        }
        return (info, name)
    }

    private func waitForExit(_ pid: Int32, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !LaunchInfo.isAlive(pid) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return !LaunchInfo.isAlive(pid)
    }

    static func signalName(_ sig: Int32) -> String {
        switch sig {
        case SIGINT: return "SIGINT"
        case SIGTERM: return "SIGTERM"
        case SIGKILL: return "SIGKILL"
        case SIGSEGV: return "SIGSEGV"
        case SIGABRT: return "SIGABRT"
        case SIGBUS: return "SIGBUS"
        case SIGILL: return "SIGILL"
        case SIGTRAP: return "SIGTRAP"
        case SIGHUP: return "SIGHUP"
        case SIGQUIT: return "SIGQUIT"
        default: return "signal \(sig)"
        }
    }

    static func stderr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
