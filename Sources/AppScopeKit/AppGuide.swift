import Foundation

/// The AppScope guide shown from Help › AppScope Guide and `appscope guide`: what the tool does, what
/// each export choice is for, how different kinds of apps deploy, and how signing works. Self-contained
/// HTML (no scripts, nothing loaded from the network), in the same look as an export's guide.html.
public enum AppGuide {
    struct Stop { let title, text, commands, whereInApp: String }
    struct AppKind {
        let title, examples, finds: String
        let export: [String]
        let deploy: [(String, String)]
        let watch: [String]
    }

    static let stops = [
        Stop(title: "Inspect a process",
             text: "Where the app came from (.pkg, Homebrew, App Store, download), who signed it and whether it is notarized, every library it loads with missing ones flagged, the launchd job that starts it, its ports and open files. Group by App puts an app's helper processes under it and says what each one does.",
             commands: "appscope profile <app>\nappscope list --by-app -f <name>", whereInApp: "Overview, Dependencies, Network, Processes tabs; Group by App (⌥⌘G)"),
        Stop(title: "Read its logs in one stream",
             text: "Unified log, stdout and stderr, the app's own log files and crash reports, merged in time order. Follow live, filter by level, save it all as evidence.",
             commands: "appscope logs <app> --since 1h -l error\nappscope logs <app> -f --save", whereInApp: "Output tab"),
        Stop(title: "Check it is healthy",
             text: "Built-in checks (signature, notarization, libraries, translocation, crashes), plus check profiles in YAML written from a known good install. Exit codes for CI and MDM scripts.",
             commands: "appscope check --init <app> --write\nappscope check --all", whereInApp: "Health tab, Run All Checks (⇧⌘K)"),
        Stop(title: "Record what an installer changes",
             text: "Preflight a .pkg without installing it, or install it while recording every app, receipt, launchd job and file it adds. Watch mode reports installs AppScope didn't start.",
             commands: "appscope install --preflight Vendor.pkg\nappscope watch", whereInApp: "Install & Monitor (⌥⌘I), Watch for Installs (⌥⌘W)"),
        Stop(title: "Export the setup",
             text: "Reads the app's preferences, config files and permissions, leaves out secrets and this Mac's own state, and writes a profile, a settings script, an installer package, check scripts and a guide to the export.",
             commands: "appscope export-config <app> --list\nappscope export-config <app> --pkg", whereInApp: "Export Configuration (⇧⌘E)"),
        Stop(title: "Deploy and verify",
             text: "Upload the profile and package to Jamf Pro, Intune or another MDM. The check scripts run on every Mac without AppScope and report PASS, NOT INSTALLED, or what differs.",
             commands: "<result>FAIL: version 1.2 is older than 1.4;\n  preferences differ: AutoUpdate</result>", whereInApp: "Jamf extension attribute, Intune custom attribute"),
    ]

