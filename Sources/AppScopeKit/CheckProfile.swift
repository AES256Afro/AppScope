import Foundation

/// A per-app check profile: how to find the app, and what "installed and running correctly"
/// means for it. Written in YAML so teams can review and commit them:
///
///     name: Druva inSync
///     match:
///       bundle_id: com.druva.inSync
///     expect:                 # failures exit 1
///       running: true
///       version: ">= 8.1"
///       team_id: JN6HK3RMAP
///       listening: [7010]
///     prefer:                 # only warn
///       no_crashes_within: 24h
///       max_memory: 1G
///
/// `CheckProfile.keys` lists every expectation.
public struct CheckProfile: Sendable, Identifiable {
    public var id: String { file ?? name }
    public var name: String
    public var description: String?
    /// The file it was loaded from, if any.
    public var file: String?
    public var match: Match
    public var rules: [Rule]
    /// Built-in check IDs to leave out (`skip: [hardened]`).
    public var skip: [String]

    public struct Match: Sendable, Equatable {
        public var bundleID: String?
        /// Process name, exact (case-insensitive).
        public var processName: String?
        /// Path of the app or executable; `*` and `?` wildcards allowed.
        public var path: String?

        public init(bundleID: String? = nil, processName: String? = nil, path: String? = nil) {
            self.bundleID = bundleID; self.processName = processName; self.path = path
        }

        public var summary: String {
            [bundleID.map { "bundle ID \($0)" }, processName.map { "process \($0)" }, path.map { "path \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
        }

        /// Does this running process belong to the profile? Bundle ID and path compare against the
        /// process's own bundle and its outermost app, so `match: {path: /Applications/Zoom.app}`
        /// finds Zoom's main process.
        public func matches(_ p: ProcessSnapshot) -> Bool {
            if let bundleID, p.bundle?.identifier?.caseInsensitiveCompare(bundleID) != .orderedSame { return false }
            if let processName, p.name.caseInsensitiveCompare(processName) != .orderedSame { return false }
            if let path {
                let candidates = [p.executablePath, p.bundle?.path, p.bundle.map { InstallSource.outermostApp(containing: $0.path) }]
                guard candidates.contains(where: { $0.map { CheckProfile.pathMatches($0, pattern: path) } == true }) else { return false }
            }
            return true
        }
    }

    public struct Rule: Sendable {
        public var expectation: Expectation
        /// `expect:` (fails) or `prefer:` (warns).
        public var required: Bool
        public var line: Int
    }

    public enum Expectation: Sendable {
        case running(Bool)
        case version(VersionRequirement)
        case build(VersionRequirement)
        case bundleID(String)
        case teamID([String])
        case signer([SignatureInfo.Signer])
        case signed(Bool)
        case notarized(Bool)
        case hardenedRuntime(Bool)
        case location([String])
        case installedBy([InstallInfo.Kind], text: String)
        case package(String)
        case launchd(label: String?, loaded: Bool?, running: Bool?)
        case listening([Port])
        case architecture(String)
        case librariesResolve(Bool)
        case noCrashesWithin(TimeInterval, text: String)
        case maxMemory(UInt64)
        case maxCPU(Double)
        case user(String)
        case entitlements([String])
        case files([String])
        case managedPreferences(Bool)

        /// The built-in check this replaces, so results don't show the same thing twice.
        var replacesBuiltIn: String? {
            switch self {
            case .notarized: return "notarized"
            case .signed, .signer: return "signature"
            case .hardenedRuntime: return "hardened"
            case .librariesResolve: return "libraries"
            case .architecture: return "architecture"
            case .launchd: return "launchd"
            case .noCrashesWithin: return "crashes"
            case .installedBy, .package: return "install-source"
            default: return nil
            }
        }

        /// Needs a running process to evaluate.
        var needsProcess: Bool {
            switch self {
            case .listening, .maxMemory, .maxCPU, .user: return true
            default: return false
            }
        }
    }

    public struct Port: Sendable, Equatable, CustomStringConvertible {
        public var number: Int
        /// "TCP", "UDP", or nil for either.
        public var proto: String?
        public var description: String { (proto.map { $0 + " " } ?? "") + String(number) }
    }

    /// Every key `expect:` and `prefer:` accept, with an example and what it checks.
    public static let keys: [(key: String, example: String, summary: String)] = [
        ("running", "true", "A process matching the profile is running (false: must not be running)"),
        ("version", "\">= 8.1, < 9\"", "CFBundleShortVersionString; = != > >= < <=, comma for AND, 8.1.* for a series"),
        ("build", "\">= 2310\"", "CFBundleVersion, same operators as version"),
        ("bundle_id", "com.druva.inSync", "CFBundleIdentifier"),
        ("team_id", "JN6HK3RMAP", "Developer team ID in the code signature (or a list of allowed IDs)"),
        ("signer", "developer_id", "apple, app_store, developer_id, development, adhoc, unsigned (or a list)"),
        ("signed", "true", "Has a valid code signature"),
        ("notarized", "true", "Notarized by Apple (Developer ID apps)"),
        ("hardened_runtime", "true", "Hardened runtime enabled"),
        ("location", "/Applications/Druva inSync.app", "Where it's installed; * and ? wildcards, or a list"),
        ("installed_by", "package", "package, homebrew, homebrew_cask, homebrew_formula, app_store, downloaded, system, unknown"),
        ("package", "com.druva.inSync.pkg", "A pkgutil receipt with this ID (or a prefix ending in *)"),
        ("launchd", "{ label: com.druva.inSyncAgent, running: true }", "Its launchd job: a label, or label/loaded/running"),
        ("listening", "[7010, udp/5353]", "Listening on these ports (the app's helpers count too)"),
        ("architecture", "native", "native (no Rosetta), arm64, or x86_64"),
        ("libraries_resolve", "true", "Every linked library and framework is present"),
        ("no_crashes_within", "24h", "No crash report newer than this (s, m, h, d, w)"),
        ("max_memory", "1G", "Memory footprint at most this (K, M, G)"),
        ("max_cpu", "50", "CPU % at most this (sampled for a moment)"),
        ("user", "root", "Runs as this user"),
        ("entitlements", "[com.apple.security.device.camera]", "Its signature grants these entitlements"),
        ("files", "[\"/Library/Application Support/Druva/inSync/inSyncConfig.ini\"]", "These files or folders exist (~ is your home)"),
        ("managed_preferences", "true", "An MDM configuration profile sets its preferences"),
    ]

    /// Top-level keys.
    static let topKeys = ["name", "description", "match", "expect", "prefer", "skip"]
    static let matchKeys = ["bundle_id", "name", "path"]

    public init(name: String, description: String? = nil, file: String? = nil, match: Match, rules: [Rule], skip: [String] = []) {
        self.name = name; self.description = description; self.file = file
        self.match = match; self.rules = rules; self.skip = skip
    }
}

// MARK: Loading

public struct CheckProfileError: Error, CustomStringConvertible, Sendable {
    public var file: String?
    public var line: Int?
    public var message: String

