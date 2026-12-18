import CoreServices
import Foundation

// MARK: Evaluation

extension CheckProfile {
    /// Results of this profile's own expectations against `target` (nil when the app isn't
    /// installed or running anywhere AppScope can find).
    public func evaluate(_ target: InstallProfile?, now: Date = Date()) -> [CheckResult] {
        var results: [CheckResult] = []
        guard let p = target else {
            let wantsAbsent = rules.contains { if case .running(false) = $0.expectation { return true }; return false }
            results.append(CheckResult(id: "profile.installed", title: wantsAbsent ? "Not running" : "Installed",
                                       status: wantsAbsent ? .pass : .fail,
                                       detail: wantsAbsent ? "not running or installed" : "nothing matches \(match.summary)", source: name))
            return results
        }
        let running = p.process != nil
        for rule in rules {
            for (id, title, outcome) in Self.judge(rule.expectation, p, running: running, now: now) {
                let status: CheckResult.Status
                switch outcome {
                case .met: status = .pass
                case .unmet: status = rule.required ? .fail : .warn
                case .unknown:
                    // A requirement that can't be verified must not pass silently in CI or MDM. The
                    // exception is a process check while the app isn't running: `running:` covers that.
                    let coveredByRunning = rule.expectation.needsProcess && !running
                    status = rule.required && !coveredByRunning ? .fail : .info
                }
                let detail = status == .fail && { if case .unknown = outcome { return true } else { return false } }()
                    ? "couldn't check: " + outcome.detail : outcome.detail
                results.append(CheckResult(id: "profile." + id, title: title, status: status, detail: detail, source: name))
            }
        }
        return results
    }

    /// Built-in checks (minus `skip:` and those this profile replaces) followed by the profile's own.
    public func results(_ target: InstallProfile?, includeBuiltIn: Bool = true, now: Date = Date()) -> [CheckResult] {
        let own = evaluate(target, now: now)
        guard includeBuiltIn, let target else { return own }
        return Self.builtIn(target, for: [self], now: now) + own
    }

    /// Built-in checks, minus the ones any of `profiles` skip or replace with their own.
    public static func builtIn(_ target: InstallProfile, for profiles: [CheckProfile], now: Date = Date()) -> [CheckResult] {
        let replaced = Set(profiles.flatMap { $0.rules.compactMap(\.expectation.replacesBuiltIn) + $0.skip })
        return BuiltInChecks.evaluate(target, now: now).filter {
            !replaced.contains($0.id) && !(replaced.contains("location") && $0.id == "translocation")
        }
    }

    enum Outcome {
        case met(String), unmet(String), unknown(String)
        var detail: String { switch self { case .met(let s), .unmet(let s), .unknown(let s): return s } }
    }