    static let kinds = [
        AppKind(title: "Native app with preferences",
                examples: "Most Mac apps written for macOS: editors, utilities, document apps.",
                finds: "Settings in a defaults domain (~/Library/Preferences/<bundle-id>.plist, or the app's container when sandboxed).",
                export: ["The .mobileconfig carries everything: managed for policy, set once for starting values.",
                         "The .plist alone if your MDM screen asks for a preference file."],
                deploy: [("Jamf Pro", "Configuration Profiles › Upload, or Application & Custom Settings with the .plist."),
                         ("Intune", "Templates › Custom with the .mobileconfig, or Templates › Preference file with the .plist."),
                         ("By hand", "Double-click the profile, or defaults import for one user.")],
                watch: ["Some apps only read a key at launch: quit and reopen after the profile lands."]),
        AppKind(title: "Electron or cross-platform app",
                examples: "Chat, editor and AI desktop apps built on Electron or similar.",
                finds: "Most settings in JSON files under ~/Library/Application Support/<App>, with home-folder paths and runtime files beside them.",
                export: ["apply-settings.sh merges the JSON settings into each user's file and rewrites home paths for that user.",
                         "--pkg installs the script with a login agent so every user gets it once.",
                         "The profile still carries privacy permissions and login items."],
                deploy: [("Jamf Pro", "The package in a policy, or the script on the Login trigger once per user; the profile alongside."),
                         ("Intune", "The package as macOS app (PKG), or the script as a shell script run once; the profile as Custom.")],
                watch: ["Check the vendor's admin guide first: some read a managed preferences domain for policy.",
                        "Sign-ins and licence keys never travel; users sign in on their own Mac."]),
        AppKind(title: "App Store app",
                examples: "Apps bought or licensed through Apple Business Manager or Apple School Manager.",
                finds: "An App Store receipt and, usually, a sandbox container for its preferences.",
                export: ["The .mobileconfig for its preferences (AppScope reads the container).",
                         "Don't use --with-app: App Store apps are licensed per user or device and installed from the store."],
                deploy: [("Jamf Pro", "Mac Apps with Volume Purchasing (Apps and Books), plus the profile."),
                         ("Intune", "Apps › macOS › Volume Purchase Program apps, plus the profile.")],
                watch: ["Updates come from the App Store; your MDM can push them."]),
        AppKind(title: "Security agent, VPN or network filter",
                examples: "Endpoint security, VPN and content filter clients.",
                finds: "A system extension, launchd daemons, and privacy needs such as Full Disk Access.",
                export: ["System extension policy and managed login items, so users don't get approval prompts.",
                         "Full Disk Access only if the vendor requires it (off by default).",
                         "The check scripts confirm the version and team on every Mac."],
                deploy: [("Jamf Pro", "The vendor's signed package and the vendor's own profile first; compare them with this export."),
                         ("Intune", "The vendor's package as line-of-business or PKG app, and their profile as Custom.")],
                watch: ["Enrolment tokens and tenant keys are secrets: they're left out. Use the vendor's install parameters."]),
        AppKind(title: "Video and screen-sharing app",
                examples: "Video meeting and remote support apps.",
                finds: "Camera, Microphone and Screen Recording usage descriptions, plus a launchd helper.",
                export: ["Profile for preferences and login items.",
                         "Camera and Microphone stay off: MDM can only deny them.",
                         "Screen Recording can only be set so standard users may approve it themselves."],
                deploy: [("Jamf Pro", "Vendor package or App Installers title, plus the profile."),
                         ("Intune", "Vendor package as PKG or DMG app, plus the profile.")],
                watch: ["Tell users they will be asked for the camera and microphone the first time."]),
        AppKind(title: "Menu bar agent or sync client",
                examples: "Backup, sync, clipboard and status bar tools that start at login.",
                finds: "A login item or launchd agent, often a helper app inside the bundle.",
                export: ["Managed login items: no \u{201C}background item added\u{201D} alert, and users can't turn it off.",
                         "The check scripts confirm the launchd job is loaded."],
                deploy: [("Jamf Pro", "Profile first, then the app, so the login item is allowed when it registers."),
                         ("Intune", "Same order: profile, then app.")],
                watch: ["If the agent runs as root it is a daemon: the export lists it under background items too."]),
        AppKind(title: "Command-line tool",
                examples: "Homebrew formulae and vendor CLIs in /usr/local/bin or /opt.",
                finds: "No app bundle or bundle ID, so no configuration profile can target it.",
                export: ["export-config needs an app bundle. Use appscope profile and appscope check instead.",
                         "Write a check profile from a working install (appscope check --init) to verify other Macs."],
                deploy: [("Jamf Pro", "A package or a script that installs it; the check profile in a script."),
                         ("Intune", "A shell script or PKG; the check as a custom attribute.")],
                watch: ["Its settings are usually dotfiles in each home folder, which AppScope doesn't export."]),
    ]

    static func e(_ s: String) -> String { ExportGuide.e(s) }

