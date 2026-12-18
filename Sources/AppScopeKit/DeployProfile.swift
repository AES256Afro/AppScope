import Foundation

/// Builds what an admin needs to deploy an app's current setup to other Macs: a preferences
/// .plist, a .mobileconfig (preferences plus privacy, background-item, system-extension, and
/// notification payloads), a script for config files, and a check profile.
public struct DeployPlan: Codable, Sendable {
    public var appName: String
    public var bundleID: String
    public var appPath: String
    public var teamID: String?
    /// Designated requirement: how privacy payloads recognise the app.
    public var codeRequirement: String?
    public var settings: AppSettings
    /// Keys chosen per domain (default: the ones classed as settings).
    public var selectedKeys: [String: [String]]
    /// Config files chosen for the deploy script (default: all found).
    public var selectedFiles: [String]
    public var options: Options
    public var privacy: [PrivacyService]
    public var backgroundItems: [BackgroundItem]
    public var systemExtensions: [SystemExtension]
    /// What the target Mac needs and where the app came from.
    public var requirements: AppRequirements
    /// Identifies this export: the deploy script records it per user so `--once` runs only once.
    public var exportID: String
    public var exportedAt: Date

    public struct Options: Codable, Sendable, Equatable {
        /// Managed ("Forced": users can't change them) or set once as defaults.
        public var preferenceMode: PreferenceMode = .managed
        public var includePrivacy = true
        public var includeBackgroundItems = true
        public var includeSystemExtensions = true
        public var includeNotifications = false
        /// Put secrets in the exports (off: they're left out or redacted).
        public var includeSecrets = false
        /// "com.aes256.appscope" style prefix for payload identifiers.
        public var identifierPrefix = "com.aes256.appscope"
        public var organization = AppScope.organization
        /// Also apply the preferences from the deploy script (once per user, users can change them
        /// afterwards), for Macs without MDM or before the profile arrives.
        public var preferencesInScript = true
        /// A package will install the deploy script with a login agent: the profile then lists
        /// that agent as a managed login item.
        public var package = false
        public init() {}
    }

    public enum PreferenceMode: String, Codable, Sendable, CaseIterable {
        /// Users can't change them (custom settings payload).
        case managed
        /// Applied once as the user's own values; users can change them afterwards.
        case setOnce = "set-once"
    }

    /// One privacy (TCC) service the app declares it uses.
    public struct PrivacyService: Codable, Sendable, Identifiable, Equatable {
        public var id: String { service }
        /// PPPC service key (SystemPolicyDesktopFolder, Accessibility, …).
        public var service: String
        public var title: String
        /// Info.plist key or entitlement that shows the app uses it.
        public var evidence: String
        /// MDM can only deny this one (Camera, Microphone) or let standard users approve it (Screen Recording).
        public var mdmLimit: String?
        public var included: Bool

        public init(service: String, title: String, evidence: String, mdmLimit: String?, included: Bool) {
            self.service = service; self.title = title; self.evidence = evidence; self.mdmLimit = mdmLimit; self.included = included
        }
    }

    public struct BackgroundItem: Codable, Sendable, Identifiable, Equatable {
        public var id: String { ruleType + ":" + value }
        /// TeamIdentifier, BundleIdentifier, Label, or BundleIdentifierPrefix.
        public var ruleType: String
        public var value: String
        public var comment: String
    }

    public struct SystemExtension: Codable, Sendable, Identifiable, Equatable {
        public var id: String { bundleID }
        public var bundleID: String
        /// NetworkExtension, EndpointSecurityExtension, or DriverExtension.
        public var type: String
        public var path: String
    }
}

public enum DeployError: Error, CustomStringConvertible {
    case notAnApp(String)
    case noBundleID
    case signingFailed(String)

    public var description: String {
        switch self {
        case .notAnApp(let p): return "\(p) isn't an app bundle; configuration profiles need a bundle ID"
        case .noBundleID: return "the app has no bundle identifier"
        case .signingFailed(let s): return "couldn't sign the profile: \(s)"
        }
    }
}