    public var description: String {
        var where_ = file.map { ($0 as NSString).lastPathComponent } ?? "profile"
        if let line { where_ += " line \(line)" }
        return "\(where_): \(message)"
    }
}

extension CheckProfile {
    public static func load(file: String) throws -> CheckProfile {
        let text: String
        do { text = try String(contentsOfFile: file, encoding: .utf8) } catch {
            throw CheckProfileError(file: file, line: nil, message: "can't read the file (\(error.localizedDescription))")
        }
        return try parse(text, file: file)
    }

    public static func parse(_ text: String, file: String? = nil) throws -> CheckProfile {
        func err(_ line: Int?, _ message: String) -> CheckProfileError { CheckProfileError(file: file, line: line, message: message) }
        let doc: YAML
        do { doc = try YAML.parse(text) } catch let e as YAMLError { throw err(e.line, e.message) }
        guard case .map(let top) = doc else { throw err(1, "a profile is a set of 'key: value' lines (name, match, expect, prefer)") }

        for e in top where !topKeys.contains(e.key) {
            throw err(e.line, "unknown key '\(e.key)'" + suggestion(e.key, topKeys) + " (profiles use: \(topKeys.joined(separator: ", ")))")
        }
        let stem = file.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        guard let name = doc["name"]?.string ?? stem, !name.isEmpty else { throw err(1, "'name' is required") }

        // match
        guard let matchEntry = top.first(where: { $0.key == "match" }) else {
            throw err(1, "'match' is required: how to find the app (bundle_id, name, or path)")
        }
        guard case .map(let mEntries) = matchEntry.value else {
            throw err(matchEntry.line, "'match' needs bundle_id, name, or path under it")
        }
        var match = Match()
        for e in mEntries {
            guard let v = e.value.string, !v.isEmpty else { throw err(e.line, "'\(e.key)' needs a value") }
            switch e.key {
            case "bundle_id": match.bundleID = v
            case "name": match.processName = v
            case "path": match.path = (v as NSString).expandingTildeInPath
            default: throw err(e.line, "unknown match key '\(e.key)'" + suggestion(e.key, matchKeys) + " (use bundle_id, name, or path)")
            }
        }
        guard match != Match() else { throw err(matchEntry.line, "'match' needs bundle_id, name, or path") }

        var rules: [Rule] = []
        for (section, required) in [("expect", true), ("prefer", false)] {
            guard let s = top.first(where: { $0.key == section }) else { continue }
            if case .scalar(let v) = s.value, v.isEmpty { continue }
            guard case .map(let entries) = s.value else { throw err(s.line, "'\(section)' needs 'key: value' lines under it") }
            for e in entries {
                rules.append(Rule(expectation: try expectation(e, err: err), required: required, line: e.line))
            }
        }
        if rules.isEmpty, top.first(where: { $0.key == "expect" || $0.key == "prefer" }) == nil {
            throw err(1, "add an 'expect:' (or 'prefer:') section with at least one check")
        }

        var skip: [String] = []
        if let s = top.first(where: { $0.key == "skip" }) {
            for item in s.value.items {
                guard let id = item.string, !id.isEmpty else { continue }
                guard BuiltInChecks.ids.contains(id) else {
                    throw err(s.line, "'\(id)' isn't a built-in check" + suggestion(id, BuiltInChecks.ids) + " (built-in: \(BuiltInChecks.ids.joined(separator: ", ")))")
                }
                skip.append(id)
            }
        }
        return CheckProfile(name: name, description: doc["description"]?.string, file: file, match: match, rules: rules, skip: skip)
    }

