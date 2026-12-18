import Foundation

/// An app's current settings, as found on this Mac: its preferences domains (which a
/// configuration profile can manage) and config files (which a profile can't; they need a
/// script or package).
public struct AppSettings: Codable, Sendable {
    public var bundleID: String
    public var appName: String
    public var domains: [Domain]
    public var files: [ConfigFile]
    public var notes: [String]

    public struct Domain: Codable, Sendable, Identifiable {
        public var id: String { name + "|" + scope.rawValue }
        public var name: String
        public var scope: Scope
        public var path: String
        public var items: [Item]
    }

    public enum Scope: String, Codable, Sendable {
        /// ~/Library/Preferences
        case user
        /// ~/Library/Containers/<id>/Data/Library/Preferences (sandboxed apps)
        case container
        /// /Library/Preferences (every user)
        case system
        /// /Library/Managed Preferences: already set by MDM
        case managed
    }

    public struct Item: Codable, Sendable, Identifiable {
        public var id: String { key }
        public var key: String
        public var value: PlistValue
        public var kind: Kind
        /// Why it's not included by default.
        public var reason: String?
        /// Included in exports unless changed.
        public var included: Bool { kind == .setting }
    }

    public enum Kind: String, Codable, Sendable {
        /// A real setting: deploy it.
        case setting
        /// Looks like a token, password, or key: never included unless asked.
        case secret
        /// Window positions, timestamps, IDs, caches: specific to this Mac or user.
        case state
    }

    public struct ConfigFile: Codable, Sendable, Identifiable {
        public var id: String { path }
        public var path: String
        public var size: Int
        public var format: String
        /// Keys whose values look secret (redacted in deploy scripts unless asked).
        public var secretKeys: [String]
        /// Keys that are this Mac's state (timestamps, PIDs, device names): left out of deploy scripts.
        public var stateKeys: [String] = []
        /// Settings left once state and secrets are removed (non-JSON files count as 1).
        public var settingCount: Int = 1
        /// Places that hold this user's home folder path; the deploy script rewrites them to the target user's.
        public var homePathCount: Int = 0
        /// Why it isn't selected by default (runtime state, nothing left to deploy).
        public var skipReason: String?
    }
}

extension AppSettings {
    /// Reads the app's settings for the current user (or `home`).
    public static func read(bundleID: String, appName: String, appPath: String? = nil,
                            home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> AppSettings {
        var domains: [Domain] = []
        var notes: [String] = []
        let fm = FileManager.default

        func add(_ name: String, _ scope: Scope, _ path: String, _ values: [String: PlistValue]?) {
            guard let values, !values.isEmpty else { return }
            let items = values.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
                let (kind, reason) = classify(key: key, value: values[key]!, home: home)
                return Item(key: key, value: values[key]!, kind: kind, reason: reason)
            }
            domains.append(Domain(name: name, scope: scope, path: path, items: items))
        }

        let container = "\(home)/Library/Containers/\(bundleID)/Data/Library/Preferences/\(bundleID).plist"
        let userPlist = "\(home)/Library/Preferences/\(bundleID).plist"
        if fm.fileExists(atPath: container) {
            add(bundleID, .container, container, PlistValue.read(file: container))
        }
        // cfprefsd has the latest values (files can lag); fall back to the file.
        add(bundleID, .user, userPlist, userPreferences(bundleID) ?? PlistValue.read(file: userPlist))
        let system = "/Library/Preferences/\(bundleID).plist"
        add(bundleID, .system, system, PlistValue.read(file: system))
        for path in InstallSource.managedPreferences(bundleID: bundleID, user: NSUserName()) {
            add(bundleID, .managed, path, PlistValue.read(file: path))
        }
        // Helper domains that share the app's ID as a prefix (com.vendor.app.helper).
        if let names = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Preferences") {
            for n in names.sorted() where n.hasPrefix(bundleID + ".") && n.hasSuffix(".plist") {
                let domain = String(n.dropLast(6))
                guard domain != bundleID else { continue }
                add(domain, .user, "\(home)/Library/Preferences/\(n)", PlistValue.read(file: "\(home)/Library/Preferences/\(n)"))
            }
        }
        if domains.contains(where: { $0.scope == .managed }) {
            notes.append("Some settings are already managed by MDM (/Library/Managed Preferences); an exported profile would overlap them.")
        }