extension DeployPlan {
    public static func make(from profile: InstallProfile, options: Options = Options(),
                            home: String = FileManager.default.homeDirectoryForCurrentUser.path) throws -> DeployPlan {
        guard let appPath = profile.appPath ?? profile.bundle?.path else { throw DeployError.notAnApp(profile.executable) }
        let info = Bundle(path: appPath)?.infoDictionary ?? [:]
        guard let bundleID = info["CFBundleIdentifier"] as? String ?? profile.bundle?.identifier else { throw DeployError.noBundleID }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? profile.bundle?.name
            ?? ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let settings = AppSettings.read(bundleID: bundleID, appName: name, appPath: appPath, home: home)
        let appSig = profile.appPath == profile.bundle?.path ? profile.signature : CodeSignature.inspect(path: appPath, pid: nil, deep: false)
        var selected: [String: [String]] = [:]
        for d in settings.domains where d.scope != .managed {
            selected[d.name, default: []] += d.items.filter { $0.included || (options.includeSecrets && $0.kind == .secret) }.map(\.key)
        }
        let now = Date()
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return DeployPlan(appName: name, bundleID: bundleID, appPath: appPath, teamID: appSig.teamID,
                          codeRequirement: CodeSignature.designatedRequirement(path: appPath),
                          settings: settings, selectedKeys: selected.mapValues { Array(Set($0)).sorted() },
                          selectedFiles: settings.files.filter { $0.skipReason == nil && $0.settingCount > 0 && ($0.format == "JSON" || $0.secretKeys.isEmpty || options.includeSecrets) }.map(\.path),
                          options: options,
                          privacy: privacyServices(info: info, entitlements: appSig.entitlementKeys),
                          backgroundItems: backgroundItems(appPath: appPath, bundleID: bundleID, teamID: appSig.teamID, launchd: profile.launchd),
                          systemExtensions: systemExtensions(appPath: appPath),
                          requirements: AppRequirements.from(profile: profile, appPath: appPath, info: info, signature: appSig),
                          exportID: stamp.string(from: now), exportedAt: now)
    }

    /// Label of the login agent a package installs.
    public var agentLabel: String { "\(options.identifierPrefix).deploy.\(bundleID)" }
    /// Where a package puts the deploy script and its files.
    public var packageFolder: String { "/Library/Application Support/AppScope/Deploy/\(bundleID)" }
    /// The payload identifier of the exported profile, which the check script looks for.
    public var profileIdentifier: String { options.identifierPrefix + "." + bundleID }

    // MARK: Discovery

    /// Usage descriptions in Info.plist (and a few entitlements) → PPPC services.
    static func privacyServices(info: [String: Any], entitlements: [String]) -> [PrivacyService] {
        let map: [(key: String, service: String, title: String, limit: String?)] = [
            ("NSDesktopFolderUsageDescription", "SystemPolicyDesktopFolder", "Desktop folder", nil),
            ("NSDocumentsFolderUsageDescription", "SystemPolicyDocumentsFolder", "Documents folder", nil),
            ("NSDownloadsFolderUsageDescription", "SystemPolicyDownloadsFolder", "Downloads folder", nil),
            ("NSRemovableVolumesUsageDescription", "SystemPolicyRemovableVolumes", "Removable volumes", nil),
            ("NSNetworkVolumesUsageDescription", "SystemPolicyNetworkVolumes", "Network volumes", nil),
            ("NSCalendarsUsageDescription", "Calendar", "Calendars", nil),
            ("NSCalendarsFullAccessUsageDescription", "Calendar", "Calendars", nil),
            ("NSRemindersUsageDescription", "Reminders", "Reminders", nil),
            ("NSRemindersFullAccessUsageDescription", "Reminders", "Reminders", nil),
            ("NSContactsUsageDescription", "AddressBook", "Contacts", nil),
            ("NSPhotoLibraryUsageDescription", "Photos", "Photos", nil),
            ("NSSpeechRecognitionUsageDescription", "SpeechRecognition", "Speech recognition", nil),
            ("NSAppleEventsUsageDescription", "AppleEvents", "Automation (Apple Events)", "needs the target app; add AEReceiver entries by hand"),
            ("NSCameraUsageDescription", "Camera", "Camera", "MDM can only deny this; users still approve it"),
            ("NSMicrophoneUsageDescription", "Microphone", "Microphone", "MDM can only deny this; users still approve it"),
            ("NSAudioCaptureUsageDescription", "ScreenCapture", "Screen and audio recording", "MDM can only let standard users approve it"),
        ]
        var out: [PrivacyService] = []
        for m in map where info[m.key] != nil && !out.contains(where: { $0.service == m.service }) {
            // Apple Events needs a receiver, and the deny-only ones would block the app: leave them out by default.
            out.append(PrivacyService(service: m.service, title: m.title, evidence: m.key, mdmLimit: m.limit, included: m.limit == nil))
        }
        // Always offered, never on by default: the big two.
        out.append(PrivacyService(service: "SystemPolicyAllFiles", title: "Full Disk Access", evidence: "offered for every app", mdmLimit: nil, included: false))
        out.append(PrivacyService(service: "Accessibility", title: "Accessibility", evidence: entitlements.contains("com.apple.security.automation.apple-events") ? "automation entitlement" : "offered for every app", mdmLimit: nil, included: false))
        if info["NSScreenCaptureUsageDescription"] != nil || entitlements.contains("com.apple.security.screen-capture") {
            if !out.contains(where: { $0.service == "ScreenCapture" }) {
                out.append(PrivacyService(service: "ScreenCapture", title: "Screen recording", evidence: "NSScreenCaptureUsageDescription", mdmLimit: "MDM can only let standard users approve it", included: false))
            }
        }
        return out
    }