    private static func expectation(_ e: YAML.Entry, err: (Int?, String) -> CheckProfileError) throws -> Expectation {
        let v = e.value
        func string() throws -> String {
            guard let s = v.string, !s.isEmpty else { throw err(e.line, "'\(e.key)' needs a value, e.g. \(example(e.key))") }
            return s
        }
        func bool() throws -> Bool {
            guard let b = v.bool else { throw err(e.line, "'\(e.key)' should be true or false") }
            return b
        }
        func strings() throws -> [String] {
            let list = v.items.compactMap(\.string).filter { !$0.isEmpty }
            guard !list.isEmpty, list.count == v.items.count else { throw err(e.line, "'\(e.key)' needs a value or a list, e.g. \(example(e.key))") }
            return list
        }

        switch e.key {
        case "running": return .running(try bool())
        case "version", "build":
            let raw = try string()
            guard let req = VersionRequirement(raw) else {
                throw err(e.line, "can't read '\(raw)' as a version requirement (try \">= 8.1\", \"8.1.*\", or \">= 8, < 9\")")
            }
            return e.key == "version" ? .version(req) : .build(req)
        case "bundle_id": return .bundleID(try string())
        case "team_id": return .teamID(try strings())
        case "signer":
            return .signer(try strings().map { s in
                guard let signer = signerAliases[s.lowercased()] else {
                    throw err(e.line, "unknown signer '\(s)' (use \(signerAliases.keys.sorted().joined(separator: ", ")))")
                }
                return signer
            })
        case "signed": return .signed(try bool())
        case "notarized": return .notarized(try bool())
        case "hardened_runtime": return .hardenedRuntime(try bool())
        case "location": return .location(try strings().map { ($0 as NSString).expandingTildeInPath })
        case "installed_by":
            let names = try strings()
            var kinds: [InstallInfo.Kind] = []
            for n in names {
                guard let k = installAliases[n.lowercased()] else {
                    throw err(e.line, "unknown install source '\(n)' (use \(installAliases.keys.sorted().joined(separator: ", ")))")
                }
                kinds += k
            }
            return .installedBy(kinds, text: names.joined(separator: " or "))
        case "package": return .package(try string())
        case "launchd":
            if let label = v.string {
                guard !label.isEmpty else { throw err(e.line, "'launchd' needs a label, e.g. \(example("launchd"))") }
                return .launchd(label: label, loaded: true, running: nil)
            }
            guard case .map(let entries) = v else { throw err(e.line, "'launchd' needs a label, or { label, loaded, running }") }
            var label: String?, loaded: Bool?, running: Bool?
            for f in entries {
                switch f.key {
                case "label": label = f.value.string
                case "loaded": loaded = f.value.bool; if loaded == nil { throw err(f.line, "'loaded' should be true or false") }
                case "running": running = f.value.bool; if running == nil { throw err(f.line, "'running' should be true or false") }
                default: throw err(f.line, "unknown launchd key '\(f.key)' (use label, loaded, running)")
                }
            }
            return .launchd(label: label, loaded: loaded ?? (running == true ? true : nil), running: running)
        case "listening":
            return .listening(try strings().map { s in
                guard let port = parsePort(s) else { throw err(e.line, "can't read '\(s)' as a port (use 7010, tcp/7010, or udp/5353)") }
                return port
            })
        case "architecture":
            let a = try string().lowercased()
            guard ["native", "arm64", "x86_64", "intel", "rosetta"].contains(a) else {
                throw err(e.line, "architecture should be native, arm64, or x86_64")
            }
            return .architecture(a == "intel" || a == "rosetta" ? "x86_64" : a)
        case "libraries_resolve": return .librariesResolve(try bool())
        case "no_crashes_within":
            let raw = try string()
            guard let d = parseDuration(raw) else { throw err(e.line, "can't read '\(raw)' as a duration (use 90s, 30m, 24h, 7d, or 2w)") }
            return .noCrashesWithin(d, text: raw)
        case "max_memory":
            let raw = try string()
            guard let b = parseBytes(raw) else { throw err(e.line, "can't read '\(raw)' as a size (use 512M, 1.5G, or a number of bytes)") }
            return .maxMemory(b)
        case "max_cpu":
            let raw = try string().replacingOccurrences(of: "%", with: "")
            guard let n = Double(raw), n >= 0 else { throw err(e.line, "max_cpu should be a percentage, e.g. 50") }
            return .maxCPU(n)
        case "user": return .user(try string())
        case "entitlements": return .entitlements(try strings())
        case "files": return .files(try strings().map { ($0 as NSString).expandingTildeInPath })
        case "managed_preferences": return .managedPreferences(try bool())
        default:
            let all = keys.map(\.key)
            throw err(e.line, "unknown check '\(e.key)'" + suggestion(e.key, all) + "; run 'appscope check --keys' for the list")
        }
    }

