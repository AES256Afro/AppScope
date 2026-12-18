import Foundation

/// Builds an installer package from an export: it installs apply-settings.sh and a login agent
/// that runs it once for each user at login, and applies the settings for whoever is logged in
/// when it installs. With `includeApp`, the package also carries this Mac's copy of the app.
public enum DeployPackage {
    public struct Request: Sendable {
        /// "Developer ID Installer: …" identity to sign with; nil looks for one in the keychain.
        public var signIdentity: String?
        /// Never sign, even if an identity is found.
        public var unsigned = false
        /// Put the app bundle in the package too (repackaging: check the vendor's license).
        public var includeApp = false
        public init(signIdentity: String? = nil, unsigned: Bool = false, includeApp: Bool = false) {
            self.signIdentity = signIdentity; self.unsigned = unsigned; self.includeApp = includeApp
        }
    }

    public struct Result: Sendable {
        public var url: URL
        public var identifier: String
        public var version: String
        /// The identity it was signed with, if any.
        public var signedBy: String?
        public var includesApp: Bool
    }

    public enum Failure: Error, CustomStringConvertible {
        case noScript
        case tool(String, String)
        public var description: String {
            switch self {
            case .noScript: return "nothing to package: no preferences or config files are selected"
            case .tool(let t, let e): return "\(t) failed: \(e)"
            }
        }
    }

    /// The first "Developer ID Installer" identity in the keychain, if there is one.
    public static func installerIdentity() -> String? {
        guard let r = Shell.run("/usr/bin/security", ["find-identity", "-v", "-p", "basic"], timeout: 15), r.succeeded else { return nil }
        for line in r.stdout.split(separator: "\n") {
            guard let open = line.firstIndex(of: "\""), let close = line.lastIndex(of: "\""), open < close else { continue }
            let name = String(line[line.index(after: open)..<close])
            if name.hasPrefix("Developer ID Installer:") { return name }
        }
        return nil
    }

    /// Whether the package at `url` carries a Developer ID Installer signature.
    public static func isSigned(_ url: URL) -> Bool {
        Shell.run("/usr/sbin/pkgutil", ["--check-signature", url.path], timeout: 20)?.stdout.contains("Developer ID Installer") == true
    }

