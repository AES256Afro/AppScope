import Foundation
import AppScopeKit

struct ExportConfigCommand {
    static let usage = """
    USAGE: appscope export-config <pid | name> [options]
           appscope export-config --path <app> [options]

    Export an app's current setup so other Macs can get the same one: its preferences as a
    .plist and a .mobileconfig (plus privacy, background-item, system-extension, and
    notification payloads), a script for config files a profile can't set, and a check
    profile. Upload the .mobileconfig to Jamf or Intune.

    By default everything goes to <captures>/<app>/Deploy/<date_time>/.

    OPTIONS:
          --list                 Show what was found and what would be exported; write nothing
          --json                 With --list: machine-readable
      -o, --out <dir>            Write the files here instead
          --mobileconfig <file>  Write only the profile, to this file
          --plist <file>         Write only the preferences plist, to this file
          --set-once             Apply preferences once (users can change them) instead of managing them
          --only <keys>          Export only these preference keys (comma-separated)
          --add <keys>           Also export these keys (e.g. ones classed as per-Mac state)
          --skip <keys>          Leave these keys out
          --include-secrets      Include values that look like tokens or passwords (off by default)
          --privacy <services>   Privacy services to allow: auto (default), none, or a list such as
                                 desktop,documents,downloads,full-disk,accessibility,calendar,contacts
          --notifications        Add a payload allowing its notifications
          --no-background        Leave out managed login items
          --no-files             Leave out the config-file deploy script
          --org <name>           PayloadOrganization (default: the owner in branding)
          --prefix <id>          Payload identifier prefix (default: \(AppScope.preferencesDomain))
          --sign <identity>      Sign the profile with this keychain identity (security cms)
      -h, --help                 Show this help

    EXAMPLES:
      appscope export-config Claude --list
      appscope export-config Claude --set-once --privacy desktop,documents,downloads
      appscope export-config --path "/Applications/Zoom.app" --mobileconfig zoom.mobileconfig

    NOTES:
      Configuration profiles only set preferences an app reads through macOS preferences.
      Settings kept in JSON or other files (common for Electron apps) go in deploy-config-files.sh.
      Privacy payloads can't grant Camera or Microphone (MDM can only deny them).
    """

    enum Target { case pid(Int32), search(String), path(String) }

    var target: Target
    var list = false
    var json = false
    var out: String?
    var mobileconfigPath: String?
    var plistPath: String?
    var only: [String]?
    var add: [String] = []
    var skip: [String] = []
    var privacy: String = "auto"
    var noFiles = false
    var sign: String?
    var options = DeployPlan.Options()