    static func example(_ key: String) -> String {
        keys.first { $0.key == key }.map { "\(key): \($0.example)" } ?? key
    }

    static let signerAliases: [String: SignatureInfo.Signer] = [
        "apple": .apple, "app_store": .appStore, "appstore": .appStore, "developer_id": .developerID,
        "developerid": .developerID, "development": .development, "adhoc": .adhoc, "ad_hoc": .adhoc, "unsigned": .unsigned,
    ]

    static let installAliases: [String: [InstallInfo.Kind]] = [
        "package": [.package], "pkg": [.package], "homebrew": [.homebrewFormula, .homebrewCask],
        "homebrew_cask": [.homebrewCask], "cask": [.homebrewCask], "homebrew_formula": [.homebrewFormula],
        "formula": [.homebrewFormula], "app_store": [.appStore], "appstore": [.appStore],
        "downloaded": [.downloaded], "system": [.system], "unknown": [.unknown],
    ]

    /// " (did you mean 'version'?)" for a close typo, else "".
    static func suggestion(_ word: String, _ options: [String]) -> String {
        let scored = options.map { ($0, editDistance(word.lowercased(), $0)) }.min { $0.1 < $1.1 }
        guard let (best, d) = scored, d <= max(2, max(word.count, best.count) / 3) else { return "" }
        return " (did you mean '\(best)'?)"
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = row[0]; row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }
}

// MARK: Values

/// `">= 8.1, < 9"`, `"8.1.2"`, `"8.1.*"`, `"!= 8.0.3"`.
public struct VersionRequirement: Sendable, Equatable, CustomStringConvertible {
    public enum Op: String, Sendable { case eq = "=", ne = "!=", gt = ">", ge = ">=", lt = "<", le = "<=", series = "*" }
    public var clauses: [(op: Op, version: String)]
    public var description: String

    public static func == (a: Self, b: Self) -> Bool { a.description == b.description }

    public init?(_ text: String) {
        description = text.trimmingCharacters(in: .whitespaces)
        clauses = []
        for part in description.split(separator: ",") {
            var s = part.trimmingCharacters(in: .whitespaces)
            var op = Op.eq
            for candidate in [Op.ge, .le, .ne, .gt, .lt] where s.hasPrefix(candidate.rawValue) {
                op = candidate; s = String(s.dropFirst(candidate.rawValue.count)); break
            }
            if op == .eq, s.hasPrefix("==") { s = String(s.dropFirst(2)) } else if op == .eq, s.hasPrefix("=") { s = String(s.dropFirst()) }
            s = s.trimmingCharacters(in: .whitespaces)
            if s.hasSuffix(".*") || s.hasSuffix(".x") {
                guard op == .eq else { return nil }
                op = .series; s = String(s.dropLast(2))
            }
            guard s.first?.isNumber == true,
                  s.allSatisfy({ $0.isNumber || $0.isLetter || ".-_ ()".contains($0) }) else { return nil }
            clauses.append((op, s))
        }
        guard !clauses.isEmpty else { return nil }
    }