    public static func build(plan: DeployPlan, exportFolder: URL, request: Request, home: String = AppSettings.home) throws -> Result {
        var plan = plan
        plan.options.package = true
        guard let script = plan.deployScript(home: home) else { throw Failure.noScript }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("appscope-pkg-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let root = work.appendingPathComponent("root"), scripts = work.appendingPathComponent("scripts")
        let folder = root.appendingPathComponent(String(plan.packageFolder.dropFirst()))
        let agents = root.appendingPathComponent("Library/LaunchAgents")
        for d in [folder, agents, scripts] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }

        func put(_ text: String, _ url: URL, mode: Int) throws {
            try Data(text.utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        let scriptPath = plan.packageFolder + "/" + DeployPlan.FileName.script
        try put(script, folder.appendingPathComponent(DeployPlan.FileName.script), mode: 0o755)
        try put(plan.checkScript(for: .jamf, home: home), folder.appendingPathComponent(DeployPlan.FileName.jamfCheck), mode: 0o755)
        try put(uninstallScript(plan: plan, includesApp: request.includeApp), folder.appendingPathComponent("uninstall.sh"), mode: 0o755)
        let agent: [String: Any] = [
            "Label": plan.agentLabel,
            "ProgramArguments": ["/bin/bash", scriptPath, "--once"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Background",
        ]
        try PlistValue.xml(agent).write(to: agents.appendingPathComponent(plan.agentLabel + ".plist"))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: agents.appendingPathComponent(plan.agentLabel + ".plist").path)
        try put(postinstall(plan: plan, scriptPath: scriptPath), scripts.appendingPathComponent("postinstall"), mode: 0o755)

        let version = plan.exportID.replacingOccurrences(of: "-", with: ".")
        let identifier = "\(plan.options.identifierPrefix).deploy.\(plan.bundleID)"
        let configPkg = work.appendingPathComponent("config.pkg")
        try run("/usr/bin/pkgbuild", ["--root", root.path, "--scripts", scripts.path, "--identifier", identifier,
                                      "--version", version, "--install-location", "/", "--ownership", "recommended", configPkg.path])
        var parts = [configPkg]

        if request.includeApp {
            let appRoot = work.appendingPathComponent("approot")
            try fm.createDirectory(at: appRoot, withIntermediateDirectories: true)
            let staged = appRoot.appendingPathComponent((plan.appPath as NSString).lastPathComponent)
            // ditto keeps the bundle's symlinks, extended attributes and signature intact.
            try run("/usr/bin/ditto", [plan.appPath, staged.path], timeout: 600)
            _ = Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path], timeout: 120)
            let components = work.appendingPathComponent("components.plist")
            try run("/usr/bin/pkgbuild", ["--analyze", "--root", appRoot.path, components.path])
            // Not relocatable: otherwise Installer "upgrades" a copy it finds elsewhere on disk.
            if var list = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: components), format: nil)) as? [[String: Any]] {
                for i in list.indices { list[i]["BundleIsRelocatable"] = false; list[i]["BundleOverwriteAction"] = "upgrade" }
                try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0).write(to: components)
            }
            let appPkg = work.appendingPathComponent("app.pkg")
            try run("/usr/bin/pkgbuild", ["--root", appRoot.path, "--component-plist", components.path, "--install-location", "/Applications",
                                          "--identifier", "\(plan.options.identifierPrefix).app.\(plan.bundleID)",
                                          "--version", plan.requirements.version ?? version, appPkg.path], timeout: 900)
            parts.insert(appPkg, at: 0)
        }

        let identity = request.unsigned ? nil : (request.signIdentity ?? installerIdentity())
        let name = "\(EvidenceFolder.safeName(plan.appName))-settings\(request.includeApp ? "-with-app" : "")-\(plan.exportID).pkg"
        let out = exportFolder.appendingPathComponent(name)
        var args = parts.flatMap { ["--package", $0.path] }
        if let identity { args += ["--sign", identity, "--timestamp"] }
        try run("/usr/bin/productbuild", args + [out.path], timeout: 900)
        return Result(url: out, identifier: identifier, version: version, signedBy: identity, includesApp: request.includeApp)
    }

    static func postinstall(plan: DeployPlan, scriptPath: String) -> String {
        """
        #!/bin/bash
        # Applies \(plan.appName) settings for the user logged in now. The login agent
        # \(plan.agentLabel) applies them for every other user at their next login.
        [ "$3" = "/" ] || exit 0
        USER_NOW="$(/usr/bin/stat -f%Su /dev/console)"
        if [ -n "$USER_NOW" ] && [ "$USER_NOW" != "root" ] && [ "$USER_NOW" != "loginwindow" ] && [ "$USER_NOW" != "_mbsetupuser" ]; then
          /bin/bash '\(scriptPath)' --once "$USER_NOW" || echo "Couldn't apply the settings for $USER_NOW now; the login agent tries again at their next login."
        fi
        exit 0

        """
    }

    static func uninstallScript(plan: DeployPlan, includesApp: Bool) -> String {
        """
        #!/bin/bash
        # Removes what the \(plan.appName) settings package installed: the login agent, this folder and the
        # package receipt. Settings already applied stay with each user (their old files are *.appscope-backup).
        # Run as root.
        set -u
        [ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }
        /bin/rm -f '/Library/LaunchAgents/\(plan.agentLabel).plist'
        /bin/rm -rf '\(plan.packageFolder)'
        /usr/sbin/pkgutil --forget '\(plan.options.identifierPrefix).deploy.\(plan.bundleID)' >/dev/null 2>&1
        \(includesApp ? "# The app came from the same package; remove it with: rm -rf '/Applications/\((plan.appPath as NSString).lastPathComponent)'\n/usr/sbin/pkgutil --forget '\(plan.options.identifierPrefix).app.\(plan.bundleID)' >/dev/null 2>&1" : "")
        echo "Removed."

        """
    }

    private static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 120) throws {
        guard let r = Shell.run(tool, args, timeout: timeout) else { throw Failure.tool((tool as NSString).lastPathComponent, "couldn't start") }
        guard r.succeeded else {
            let detail = (r.stderr + r.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.tool((tool as NSString).lastPathComponent, r.timedOut ? "timed out" : detail.isEmpty ? "exit \(r.status)" : detail)
        }
    }
}