    static func judge(_ e: Expectation, _ p: InstallProfile, running: Bool, now: Date) -> [(String, String, Outcome)] {
        func one(_ id: String, _ title: String, _ o: Outcome) -> [(String, String, Outcome)] { [(id, title, o)] }
        func check(_ ok: Bool, _ detail: String) -> Outcome { ok ? .met(detail) : .unmet(detail) }
        if e.needsProcess, !running {
            let title: String
            switch e {
            case .listening(let ports): title = "Listening on " + ports.map(\.description).joined(separator: ", ")
            case .maxMemory(let b): title = "Memory at most \(Format.bytes(b))"
            case .maxCPU(let n): title = "CPU at most \(Format.percent(n))%"
            case .user(let u): title = "Runs as \(u)"
            default: title = "Check"
            }
            return one("not-running", title, .unknown("not running, so this can't be checked"))
        }
        let s = p.signature
        switch e {
        case .running(let want):
            let detail = p.process.map { (want ? "" : "running as ") + "PID \($0.pid)" + (p.helperPIDs.map { " + \($0.count) helper\($0.count == 1 ? "" : "s")" } ?? "") } ?? "not running"
            return one("running", want ? "Running" : "Not running", check(running == want, detail))

        case .version(let req), .build(let req):
            let isVersion: Bool = { if case .version = e { return true }; return false }()
            let have = isVersion ? p.bundle?.version : p.bundle?.build
            let title = (isVersion ? "Version " : "Build ") + req.description
            guard let have else { return one(isVersion ? "version" : "build", title, .unmet(p.bundle == nil ? "not an app bundle" : "no \(isVersion ? "CFBundleShortVersionString" : "CFBundleVersion")")) }
            return one(isVersion ? "version" : "build", title, check(req.isSatisfied(by: have), have))

        case .bundleID(let want):
            let have = p.bundle?.identifier
            return one("bundle-id", "Bundle ID \(want)", check(have == want, have ?? "no bundle identifier"))

        case .teamID(let allowed):
            let have = s.teamID
            return one("team-id", "Team ID " + allowed.joined(separator: " or "), check(have.map(allowed.contains) == true, have ?? "no team ID (\(s.signer.rawValue))"))

        case .signer(let allowed):
            let names: [SignatureInfo.Signer: String] = [.apple: "Apple", .appStore: "the App Store", .developerID: "a Developer ID",
                                                         .development: "a development certificate", .adhoc: "ad-hoc", .unsigned: "nobody (unsigned)", .other: "other"]
            return one("signer", "Signed by " + allowed.map { names[$0] ?? $0.rawValue }.joined(separator: " or "),
                       check(allowed.contains(s.signer), s.authorities.first ?? s.signer.rawValue))

        case .signed(let want):
            let ok = s.signer != .unsigned && s.isValid
            return one("signed", want ? "Valid code signature" : "Not signed",
                       check(ok == want, ok ? (s.authorities.first ?? s.signer.rawValue) : (s.signer == .unsigned ? "unsigned" : s.validationError ?? "invalid")))

        case .notarized(let want):
            // Only Developer ID code can carry a notarization ticket; ad-hoc, development and
            // unsigned code is never notarized, whatever the ticket lookup says.
            let neverNotarized: Set<SignatureInfo.Signer> = [.adhoc, .development, .unsigned]
            let have: Bool? = s.signer == .apple || s.signer == .appStore ? true : neverNotarized.contains(s.signer) ? false : s.isNotarized
            guard let have else { return one("notarized", "Notarized", .unknown("couldn't check notarization")) }
            return one("notarized", want ? "Notarized by Apple" : "Not notarized",
                       check(have == want, have ? (s.signer == .developerID ? "notarization ticket found" : s.signer.rawValue) : "not notarized"))

        case .hardenedRuntime(let want):
            return one("hardened", want ? "Hardened runtime" : "No hardened runtime", check(s.hardenedRuntime == want, s.hardenedRuntime ? "enabled" : "not enabled"))

        case .location(let patterns):
            let here = p.appPath ?? p.executable
            let ok = patterns.contains { pathMatches(here, pattern: $0) || pathMatches(p.executable, pattern: $0) }
            return one("location", "Installed at " + patterns.map(\.abbreviatingHome).joined(separator: " or "),
                       check(ok && !p.install.isTranslocated, p.install.isTranslocated ? "translocated (\(here))" : here.abbreviatingHome))

        case .installedBy(let kinds, let text):
            return one("installed-by", "Installed by \(text)", check(kinds.contains(p.install.kind), p.install.summary))

        case .package(let id):
            let ids = p.install.packageReceipts.map(\.identifier)
            let ok = id.hasSuffix("*") ? ids.contains { $0.hasPrefix(String(id.dropLast())) } : ids.contains(id)
            let found = p.install.packageReceipts.first { id.hasSuffix("*") ? $0.identifier.hasPrefix(String(id.dropLast())) : $0.identifier == id }
            return one("package", "Package receipt \(id)",
                       check(ok, found.map { r in r.identifier + (r.version.map { " \($0)" } ?? "") } ?? (ids.isEmpty ? "no package receipts" : ids.joined(separator: ", "))))

        case .launchd(let label, let loaded, let wantRunning):
            let job = p.launchd
            var out: [(String, String, Outcome)] = []
            let name = label ?? job?.label ?? "launchd job"
            if let label {
                out.append(("launchd", "launchd job \(label)", check(job?.label == label, job.map { "found \($0.label)" + ($0.label == label ? " (\($0.plistPath.abbreviatingHome))" : "") } ?? "no launchd job runs this program")))
                if job?.label != label { return out }
            } else if job == nil {
                return one("launchd", "launchd job", .unmet("no launchd job runs this program"))
            }
            guard let job else { return out }
            if let loaded {
                if let isLoaded = job.isLoaded {
                    out.append(("launchd-loaded", loaded ? "\(name) loaded" : "\(name) not loaded", check(isLoaded == loaded, isLoaded ? "loaded in \(job.domain)" : "not loaded")))
                } else {
                    out.append(("launchd-loaded", "\(name) loaded", .unknown("state isn't readable: \(HelperIdentity.hint)")))
                }
            }
            if let wantRunning {
                if let state = job.state {
                    out.append(("launchd-running", wantRunning ? "\(name) running" : "\(name) not running",
                                check((state == "running") == wantRunning, state + (job.jobPID.map { ", PID \($0)" } ?? "") + (job.lastExitCode.map { ", last exit \($0)" } ?? ""))))
                } else {
                    out.append(("launchd-running", "\(name) running", .unknown("state isn't readable: \(HelperIdentity.hint)")))
                }
            }
            return out

        case .listening(let ports):
            // lsof answers [] (not nil) for helpers it can't see, so an empty helper list proves nothing.
            guard p.network != nil || !(p.helperNetwork ?? []).isEmpty else {
                return ports.map { ("listening.\($0.number)", "Listening on \($0)", .unknown("sockets aren't visible: \(HelperIdentity.hint)")) }
            }
            let sockets = (p.network ?? []) + (p.helperNetwork ?? [])
            let listening = sockets.filter(\.isListening)
            let open = Set(listening.compactMap { s in portNumber(s.local).map { "\(s.proto) \($0)" } }).sorted()
            return ports.map { port in
                let hit = listening.first { portNumber($0.local) == port.number && (port.proto == nil || $0.proto == port.proto) }
                let detail = hit.map { s in "\(s.proto) \(s.local)" + (s.pid != nil && s.pid != p.process?.pid ? " (\(s.processName ?? "helper") \(s.pid!))" : "") }
                    ?? (open.isEmpty ? "not listening on any port" : "not listening (listening on \(open.prefix(8).joined(separator: ", ")))")
                return ("listening.\(port.number)", "Listening on \(port)", check(hit != nil, detail))
            }

        case .architecture(let want):
            let translated = p.process?.isTranslated ?? false
            let slice = translated ? "x86_64" : (p.dependencies?.slice ?? "unknown")
            let ok: Bool
            switch want {
            case "native": ok = !translated && slice != "x86_64" || (!translated && p.process == nil && slice == "arm64")
            default: ok = slice == want
            }
            return one("architecture", want == "native" ? "Runs natively" : "Architecture \(want)",
                       check(ok, translated ? "Intel code under Rosetta" : slice))

        case .librariesResolve(let want):
            guard let d = p.dependencies else { return one("libraries", "All required libraries resolve", .unknown("couldn't read the Mach-O headers")) }
            let missing = d.missing
            return one("libraries", "All required libraries resolve",
                       check(missing.isEmpty == want, missing.isEmpty ? "\(d.libraries.count) libraries" : "missing " + missing.map { ($0.installName as NSString).lastPathComponent }.joined(separator: ", ")))

        case .noCrashesWithin(let window, let text):
            let c = p.crashes
            let title = "No crashes within \(text)"
            guard let latest = c.latest else { return one("crashes", title, .met("no crash reports on file")) }
            let age = now.timeIntervalSince(latest)
            return one("crashes", title, check(age > window, "last crash \(Format.duration(age)) ago" + (c.total > 1 ? " (\(c.total) on file)" : "")))

        case .maxMemory(let limit):
            guard let used = p.process?.memoryBytes else { return one("memory", "Memory at most \(Format.bytes(limit))", .unknown("memory isn't visible: \(HelperIdentity.hint)")) }
            return one("memory", "Memory at most \(Format.bytes(limit))", check(used <= limit, Format.bytes(used)))

        case .maxCPU(let limit):
            guard let cpu = p.process?.cpuPercent else { return one("cpu", "CPU at most \(Format.percent(limit))%", .unknown("CPU isn't visible: \(HelperIdentity.hint)")) }
            return one("cpu", "CPU at most \(Format.percent(limit))%", check(cpu <= limit, Format.percent(cpu) + "%"))

        case .user(let want):
            let have = p.process?.user ?? "?"
            return one("user", "Runs as \(want)", check(have == want, have))

        case .entitlements(let wanted):
            let have = Set(s.entitlementKeys)
            return wanted.map { k in ("entitlement.\(k)", "Entitlement \(k)", check(have.contains(k), have.contains(k) ? "granted" : "not in the signature")) }

        case .files(let paths):
            return paths.map { path in
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                return ("file.\(path)", "\(isDir.boolValue ? "Folder" : "File") \(path.abbreviatingHome)", check(exists, exists ? "exists" : "missing"))
            }

        case .managedPreferences(let want):
            let m = p.install.managedPreferences
            return one("managed-preferences", want ? "Preferences managed by MDM" : "No MDM-managed preferences",
                       check(m.isEmpty != want, m.isEmpty ? "none" : m.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))
        }
    }