    /// Managed login items (macOS 13+): the team ID covers everything the vendor signs, plus
    /// each launchd job and login item the app ships, so users can't turn them off.
    static func backgroundItems(appPath: String, bundleID: String, teamID: String?, launchd: LaunchdJob?) -> [BackgroundItem] {
        var out: [BackgroundItem] = []
        let fm = FileManager.default
        var labels: [String] = []
        for sub in ["LaunchAgents", "LaunchDaemons"] {
            let dir = "\(appPath)/Contents/Library/\(sub)"
            for f in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where f.hasSuffix(".plist") {
                if let label = NSDictionary(contentsOfFile: "\(dir)/\(f)")?["Label"] as? String { labels.append(label) }
            }
        }
        if let launchd { labels.append(launchd.label) }
        let loginItems = ((try? fm.contentsOfDirectory(atPath: "\(appPath)/Contents/Library/LoginItems")) ?? []).sorted()
            .compactMap { Bundle(path: "\(appPath)/Contents/Library/LoginItems/\($0)")?.bundleIdentifier }
        guard !labels.isEmpty || !loginItems.isEmpty else { return [] }
        if let teamID { out.append(BackgroundItem(ruleType: "TeamIdentifier", value: teamID, comment: "Everything signed by this team")) }
        for l in Array(Set(labels)).sorted() { out.append(BackgroundItem(ruleType: "Label", value: l, comment: "launchd job")) }
        for b in loginItems { out.append(BackgroundItem(ruleType: "BundleIdentifier", value: b, comment: "login item")) }
        if out.isEmpty { out.append(BackgroundItem(ruleType: "BundleIdentifier", value: bundleID, comment: "the app")) }
        return out
    }

    static func systemExtensions(appPath: String) -> [SystemExtension] {
        let dir = "\(appPath)/Contents/Library/SystemExtensions"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().compactMap { name in
            let path = "\(dir)/\(name)"
            guard let info = Bundle(path: path)?.infoDictionary, let id = info["CFBundleIdentifier"] as? String else { return nil }
            let type: String
            if name.hasSuffix(".dext") || info["IOKitPersonalities"] != nil { type = "DriverExtension" }
            else if info["NSEndpointSecurityMachServiceName"] != nil { type = "EndpointSecurityExtension" }
            else { type = "NetworkExtension" }
            return SystemExtension(bundleID: id, type: type, path: path)
        }
    }

    // MARK: Outputs

    /// The chosen preferences of the app's own domain (and helper domains), merged per domain.
    public func preferences() -> [String: [String: PlistValue]] {
        var out: [String: [String: PlistValue]] = [:]
        // Later scopes (user over system) win, matching what the app sees.
        for d in settings.domains.sorted(by: { order($0.scope) < order($1.scope) }) where d.scope != .managed {
            let keys = Set(selectedKeys[d.name] ?? [])
            for item in d.items where keys.contains(item.key) && (options.includeSecrets || item.kind != .secret) {
                out[d.name, default: [:]][item.key] = item.value
            }
        }
        return out
    }