    public static func html() -> String {
        func list(_ items: [String]) -> String { items.isEmpty ? "" : "<ul>" + items.map { "<li>\(e($0))</li>" }.joined() + "</ul>" }
        let stopHTML = stops.enumerated().map { i, s in
            "<div class=\"stop\"><span class=\"n\">\(i + 1)</span><h3>\(e(s.title))</h3><p>\(e(s.text))</p><pre>\(e(s.commands))</pre><p class=\"where\">In the app: \(e(s.whereInApp))</p></div>"
        }.joined()
        let help = ExportHelp.all.map { t in
            """
            <article class="card" id="\(e(t.id))">
              <header><h3>\(e(t.title))</h3></header>
              <p>\(e(t.summary))</p>
              <div class="two">
                <div><h4>Use it for</h4>\(list(t.useFor))</div>
                <div><h4>Choosing</h4>\(list(t.choose))</div>
              </div>
              \(t.cannot.isEmpty ? "" : "<h4>It can't</h4>" + list(t.cannot))
              \(t.links.isEmpty ? "" : "<p class=\"links\">" + t.links.map { "<a href=\"\(e($0.url))\">\(e($0.title))</a>" }.joined(separator: " · ") + "</p>")
            </article>
            """
        }.joined(separator: "\n")
        let kindHTML = kinds.map { k in
            """
            <article class="card">
              <header><h3>\(e(k.title))</h3></header>
              <p class="ex">\(e(k.examples))</p>
              <h4>What AppScope finds</h4><p>\(e(k.finds))</p>
              <h4>What to export</h4>\(list(k.export))
              <h4>How to deploy</h4><ul>\(k.deploy.map { "<li><b>\(e($0.0))</b> \(e($0.1))</li>" }.joined())</ul>
              <h4>Watch for</h4>\(list(k.watch))
            </article>
            """
        }.joined(separator: "\n")
        let signRows: [(what: String, needs: String, how: String, command: String)] = [
            ("Configuration profile", "Not for Jamf Pro or Intune: they sign what they deliver. Sign it yourself for double-click installs or an MDM that doesn't.",
             "Any signing identity in your keychain; a Developer ID Application certificate is the usual one. When exporting:", "--sign \"<identity>\""),
            ("Installer package", "Not for Jamf Pro policies or Intune's macOS app (PKG) type. Yes for Intune's line-of-business type, MDMs that install through Apple's InstallEnterpriseApplication command, and double-click installs.",
             "A Developer ID Installer certificate. AppScope uses one from your keychain automatically, or name it:", "--pkg-sign \"Developer ID Installer: Name (TEAMID)\""),
            ("Notarization", "Only for packages people download and open themselves; Gatekeeper checks those. Packages your MDM installs aren't checked.",
             "Submit, then staple the ticket to the package:", "xcrun notarytool submit file.pkg --keychain-profile <profile> --wait\nxcrun stapler staple file.pkg"),
        ]
        let signHTML = signRows.map { "<tr><th>\(e($0.what))</th><td>\(e($0.needs))</td><td>\(e($0.how))<pre>\(e($0.command))</pre></td></tr>" }.joined()

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>AppScope guide</title>
        <meta name="description" content="How AppScope works, what each export choice is for, how different kinds of Mac apps deploy through Jamf Pro and Intune, and how signing works.">
        <style>
        \(ExportGuide.css)
        .stops{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,340px),1fr));gap:18px;margin-top:18px}
        .stop{background:var(--card);border:1px solid var(--line);border-radius:6px;padding:18px;position:relative}
        .stop .n{font-size:14px;font-weight:800;color:var(--route)}
        .stop pre{background:light-dark(#13242e,#06121a);color:#e6eef0;border-radius:6px;padding:10px 12px;font:13px/1.45 ui-monospace,Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere}
        .where{font-size:14px;color:var(--soft)}
        .ex{color:var(--soft)}
        .links{font-size:14px}
        .sign th{width:11em}
        .sign td{font-size:15px}
        .sign pre{margin:6px 0 0;font:13px/1.45 ui-monospace,Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere;color:var(--route)}
        .toc{display:flex;flex-wrap:wrap;gap:8px 18px;font-size:15px;margin-top:14px}
        .worked ol li{margin:8px 0}
        .worked code{font-size:13px}
        </style>
        </head>
        <body>
        <section class="band hero">
          <div class="wrap">
            <div>
              <h1>How AppScope works</h1>
              <p class="lede">AppScope looks inside any app running on a Mac: where it came from, who signed it, what it loads, what it logs and whether it is healthy. When one Mac has an app set up right, it exports that setup so Jamf Pro, Intune or a script can give every Mac the same one, then checks that it landed.</p>
              <nav class="toc"><a href="#stops">Six stops</a><a href="#choices">Export choices</a><a href="#kinds">Kinds of apps</a><a href="#example">A worked example</a><a href="#signing">Signing</a></nav>
            </div>
            <aside class="legend">
              <div class="figs"><div><b>6</b><span>stops, in the app and the CLI</span></div><div><b>9</b><span>files in an export, plus a .pkg if chosen</span></div><div><b>7</b><span>kinds of apps below</span></div><div><b>0</b><span>tools needed on target Macs</span></div></div>
              <p class="meta">\(e(AppScope.productName)) \(e(AppScope.version)) · \(e(AppScope.organization))</p>
            </aside>
            <svg class="map" viewBox="0 0 1200 330" role="img" aria-label="A route with six stops: inspect, logs, check, record installs, export, deploy and verify">
              <g fill="none" stroke="var(--brown)" stroke-width="1.6">
                <path d="M0 300 C150 250 260 320 420 270 S680 190 840 245 S1060 310 1200 260" stroke-opacity=".32"/>
                <path d="M0 275 C160 225 270 295 430 245 S690 165 850 220 S1070 285 1200 235" stroke-opacity=".24"/>
                <path d="M0 322 C170 280 280 335 440 298 S700 225 860 270 S1080 330 1200 290" stroke-opacity=".18"/>
              </g>
              <path d="M90 150 C170 80 250 80 300 140 S420 210 500 150 S610 70 690 130 S820 210 900 150 S1030 70 1110 130" fill="none" stroke="var(--route)" stroke-width="6" stroke-dasharray="16 11" stroke-linecap="round"/>
              <path d="M1110 175 C1000 300 300 300 90 190" fill="none" stroke="var(--route)" stroke-width="2.5" stroke-dasharray="3 10" stroke-linecap="round"/>
              <g font-family="inherit" text-anchor="middle" fill="var(--ink)">
                <g transform="translate(90 150)"><circle r="40" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><circle r="15" fill="none" stroke="var(--ink)" stroke-width="3"/><path d="M11 11 L24 24" stroke="var(--ink)" stroke-width="4" stroke-linecap="round"/></g>
                <text x="90" y="222" font-size="21" font-weight="800">Inspect</text>
                <g transform="translate(300 140)"><circle r="40" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><path d="M-18 -12 h36 M-18 -2 h26 M-18 8 h32 M-18 18 h18" stroke="var(--ink)" stroke-width="3.5" stroke-linecap="round"/></g>
                <text x="300" y="70" font-size="21" font-weight="800">Read logs</text>
                <g transform="translate(500 150)"><circle r="40" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><path d="M-16 0 l11 12 l22 -24" fill="none" stroke="var(--route)" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/></g>
                <text x="500" y="222" font-size="21" font-weight="800">Check</text>
                <g transform="translate(690 130)"><circle r="40" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><path d="M-16 -18 h32 v36 h-32 z M-8 -6 h16 M-8 4 h16" fill="none" stroke="var(--ink)" stroke-width="3" stroke-linejoin="round"/></g>
                <text x="690" y="60" font-size="21" font-weight="800">Record installs</text>
                <g transform="translate(900 150)"><circle r="40" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><path d="M-20 -14 h14 l6 6 h20 v26 h-40 z" fill="var(--sea)" stroke="var(--ink)" stroke-width="3" stroke-linejoin="round"/></g>
                <text x="900" y="222" font-size="21" font-weight="800">Export setup</text>
                <g transform="translate(1110 130)"><rect x="-34" y="-28" width="50" height="36" rx="5" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/><rect x="-16" y="-12" width="50" height="36" rx="5" fill="var(--land)" stroke="var(--ink)" stroke-width="3"/></g>
                <text x="1100" y="60" font-size="21" font-weight="800">Every Mac</text>
                <text x="600" y="312" font-size="18" font-weight="700" fill="var(--route)">check scripts report back: PASS, or what differs on each Mac</text>
              </g>
            </svg>
          </div>
        </section>

        <section class="band" id="stops"><div class="wrap">
          <h2>Six stops, one tool</h2>
          <p>Every stop works in the app window and as an <code>appscope</code> command, so the same answers come from a click, a script or an SSH session (<code>appscope tui</code>).</p>
          <div class="stops">\(stopHTML)</div>
        </div></section>

        <section class="band needs" id="choices"><div class="wrap" style="display:block">
          <h2>What each export choice is for</h2>
          <p>The same help sits behind the ⓘ beside each section of Export Configuration.</p>
          <div class="cards">
        \(help)
          </div>
        </div></section>

        <section class="band" id="kinds"><div class="wrap">
          <h2>Deploying different kinds of apps</h2>
          <p>Apps keep their settings and permissions in different places, so the same export is used differently. Find the kind closest to yours.</p>
          <div class="cards">
        \(kindHTML)
          </div>
        </div></section>

        <section class="band needs worked" id="example"><div class="wrap" style="display:block">
          <h2>A worked example: an Electron app to 200 Macs with Jamf Pro</h2>
          <ol>
            <li>Set the app up on one Mac the way everyone should have it, then quit and reopen it so its files are written.</li>
            <li>In AppScope select it and press Export Configuration (or <code>appscope export-config &lt;app&gt; --list</code>). Check the config files: the settings file is on, runtime files such as <code>last-run-marks.json</code> are off with the reason shown.</li>
            <li>Turn on the installer package. Leave the app out of it if the vendor has a package or an App Installers title.</li>
            <li>Export. guide.html opens: follow its Jamf Pro column. App first (App Installers or the vendor package), then the profile, then the settings package in a policy.</li>
            <li>Add <code>jamf-extension-attribute.sh</code> as an extension attribute and a smart group where the result isn't PASS. Macs fall out of the group as they match.</li>
            <li>When the vendor ships a new version, export again on the reference Mac: the export ID changes, so <code>--once</code> applies the new settings once more per user.</li>
          </ol>
        </div></section>

        <section class="band" id="signing"><div class="wrap">
          <h2>Signing</h2>
          <p>Nothing in an export has to be signed for Jamf Pro or for Intune's PKG type. Sign when the route below needs it.</p>
          <div class="scroll"><table class="sign"><tr><th>What</th><th>Needs signing?</th><th>How</th></tr>\(signHTML)</table></div>
          <h3 style="margin-top:24px">Getting the certificates</h3>
          <ol class="steps">
            <li>An Apple Developer Program team (the account holder or an admin) creates them at <a href="\(Docs.installerCert)">Certificates › Add</a>: choose Developer ID Installer for packages, Developer ID Application for apps and profiles.</li>
            <li>Make the signing request in Keychain Access (Certificate Assistant › Request a Certificate From a Certificate Authority), upload it, download the certificate and double-click it.</li>
            <li><code>security find-identity -v</code> lists the identities AppScope can use. Export again and the package is signed.</li>
            <li>Notarizing for downloads: <a href="\(Docs.notarization)">Apple's notarization guide</a>.</li>
          </ol>
          <p class="links">More: <a href="\(Docs.intuneLOB)">Intune line-of-business apps</a> · <a href="\(Docs.jamfPackages)">Jamf Pro packages</a> · <a href="\(Docs.appleManagedApps)">Apple: distribute managed apps</a></p>
        </div></section>

        <footer class="band"><div class="wrap">\(e(AppScope.productName)) \(e(AppScope.version)). Help › AppScope Guide in the app, or <code>appscope guide --open</code>. Every export writes its own guide.html for that app.</div></footer>
        </body>
        </html>

        """
    }
}
