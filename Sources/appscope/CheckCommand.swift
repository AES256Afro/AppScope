import Foundation
import AppScopeKit

struct CheckCommand {
    static var usage: String { """
    USAGE: appscope check [<profile | pid | name>] [options]
           appscope check --init <pid | name | path> [--write]
           appscope check --list | --lint [<file>…] | --keys

    Check that apps are installed and running the way their check profiles say. Each
    profile is a YAML file in the checks folder (\(CheckFolder.resolve().url.path.abbreviatingHome)).

      appscope check                     Run every profile in the checks folder
      appscope check <profile>           Run one: a profile name, a file name, or a path to a .yaml file
      appscope check <pid | name>        Check one running process: built-in checks plus matching profiles
      appscope check --init <target>     Print a profile made from a known-good install (--write saves it)
      appscope check --list              List the profiles in the checks folder
      appscope check --lint [<file>…]    Validate profiles without running them
      appscope check --keys              List every check a profile can use

    OPTIONS:
          --checks <dir>    Checks folder for this run (else $APPSCOPE_CHECKS, the setting, ~/AppScope/Checks)
          --json            Machine-readable report
          --junit <file>    Also write a JUnit XML report (for CI dashboards)
          --strict          Warnings fail too
          --no-builtin      Only the profile's own checks, not the built-in ones
      -q, --quiet           Only show warnings, failures, and the summary
          --write           With --init: save to the checks folder instead of printing
      -h, --help            Show this help

    EXIT STATUS:
      0  everything passed (warnings allowed unless --strict)
      1  a check failed
      2  a profile couldn't be read, there are no profiles, or no such process
      64 usage error

    A PROFILE:
      name: Druva inSync
      match:
        bundle_id: com.druva.inSync     # or name: <process>, or path: /Applications/X.app
      expect:                           # failures exit 1
        running: true
        version: ">= 8.1"
        team_id: JN6HK3RMAP
        listening: [7010]
      prefer:                           # only warn
        no_crashes_within: 24h
        max_memory: 1G

    Set the folder for every Mac with `appscope config checks-dir <dir>` or an MDM profile
    (\(AppScope.preferencesDomain) \(CheckFolder.settingKey)).
    """ }

    enum Mode { case all, one(String), initial(String), list, lint([String]), keys }

    var mode: Mode
    var folder: CheckFolder
    var json = false
    var junit: String?
    var strict = false
    var builtIn = true
    var quiet = false
    var write = false

    init(_ args: inout Arguments) throws {
        folder = CheckFolder.resolve(flag: try args.option("--checks"))
        json = args.flag("--json")
        junit = try args.option("--junit")
        strict = args.flag("--strict")
        builtIn = !args.flag("--no-builtin")
        quiet = args.flag("-q", "--quiet")
        write = args.flag("--write")
        if let target = try args.option("--init") {
            mode = .initial(target)
        } else if args.flag("--list") {
            mode = .list
        } else if args.flag("--keys") {
            mode = .keys
        } else if args.flag("--lint") {
            var files: [String] = []
            while let f = args.popCommand() { files.append(f) }
            mode = .lint(files)
        } else if let target = args.popCommand() {
            mode = .one(target)
        } else {
            mode = .all
        }
        try args.finish()
        if write, case .initial = mode {} else if write { throw UsageError("--write only goes with --init") }
    }

