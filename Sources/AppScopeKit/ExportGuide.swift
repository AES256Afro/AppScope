import Foundation

/// One file of an export, explained: what it holds for this app, what it is for, what it can't
/// do, and how each platform takes it. The CLI's README, the app's export sheet and guide.html
/// all read these, so the explanations stay the same everywhere.
public struct ExportArtifact: Sendable, Identifiable {
    public typealias Step = AppRequirements.Step
    public var id: String { file }
    public var file: String
    public var title: String
    public var what: String
    public var holds: [String]
    public var useFor: [String]
    public var cannot: [String]
    public var howTo: [Step]
}

enum Docs {
    static let jamfProfiles = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Computer_Configuration_Profiles"
    static let jamfEA = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Computer_Extension_Attributes"
    static let jamfScripts = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Scripts"
    static let jamfPackages = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Package_Management"
    static let intuneCustom = "https://learn.microsoft.com/en-us/intune/device-configuration/templates/configure-custom-settings-apple"
    static let intunePrefFile = "https://learn.microsoft.com/en-us/intune/device-configuration/templates/configure-preference-file-macos"
    static let intuneScripts = "https://learn.microsoft.com/en-us/intune/device-management/tools/run-shell-scripts-macos"
    static let intunePkg = "https://learn.microsoft.com/en-us/intune/app-management/deployment/add-unmanaged-pkg-macos"
    static let applePPPC = "https://support.apple.com/guide/deployment/privacy-preferences-policy-control-payload-dep38df53c2a/web"
    static let appleLoginItems = "https://support.apple.com/guide/deployment/managed-login-items-payload-settings-dep07b92494/web"
    static let installerCert = "https://developer.apple.com/account/resources/certificates/add"
    static let jamfAppInstallers = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/App_Installers"
    static let intuneDMG = "https://learn.microsoft.com/en-us/intune/app-management/deployment/add-dmg-macos"
    static let intuneLOB = "https://learn.microsoft.com/en-us/intune/app-management/deployment/add-lob-macos"
    static let appleManagedApps = "https://support.apple.com/guide/deployment/distribute-managed-apps-dep575bfed86/web"
    static let notarization = "https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution"
}

extension ExportArtifact {
    static func plural(_ n: Int, _ word: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? word : many ?? word + "s")" }