    /// `*:7010`, `127.0.0.1:7010`, `[::1]:7010` → 7010.
    static func portNumber(_ endpoint: String) -> Int? {
        endpoint.split(separator: ":").last.flatMap { Int($0) }
    }
}

// MARK: Running

/// One profile's outcome.
public struct CheckReport: Codable, Sendable, Identifiable {
    public var id: String { (file ?? profile) + "|" + String(pid ?? 0) }
    public var profile: String
    public var file: String?
    public var pid: Int32?
    /// The app or executable checked.
    public var path: String?
    public var appName: String?
    public var results: [CheckResult]
    /// Set when the profile couldn't be read; `results` is empty then.
    public var error: String?
    public var checkedAt: Date
    public var seconds: Double

    public var status: CheckResult.Status { error != nil ? .fail : BuiltInChecks.worst(results) }

    public init(profile: String, file: String?, pid: Int32?, path: String?, appName: String?,
                results: [CheckResult], error: String?, checkedAt: Date, seconds: Double) {
        self.profile = profile; self.file = file; self.pid = pid; self.path = path; self.appName = appName
        self.results = results; self.error = error; self.checkedAt = checkedAt; self.seconds = seconds
    }

    public static func failedToLoad(_ error: CheckProfileError) -> CheckReport {
        let name = error.file.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "profile"
        return CheckReport(profile: name, file: error.file, pid: nil, path: nil, appName: nil, results: [],
                           error: error.description, checkedAt: Date(), seconds: 0)
    }
}