    private func order(_ s: AppSettings.Scope) -> Int { [.system: 0, .user: 1, .container: 2, .managed: 3][s] ?? 0 }

    /// A plist of the app's own domain: `defaults import <id> file.plist`, or upload to Jamf
    /// (Application & Custom Settings) or Intune (Preference file).
    public func plist(domain: String? = nil) throws -> Data {
        try PlistValue.xml((preferences()[domain ?? bundleID] ?? [:]).mapValues(\.object))
    }

    /// An unsigned .mobileconfig. Jamf and Intune sign profiles when they deliver them; use
    /// `sign(_:identity:)` for one you'll install by hand.
    public func mobileconfig(now: Date = Date()) throws -> Data {
        var payloads: [[String: Any]] = []
        let prefix = profileIdentifier
        func payload(_ type: String, _ name: String, _ suffix: String, _ content: [String: Any]) -> [String: Any] {
            var p = content
            p["PayloadType"] = type
            p["PayloadVersion"] = 1
            p["PayloadIdentifier"] = "\(prefix).\(suffix)"
            p["PayloadUUID"] = UUID().uuidString
            p["PayloadDisplayName"] = name
            return p
        }

        for (domain, values) in preferences().sorted(by: { $0.key < $1.key }) where !values.isEmpty {
            let objects = values.mapValues(\.object)
            switch options.preferenceMode {
            case .managed:
                payloads.append(payload(domain, "\(appName) settings (\(domain))", "prefs.\(domain)", objects))
            case .setOnce:
                let mcx: [String: Any] = [domain: ["Set-Once": [["mcx_data_timestamp": now, "mcx_preference_settings": objects]]]]
                payloads.append(payload("com.apple.ManagedClient.preferences", "\(appName) default settings (\(domain))", "mcx.\(domain)", ["PayloadContent": mcx]))
            }
        }

        let privacy = self.privacy.filter(\.included)
        if options.includePrivacy, !privacy.isEmpty, let req = codeRequirement {
            var services: [String: Any] = [:]
            for s in privacy {
                var entry: [String: Any] = ["Identifier": bundleID, "IdentifierType": "bundleID", "CodeRequirement": req,
                                            "StaticCode": false, "Comment": "\(s.title): from \(s.evidence) (\(AppScope.productName))"]
                switch s.service {
                case "Camera", "Microphone": entry["Authorization"] = "Deny"
                case "ScreenCapture": entry["Authorization"] = "AllowStandardUserToSetSystemService"
                default: entry["Authorization"] = "Allow"
                }
                services[s.service] = [entry]
            }
            payloads.append(payload("com.apple.TCC.configuration-profile-policy", "\(appName) privacy permissions", "pppc", ["Services": services]))
        }

        var items = backgroundItems
        if options.package { items.append(BackgroundItem(ruleType: "Label", value: agentLabel, comment: "AppScope login agent that applies the settings for each user")) }
        if options.includeBackgroundItems, !items.isEmpty {
            let rules = items.map { ["RuleType": $0.ruleType, "RuleValue": $0.value, "Comment": $0.comment] }
            payloads.append(payload("com.apple.servicemanagement", "\(appName) background items", "loginitems", ["Rules": rules]))
        }

        if options.includeSystemExtensions, !systemExtensions.isEmpty, let teamID {
            let types = Dictionary(grouping: systemExtensions, by: \.type).keys.sorted()
            payloads.append(payload("com.apple.system-extension-policy", "\(appName) system extensions", "sysext", [
                "AllowUserOverrides": true,
                "AllowedSystemExtensions": [teamID: systemExtensions.map(\.bundleID)],
                "AllowedSystemExtensionTypes": [teamID: types],
            ]))
        }

        if options.includeNotifications {
            payloads.append(payload("com.apple.notificationsettings", "\(appName) notifications", "notifications", [
                "NotificationSettings": [[
                    "BundleIdentifier": bundleID, "NotificationsEnabled": true, "AlertType": 1, "BadgesEnabled": true,
                    "SoundsEnabled": true, "ShowInLockScreen": true, "ShowInNotificationCenter": true, "CriticalAlertEnabled": false,
                ]],
            ]))
        }

        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": prefix,
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "\(appName) configuration",
            "PayloadDescription": "Settings and permissions for \(appName) (\(bundleID)), exported by \(AppScope.productName) \(AppScope.version) from a working install (export \(exportID)).",
            "PayloadOrganization": options.organization,
            "PayloadScope": "System",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": payloads,
        ]
        return try PlistValue.xml(profile)
    }

    /// Signs a profile with a keychain identity (`security cms -S`), so macOS shows it as verified.
    public static func sign(_ profile: Data, identity: String) throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("appscope-sign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.mobileconfig"), output = dir.appendingPathComponent("out.mobileconfig")
        try profile.write(to: input)
        guard let r = Shell.run("/usr/bin/security", ["cms", "-S", "-N", identity, "-i", input.path, "-o", output.path], timeout: 30),
              r.succeeded, let signed = FileManager.default.contents(atPath: output.path) else {
            throw DeployError.signingFailed("security cms: identity '\(identity)' not found or not usable for signing")
        }
        return signed
    }

    /// A shell script that applies the chosen config files (and, with `preferencesInScript`, the
    /// preferences) for one user. Jamf and Intune run scripts as root; as root it re-runs itself
    /// as the logged-in user (or the user named as its argument), so every write has that user's
    /// rights only. `--once` skips users it has already run for, which is how the package's login
    /// agent covers users who log in later. This user's home path in the files becomes the target
    /// user's. Secrets are left out unless `includeSecrets`.
    public func deployScript(home: String = AppSettings.home) -> String? {
        let files = settings.files.filter { selectedFiles.contains($0.path) }
        let prefs = options.preferencesInScript ? preferences().filter { !$0.value.isEmpty } : [:]
        guard !files.isEmpty || !prefs.isEmpty else { return nil }
        let token = AppSettings.homeToken
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var out = """
        #!/bin/bash
        # Applies \(appName) (\(bundleID)) settings for one user. Exported by \(AppScope.productName) \(AppScope.version), export \(exportID).
        # Run as root from Jamf (Policies › Scripts) or Intune (Devices › macOS › Shell scripts), or as the user.
        #   apply-settings.sh [--once] [user]
        # As root it re-runs itself as the logged-in user (or the user named), so every write has that user's rights only.
        # --once: do nothing if this export was already applied for the user (the package's login agent uses this).
        # Files go to the same place under the user's home; existing files are kept as *.appscope-backup.
        # JSON files are merged into the user's file (its other keys, and its own secrets, stay); other files are replaced.
        # Preferences are written once as the user's own values: they can change them later (a profile can enforce them instead).
        # Paths in the source user's home folder are written as the target user's home.
        set -euo pipefail

        EXPORT_ID=\(q(exportID))
        BUNDLE_ID=\(q(bundleID))
        # Jamf passes the target volume, computer name and user name, then parameters 4 to 11.
        # Parameter 4 may be --once.
        if [ "${1:-}" = "/" ]; then
          JAMF_USER="${3:-}"; JAMF_P4="${4:-}"
          set --
          if [ "$JAMF_P4" = "--once" ]; then set -- --once; fi
          if [ -n "$JAMF_USER" ]; then set -- "$@" "$JAMF_USER"; fi
        fi
        ONCE=0
        if [ "${1:-}" = "--once" ]; then ONCE=1; shift; fi

        if [ "$(id -u)" -eq 0 ]; then
          TARGET_USER="${1:-$(/usr/bin/stat -f%Su /dev/console)}"
          if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ] || [ "$TARGET_USER" = "loginwindow" ] || [ "$TARGET_USER" = "_mbsetupuser" ]; then
            echo "No user logged in; pass a user name as the first argument." >&2; exit 1
          fi
          /usr/bin/id -u "$TARGET_USER" >/dev/null 2>&1 || { echo "No user $TARGET_USER." >&2; exit 1; }
          [ -f "$0" ] || { echo "Run this script from a file, not from standard input." >&2; exit 1; }
          # Root writing into a user's home would follow any symlink the user planted there
          # (config.json -> /etc/sudoers), so the rest runs as that user. MDM agents keep their
          # scripts in folders only root can read: hand the user a copy.
          COPY="$(/usr/bin/mktemp /private/tmp/appscope-apply.XXXXXX)"
          /bin/cat "$0" > "$COPY"
          /usr/sbin/chown "$TARGET_USER" "$COPY"
          /bin/chmod 500 "$COPY"
          ARGS=(); [ "$ONCE" -eq 1 ] && ARGS+=(--once)
          set +e
          /usr/bin/sudo -H -u "$TARGET_USER" /bin/bash "$COPY" "${ARGS[@]+"${ARGS[@]}"}"
          STATUS=$?
          /bin/rm -f "$COPY"
          exit $STATUS
        fi
        TARGET_USER="$(id -un)"
        TARGET_HOME="$(/usr/bin/dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory | /usr/bin/awk '{print $2}')"
        [ -d "$TARGET_HOME" ] || TARGET_HOME="$HOME"
        # A user may aim it at another folder of their own, to try it out first.
        TARGET_HOME="${APPSCOPE_TARGET_HOME:-$TARGET_HOME}"
        MARK="$TARGET_HOME/Library/Application Support/AppScope/Applied/$BUNDLE_ID.$EXPORT_ID"
        if [ "$ONCE" -eq 1 ] && [ -f "$MARK" ]; then echo "Already applied for $TARGET_USER (export $EXPORT_ID)."; exit 0; fi

        write_file() {  # <path relative to home> <base64 contents>: replaces the file (backup kept)
          local dest="$TARGET_HOME/$1" content
          /bin/mkdir -p "$(/usr/bin/dirname "$dest")"
          if [ -f "$dest" ]; then /bin/cp -p "$dest" "$dest.appscope-backup"; fi
          content="$(echo "$2" | /usr/bin/base64 -D; echo x)"
          content="${content%x}"
          printf '%s' "${content//\(token)/$TARGET_HOME}" > "$dest"
          echo "Wrote $dest"
        }

        merge_json() {  # <path relative to home> <base64 JSON>: deep-merges into the existing file (backup kept)
          local dest="$TARGET_HOME/$1"
          /bin/mkdir -p "$(/usr/bin/dirname "$dest")"
          if [ -f "$dest" ]; then /bin/cp -p "$dest" "$dest.appscope-backup"; fi
          /usr/bin/osascript -l JavaScript - "$dest" "$2" "$TARGET_HOME" <<'JXA'
        ObjC.import('Foundation')
        function run(argv) {
          var dest = argv[0]
          var text = $.NSString.alloc.initWithDataEncoding($.NSData.alloc.initWithBase64EncodedStringOptions(argv[1], 0), 4).js
          var home = JSON.stringify(argv[2]).slice(1, -1)
          var incoming = JSON.parse(text.split('\(token)').join(home))
          var existing = {}
          if ($.NSFileManager.defaultManager.fileExistsAtPath(dest)) {
            try { existing = JSON.parse($.NSString.stringWithContentsOfFileEncodingError(dest, 4, null).js) } catch (e) { existing = {} }
          }
          function isObj(v) { return v !== null && typeof v === 'object' && !Array.isArray(v) }
          function merge(a, b) { for (var k in b) { if (isObj(a[k]) && isObj(b[k])) merge(a[k], b[k]); else a[k] = b[k] } return a }
          var out = isObj(existing) ? merge(existing, incoming) : incoming
          if (!$(JSON.stringify(out, null, 2)).writeToFileAtomicallyEncodingError(dest, false, 4, null)) { throw new Error('could not write ' + dest) }
        }
        JXA
          echo "Merged $dest"
        }

        apply_prefs() {  # <domain> <base64 XML plist>: merges these keys into the user's preferences
          /usr/bin/osascript -l JavaScript - "$1" "$2" "$TARGET_HOME" <<'JXA'
        ObjC.import('Foundation')
        function run(argv) {
          var xml = $.NSString.alloc.initWithDataEncoding($.NSData.alloc.initWithBase64EncodedStringOptions(argv[1], 0), 4).js
          var home = argv[2].replace(/&/g, '&amp;').replace(/</g, '&lt;')
          var data = $(xml.split('\(token)').join(home)).dataUsingEncoding(4)
          var incoming = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError(data, 0, null, null)
          var defaults = $.NSUserDefaults.standardUserDefaults
          var merged = $.NSMutableDictionary.dictionary
          var current = defaults.persistentDomainForName(argv[0])
          if (current && !current.isNil()) merged.addEntriesFromDictionary(current)
          merged.addEntriesFromDictionary(incoming)
          defaults.setPersistentDomainForName(merged, argv[0])
        }
        JXA
          echo "Set preferences for $1"
        }


        """
        for (domain, values) in prefs.sorted(by: { $0.key < $1.key }) {
            guard let xml = try? PlistValue.xml(values.mapValues(\.object)) else { continue }
            out += "apply_prefs \(q(domain)) '\(AppSettings.tokenizeHome(xml, home: home).base64EncodedString())'\n"
        }
        for f in files {
            guard let data = AppSettings.deployableContents(of: f, includeSecrets: options.includeSecrets, home: home) else {
                out += "# Skipped \(f.path.abbreviatingHome): it holds secrets (\(f.secretKeys.joined(separator: ", "))) and isn't JSON, so they can't be left out.\n"
                    + "# Export with --include-secrets to deploy it as it is.\n"
                continue
            }
            let rel = f.path.hasPrefix(home + "/") ? String(f.path.dropFirst(home.count + 1)) : f.path
            if !f.secretKeys.isEmpty {
                out += options.includeSecrets ? "# WARNING: contains secrets (\(f.secretKeys.joined(separator: ", ")))\n"
                    : "# Secrets left out (the target keeps its own): \(f.secretKeys.joined(separator: ", "))\n"
            }
            if !f.stateKeys.isEmpty { out += "# Left out (this Mac's state): \(f.stateKeys.joined(separator: ", "))\n" }
            if f.homePathCount > 0 { out += "# \(f.homePathCount) path\(f.homePathCount == 1 ? "" : "s") in the home folder, written for the target user\n" }
            out += (f.format == "JSON" ? "merge_json" : "write_file") + " \(q(rel)) '\(data.base64EncodedString())'\n"
        }
        // Comments name keys and paths; this user's home shows as ~ there.
        out = out.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.hasPrefix("#") ? line.replacingOccurrences(of: home + "/", with: "~/").replacingOccurrences(of: home, with: "~") : String(line)
        }.joined(separator: "\n")
        out += """

        /bin/mkdir -p "$(/usr/bin/dirname "$MARK")"
        /bin/date -u +%Y-%m-%dT%H:%M:%SZ > "$MARK"
        echo "Applied \(appName) settings for $TARGET_USER (export $EXPORT_ID)."

        """
        return out
    }

    /// File names in an export folder.
    public enum FileName {
        public static let script = "apply-settings.sh"
        public static let checkProfile = "check-profile.yaml"
        public static let jamfCheck = "jamf-extension-attribute.sh"
        public static let intuneCheck = "intune-custom-attribute.sh"
        public static let guide = "guide.html"
        public static let readme = "README.txt"
        public static let plan = "deploy-plan.json"
    }

    /// Writes everything into `folder`: <id>.mobileconfig, <id>.plist, apply-settings.sh,
    /// check-profile.yaml, the Jamf and Intune check scripts, guide.html, README.txt and
    /// deploy-plan.json; with `package`, also the .pkg; with `guide` false, no guide.html (README.txt
    /// is always written). Returns the files written. `home` is the home folder the plan was made from
    /// (the one passed to `make`), which becomes each target user's.
    @discardableResult
    public func write(to folder: URL, profile: InstallProfile, sign identity: String? = nil,
                      package: DeployPackage.Request? = nil, guide: Bool = true, home: String = AppSettings.home) throws -> [URL] {
        var plan = self
        if package != nil { plan.options.package = true }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [URL] = []
        func save(_ name: String, _ data: Data, executable: Bool = false) throws {
            let url = folder.appendingPathComponent(name)
            let h = try EvidenceFolder.createForWriting(url)
            h.write(data)
            try h.close()
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            written.append(url)
        }
        if !(plan.preferences()[bundleID] ?? [:]).isEmpty { try save("\(bundleID).plist", try plan.plist()) }
        var config = try plan.mobileconfig()
        if let identity { config = try Self.sign(config, identity: identity) }
        try save("\(bundleID).mobileconfig", config)
        if let script = plan.deployScript(home: home) { try save(FileName.script, Data(script.utf8), executable: true) }
        try save(FileName.checkProfile, Data(CheckProfile.baseline(from: profile).utf8))
        try save(FileName.jamfCheck, Data(plan.checkScript(for: .jamf, home: home).utf8), executable: true)
        try save(FileName.intuneCheck, Data(plan.checkScript(for: .intune, home: home).utf8), executable: true)
        var pkg: DeployPackage.Result?
        if let package {
            pkg = try DeployPackage.build(plan: plan, exportFolder: folder, request: package, home: home)
            written.append(pkg!.url)
        }
        let names = written.map(\.lastPathComponent) + (guide ? [FileName.guide] : []) + [FileName.readme, FileName.plan]
        if guide { try save(FileName.guide, Data(ExportGuide.html(plan: plan, files: names, signedProfile: identity != nil, package: pkg).utf8)) }
        try save(FileName.readme, Data(plan.readme(files: names, signed: identity != nil, package: pkg).utf8))
        // A review file: this user's home shows as ~.
        let report = String(decoding: try LogExport.encoder(pretty: true).encode(plan.redactedForReport()), as: UTF8.self)
        try save(FileName.plan, Data(report.replacingOccurrences(of: home + "/", with: "~/").utf8))
        return written
    }

    /// The plan with secret values blanked, for reports.
    public func redactedForReport() -> DeployPlan {
        var copy = self
        for i in copy.settings.domains.indices {
            for j in copy.settings.domains[i].items.indices where copy.settings.domains[i].items[j].kind == .secret {
                copy.settings.domains[i].items[j].value = .string("REDACTED")
            }
        }
        return copy
    }

    public func summary() -> [String] {
        let prefs = preferences()
        var out: [String] = []
        let count = prefs.values.reduce(0) { $0 + $1.count }
        out.append("Preferences: \(count) setting\(count == 1 ? "" : "s") in \(prefs.count) domain\(prefs.count == 1 ? "" : "s") (\(options.preferenceMode == .managed ? "managed: users can't change them" : "set once: users can change them"))")
        let skipped = settings.domains.flatMap(\.items).filter { !$0.included }
        if !skipped.isEmpty {
            out.append("  left out: \(skipped.filter { $0.kind == .secret }.count) secret, \(skipped.filter { $0.kind == .state }.count) per-Mac state")
        }
        if options.includePrivacy {
            let p = privacy.filter(\.included)
            out.append("Privacy (PPPC): " + (p.isEmpty ? "none" : p.map(\.title).joined(separator: ", ")) + (codeRequirement == nil ? " (no code requirement: unsigned app, payload skipped)" : ""))
        }
        if options.includeBackgroundItems, !backgroundItems.isEmpty { out.append("Background items: " + backgroundItems.map { "\($0.ruleType) \($0.value)" }.joined(separator: ", ")) }
        if options.includeSystemExtensions, !systemExtensions.isEmpty { out.append("System extensions: " + systemExtensions.map { "\($0.bundleID) (\($0.type))" }.joined(separator: ", ")) }
        if options.includeNotifications { out.append("Notifications: allowed (alerts, badges, sounds)") }
        let files = settings.files.filter { selectedFiles.contains($0.path) }
        if !files.isEmpty {
            out.append("Config files (\(FileName.script), not the profile): " + files.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", "))
            let home = files.reduce(0) { $0 + $1.homePathCount }
            if home > 0 { out.append("  \(home) home-folder path\(home == 1 ? "" : "s") rewritten for each target user") }
        }
        return out + settings.notes
    }

    func readme(files: [String], signed: Bool, package: DeployPackage.Result?) -> String {
        var out = """
        \(appName) \(requirements.version ?? "") (\(bundleID)): deployment files
        Exported by \(AppScope.productName) \(AppScope.version), export \(exportID).\(files.contains(FileName.guide) ? " Open guide.html for the full guide." : "")

        \(summary().map { "  " + $0 }.joined(separator: "\n"))

        FILES

        """
        for a in ExportArtifact.all(for: self, package: package, signedProfile: signed) where files.contains(a.file) {
            out += "  \(a.file)\n    \(a.what)\n"
            for s in a.howTo { out += "    \(s.platform): \(s.text)\n" }
            out += "\n"
        }
        out += """
        WHAT THIS EXPORT CAN'T CARRY
        \(ExportArtifact.limits(for: self).map { "  - " + $0 }.joined(separator: "\n"))

        """
        return out
    }
}