    func run() throws -> Int32 {
        switch mode {
        case .keys:
            for k in CheckProfile.keys {
                print(k.key.padding(toLength: 21, withPad: " ", startingAt: 0) + k.summary)
                print(String(repeating: " ", count: 21) + Style.terminal.dim("\(k.key): \(k.example)"))
            }
            print("\nUnder 'skip:', built-in checks to leave out: \(BuiltInChecks.ids.joined(separator: ", "))")
            return 0

        case .list:
            let (profiles, errors) = folder.load()
            print(Style.terminal.dim("\(folder.url.path.abbreviatingHome) (\(folder.source.rawValue))"))
            if profiles.isEmpty, errors.isEmpty { print("No profiles yet. Make one with: appscope check --init <app> --write") }
            for p in profiles {
                let file = ((p.file ?? "") as NSString).lastPathComponent
                print("  \(file.padding(toLength: 28, withPad: " ", startingAt: 0)) \(p.name)  " + Style.terminal.dim("\(p.match.summary) · \(p.rules.count) check\(p.rules.count == 1 ? "" : "s")"))
            }
            for e in errors { print("  \(Style.terminal.bad) \(e)") }
            return errors.isEmpty ? 0 : 2

        case .lint(let files):
            var errors: [CheckProfileError] = []
            var count = 0
            if files.isEmpty {
                let loaded = folder.load()
                count = loaded.profiles.count + loaded.errors.count
                errors = loaded.errors
            } else {
                for f in files {
                    count += 1
                    do { _ = try CheckProfile.load(file: CaptureRoot.absolute(f)) } catch let e as CheckProfileError { errors.append(e) }
                }
            }
            for e in errors { print("\(Style.terminal.bad) \(e)") }
            print(errors.isEmpty ? "\(Style.terminal.ok) \(count) profile\(count == 1 ? "" : "s") OK" : "\(errors.count) of \(count) profile\(count == 1 ? "" : "s") have errors")
            return errors.isEmpty ? (count == 0 ? 2 : 0) : 2

        case .initial(let target):
            let profile = try profileTarget(target)
            let text = CheckProfile.baseline(from: profile)
            guard write else { print(text, terminator: ""); return 0 }
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            let url = folder.newFileURL(for: profile.bundle?.name ?? profile.process?.name ?? "app")
            try EvidenceFolder.createForWriting(url).write(Data(text.utf8))
            print("Saved \(url.path.abbreviatingHome). Review it, then run: appscope check \((url.lastPathComponent as NSString).deletingPathExtension)")
            return 0

        case .all:
            let (profiles, errors) = folder.load()
            if profiles.isEmpty, errors.isEmpty {
                FileHandle.standardError.write(Data("No check profiles in \(folder.url.path.abbreviatingHome).\nMake one from a working app with: appscope check --init <app> --write\n".utf8))
                return 2
            }
            let processes = ProcessSampler.snapshot(interval: 0)
            let reports = errors.map(CheckReport.failedToLoad) + profiles.map { CheckRunner.run($0, processes: processes, includeBuiltIn: builtIn) }
            return try finish(reports)

        case .one(let target):
            // A profile file or name first; otherwise a process.
            if let profile = try findProfile(target) {
                return try finish([CheckRunner.run(profile, includeBuiltIn: builtIn)])
            }
            let pid = try Int32(target) ?? Targets.resolve(target)
            let (profiles, errors) = folder.load()
            let snapshot = ProcessSampler().sample(pids: [pid]).first
            let matching = snapshot.map { s in profiles.filter { $0.match.matches(s) } } ?? []
            // One profile for the lot, so lsof and CPU sampling run once.
            let merged = CheckProfile(name: "", match: CheckProfile.Match(), rules: matching.flatMap(\.rules))
            let target = try Profiler.profile(pid: pid, options: CheckRunner.options(for: merged))
            var reports = errors.map(CheckReport.failedToLoad)
            if matching.isEmpty {
                reports.append(CheckReport(profile: "Built-in checks", file: nil, pid: pid, path: target.appPath ?? target.executable,
                                           appName: target.bundle?.name ?? target.process?.name, results: BuiltInChecks.evaluate(target),
                                           error: nil, checkedAt: Date(), seconds: 0))
            } else {
                reports += matching.map { CheckRunner.run($0, target: target, includeBuiltIn: builtIn) }
            }
            return try finish(reports)
        }
    }

    private func finish(_ reports: [CheckReport]) throws -> Int32 {
        if json {
            FileHandle.standardOutput.write(try CheckReportFormat.json(reports, strict: strict))
            FileHandle.standardOutput.write(Data("\n".utf8))
        } else {
            print(CheckReportFormat.text(reports, style: .terminal, quiet: quiet))
        }
        if let junit {
            let url = URL(fileURLWithPath: CaptureRoot.absolute(junit))
            try EvidenceFolder.createForWriting(url).write(Data(CheckReportFormat.junit(reports, strict: strict).utf8))
            if !json { print(Style.terminal.dim("JUnit report: \(url.path.abbreviatingHome)")) }
        }
        return CheckRunner.exitStatus(reports, strict: strict)
    }

    /// `zoom.yaml`, `./checks/zoom.yaml`, `zoom` (file name), or `Zoom` (profile name).
    private func findProfile(_ target: String) throws -> CheckProfile? {
        let path = CaptureRoot.absolute(target)
        if target.hasSuffix(".yaml") || target.hasSuffix(".yml") || target.contains("/") {
            if FileManager.default.fileExists(atPath: path) { return try CheckProfile.load(file: path) }
            if target.hasSuffix(".yaml") || target.hasSuffix(".yml") {
                let inFolder = folder.url.appendingPathComponent(target).path
                if FileManager.default.fileExists(atPath: inFolder) { return try CheckProfile.load(file: inFolder) }
                throw UsageError("no profile file \(target) here or in \(folder.url.path.abbreviatingHome)")
            }
        }
        for f in folder.files where ((f as NSString).lastPathComponent as NSString).deletingPathExtension.caseInsensitiveCompare(target) == .orderedSame {
            return try CheckProfile.load(file: f)
        }
        return folder.load().profiles.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
    }

    private func profileTarget(_ target: String) throws -> InstallProfile {
        let options = Profiler.Options(cpuInterval: 0.3, deepVerify: false, includeOpenFiles: true)
        if let pid = Int32(target) { return try Profiler.profile(pid: pid, options: options) }
        if target.contains("/"), FileManager.default.fileExists(atPath: CaptureRoot.absolute(target)) {
            return try Profiler.profile(path: CaptureRoot.absolute(target), options: options)
        }
        return try Profiler.profile(pid: try Targets.resolve(target), options: options)
    }
}