    init(_ args: inout Arguments) throws {
        let path = try args.option("--path")
        list = args.flag("--list")
        json = args.flag("--json")
        out = try args.option("-o", "--out")
        mobileconfigPath = try args.option("--mobileconfig")
        plistPath = try args.option("--plist")
        if args.flag("--set-once") { options.preferenceMode = .setOnce }
        func keys(_ s: String?) -> [String]? { s.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
        only = keys(try args.option("--only"))
        add = keys(try args.option("--add")) ?? []
        skip = keys(try args.option("--skip")) ?? []
        options.includeSecrets = args.flag("--include-secrets")
        privacy = try args.option("--privacy") ?? "auto"
        options.includeNotifications = args.flag("--notifications")
        options.includeBackgroundItems = !args.flag("--no-background")
        noFiles = args.flag("--no-files")
        if let org = try args.option("--org") { options.organization = org }
        if let prefix = try args.option("--prefix") { options.identifierPrefix = prefix }
        sign = try args.option("--sign")
        let positional = args.popCommand()
        try args.finish()
        switch (path, positional) {
        case let (p?, nil): target = .path(p)
        case let (nil, t?): target = Int32(t).map(Target.pid) ?? .search(t)
        case (nil, nil): throw UsageError("give a PID, an app name, or --path")
        case (_?, _?): throw UsageError("give either a process or --path, not both")
        }
        if json, !list { throw UsageError("--json goes with --list") }
    }

    static let privacyAliases: [String: String] = [
        "desktop": "SystemPolicyDesktopFolder", "documents": "SystemPolicyDocumentsFolder", "downloads": "SystemPolicyDownloadsFolder",
        "full-disk": "SystemPolicyAllFiles", "fda": "SystemPolicyAllFiles", "accessibility": "Accessibility",
        "removable": "SystemPolicyRemovableVolumes", "network-volumes": "SystemPolicyNetworkVolumes", "calendar": "Calendar",
        "reminders": "Reminders", "contacts": "AddressBook", "photos": "Photos", "speech": "SpeechRecognition",
        "screen": "ScreenCapture", "camera": "Camera", "microphone": "Microphone", "apple-events": "AppleEvents",
    ]

    func run() throws -> Int32 {
        let opts = Profiler.Options(cpuInterval: 0, deepVerify: false, includeOpenFiles: true)
        let profile: InstallProfile
        switch target {
        case .pid(let pid): profile = try Profiler.profile(pid: pid, options: opts)
        case .path(let p): profile = try Profiler.profile(path: CaptureRoot.absolute(p), options: opts)
        case .search(let text):
            // An app name that isn't running: look in /Applications.
            if let pid = try? Targets.resolve(text) { profile = try Profiler.profile(pid: pid, options: opts) }
            else if FileManager.default.fileExists(atPath: "/Applications/\(text).app") { profile = try Profiler.profile(path: "/Applications/\(text).app", options: opts) }
            else { _ = try Targets.resolve(text); fatalError() }
        }

        var plan = try DeployPlan.make(from: profile, options: options)
        try applyChoices(&plan)
        if noFiles { plan.selectedFiles = [] }

        if list {
            if json {
                FileHandle.standardOutput.write(try LogExport.encoder(pretty: true).encode(plan.redactedForReport()))
                FileHandle.standardOutput.write(Data("\n".utf8))
            } else {
                printList(plan)
            }
            return 0
        }

        if mobileconfigPath != nil || plistPath != nil {
            if var p = mobileconfigPath {
                if (p as NSString).pathExtension.lowercased() != "mobileconfig" { p += ".mobileconfig" }
                var data = try plan.mobileconfig()
                if let sign { data = try DeployPlan.sign(data, identity: sign) }
                try write(data, to: p)
                print("Wrote \(CaptureRoot.absolute(p).abbreviatingHome)")
            }
            if var p = plistPath {
                if (p as NSString).pathExtension.lowercased() != "plist" { p += ".plist" }
                try write(try plan.plist(), to: p)
                print("Wrote \(CaptureRoot.absolute(p).abbreviatingHome)")
            }
            return 0
        }

        let folder: URL
        if let out { folder = URL(fileURLWithPath: CaptureRoot.absolute(out)) }
        else {
            let app = EvidenceFolder.appName(bundle: profile.bundle, processName: profile.process?.name ?? plan.appName)
            folder = try EvidenceFolder(app: "Deploy", root: CaptureRoot.resolve().url.appendingPathComponent(EvidenceFolder.safeName(app))).url
        }
        let files = try plan.write(to: folder, profile: profile, sign: sign)
        let s = Style.terminal
        print(s.bold("\(plan.appName) (\(plan.bundleID))"))
        for line in plan.summary() { print("  " + line) }
        print("\nWrote \(folder.path.abbreviatingHome)/")
        for f in files { print("  " + f.lastPathComponent) }
        print(s.dim("\nUpload \(plan.bundleID).mobileconfig to Jamf (Configuration Profiles › Upload) or Intune (Templates › Custom). See README.txt."))
        return 0
    }

    private func applyChoices(_ plan: inout DeployPlan) throws {
        let allKeys = Set(plan.settings.domains.flatMap { $0.items.map(\.key) })
        for k in (only ?? []) + add + skip where !allKeys.contains(k) {
            throw UsageError("no preference '\(k)' (see: appscope export-config <app> --list)")
        }
        for d in plan.settings.domains where d.scope != .managed {
            var keys = Set(plan.selectedKeys[d.name] ?? [])
            if let only { keys = Set(d.items.map(\.key)).intersection(only) }
            keys.formUnion(Set(d.items.map(\.key)).intersection(add))
            keys.subtract(skip)
            plan.selectedKeys[d.name] = keys.sorted()
        }
        switch privacy {
        case "auto": break
        case "none": plan.options.includePrivacy = false
        default:
            var wanted: Set<String> = []
            for name in privacy.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
                guard let service = Self.privacyAliases[name] else {
                    throw UsageError("unknown privacy service '\(name)' (use \(Self.privacyAliases.keys.sorted().joined(separator: ", ")))")
                }
                wanted.insert(service)
            }
            for i in plan.privacy.indices { plan.privacy[i].included = wanted.contains(plan.privacy[i].service) }
            for service in wanted where !plan.privacy.contains(where: { $0.service == service }) {
                plan.privacy.append(DeployPlan.PrivacyService(service: service, title: service, evidence: "--privacy", mdmLimit: nil, included: true))
            }
        }
    }

