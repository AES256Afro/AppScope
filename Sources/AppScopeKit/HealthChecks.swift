import Foundation

public struct CheckResult: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, Comparable {
        case pass, info, warn, fail
        var rank: Int { [.pass: 0, .info: 1, .warn: 2, .fail: 3][self]! }
        public static func < (a: Status, b: Status) -> Bool { a.rank < b.rank }
    }
    public var id: String
    public var title: String
    public var status: Status
    public var detail: String
    /// The check profile it came from; nil for built-in checks.
    public var source: String? = nil
}

/// "Is it installed and running correctly?" checks that need no configuration.
/// Per-app expectations (versions, ports, launchd jobs) come from check profiles (`CheckProfile`).
public enum BuiltInChecks {
    /// Every ID `evaluate` can return (check profiles can `skip:` them).
    public static let ids = ["signature", "notarized", "hardened", "running-copy", "libraries", "translocation",
                             "location", "architecture", "launchd", "crashes", "install-source"]

    public static func evaluate(_ p: InstallProfile, now: Date = Date()) -> [CheckResult] {
        var r: [CheckResult] = []
        func add(_ id: String, _ title: String, _ status: CheckResult.Status, _ detail: String) {
            r.append(CheckResult(id: id, title: title, status: status, detail: detail))
        }
        let s = p.signature

        switch (s.signer, s.isValid) {
        case (.unsigned, _): add("signature", "Code signature", .fail, "unsigned")
        case (_, false): add("signature", "Code signature", .fail, s.validationError ?? "invalid")
        case (.adhoc, true): add("signature", "Code signature", .warn, "ad-hoc signed (no identity)")
        default: add("signature", "Code signature", .pass, s.authorities.first ?? s.signer.rawValue)
        }

        switch s.signer {
        case .developerID:
            add("notarized", "Notarized by Apple", s.isNotarized == true ? .pass : .fail,
                s.isNotarized == true ? "notarization ticket found" : "not notarized")
        case .apple: add("notarized", "Notarized by Apple", .pass, "part of macOS")
        case .appStore: add("notarized", "Notarized by Apple", .pass, "Mac App Store")
        default: break
        }

        if s.signer != .apple, s.signer != .unsigned {
            add("hardened", "Hardened runtime", s.hardenedRuntime ? .pass : .warn, s.hardenedRuntime ? "enabled" : "not enabled")
        }

        if let running = s.runningCodeValid {
            add("running-copy", "Running copy matches its signature", running ? .pass : .fail,
                running ? "unchanged since launch" : (s.runningCodeError ?? "modified or replaced on disk"))
        }

        if let d = p.dependencies {
            let missing = d.missing
            add("libraries", "All required libraries resolve", missing.isEmpty ? .pass : .fail,
                missing.isEmpty ? "\(d.libraries.count) libraries" : missing.map { ($0.installName as NSString).lastPathComponent }.joined(separator: ", "))
        }

        if p.install.isTranslocated {
            add("translocation", "Runs from its installed location", .warn, "translocated: move the app to /Applications")
        } else {
            let loc = p.install.location
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if loc.hasPrefix(home + "/Downloads/") || loc.hasPrefix("/Volumes/") || loc.hasPrefix("/private/var/folders/") {
                add("location", "Installed in a stable location", .warn, "running from \(loc)")
            } else {
                add("location", "Installed in a stable location", .pass, loc)
            }
        }

        if let proc = p.process {
            add("architecture", "Runs natively", proc.isTranslated ? .warn : .pass,
                proc.isTranslated ? "Intel code under Rosetta" : (p.dependencies?.slice ?? "native"))
        }

        if let job = p.launchd {
            switch (job.isLoaded, job.state, job.isThisProcess) {
            case (false?, _, _): add("launchd", "launchd job loaded", .fail, "\(job.label) is not loaded")
            case (true?, "running"?, true?): add("launchd", "launchd job running", .pass, "\(job.label), PID \(job.jobPID.map(String.init) ?? "?")")
            case (true?, let state?, _): add("launchd", "launchd job running", state == "running" ? .info : .warn, "\(job.label): \(state)")
            default: add("launchd", "launchd job", .info, "\(job.label) (state needs admin to read)")
            }
        }

        let c = p.crashes
        add("crashes", "No crash reports in the last 24 hours", c.last24Hours == 0 ? .pass : .warn,
            c.last24Hours == 0 ? (c.total == 0 ? "none on file" : "\(c.total) older") : "\(c.last24Hours) in the last 24 h")

        add("install-source", "Install source", .info, p.install.summary)
        return r
    }

    public static func worst(_ results: [CheckResult]) -> CheckResult.Status {
        results.map(\.status).max() ?? .pass
    }
}