    /// Every file an export of `plan` can contain, in the order a person should read about them.
    public static func all(for plan: DeployPlan, package: DeployPackage.Result? = nil, signedProfile: Bool = false) -> [ExportArtifact] {
        let id = plan.bundleID
        let prefs = plan.preferences()
        let prefCount = prefs.values.reduce(0) { $0 + $1.count }
        let files = plan.settings.files.filter { plan.selectedFiles.contains($0.path) }
        let privacy = plan.options.includePrivacy && plan.codeRequirement != nil ? plan.privacy.filter(\.included) : []
        var out: [ExportArtifact] = []

        var profileHolds: [String] = []
        if prefCount > 0 {
            profileHolds.append("\(plural(prefCount, "preference")) in \(plural(prefs.count, "domain")), "
                                + (plan.options.preferenceMode == .managed ? "managed: users can't change them" : "set once: users can change them later"))
        }
        if !privacy.isEmpty { profileHolds.append("Privacy permissions granted without a prompt: " + privacy.map(\.title).joined(separator: ", ")) }
        if plan.options.includeBackgroundItems, !plan.backgroundItems.isEmpty || plan.options.package {
            profileHolds.append("Login and background items allowed, so users get no \u{201C}background item added\u{201D} alert and can't turn them off")
        }
        if plan.options.includeSystemExtensions, !plan.systemExtensions.isEmpty {
            profileHolds.append("System extensions allowed without user approval: " + plan.systemExtensions.map(\.bundleID).joined(separator: ", "))
        }
        if plan.options.includeNotifications { profileHolds.append("Notifications turned on (alerts, badges, sounds)") }
        if profileHolds.isEmpty { profileHolds.append("No settings were selected, so the profile is empty apart from its name") }
        profileHolds.append(signedProfile ? "Signed, so macOS shows it as verified" : "Unsigned: Jamf and Intune sign it when they deliver it")
        out.append(ExportArtifact(
            file: "\(id).mobileconfig", title: "Configuration profile",
            what: "The settings and permissions an MDM can enforce, in Apple's profile format.",
            holds: profileHolds,
            useFor: ["Setting every Mac the same way and keeping it that way", "Granting privacy access (folders, Full Disk Access, Accessibility) so users aren't asked",
                     "Stopping users from turning off the app's background items"],
            cannot: ["Set anything the app keeps in its own files (that is apply-settings.sh)", "Grant Camera or Microphone: MDM can only deny them",
                     "Grant privacy, login-item or extension access when opened by hand: those payloads only work when an MDM installs the profile"],
            howTo: [
                Step(platform: "Jamf Pro", text: "Computers › Configuration Profiles › Upload, choose this file, then set Scope to the Macs that should get it.", link: Docs.jamfProfiles),
                Step(platform: "Intune", text: "Devices › macOS › Configuration › Create › New policy › Templates › Custom. Upload this file, Deployment channel: Device channel, then assign a group.", link: Docs.intuneCustom),
                Step(platform: "Other MDM", text: "Kandji, Mosyle, Addigy and Workspace ONE all take it as a custom profile."),
                Step(platform: "By hand", text: "Double-click it, then approve it in System Settings › General › Device Management. Preferences apply; privacy and login-item payloads don't."),
            ]))

        if !(prefs[id] ?? [:]).isEmpty {
            let keys = (prefs[id] ?? [:]).keys.sorted()
            out.append(ExportArtifact(
                file: "\(id).plist", title: "Preferences file",
                what: "The app's own preferences alone, for MDM screens that ask for a preference file instead of a whole profile.",
                holds: ["\(plural(keys.count, "key")): " + keys.prefix(8).joined(separator: ", ") + (keys.count > 8 ? ", …" : "")],
                useFor: ["Jamf's Application & Custom Settings and Intune's Preference file template", "Reviewing exactly which values will be set"],
                cannot: ["Carry privacy, login-item or extension settings", "Set preferences of helper domains (the profile has those)"],
                howTo: [
                    Step(platform: "Jamf Pro", text: "Configuration Profiles › New › Application & Custom Settings › Upload. Preference domain \(id), then upload this file.", link: Docs.jamfProfiles),
                    Step(platform: "Intune", text: "Devices › macOS › Configuration › Create › Templates › Preference file. Preference domain name \(id), upload this file.", link: Docs.intunePrefFile),
                    Step(platform: "By hand", text: "defaults import \(id) \(id).plist (replaces that user's whole domain)."),
                ]))
        }

        if plan.deployScript() != nil {
            let skipped = plan.settings.files.filter { !plan.selectedFiles.contains($0.path) }
            let secretCount = files.reduce(0) { $0 + $1.secretKeys.count }
            let stateCount = files.reduce(0) { $0 + $1.stateKeys.count }
            let homeCount = files.reduce(0) { $0 + $1.homePathCount }
            var holds: [String] = []
            if plan.options.preferencesInScript, prefCount > 0 { holds.append("\(plural(prefCount, "preference")), written once as the user's own values") }
            if !files.isEmpty { holds.append("\(plural(files.count, "config file")): " + files.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")) }
            if homeCount > 0 { holds.append("\(plural(homeCount, "path")) in this user's home folder, rewritten to each target user's home when it runs") }
            if secretCount + stateCount > 0 { holds.append("Left out: \(plural(secretCount, "secret")) and \(plural(stateCount, "per-Mac value")) (each Mac keeps its own)") }
            if !skipped.isEmpty { holds.append("Not included: " + plural(skipped.count, "file") + " that only hold this Mac's runtime state") }
            out.append(ExportArtifact(
                file: DeployPlan.FileName.script, title: "Settings script",
                what: "Applies the settings a profile can't reach (the app's own config files) for one user, as that user.",
                holds: holds,
                useFor: ["Apps that keep settings in JSON, YAML or INI files, common for Electron apps", "Macs without MDM, or before the profile arrives",
                         "Re-applying a known good setup after a user breaks theirs"],
                cannot: ["Enforce anything: users can change these values afterwards", "Reach settings in databases, the keychain or the vendor's servers",
                         "Run for users who log in later on its own: the package's login agent does that"],
                howTo: [
                    Step(platform: "Jamf Pro", text: "Settings › Computer management › Scripts › New, paste it. Add it to a policy with the Login trigger, Execution frequency Once per user per computer; parameter 4 may be --once.", link: Docs.jamfScripts),
                    Step(platform: "Intune", text: "Devices › macOS › Shell scripts › Add. Run script as signed-in user: No, Script frequency: Not configured (runs once).", link: Docs.intuneScripts),
                    Step(platform: "By hand", text: "sudo ./\(DeployPlan.FileName.script) (the logged-in user) or sudo ./\(DeployPlan.FileName.script) someuser"),
                ]))
        }

        if let package {
            out.append(ExportArtifact(
                file: package.url.lastPathComponent, title: "Installer package",
                what: "Installs the settings script and a login agent, so the user logged in now gets the setup at once and every other user at their first login.",
                holds: ["Package \(package.identifier) version \(package.version)",
                        package.includesApp ? "This Mac's copy of \(plan.appName) \(plan.requirements.version ?? ""), installed to /Applications" : "The settings only: install the app separately",
                        "Login agent \(plan.agentLabel), script and uninstall.sh in \(plan.packageFolder)",
                        package.signedBy.map { "Signed by \($0)" } ?? "Unsigned: fine for Jamf and Intune's macOS app (PKG) type"],
                useFor: ["One install that covers every user of a shared Mac", "Intune, which deploys apps and scripts most reliably as packages",
                         package.includesApp ? "Putting the same app version and setup on a Mac in one step" : "Pairing with the vendor's own app installer"],
                cannot: ["Enforce settings (pair it with the profile)", "Update the app later: the vendor's updater or your MDM's app catalogue does that",
                         package.signedBy == nil ? "Go in as an Intune line-of-business app: that type needs a Developer ID Installer signature" : "Undo settings it applied (uninstall.sh removes the agent; user files keep *.appscope-backup copies)"],
                howTo: [
                    Step(platform: "Jamf Pro", text: "Settings › Computer management › Packages › New, upload it, then add it to a policy (Packages payload) with the Enrollment Complete or Recurring Check-in trigger.", link: Docs.jamfPackages),
                    Step(platform: "Intune", text: "Apps › macOS › Add › macOS app (PKG). Upload it and assign it as Required.", link: Docs.intunePkg),
                    Step(platform: "By hand", text: "sudo installer -pkg \"\(package.url.lastPathComponent)\" -target /"),
                ]))
        }

        let checks = checkList(plan)
        out.append(ExportArtifact(
            file: DeployPlan.FileName.jamfCheck, title: "Jamf check (extension attribute)",
            what: "Reports on every Mac whether the app is there and set up like this export.",
            holds: checks,
            useFor: ["A smart group of Macs that need fixing (attribute is not PASS)", "Proof for an audit that the rollout landed"],
            cannot: ["Fix anything: pair the smart group with the package or script"],
            howTo: [Step(platform: "Jamf Pro", text: "Settings › Computer management › Extension attributes › New. Data type String, input type Script, paste this file. Results show in each computer's inventory.", link: Docs.jamfEA)]))
        out.append(ExportArtifact(
            file: DeployPlan.FileName.intuneCheck, title: "Intune check (custom attribute)",
            what: "The same check for Intune: it runs about every 8 hours and reports PASS or what differs.",
            holds: checks,
            useFor: ["A per-device report of drift from this setup"],
            cannot: ["Fix anything: Intune can't act on a custom attribute by itself"],
            howTo: [Step(platform: "Intune", text: "Devices › macOS › Custom attributes › Add. Upload this file, data type String, assign a group. Results: the attribute's Device status.", link: Docs.intuneScripts)]))
        out.append(ExportArtifact(
            file: DeployPlan.FileName.checkProfile, title: "AppScope check profile",
            what: "The same expectations as rules AppScope reads, with more detail than the MDM scripts (crashes, memory, launchd state).",
            holds: ["Rules written from this Mac's working install; review them before using"],
            useFor: ["appscope check --checks <folder> on a Mac that has AppScope", "Support cases: run it on a user's Mac and read the report"],
            cannot: ["Run where AppScope isn't installed (use the Jamf or Intune script there)"],
            howTo: [Step(platform: "Any Mac", text: "Put it in a folder and run appscope check --checks <folder>; exit 0 means it passed.")]))
        out.append(ExportArtifact(
            file: DeployPlan.FileName.guide, title: "This guide",
            what: "What this export holds and how to use it, in one page.", holds: [], useFor: ["Handing the rollout to someone else"], cannot: [], howTo: []))
        out.append(ExportArtifact(
            file: DeployPlan.FileName.readme, title: "Plain-text notes",
            what: "The same guide as text, for a ticket or a change request.", holds: [], useFor: [], cannot: [], howTo: []))
        out.append(ExportArtifact(
            file: DeployPlan.FileName.plan, title: "Everything AppScope found",
            what: "Every preference, file and permission AppScope saw, with secrets blanked, for review or scripts.", holds: [], useFor: [], cannot: [], howTo: []))
        return out
    }

    static func checkList(_ plan: DeployPlan) -> [String] {
        var out = ["\(plan.appName) is at \(plan.appPath) with bundle ID \(plan.bundleID)"]
        if let v = plan.requirements.version { out.append("Version \(v) or newer") }
        if let t = plan.teamID { out.append("Signature valid, signed by team \(t)") }
        if plan.requirements.notarized == true { out.append("Gatekeeper accepts it as notarized") }
        out.append("Profile \(plan.profileIdentifier) is installed")
        let n = plan.preferences().values.reduce(0) { $0 + $1.count }
        if n > 0 { out.append("\(plural(n, "preference")) match, as the logged-in user sees them") }
        let f = plan.selectedFiles.count
        if f > 0 { out.append("\(plural(f, "config file")) present in the user's home") }
        return out
    }

    /// What no export can carry, with this app's own numbers where they apply.
    public static func limits(for plan: DeployPlan) -> [String] {
        let items = plan.settings.domains.flatMap(\.items)
        let secrets = items.filter { $0.kind == .secret }.count + plan.settings.files.reduce(0) { $0 + $1.secretKeys.count }
        let state = items.filter { $0.kind == .state }.count + plan.settings.files.reduce(0) { $0 + $1.stateKeys.count }
        var out = [
            "Sign-ins, tokens and licences\(secrets > 0 ? " (\(plural(secrets, "value")) here)" : ""): left out on purpose; each user signs in on their own Mac.",
            "This Mac's own state\(state > 0 ? " (\(plural(state, "value")): window positions, timestamps, device and account IDs)" : ": window positions, timestamps, IDs").",
            "Settings kept in databases (SQLite, LevelDB), the keychain or the vendor's servers.",
            "Camera and Microphone access: MDM can only deny it; users approve it themselves.",
        ]
        if !plan.privacy.contains(where: { $0.service == "ScreenCapture" && $0.included }) {
            out.append("Screen recording: MDM can at most let standard users approve it themselves.")
        }
        out.append("The app itself, unless the package was built with --with-app.")
        return out
    }

    /// Why this export is worth using, tied to what it holds.
    public static func benefits(for plan: DeployPlan) -> [(title: String, text: String)] {
        let privacy = plan.privacy.filter(\.included).count
        return [
            ("Same setup everywhere", "Every Mac starts from the setup that works here, not from each user's guesses."),
            ("Fewer prompts", privacy > 0 ? "\(plural(privacy, "privacy prompt")) and the background-item alert are handled before the user sees them." : "Background-item alerts are handled before the user sees them."),
            ("Safe by default", "Secrets and this Mac's IDs stay here; paths are rewritten for each user."),
            ("Proof it landed", "The check scripts turn \u{201C}did it work?\u{201D} into a PASS or a list of what differs, per Mac."),
        ]
    }
}

// MARK: guide.html

/// A one-page, self-contained guide to an export (no scripts, no network needed).
public enum ExportGuide {
    /// The survey-map look shared by guide.html and the AppScope guide.
    static let css = #"""
:root{color-scheme:light dark;--sea:light-dark(#bfe3ee,#123341);--land:light-dark(#fbfbf2,#0d1c24);--card:light-dark(#ffffff,#132a35);--ink:light-dark(#13242e,#e6eef0);--soft:light-dark(#40525c,#a9bcc3);--brown:light-dark(#a8551b,#d9894f);--route:light-dark(#d6127e,#ff5fae);--line:light-dark(#d9d3c2,#24414d)}
*{box-sizing:border-box;min-width:0}
body{margin:0;background:var(--land);color:var(--ink);font:16px/1.55 Overpass,"Avenir Next","Helvetica Neue",Helvetica,Arial,sans-serif;overflow-x:clip}
.band{padding:clamp(28px,4vw,56px) max(5vw,16px)}
.wrap{max-width:1240px;margin:0 auto}
h1,h2,h3{line-height:1.08;margin:0}
h1{font-size:clamp(32px,5vw,50px);font-weight:800}
h2{font-size:clamp(24px,3vw,32px);font-weight:800;margin-bottom:14px}
h3{font-size:19px;font-weight:800}
h4{font-size:14px;margin:14px 0 4px;color:var(--brown)}
p{margin:8px 0;max-width:70ch}
a{color:var(--route)}
code{font:600 14px/1.3 ui-monospace,Menlo,monospace;overflow-wrap:anywhere}
ul,ol{margin:4px 0;padding-left:20px}
li{margin:3px 0}
.hero{background:var(--sea)}
.hero .wrap{display:grid;grid-template-columns:minmax(0,1.5fr) minmax(0,1fr);gap:24px 32px;align-items:center}
.hero svg.map{grid-column:1/-1}
.lede{font-size:18px;color:var(--soft)}
.legend{background:var(--land);border:2px solid var(--brown);border-radius:6px;padding:18px}
.figs{display:grid;grid-template-columns:1fr 1fr;gap:14px}
.figs b{display:block;font-size:40px;line-height:1;color:var(--route)}
.figs span{font-size:14px;color:var(--soft)}
.meta{font-size:14px;color:var(--soft);margin-top:12px}
svg.map{width:100%;height:auto;display:block;margin-top:8px}
li,p{overflow-wrap:anywhere}
.cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,520px),1fr));gap:18px}
.card{background:var(--card);border:1px solid var(--line);border-radius:6px;padding:18px}
.card header{display:flex;flex-wrap:wrap;gap:4px 12px;align-items:baseline}
.card header code{color:var(--route)}
.two{display:grid;grid-template-columns:1fr 1fr;gap:16px}
.steps li{margin:6px 0}
.routes{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,250px),1fr));gap:18px}
.route{border-top:4px solid var(--route);padding-top:10px}
.route ol{padding-left:22px}
.needs{background:var(--sea)}
.needs .wrap{display:grid;grid-template-columns:minmax(0,1.2fr) minmax(0,1fr);gap:32px}
table{border-collapse:collapse;width:100%}
th,td{text-align:left;vertical-align:top;padding:8px 10px 8px 0;border-bottom:1px solid var(--line)}
th{width:9em;color:var(--brown);font-weight:700}
.warn li{color:var(--ink)}
.warn li::marker{color:var(--route)}
.ok{color:var(--soft)}
.grid4{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,220px),1fr));gap:18px}
.grid4 h3{color:var(--route)}
.limits li{margin:6px 0}
footer{font-size:14px;color:var(--soft)}
@media(max-width:760px){.hero .wrap,.needs .wrap,.two{grid-template-columns:1fr}}
"""#

    static func e(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func html(plan: DeployPlan, files: [String], signedProfile: Bool, package: DeployPackage.Result?) -> String {
        let artifacts = ExportArtifact.all(for: plan, package: package, signedProfile: signedProfile).filter { files.contains($0.file) }
        let req = plan.requirements
        let prefCount = plan.preferences().values.reduce(0) { $0 + $1.count }
        let fileCount = plan.selectedFiles.count
        let privacy = plan.options.includePrivacy && plan.codeRequirement != nil ? plan.privacy.filter(\.included).count : 0
        let date = DateFormatter.localizedString(from: plan.exportedAt, dateStyle: .long, timeStyle: .short)
        let settingCount = prefCount + plan.settings.files.filter { plan.selectedFiles.contains($0.path) }.reduce(0) { $0 + $1.settingCount }
        let figures: [(String, String)] = [
            ("\(settingCount)", settingCount == 1 ? "setting to copy" : "settings to copy"),
            ("\(fileCount)", fileCount == 1 ? "config file" : "config files"),
            ("\(privacy)", privacy == 1 ? "privacy permission" : "privacy permissions"),
            ("\(artifacts.filter { !$0.howTo.isEmpty }.count)", "files to deploy"),
        ]

        func list(_ items: [String]) -> String { items.isEmpty ? "" : "<ul>" + items.map { "<li>\(e($0))</li>" }.joined() + "</ul>" }
        func steps(_ s: [ExportArtifact.Step]) -> String {
            s.map { step in
                "<li><b>\(e(step.platform))</b> \(e(step.text))" + (step.link.map { " <a href=\"\(e($0))\">Docs</a>" } ?? "") + "</li>"
            }.joined()
        }

        let cards = artifacts.filter { !$0.holds.isEmpty || !$0.howTo.isEmpty }.map { a in
            """
            <article class="card">
              <header><code>\(e(a.file))</code><h3>\(e(a.title))</h3></header>
              <p>\(e(a.what))</p>
              \(a.holds.isEmpty ? "" : "<h4>Holds</h4>" + list(a.holds))
              <div class="two">
                <div>\(a.useFor.isEmpty ? "" : "<h4>Use it for</h4>" + list(a.useFor))</div>
                <div>\(a.cannot.isEmpty ? "" : "<h4>It can't</h4>" + list(a.cannot))</div>
              </div>
              \(a.howTo.isEmpty ? "" : "<h4>How to use it</h4><ol class=\"steps\">" + steps(a.howTo) + "</ol>")
            </article>
            """
        }.joined(separator: "\n")

        // One route per platform, in the order the files should go out.
        let has = Set(artifacts.map(\.file))
        let pkgName = package?.url.lastPathComponent
        func route(_ platform: String) -> [String] {
            var r: [String] = []
            switch platform {
            case "Jamf Pro":
                if package?.includesApp != true { r.append("Get the app onto Macs: " + (req.howToGetTheApp.first { $0.platform == "Jamf Pro" }?.text ?? "use the vendor's installer.")) }
                r.append("Upload \(plan.bundleID).mobileconfig as a configuration profile and scope it.")
                if let pkgName { r.append("Upload \(pkgName) as a package and install it from a policy (it covers every user).") }
                else if has.contains(DeployPlan.FileName.script) { r.append("Add \(DeployPlan.FileName.script) to a policy on the Login trigger, once per user per computer.") }
                r.append("Add \(DeployPlan.FileName.jamfCheck) as an extension attribute and make a smart group where it isn't PASS.")
            case "Intune":
                if package?.includesApp != true { r.append("Get the app onto Macs: " + (req.howToGetTheApp.first { $0.platform == "Intune" }?.text ?? "use the vendor's installer.")) }
                r.append("Upload \(plan.bundleID).mobileconfig as a Custom template profile on the device channel.")
                if let pkgName { r.append("Add \(pkgName) as a macOS app (PKG), Required.") }
                else if has.contains(DeployPlan.FileName.script) { r.append("Add \(DeployPlan.FileName.script) as a shell script that runs once, not as the signed-in user.") }
                r.append("Add \(DeployPlan.FileName.intuneCheck) as a custom attribute and read its device status.")
            case "Other MDM":
                r.append("Add \(plan.bundleID).mobileconfig as a custom profile.")
                if let pkgName { r.append("Add \(pkgName) as a custom app or package.") }
                else if has.contains(DeployPlan.FileName.script) { r.append("Run \(DeployPlan.FileName.script) as a script once per user.") }
                r.append("Run \(DeployPlan.FileName.jamfCheck) as a script; anything but PASS needs attention.")
            default:
                if let pkgName { r.append("sudo installer -pkg \"\(pkgName)\" -target /") }
                else if has.contains(DeployPlan.FileName.script) { r.append("sudo ./\(DeployPlan.FileName.script)") }
                r.append("Double-click \(plan.bundleID).mobileconfig and approve it in System Settings › General › Device Management (preferences only).")
                r.append("sudo ./\(DeployPlan.FileName.jamfCheck) prints PASS when the Mac matches.")
            }
            return r
        }
        let routes = ["Jamf Pro", "Intune", "Other MDM", "No MDM"].map { p in
            "<div class=\"route\"><h3>\(e(p))</h3><ol>" + route(p).map { "<li>\(e($0))</li>" }.joined() + "</ol></div>"
        }.joined()

        var needs: [(String, String)] = [
            ("App", "\(plan.appName) \(req.version ?? "")\(req.build.map { " (\($0))" } ?? "") · \(plan.bundleID)"),
            ("Came from", req.installSummary + (req.downloadedFrom.map { " · downloaded from \($0)" } ?? "")),
            ("Signed by", req.signer == "developerID" ? "Developer ID, team \(req.teamID ?? "?")\(req.notarized == true ? ", notarized" : "")" : req.signer + (req.teamID.map { ", team \($0)" } ?? "")),
            ("Runs on", req.architectures.isEmpty ? "unknown" : req.architectures.map { $0 == "arm64" ? "Apple silicon" : $0 == "x86_64" ? "Intel" : $0 }.joined(separator: " and ")),
        ]
        if let m = req.minimumMacOS { needs.append(("macOS", "\(m) or later")) }
        if !req.externalLibraries.isEmpty { needs.append(("Outside libraries", req.externalLibraries.joined(separator: ", "))) }
        if let l = req.launchdLabel { needs.append(("Background job", l)) }
        if !req.bundledHelpers.isEmpty { needs.append(("Helpers in the app", req.bundledHelpers.joined(separator: ", "))) }
        if !plan.systemExtensions.isEmpty { needs.append(("System extensions", plan.systemExtensions.map { "\($0.bundleID) (\($0.type))" }.joined(separator: ", "))) }
        let needRows = needs.map { "<tr><th>\(e($0.0))</th><td>\(e($0.1))</td></tr>" }.joined()
        let getApp = steps(req.howToGetTheApp)
        let risks = req.risks.isEmpty ? "<p class=\"ok\">Nothing found that would stop it running on another Mac of the same kind.</p>" : "<ul class=\"warn\">" + req.risks.map { "<li>\(e($0))</li>" }.joined() + "</ul>"
        let limits = ExportArtifact.limits(for: plan).map { "<li>\(e($0))</li>" }.joined()
        let benefits = ExportArtifact.benefits(for: plan).map { "<div><h3>\(e($0.title))</h3><p>\(e($0.text))</p></div>" }.joined()
        let figureHTML = figures.map { "<div><b>\(e($0.0))</b><span>\(e($0.1))</span></div>" }.joined()
        let name = e(plan.appName)

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(name) export guide</title>
        <meta name="description" content="What the \(name) export from AppScope holds and how to deploy it with Jamf Pro, Intune, another MDM or by hand.">
        <style>
        \(css)
        </style>
        </head>
        <body>
        <section class="band hero">
          <div class="wrap">
            <div>
              <h1>Deploying \(name) with this Mac's setup</h1>
              <p class="lede">This export copies how \(name) is set up here (its settings, files and permissions) so Jamf Pro, Intune or a script can give other Macs the same setup, then check that it landed.</p>
            </div>
            <aside class="legend">
              <div class="figs">\(figureHTML)</div>
              <p class="meta">\(name) \(e(req.version ?? "")) · <code>\(e(plan.bundleID))</code><br>Export \(e(plan.exportID)), \(e(date)) · \(e(AppScope.productName)) \(e(AppScope.version))</p>
            </aside>
            <svg class="map" viewBox="0 0 1000 230" role="img" aria-label="Route: this Mac, the export folder, your MDM, other Macs, and the check that reports back">
              <g fill="none" stroke="var(--brown)" stroke-width="1.5">
                <path d="M0 200 C140 150 220 215 360 165 S580 95 720 150 S900 205 1000 165" stroke-opacity=".35"/>
                <path d="M0 175 C150 125 230 190 370 140 S590 70 730 125 S910 180 1000 140" stroke-opacity=".25"/>
                <path d="M0 225 C160 180 240 235 380 195 S600 130 740 180 S920 230 1000 200" stroke-opacity=".18"/>
              </g>
              <path d="M110 90 C230 30 330 30 420 80 S600 130 700 80 S840 30 900 80" fill="none" stroke="var(--route)" stroke-width="5" stroke-dasharray="14 10" stroke-linecap="round"/>
              <path d="M900 130 C760 215 260 215 110 140" fill="none" stroke="var(--route)" stroke-width="2.5" stroke-dasharray="3 9" stroke-linecap="round"/>
              <g font-family="inherit" font-size="20" font-weight="800" fill="var(--ink)" text-anchor="middle">
                <rect x="60" y="52" width="100" height="68" rx="8" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/>
                <rect x="72" y="62" width="76" height="46" rx="3" fill="var(--sea)"/>
                <rect x="94" y="120" width="32" height="10" fill="var(--ink)"/>
                <text x="110" y="158">This Mac</text>
                <path d="M374 48 h34 l9 9 h50 v50 h-93 z" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/>
                <text x="420" y="140">Export</text>
                <circle cx="700" cy="80" r="36" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/>
                <text x="700" y="87" font-size="16">MDM</text>
                <text x="700" y="140">Jamf · Intune</text>
                <rect x="852" y="46" width="76" height="52" rx="7" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/>
                <rect x="870" y="62" width="76" height="52" rx="7" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/>
                <rect x="894" y="114" width="28" height="8" fill="var(--ink)"/>
                <text x="900" y="152">Other Macs</text>
                <text x="505" y="222" font-size="17" font-weight="700" fill="var(--route)">check scripts report PASS or what differs</text>
              </g>
            </svg>
          </div>
        </section>

        <section class="band"><div class="wrap">
          <h2>Pick your route</h2>
          <p>The same files work with any MDM. Follow one column top to bottom.</p>
          <div class="routes">\(routes)</div>
        </div></section>

        <section class="band"><div class="wrap">
          <h2>What is in this export</h2>
          <div class="cards">
        \(cards)
          </div>
        </div></section>

        <section class="band needs"><div class="wrap">
          <div>
            <h2>What the other Macs need</h2>
            <div class="scroll"><table>\(needRows)</table></div>
          </div>
          <div>
            <h3>Before you deploy</h3>
            \(risks)
            <h3 style="margin-top:18px">Getting the app there</h3>
            <ol class="steps">\(getApp)</ol>
          </div>
        </div></section>

        <section class="band"><div class="wrap">
          <h2>Why use it</h2>
          <div class="grid4">\(benefits)</div>
          <h2 style="margin-top:36px">What no export can carry</h2>
          <ul class="limits">\(limits)</ul>
        </div></section>

        <footer class="band"><div class="wrap">Made by \(e(AppScope.productName)) \(e(AppScope.version)) from a working install. Secrets and this Mac's IDs were left out; paths in the home folder are rewritten for each user. Review the settings before you scope them to every Mac.</div></footer>
        </body>
        </html>

        """
    }
}