public enum CheckRunner {
    /// Process exit status for a set of reports: 0 all passed, 1 a check failed (or warned with
    /// `strict`), 2 a profile couldn't be read.
    public static func exitStatus(_ reports: [CheckReport], strict: Bool = false) -> Int32 {
        if reports.contains(where: { $0.error != nil }) { return 2 }
        let worst = reports.map(\.status).max() ?? .pass
        return worst == .fail || (strict && worst == .warn) ? 1 : 0
    }

    /// Finds the app (its top running process, else its installed copy), profiles it, and checks it.
    public static func run(_ profile: CheckProfile, processes: [ProcessSnapshot]? = nil, includeBuiltIn: Bool = true) -> CheckReport {
        let start = Date()
        let all = processes ?? ProcessSampler.snapshot(interval: 0)
        var target: InstallProfile?
        if let pid = mainProcess(for: profile.match, in: all) {
            target = try? Profiler.profile(pid: pid, options: options(for: profile))
        }
        if target == nil, let path = installedPath(for: profile.match) {
            target = try? Profiler.profile(path: path, options: options(for: profile))
        }
        return report(profile, target: target, includeBuiltIn: includeBuiltIn, start: start)
    }

    /// Checks a process you already picked (the app's Health tab, `appscope check <pid>`).
    public static func run(_ profile: CheckProfile, target: InstallProfile, includeBuiltIn: Bool = true) -> CheckReport {
        report(profile, target: target, includeBuiltIn: includeBuiltIn, start: Date())
    }

    static func report(_ profile: CheckProfile, target: InstallProfile?, includeBuiltIn: Bool, start: Date) -> CheckReport {
        CheckReport(profile: profile.name, file: profile.file, pid: target?.process?.pid, path: target.map { $0.appPath ?? $0.executable },
                    appName: target.flatMap { $0.bundle?.name ?? $0.process?.name },
                    results: profile.results(target, includeBuiltIn: includeBuiltIn),
                    error: nil, checkedAt: Date(), seconds: Date().timeIntervalSince(start))
    }

    /// Only pay for lsof and CPU sampling when the profile asks for them.
    public static func options(for profile: CheckProfile) -> Profiler.Options {
        let needsSockets = profile.rules.contains { if case .listening = $0.expectation { return true }; return false }
        let needsCPU = profile.rules.contains { if case .maxCPU = $0.expectation { return true }; return false }
        return Profiler.Options(cpuInterval: needsCPU ? 0.5 : 0, deepVerify: false, includeOpenFiles: needsSockets)
    }

