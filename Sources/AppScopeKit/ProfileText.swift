import Foundation

/// Human-readable profile, in sections.
public struct ProfileRenderer {
    public let profile: InstallProfile
    public let style: Style
    public let allDeps: Bool

    private var lines: [String] = []

    public init(profile: InstallProfile, style: Style, allDeps: Bool) {
        self.profile = profile; self.style = style; self.allDeps = allDeps
    }

    public func render() -> String {
        var r = self
        r.header()
        r.identity()
        r.installation()
        r.signature()
        r.dependencies()
        r.launchd()
        r.network()
        r.files()
        r.notes()
        return r.lines.joined(separator: "\n")
    }

    // MARK: Sections

    private mutating func header() {
        let p = profile
        let name = p.bundle?.name ?? p.process?.name ?? (p.executable as NSString).lastPathComponent
        let pid = p.process.map { "PID \($0.pid)" } ?? "not running"
        lines.append(style.bold("\(name)  ·  \(pid)"))
        if let b = p.bundle, let id = b.identifier {
            lines.append(style.dim([id, b.version, b.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")))
        }
    }

    private mutating func identity() {
        section("IDENTITY")
        let p = profile
        row("Executable", p.executable.abbreviatingHome)
        if let app = p.appPath, app != p.bundle?.path { row("App", app.abbreviatingHome) }
        if let b = p.bundle { row("Bundle", b.path.abbreviatingHome) }
        if let d = p.dependencies {
            var arch = d.slice ?? "?"
            if d.architectures.count > 1 { arch += style.dim("  (universal: \(d.architectures.joined(separator: ", ")))") }
            if p.process?.isTranslated == true { arch += "  " + style.yellow("running under Rosetta") }
            row("Architecture", arch)
        }
        guard let proc = p.process else { return }
        row("User", "\(proc.user) (uid \(proc.uid))")
        row("Parent", "\(proc.ppid)" + (p.parentName.map { " (\($0))" } ?? ""))
        if let start = proc.startTime {
            row("Started", "\(Self.dateTime(start))  (up \(Format.duration(proc.uptime())))")
        }
        let res = [proc.cpuPercent.map { "\(Format.percent($0))% CPU" }, proc.memoryBytes.map { "\(Format.bytes($0)) memory" },
                   proc.threadCount.map { "\($0) threads" }, p.openFileCount.map { "\($0) open files" }].compactMap { $0 }
        row("Resources", res.isEmpty ? style.dim("not visible without sudo") : res.joined(separator: " · "))
        if let args = p.arguments, args.count > 1 {
            let joined = args.dropFirst().map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
            row("Arguments", joined.count > 300 ? String(joined.prefix(300)) + "…" : joined)
        }
        if let cwd = p.links.first(where: { $0.kind == .workingDirectory }) { row("Working dir", cwd.path.abbreviatingHome) }
    }

    private mutating func installation() {
        section("INSTALLATION")
        let i = profile.install
        row("Source", i.summary)
        row("Location", i.location.abbreviatingHome)
        for r in i.packageReceipts {
            row("Receipt", [r.identifier, r.version, r.installDate.map { "installed \(Self.date($0))" }]
                .compactMap { $0 }.joined(separator: "  ")
                + (r.matchedBy == "receipt" ? style.dim("  (matched by package contents)") : ""))
            if r.matchedBy == "receipt-moved", let staged = r.installedTo {
                row("", style.dim("installed to \(staged), then moved into place"))
            }
        }
        if let h = i.homebrew {
            row("Homebrew", "\(h.kind.rawValue) \(h.name)" + (h.version.map { " \($0)" } ?? "") + style.dim("  (\(h.prefix))"))
        }
        if let q = i.quarantine {
            var s = [q.agent.map { "via \($0)" }, q.date.map { "on \(Self.date($0))" }].compactMap { $0 }.joined(separator: " ")
            if s.isEmpty { s = "quarantined" }
            s += q.userApproved ? style.dim("  (opened and approved by a user)") : "  " + style.yellow("(not yet approved in Gatekeeper)")
            row("Downloaded", s)
            for url in q.whereFroms.prefix(2) { row("", style.dim(url)) }
        }
        if i.isTranslocated {
            row("", "\(style.warn) Translocated: running from a temporary read-only copy. Move the app to /Applications.")
        }
        for m in i.managedPreferences { row("Managed prefs", m) }
    }

    private mutating func signature() {
        section("CODE SIGNATURE")
        let s = profile.signature
        if s.signer == .unsigned {
            row("Status", "\(style.bad) Unsigned")
            return
        }
        row("Status", s.isValid ? "\(style.ok) Valid" : "\(style.bad) Invalid: \(s.validationError ?? "unknown error")")
        let signer: String
        switch s.signer {
        case .apple: signer = "Apple"
        case .appStore: signer = "Mac App Store"
        case .developerID: signer = "Developer ID"
        case .development: signer = "Development certificate (not for distribution)"
        case .adhoc: signer = "Ad-hoc (no identity)"
        case .other: signer = "Other certificate"
        case .unsigned: signer = "Unsigned"
        }
        row("Signer", signer + (s.authorities.first.map { style.dim("  \($0)") } ?? ""))
        if let team = s.teamID { row("Team ID", team) }
        if let id = s.identifier { row("Identifier", id) }
        if let n = s.isNotarized { row("Notarized", n ? "\(style.ok) yes" : "\(style.bad) no") }
        if s.signer != .apple {
            // Apple platform binaries are protected by other means and don't set this flag.
            row("Hardened", s.hardenedRuntime ? "\(style.ok) hardened runtime" : "\(style.warn) no hardened runtime")
        }
        if let t = s.signingTime { row("Signed", Self.dateTime(t)) }
        if let running = s.runningCodeValid {
            row("Running copy", running ? "\(style.ok) matches its signature"
                                        : "\(style.bad) \(s.runningCodeError ?? "doesn't match"), possibly replaced on disk after launch")
        }
        if !s.entitlementKeys.isEmpty {
            let shown = s.entitlementKeys.prefix(4).map { $0.replacingOccurrences(of: "com.apple.security.", with: "") }
            row("Entitlements", "\(s.entitlementKeys.count): " + shown.joined(separator: ", ")
                + (s.entitlementKeys.count > 4 ? ", …" : ""))
        }
        if !s.resourcesVerified, s.assessedPath == profile.bundle?.path {
            row("", style.dim("Bundle resources not checked; use --deep-verify for a full check."))
        }
    }

    private mutating func dependencies() {
        guard let d = profile.dependencies else { return }
        let counts = [("system", d.count(.system)), ("bundled", d.count(.bundled)),
                      ("third-party", d.count(.thirdParty)), ("missing", d.count(.missing) + d.count(.missingWeak))]
        let summary = counts.filter { $0.1 > 0 || $0.0 == "missing" }.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
        section("DEPENDENCIES", detail: "\(d.libraries.count) libraries: \(summary)")

        // Default view: every missing library, plus up to 8 direct non-system ones.
        var hidden = 0
        var directShown = 0
        for dep in d.libraries.sorted(by: Self.dependencyOrder) {
            let isMissing = dep.kind == .missing || dep.kind == .missingWeak
            let show = allDeps || isMissing || (dep.depth == 1 && dep.kind != .system && directShown < 8)
            guard show else { hidden += 1; continue }
            if !isMissing { directShown += 1 }
            lines.append("  " + dependencyLine(dep))
        }
        if d.missing.isEmpty { lines.append("  \(style.ok) All required libraries resolve") }
        if hidden > 0 { lines.append(style.dim("  + \(hidden) more libraries (--all-deps to list)")) }
    }

    private func dependencyLine(_ dep: Dependency) -> String {
        let tag: String
        switch dep.kind {
        case .missing: tag = style.red("MISSING    ")
        case .missingWeak: tag = style.yellow("weak, absent")
        case .system: tag = style.dim("system     ")
        case .bundled: tag = "bundled    "
        case .thirdParty: tag = style.yellow("third-party")
        }
        var text = shorten(dep.resolvedPath ?? dep.installName)
        if let brew = dep.homebrewFormula { text += style.dim("  (brew: \(brew))") }
        if let parent = dep.requiredBy { text += style.dim("  ← \((parent as NSString).lastPathComponent)") }
        if dep.kind == .missing, dep.installName.hasPrefix("@") { text = dep.installName + style.dim(" (not found in any rpath)") + (dep.requiredBy.map { style.dim("  ← \(($0 as NSString).lastPathComponent)") } ?? "") }
        return "\(tag) \(text)"
    }

    private static func dependencyOrder(_ a: Dependency, _ b: Dependency) -> Bool {
        func rank(_ k: Dependency.Kind) -> Int {
            switch k { case .missing: 0; case .missingWeak: 1; case .thirdParty: 2; case .bundled: 3; case .system: 4 }
        }
        if rank(a.kind) != rank(b.kind) { return rank(a.kind) < rank(b.kind) }
        if a.depth != b.depth { return a.depth < b.depth }
        return false
    }

    private mutating func launchd() {
        section("LAUNCHD")
        guard let job = profile.launchd else {
            let parent = profile.process.map { $0.ppid == 1 ? "started by launchd as an app or XPC service, not a configured job" : "child of \(profile.parentName ?? "PID \($0.ppid)")" }
            row("Job", "none" + (parent.map { style.dim("  (\($0))") } ?? ""))
            return
        }
        row("Label", "\(job.label)  " + style.dim(job.domain))
        row("Plist", job.plistPath.abbreviatingHome)
        switch (job.isLoaded, job.state) {
        case (false?, _): row("State", "\(style.bad) not loaded")
        case (true?, let state?):
            var s = state == "running" ? "\(style.ok) running" : "\(style.warn) \(state)"
            if let pid = job.jobPID { s += ", PID \(pid)" }
            if job.isThisProcess == true { s += style.dim(" (this process)") }
            if job.isThisProcess == false, profile.process != nil { s += "  " + style.yellow("(a different PID from this process)") }
            row("State", s)
        default: row("State", style.dim("unknown (launchctl print may need sudo for system jobs)"))
        }
        let flags = [job.runAtLoad == true ? "RunAtLoad" : nil, job.keepAlive == true ? "KeepAlive" : nil].compactMap { $0 }
        if !flags.isEmpty { row("Options", flags.joined(separator: ", ")) }
        if let exit = job.lastExitCode, exit != "(never exited)" { row("Last exit", exit) }
    }

    private mutating func network() {
        guard profile.process != nil else { return }
        let helpers = profile.helperNetwork ?? []
        let helperCount = profile.helperPIDs?.count ?? 0
        guard let sockets = profile.network else {
            section("NETWORK")
            row("", style.dim("Not visible (run with sudo, or drop --no-files)"))
            helperLines(helpers, helperCount: helperCount, limit: 15)
            return
        }
        var detail = sockets.isEmpty ? "no sockets in this process" : "\(sockets.count) sockets"
        if !helpers.isEmpty { detail += " · \(helpers.count) in \(helperCount) helper process\(helperCount == 1 ? "" : "es")" }
        section("NETWORK", detail: detail)
        let ordered = Self.grouped(sockets)
        for (s, n) in ordered.prefix(15) { lines.append("  " + socketLine(s, count: n)) }
        if ordered.count > 15 { lines.append(style.dim("  + \(ordered.count - 15) more (--json for all)")) }
        if sockets.isEmpty, !helpers.isEmpty {
            row("", style.dim("This app does its networking in helper processes:"))
        }
        helperLines(helpers, helperCount: helperCount, limit: max(5, 15 - min(ordered.count, 15)))
    }

    /// Sockets held by the app's other processes, labelled with process name and PID.
    private mutating func helperLines(_ helpers: [NetworkSocket], helperCount: Int, limit: Int) {
        guard !helpers.isEmpty else { return }
        let ordered = Self.grouped(helpers)
        for (s, n) in ordered.prefix(limit) {
            let who = "\(s.processName ?? "?") (\(s.pid.map(String.init) ?? "?"))"
            lines.append("  " + socketLine(s, count: n) + "  " + style.dim("← " + who))
        }
        if ordered.count > limit { lines.append(style.dim("  + \(ordered.count - limit) more in helpers (--json for all)")) }
    }

    private func socketLine(_ s: NetworkSocket, count: Int = 1) -> String {
        let state = s.isListening ? style.green("LISTEN     ") : (s.state ?? "-").padding(toLength: 11, withPad: " ", startingAt: 0)
        return "\(state) \(s.proto.padding(toLength: 3, withPad: " ", startingAt: 0))  \(s.local)" + (s.remote.map { " → \($0)" } ?? "")
            + (count > 1 ? style.dim("  ×\(count)") : "")
    }

    /// Listening first; identical sockets in one process (e.g. an mDNS socket per
    /// network interface) folded into one line with a count. JSON keeps every socket.
    static func grouped(_ sockets: [NetworkSocket]) -> [(NetworkSocket, Int)] {
        var order: [String] = []
        var groups: [String: (NetworkSocket, Int)] = [:]
        for s in sockets {
            let key = [s.state ?? "", s.proto, s.local, s.remote ?? "", s.pid.map(String.init) ?? ""].joined(separator: "|")
            if let g = groups[key] { groups[key] = (g.0, g.1 + 1) } else { groups[key] = (s, 1); order.append(key) }
        }
        return order.compactMap { groups[$0] }
            .sorted { ($0.0.isListening ? 0 : 1, $0.0.local) < ($1.0.isListening ? 0 : 1, $1.0.local) }
    }

    private mutating func files() {
        section("LOGS & FILES")
        let labels: [FileLink.Kind: String] = [
            .stdout: "stdout", .stderr: "stderr", .openLog: "Open log", .launchdPlist: "launchd plist",
            .launchdStdout: "launchd stdout", .launchdStderr: "launchd stderr", .logDirectory: "Log folder",
            .preferences: "Preferences", .managedPreferences: "Managed prefs", .container: "Container",
            .applicationSupport: "App Support", .caches: "Caches",
        ]
        let order: [FileLink.Kind] = [.stdout, .stderr, .launchdStdout, .launchdStderr, .openLog, .logDirectory,
                                      .preferences, .managedPreferences, .applicationSupport, .container, .caches, .launchdPlist]
        var any = false
        for kind in order {
            for link in profile.links where link.kind == kind {
                any = true
                var text = link.path.abbreviatingHome
                if let d = link.detail { text += style.dim("  (\(d))") }
                if !link.exists { text += "  " + style.red("✗ missing") }
                row(labels[kind] ?? kind.rawValue, text)
            }
        }
        if !any { row("", style.dim("No log or data locations found")) }

        let c = profile.crashes
        if c.total == 0 {
            row("Crash reports", "\(style.ok) none")
        } else {
            let recent = c.last24Hours > 0 ? style.red("\(c.last24Hours) in the last 24h") : "none in the last 24h"
            row("Crash reports", "\(c.total) total, \(recent)")
            for link in profile.links where link.kind == .crashReport {
                row("", link.path.abbreviatingHome + style.dim("  \(link.detail ?? "")"))
            }
        }
    }

    private mutating func notes() {
        guard !profile.notes.isEmpty else { return }
        section("NOTES")
        for n in profile.notes { lines.append("  " + style.dim("• " + n)) }
    }

    // MARK: Helpers

    private mutating func section(_ title: String, detail: String? = nil) {
        lines.append("")
        lines.append(style.bold(title) + (detail.map { style.dim("  \($0)") } ?? ""))
    }

    private mutating func row(_ label: String, _ value: String) {
        lines.append("  " + label.padding(toLength: 14, withPad: " ", startingAt: 0) + value)
    }

    /// Paths inside the app shown relative to it: `…/zoom.us.app/Contents/Frameworks/x`.
    private func shorten(_ path: String) -> String {
        if let app = profile.appPath, path.hasPrefix(app + "/") {
            return (app as NSString).lastPathComponent + String(path.dropFirst(app.count))
        }
        return path.abbreviatingHome
    }

    private static func date(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    private static func dateTime(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f.string(from: d)
    }
}