    public func isSatisfied(by version: String) -> Bool {
        clauses.allSatisfy { c in
            let r = Self.compare(version, c.version)
            switch c.op {
            case .eq: return r == .orderedSame
            case .ne: return r != .orderedSame
            case .gt: return r == .orderedDescending
            case .ge: return r != .orderedAscending
            case .lt: return r == .orderedAscending
            case .le: return r != .orderedDescending
            case .series:
                let want = Self.parts(c.version)
                let have = Self.parts(version)
                return have.count >= want.count && zip(have, want).allSatisfy { Self.comparePart($0, $1) == .orderedSame }
            }
        }
    }

    /// Numeric, component by component: 8.10 > 8.9, 8.1 == 8.1.0.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        var pa = parts(a), pb = parts(b)
        while pa.count < pb.count { pa.append("0") }
        while pb.count < pa.count { pb.append("0") }
        for (x, y) in zip(pa, pb) {
            let r = comparePart(x, y)
            if r != .orderedSame { return r }
        }
        return .orderedSame
    }

    static func parts(_ v: String) -> [String] {
        // "6.0.3 (12345)": the build number in parentheses isn't part of the version.
        let v = v.components(separatedBy: " (").first ?? v
        return v.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" || $0 == " " || $0 == "(" || $0 == ")" }).map(String.init)
    }

    static func comparePart(_ x: String, _ y: String) -> ComparisonResult {
        if let a = Int(x), let b = Int(y) { return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
        return x.compare(y, options: [.numeric, .caseInsensitive])
    }
}

extension CheckProfile {
    /// `7010`, `tcp/7010`, `udp:5353`.
    static func parsePort(_ s: String) -> Port? {
        let t = s.lowercased().replacingOccurrences(of: ":", with: "/")
        let parts = t.split(separator: "/").map(String.init)
        if parts.count == 1, let n = Int(parts[0]), (1...65535).contains(n) { return Port(number: n, proto: nil) }
        if parts.count == 2, ["tcp", "udp"].contains(parts[0]), let n = Int(parts[1]), (1...65535).contains(n) {
            return Port(number: n, proto: parts[0].uppercased())
        }
        return nil
    }

    /// `90s`, `30m`, `24h`, `7d`, `2w`; a bare number is hours.
    public static func parseDuration(_ s: String) -> TimeInterval? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        let units: [(String, Double)] = [("w", 604_800), ("d", 86_400), ("h", 3_600), ("m", 60), ("s", 1)]
        for (u, mult) in units where t.hasSuffix(u) {
            guard let n = Double(t.dropLast(u.count).trimmingCharacters(in: .whitespaces)), n > 0 else { return nil }
            return n * mult
        }
        return Double(t).flatMap { $0 > 0 ? $0 * 3_600 : nil }
    }

    /// `512M`, `1.5G`, `800KB`, `2GiB`, or bytes.
    public static func parseBytes(_ s: String) -> UInt64? {
        var t = s.trimmingCharacters(in: .whitespaces).uppercased()
        for suffix in ["IB", "B"] where t.hasSuffix(suffix) && t.count > suffix.count { t = String(t.dropLast(suffix.count)); break }
        let units: [Character: Double] = ["K": 0x1p10, "M": 0x1p20, "G": 0x1p30, "T": 0x1p40]
        var mult = 1.0
        if let last = t.last, let m = units[last] { mult = m; t = String(t.dropLast()) }
        guard let n = Double(t.trimmingCharacters(in: .whitespaces)), n >= 0 else { return nil }
        let bytes = n * mult
        // UInt64(_:) traps on infinity, NaN and anything past 2^64 (`inf`, `99999999T`).
        guard bytes.isFinite, bytes < 0x1p64 else { return nil }
        return UInt64(bytes)
    }

    /// Shell-style `*` and `?` match; a pattern without wildcards also matches anything inside it
    /// (`/Applications/Zoom.app` matches `/Applications/Zoom.app/Contents/MacOS/zoom.us`).
    public static func pathMatches(_ path: String, pattern: String) -> Bool {
        let p = (pattern as NSString).standardizingPath
        let s = (path as NSString).standardizingPath
        if !p.contains("*") && !p.contains("?") {
            return s.caseInsensitiveCompare(p) == .orderedSame || s.lowercased().hasPrefix(p.lowercased() + "/")
        }
        return fnmatch(p, s, FNM_CASEFOLD) == 0 || fnmatch(p + "/*", s, FNM_CASEFOLD) == 0
    }
}