    /// The app's top process: matching processes whose parent doesn't also match, preferring
    /// ones launchd started, then the oldest.
    public static func mainProcess(for match: CheckProfile.Match, in processes: [ProcessSnapshot]) -> Int32? {
        let hits = processes.filter(match.matches)
        let pids = Set(hits.map(\.pid))
        let roots = hits.filter { !pids.contains($0.ppid) }
        return roots.min { a, b in
            if (a.ppid == 1) != (b.ppid == 1) { return a.ppid == 1 }
            return a.pid < b.pid
        }?.pid
    }

    /// Where it's installed when nothing is running: the match path (if it has no wildcards),
    /// else the app Launch Services knows for the bundle ID.
    public static func installedPath(for match: CheckProfile.Match) -> String? {
        if let path = match.path, !path.contains("*"), !path.contains("?"), FileManager.default.fileExists(atPath: path) {
            return path
        }
        if let id = match.bundleID,
           let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] {
            // Prefer /Applications over copies in Downloads or on mounted images.
            return urls.map(\.path).min { a, b in
                (a.hasPrefix("/Applications/") ? 0 : 1, a.count) < (b.hasPrefix("/Applications/") ? 0 : 1, b.count)
            }
        }
        return nil
    }
}

// MARK: Folder

/// Where check profiles live. Point every Mac at a shared folder (or one an MDM package
/// installs) with the `CheckProfilesDirectory` setting.
public struct CheckFolder: Sendable {
    public enum Source: String, Sendable {
        case flag = "--checks"
        case environment = "APPSCOPE_CHECKS"
        case managed = "managed setting (MDM)"
        case saved = "saved setting"
        case defaultLocation = "default"
    }
    public var url: URL
    public var source: Source

    public static let settingKey = "CheckProfilesDirectory"
    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppScope/Checks")

    /// `--checks` → `$APPSCOPE_CHECKS` → saved/managed `CheckProfilesDirectory` → `~/AppScope/Checks`.
    public static func resolve(flag: String? = nil) -> CheckFolder {
        if let flag { return CheckFolder(url: URL(fileURLWithPath: CaptureRoot.absolute(flag)), source: .flag) }
        if let env = ProcessInfo.processInfo.environment["APPSCOPE_CHECKS"], !env.isEmpty {
            return CheckFolder(url: URL(fileURLWithPath: CaptureRoot.absolute(env)), source: .environment)
        }
        if let saved = Settings.string(settingKey) {
            return CheckFolder(url: URL(fileURLWithPath: CaptureRoot.absolute(saved)), source: Settings.isManaged(settingKey) ? .managed : .saved)
        }
        return CheckFolder(url: defaultURL, source: .defaultLocation)
    }

    @discardableResult
    public static func save(_ path: String) throws -> String {
        if Settings.isManaged(settingKey) { throw SettingsError.managed }
        let full = CaptureRoot.absolute(path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue { throw SettingsError.notADirectory(full) }
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        Settings.set(full, for: settingKey)
        guard Settings.string(settingKey) == full else { throw SettingsError.notSaved }
        return full
    }

    public static func reset() throws {
        if Settings.isManaged(settingKey) { throw SettingsError.managed }
        Settings.set(nil, for: settingKey)
    }

    /// `*.yaml` and `*.yml` files, sorted by name.
    public var files: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.filter { $0.hasSuffix(".yaml") || $0.hasSuffix(".yml") }
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { url.appendingPathComponent($0).path }
    }

    /// Every profile, plus the files that couldn't be read.
    public func load() -> (profiles: [CheckProfile], errors: [CheckProfileError]) {
        var profiles: [CheckProfile] = []
        var errors: [CheckProfileError] = []
        for f in files {
            do { profiles.append(try CheckProfile.load(file: f)) }
            catch let e as CheckProfileError { errors.append(e) }
            catch { errors.append(CheckProfileError(file: f, line: nil, message: "\(error)")) }
        }
        return (profiles, errors)
    }

    /// A file name for a new profile: `Druva inSync` → `druva-insync.yaml` (or `-2`, `-3` if taken).
    public func newFileURL(for name: String) -> URL {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        let base = slug.isEmpty ? "app" : slug
        var candidate = url.appendingPathComponent(base + ".yaml")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.appendingPathComponent("\(base)-\(n).yaml"); n += 1
        }
        return candidate
    }
}