        let files = configFiles(bundleID: bundleID, appName: appName, home: home)
        if !files.isEmpty {
            let useful = files.filter { $0.skipReason == nil && $0.settingCount > 0 }.count
            notes.append("\(files.count) config file\(files.count == 1 ? "" : "s") in Application Support (a profile can't set these): "
                         + (useful == files.count ? "all go in apply-settings.sh." : "\(useful) hold settings and go in apply-settings.sh; the rest only hold this Mac's runtime state."))
        }
        if domains.allSatisfy({ $0.items.allSatisfy { !$0.included } }), files.isEmpty {
            notes.append("No deployable settings found. The app may use defaults until changed, or store settings somewhere AppScope doesn't look (a database, the keychain, or a server).")
        }
        return AppSettings(bundleID: bundleID, appName: appName, domains: domains, files: files, notes: notes)
    }

    static func userPreferences(_ id: String) -> [String: PlistValue]? {
        let domain = id as CFString
        guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String], !keys.isEmpty,
              let values = CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any]
        else { return nil }
        return values.compactMapValues(PlistValue.init)
    }

    // MARK: Classifying

    static let secretWords = ["token", "password", "passwd", "secret", "apikey", "api_key", "api-key", "credential",
                              "auth", "cookie", "session", "privatekey", "private_key", "bearer", "jwt", "refresh", "license"]

    static func isSecretKey(_ key: String) -> Bool {
        let k = key.lowercased().replacingOccurrences(of: " ", with: "")
        if k.hasSuffix("key") && (k.contains("api") || k.contains("private") || k.contains("access") || k.contains("secret")) { return true }
        return secretWords.contains { k.contains($0) } && !k.contains("author") && !k.hasSuffix("enabled") && !k.hasSuffix("url")
    }

    /// Whether a preference is a deployable setting, a secret, or per-Mac state.
    static func classify(key: String, value: PlistValue, home: String = AppSettings.home) -> (Kind, String?) {
        if isSecretKey(key) { return (.secret, "looks like a credential") }
        if case .string(let s) = value, isUUID(s) || isPrefixedID(s) { return (.state, "a unique ID") }
        if case .string(let s) = value, looksLikeSecretValue(s) { return (.secret, "value looks like a token or key") }
        if containsSecret(value) { return (.secret, "holds a credential further down") }
        let k = key.lowercased()
        let statePrefixes = ["nswindow", "nssplitview", "nsnavpanel", "nsnavlast", "nsstatusitem", "nstoolbar", "nstableview",
                             "nsoutlineview", "webkit", "webview", "apple", "com.apple.", "nsosplitview", "mscrash", "sentry"]
        if statePrefixes.contains(where: { k.hasPrefix($0) }) { return (.state, "window or system state") }
        // AppKit, Electron, and Sparkle write these themselves; they aren't the app's settings.
        if key.hasPrefix("NS") || key.hasPrefix("Apple") || key.hasPrefix("SK") || key.hasPrefix("SU") || key.hasPrefix("MS") && key.contains("AppCenter") {
            return (.state, "written by macOS frameworks")
        }
        let stateWords = ["lastcheck", "lastrun", "lastlaunch", "lastupdate", "lastopened", "lastused", "lastseen", "lastsync",
                          "timestamp", "launchcount", "firstlaunch", "firstrun", "installid", "install_id", "deviceid", "device_id",
                          "machineid", "clientid", "userid", "user_id", "accountid", "account_id", "anonymousid", "telemetryid", "uuid", "cache", "frame",
                          "windowposition", "windowsize", "recent", "history", "sufeedurl", "suhasl", "sulast", "suupdategroup"]
        if stateWords.contains(where: { k.contains($0) }) { return (.state, "specific to this Mac or user") }
        switch value {
        case .date: return (.state, "a date (usually a timestamp)")
        case .data(let d) where d.count > 256: return (.state, "binary data")
        case .string(let s) where isTempPath(s): return (.state, "a temporary folder")
        case .string(let s) where isDateString(s): return (.state, "a date (usually a timestamp)")
        default: break
        }
        // A profile can't rewrite a path per user, so a value naming this user's home stays here.
        if mentionsHome(value, home: home) { return (.state, "a path in this user's home folder") }
        return (.setting, nil)
    }

    public static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    static func isUUID(_ s: String) -> Bool {
        s.range(of: #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#, options: .regularExpression) != nil
    }

    /// A key that embeds an account, device, or session ID (`<uuid>`, `<uuid>:<uuid>`, `session_01…`):
    /// whatever sits under it belongs to one account or Mac.
    static func isIDKey(_ k: String) -> Bool {
        k.range(of: #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, options: .regularExpression) != nil
            || isPrefixedID(k)
    }

    /// A whole value such as "acct_7f3a9c2e1b5d". Paths that merely contain a UUID stay settings.
    static func isPrefixedID(_ s: String) -> Bool {
        s.range(of: #"^(session|sess|sub|acct|user|org|device)_[A-Za-z0-9]{12,}$"#, options: .regularExpression) != nil
    }

    static func isTempPath(_ s: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains { s.hasPrefix($0) } || s == "/tmp" || s == "/private/tmp"
    }

    static func isDateString(_ s: String) -> Bool {
        s.range(of: #"^\d{4}-\d{2}-\d{2}([T ][0-9:.]+(Z|[+-]\d{2}:?\d{2})?)?$"#, options: .regularExpression) != nil
    }

    /// Milliseconds since 1970, between 2001 and 2100: a timestamp, not a setting. (Seconds are
    /// left alone: too many real settings, such as sizes in bytes, fall in that range.)
    static func isEpochMilliseconds(_ v: Any) -> Bool {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        return (978_307_200_000...4_102_444_800_000).contains(n.doubleValue)
    }

    /// Whether `value` holds this user's home folder path anywhere, in a key or a string.
    static func mentionsHome(_ value: PlistValue, home: String) -> Bool {
        switch value {
        case .string(let s): return pointsInto(s, home: home)
        case .dict(let d): return d.contains { pointsInto($0.key, home: home) || mentionsHome($0.value, home: home) }
        case .array(let a): return a.contains { mentionsHome($0, home: home) }
        default: return false
        }
    }

    static func pointsInto(_ s: String, home: String) -> Bool {
        guard home.count > 1, let r = s.range(of: home) else { return false }
        return r.upperBound == s.endIndex || "/\"' \t".contains(s[r.upperBound])
    }

    /// Whether a dictionary or array holds a secret at any depth (`Accounts = {work = {token = …}}`).
    static func containsSecret(_ value: PlistValue) -> Bool {
        switch value {
        case .dict(let d): return d.contains { isSecretKey($0.key) || containsSecret($0.value) }
        case .array(let a): return a.contains(where: containsSecret)
        case .string(let s): return looksLikeSecretValue(s)
        default: return false
        }
    }

    /// Long random-looking strings: `sk-…`, JWTs, 32+ characters of base64/hex.
    static func looksLikeSecretValue(_ s: String) -> Bool {
        // A file path, however long and random-looking its folder names, isn't a credential.
        if s.hasPrefix("/") || s.hasPrefix("~/") { return false }
        if s.hasPrefix("sk-") || s.hasPrefix("ghp_") || s.hasPrefix("xox") || s.hasPrefix("eyJ") { return s.count > 20 }
        guard s.count >= 32, !s.contains(" "), !s.contains("/") || s.count > 60 else { return false }
        let letters = s.filter(\.isLetter).count, digits = s.filter(\.isNumber).count
        return letters > 8 && digits > 4
    }

    // MARK: Config files

    /// Placeholder for the source user's home folder in exported files; the deploy script puts
    /// the target user's home in its place.
    public static let homeToken = "@@APPSCOPE_HOME@@"

    /// JSON, YAML, INI, TOML, XML, and .conf files near the top of the app's Application Support
    /// folder (and its container's), up to 1 MB each.
    static func configFiles(bundleID: String, appName: String, home: String) -> [ConfigFile] {
        let fm = FileManager.default
        let roots = ["\(home)/Library/Application Support/\(appName)", "\(home)/Library/Application Support/\(bundleID)",
                     "\(home)/Library/Containers/\(bundleID)/Data/Library/Application Support"]
        let extensions = ["json": "JSON", "yaml": "YAML", "yml": "YAML", "ini": "INI", "toml": "TOML", "conf": "conf", "cfg": "conf", "xml": "XML"]
        let skipDirs: Set<String> = ["Cache", "Caches", "Code Cache", "GPUCache", "Crashpad", "logs", "Logs", "IndexedDB",
                                     "Local Storage", "Session Storage", "Service Worker", "blob_storage", "WebStorage", "DawnGraphiteCache",
                                     "DawnWebGPUCache", "GPUPersistentCache", "Shared Dictionary", "sentry", "VideoDecodeStats", "databases"]
        var found: [ConfigFile] = []
        var seen = Set<String>()
        for root in roots where fm.fileExists(atPath: root) {
            var queue = [(root, 0)]
            while let (dir, depth) = queue.first {
                queue.removeFirst()
                for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where !name.hasPrefix(".") {
                    let path = dir + "/" + name
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                    if isDir.boolValue {
                        if depth < 1, !skipDirs.contains(name) { queue.append((path, depth + 1)) }
                        continue
                    }
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard let format = extensions[ext], !seen.contains(path),
                          let attrs = try? fm.attributesOfItem(atPath: path), let size = attrs[.size] as? Int, size > 0, size <= 1_048_576
                    else { continue }
                    // State files that only look like config.
                    let lower = name.lowercased()
                    if ["window-state", "windowstate", "probe", "worktrees", "history", "cache", "session", "state.json", "-lock", "journal"].contains(where: lower.contains) { continue }
                    seen.insert(path)
                    let keys = jsonKeys(in: path, format: format)
                    var file = ConfigFile(path: path, size: size, format: format,
                                          secretKeys: keys?.secret ?? textSecretKeys(in: path),
                                          stateKeys: keys?.state ?? [], settingCount: keys?.settings ?? 1)
                    file.homePathCount = homeMentions(in: path, home: home)
                    let relative = String(path.dropFirst(root.count + 1))
                    if let why = runtimeReason(relative: relative) { file.skipReason = why }
                    else if file.settingCount == 0 { file.skipReason = "only this Mac's state" }
                    found.append(file)
                }
            }
        }
        return found
    }

    /// Files an app rewrites while it runs (marks, downloads in progress, temp lists, device
    /// registries): never what an admin wants to push. Judged by name, since their contents
    /// look like any other JSON.
    static func runtimeReason(relative: String) -> String? {
        let lower = relative.lowercased()
        let words = ["last-", "last_", "lastrun", "-marks", "_marks", "under-way", "in-progress", "inprogress", "pending", "queue",
                     "temp-", "-temp", "_temp", "temp_", "tmp", "shadow", "registry", "-ids.", "_ids.", "download", "-parts", "upload", "crash", "telemetry",
                     "analytics", "metrics", "usage", "stats", "tokens", "-runtime", "runtime-", ".pid", "lockfile", "heartbeat"]
        guard let hit = words.first(where: lower.contains) else { return nil }
        return "runtime file (name has \u{201C}\(hit.trimmingCharacters(in: CharacterSet(charactersIn: "-_.")))\u{201D})"
    }

    static let jsonStateWords = ["updater", "epoch", "pid", "devicename", "hostname", "staged", "persisted", "tracked",
                                 "lastquit", "cleanup", "first_launch", "firstlaunch", "launched", "instance", "sessions"]

    /// Leaf keys of a JSON config file, sorted into secret, state, and settings.
    static func jsonClass(_ key: String, _ value: Any) -> Kind {
        if isEpochMilliseconds(value) { return .state }
        if let s = value as? String, isUUID(s) || isTempPath(s) || isDateString(s) { return .state }
        // A list of IDs or temporary folders is state as a whole.
        if let a = value as? [Any], !a.isEmpty, a.allSatisfy({ ($0 as? String).map { isUUID($0) || isTempPath($0) } ?? false }) { return .state }
        let plist = PlistValue(value) ?? .string("")
        if case .string(let s) = plist, isSecretKey(key) || looksLikeSecretValue(s) { return .secret }
        let k = key.lowercased()
        if jsonStateWords.contains(where: k.contains) || k.hasSuffix("_at") || key.hasSuffix("At") || k.hasSuffix("_ms") || k.hasSuffix("ms") && key.dropLast(2).last?.isLowercase == true {
            return .state
        }
        // Paths in this user's home are rewritten for the target user, so they stay settings here.
        let (kind, _) = classify(key: key, value: plist, home: "")
        return kind
    }

    /// Dotted paths of a JSON file's secret and state keys, and how many settings remain. A
    /// root that is itself secret or state is reported as "(whole file)".
    static func jsonKeys(in path: String, format: String) -> (secret: [String], state: [String], settings: Int)? {
        guard format == "JSON", let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return jsonKeys(of: obj)
    }

    static let wholeFile = "(whole file)"

    static func jsonKeys(of obj: Any) -> (secret: [String], state: [String], settings: Int) {
        var secret: [String] = [], state: [String] = [], settings = 0
        let versionKeys: Set<String> = ["v", "version", "schemaversion", "schema_version", "_version", "formatversion"]
        var onlyVersions = true
        func walk(_ v: Any, _ prefix: String, _ key: String) {
            let name = prefix.isEmpty ? wholeFile : prefix
            if let d = v as? [String: Any] {
                if d.isEmpty { return }
                // A whole object named like state (updaterRunningInstance) is state, and so is one
                // keyed by an account or device ID.
                if !key.isEmpty, jsonStateWords.contains(where: key.lowercased().contains) || isIDKey(key) { state.append(name); return }
                for (k, sub) in d { walk(sub, prefix.isEmpty ? k : prefix + "." + k, k) }
                return
            }
            if let a = v as? [Any], a.isEmpty { return }
            if !key.isEmpty, isIDKey(key) { state.append(name); return }
            switch jsonClass(key, v) {
            case .secret: secret.append(name)
            case .state: state.append(name)
            case .setting:
                settings += 1
                if !versionKeys.contains(key.lowercased()) { onlyVersions = false }
            }
        }
        walk(obj, "", "")
        // `{"v": 3}` once the per-account part is gone: nothing worth deploying.
        return (secret.sorted(), state.sorted(), onlyVersions ? 0 : settings)
    }

    /// Keys of a YAML, INI, TOML, .conf or XML file whose name or value looks like a credential.
    /// A line scan, not a parser: it only has to notice secrets, never to rewrite the file.
    static func textSecretKeys(in path: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var found = Set<String>()
        let assignment = try! NSRegularExpression(pattern: #"^\s*-?\s*["']?([A-Za-z0-9_.\- ]+?)["']?\s*[:=]\s*(.*)$"#)
        let element = try! NSRegularExpression(pattern: #"<([A-Za-z_][\w.\-]*)[^>]*>([^<]*)</\1>"#)
        let keyElement = try! NSRegularExpression(pattern: #"<key>([^<]+)</key>\s*<string>([^<]*)</string>"#)
        for line in text.split(whereSeparator: \.isNewline) {
            let s = String(line), ns = s as NSString
            for re in [assignment, element, keyElement] {
                for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
                    if value.isEmpty { continue }
                    if isSecretKey(key) || looksLikeSecretValue(value) { found.insert(key) }
                }
            }
        }
        return found.sorted()
    }

    /// How many times the file names `home` as a path (keys and values alike).
    static func homeMentions(in path: String, home: String) -> Int {
        guard home.count > 1, let data = FileManager.default.contents(atPath: path) else { return 0 }
        let text = String(decoding: data, as: UTF8.self)
        return homePattern(home).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// `home` as a whole path component, plain or with JSON-escaped slashes.
    static func homePattern(_ home: String) -> NSRegularExpression {
        let plain = NSRegularExpression.escapedPattern(for: home)
        let escaped = NSRegularExpression.escapedPattern(for: home.replacingOccurrences(of: "/", with: "\\/"))
        return try! NSRegularExpression(pattern: "(?:\(plain)|\(escaped))(?=[/\\\\\"' \\t\\n<,;:]|$)")
    }

    /// Replaces this user's home path with `homeToken`, so the file can be written for any user.
    public static func tokenizeHome(_ data: Data, home: String) -> Data {
        guard home.count > 1, let text = String(data: data, encoding: .utf8) else { return data }
        let re = homePattern(home)
        let out = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: homeToken))
        return Data(out.utf8)
    }

    /// The file as it should be deployed: state keys and (unless asked) secrets removed, so a
    /// merge on the target keeps that Mac's own values for them, and this user's home folder
    /// replaced by `homeToken`. Formats other than JSON can't be rewritten safely, so one holding
    /// secrets is withheld (`nil`) unless `includeSecrets`; so is a file that is wholly state.
    public static func deployableContents(of file: ConfigFile, includeSecrets: Bool = false,
                                          home: String = AppSettings.home) -> Data? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        if file.format != "JSON", !file.secretKeys.isEmpty, !includeSecrets { return nil }
        let drop = Set(file.stateKeys).union(includeSecrets ? [] : file.secretKeys)
        if drop.contains(wholeFile) { return nil }
        guard file.format == "JSON", !drop.isEmpty, let obj = try? JSONSerialization.jsonObject(with: data) else {
            return tokenizeHome(data, home: home)
        }
        func scrub(_ v: Any, _ prefix: String) -> Any? {
            if drop.contains(prefix), !prefix.isEmpty { return nil }
            if let d = v as? [String: Any] {
                var out: [String: Any] = [:]
                for (k, sub) in d { if let kept = scrub(sub, prefix.isEmpty ? k : prefix + "." + k) { out[k] = kept } }
                return out
            }
            return v
        }
        guard let cleaned = scrub(obj, ""),
              let json = try? JSONSerialization.data(withJSONObject: cleaned, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return tokenizeHome(json, home: home)
    }

}