    private func printList(_ plan: DeployPlan) {
        let s = Style.terminal
        print(s.bold("\(plan.appName) (\(plan.bundleID))") + s.dim("  \(plan.appPath.abbreviatingHome)  team \(plan.teamID ?? "none")"))
        for d in plan.settings.domains {
            print("\n" + s.bold("Preferences: \(d.name)") + s.dim("  \(d.scope.rawValue) · \(d.path.abbreviatingHome)"))
            let chosen = Set(plan.selectedKeys[d.name] ?? [])
            for item in d.items {
                let on = chosen.contains(item.key) && d.scope != .managed
                let mark = on ? s.ok : (item.kind == .secret ? s.red("✗") : s.dim("·"))
                let value = item.kind == .secret ? s.red("(hidden)") : item.value.summary
                let why = on ? "" : s.dim("  " + (d.scope == .managed ? "already managed" : item.reason ?? "not selected"))
                print("  \(mark) \(item.key.padding(toLength: max(28, item.key.count), withPad: " ", startingAt: 0)) \(value)\(why)")
            }
        }
        if !plan.settings.files.isEmpty {
            print("\n" + s.bold("Config files") + s.dim("  (a profile can't set these; they go in deploy-config-files.sh)"))
            for f in plan.settings.files {
                let on = plan.selectedFiles.contains(f.path)
                print("  \(on ? s.ok : s.dim("·")) \(f.path.abbreviatingHome)  " + s.dim("\(f.format), \(Format.bytes(UInt64(f.size)))")
                      + (f.secretKeys.isEmpty ? "" : s.yellow("  secrets redacted: \(f.secretKeys.joined(separator: ", "))"))
                      + (on ? "" : s.dim("  only this Mac's state")))
                if !f.stateKeys.isEmpty, on { print(s.dim("      leaves out: " + f.stateKeys.joined(separator: ", "))) }
            }
        }
        print("\n" + s.bold("Privacy (PPPC)") + (plan.codeRequirement == nil ? s.red("  no code requirement (unsigned): skipped") : ""))
        for p in plan.privacy {
            let on = p.included && plan.options.includePrivacy
            print("  \(on ? s.ok : s.dim("·")) \(p.title.padding(toLength: 28, withPad: " ", startingAt: 0)) " + s.dim(p.service + " · " + p.evidence + (p.mdmLimit.map { " · " + $0 } ?? "")))
        }
        if !plan.backgroundItems.isEmpty {
            print("\n" + s.bold("Background items (managed login items)"))
            for b in plan.backgroundItems { print("  \(plan.options.includeBackgroundItems ? s.ok : s.dim("·")) \(b.ruleType) \(b.value)  " + s.dim(b.comment)) }
        }
        if !plan.systemExtensions.isEmpty {
            print("\n" + s.bold("System extensions"))
            for x in plan.systemExtensions { print("  \(s.ok) \(x.bundleID)  " + s.dim(x.type)) }
        }
        if !plan.settings.notes.isEmpty { print(""); for n in plan.settings.notes { print(s.yellow("! ") + n) } }
        print(s.dim("\n✓ exported   · not exported (use --add/--only/--privacy to change)"))
    }

    private func write(_ data: Data, to path: String) throws {
        let url = URL(fileURLWithPath: CaptureRoot.absolute(path))
        let h = try EvidenceFolder.createForWriting(url)
        h.write(data)
        try h.close()
    }
}