// MARK: Baseline

extension CheckProfile {
    /// A starting profile from a known-good install: what it is now becomes what it must stay.
    /// Review it before committing: versions become ">=", memory gets headroom.
    public static func baseline(from p: InstallProfile, now: Date = Date()) -> String {
        let name = p.bundle?.name ?? p.process?.name ?? (p.executable as NSString).lastPathComponent
        func q(_ s: String) -> String {
            let plain = s.range(of: #"^[A-Za-z0-9_./@+-]+$"#, options: .regularExpression) != nil
                && !["true", "false", "yes", "no", "on", "off"].contains(s.lowercased())
            return plain ? s : "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var out: [String] = []
        out.append("# Check profile for \(name), made by \(AppScope.productName) \(AppScope.version) on \(ISO8601DateFormatter().string(from: now)).")
        out.append("# Values come from a working install. Review them, then save this file in your checks folder.")
        out.append("# expect: fails the check (exit 1). prefer: only warns. 'appscope check --keys' lists every check.")
        out.append("name: \(q(name))")
        out.append("match:")
        if let id = p.bundle?.identifier {
            out.append("  bundle_id: \(q(id))")
        } else {
            out.append("  path: \(q(p.executable))")
        }

        out.append("expect:")
        if p.process != nil { out.append("  running: true") }
        if let v = p.bundle?.version { out.append("  version: \(q(">= " + v))") }
        let s = p.signature
        if let team = s.teamID { out.append("  team_id: \(q(team))") }
        switch s.signer {
        case .developerID:
            out.append("  signer: developer_id")
            if s.isNotarized == true { out.append("  notarized: true") }
        case .apple: out.append("  signer: apple")
        case .appStore: out.append("  signer: app_store")
        default: if s.isValid, s.signer != .unsigned { out.append("  signed: true") }
        }
        let installedBy: String? = {
            switch p.install.kind {
            case .package: return "package"
            case .homebrewCask: return "homebrew_cask"
            case .homebrewFormula: return "homebrew_formula"
            case .appStore: return "app_store"
            case .system: return "system"
            case .downloaded, .unknown: return nil
            }
        }()
        if let installedBy { out.append("  installed_by: \(installedBy)") }
        if !p.install.isTranslocated { out.append("  location: \(q((p.appPath ?? p.executable).abbreviatingHome))") }
        if let d = p.dependencies, d.missing.isEmpty { out.append("  libraries_resolve: true") }
        if let job = p.launchd {
            var parts = ["label: \(q(job.label))"]
            if job.isLoaded == true { parts.append("loaded: true") }
            if job.state == "running", job.isThisProcess == true { parts.append("running: true") }
            out.append("  launchd: { \(parts.joined(separator: ", ")) }")
        }
        // Fixed ports only: ephemeral ones (49152+) change every launch.
        let listening = ((p.network ?? []) + (p.helperNetwork ?? [])).filter(\.isListening)
        let ports = Set(listening.compactMap { s -> String? in
            guard let n = portNumber(s.local), n < 49152 else { return nil }
            return s.proto == "UDP" ? "udp/\(n)" : "\(n)"
        }).sorted { (Int($0.split(separator: "/").last!) ?? 0) < (Int($1.split(separator: "/").last!) ?? 0) }
        if !ports.isEmpty { out.append("  listening: [\(ports.joined(separator: ", "))]") }
        if !p.install.managedPreferences.isEmpty { out.append("  managed_preferences: true") }

        out.append("prefer:")
        if s.signer == .developerID, s.hardenedRuntime { out.append("  hardened_runtime: true") }
        if p.process?.isTranslated == false, p.dependencies?.slice == "arm64" { out.append("  architecture: native") }
        out.append("  no_crashes_within: 24h")
        if let mem = p.process?.memoryBytes {
            // Twice today's footprint, rounded up to a tidy number.
            let mb = Double(mem) * 2 / 0x1p20
            let limit = mb >= 1024 ? "\(Int((mb / 1024).rounded(.up)))G" : "\(Int((mb / 100).rounded(.up) * 100))M"
            out.append("  max_memory: \(limit)")
        }
        return out.joined(separator: "\n") + "\n"
    }
}
