import Foundation

/// What each choice in the export sheet is for: shown as help in the sheet, and in the AppScope guide.
public struct ExportHelpTopic: Sendable, Identifiable {
    public var id: String
    public var title: String
    public var summary: String
    /// What people use it for.
    public var useFor: [String]
    /// When to turn it on, change it, or leave it.
    public var choose: [String]
    public var cannot: [String]
    public var links: [HelpLink]
}

public struct HelpLink: Sendable, Hashable {
    public var title: String
    public var url: String
}

public enum ExportHelp {
    public static let preferences = ExportHelpTopic(
        id: "preferences", title: "Preferences",
        summary: "Settings the app reads through macOS preferences (its defaults domain). A configuration profile can set these on every Mac.",
        useFor: ["Same theme, servers, update policy and feature switches on every Mac",
                 "Locking a setting so users can't change it (managed)",
                 "Giving new users a starting point they can change (set once)"],
        choose: ["Managed: for policy (update channel, server address, telemetry off). Users see the setting greyed out.",
                 "Set once: for convenience defaults. Applied the first time, then the user's own choice wins.",
                 "Per-Mac state (window positions, IDs, timestamps) is hidden and left out; turn it on only to look."],
        cannot: ["Set values the app keeps in its own files or a database", "Sign anyone in"],
        links: [HelpLink(title: "Jamf Pro: configuration profiles", url: Docs.jamfProfiles),
                HelpLink(title: "Intune: preference file", url: Docs.intunePrefFile)])

    public static let configFiles = ExportHelpTopic(
        id: "config-files", title: "Config files",
        summary: "Settings the app keeps in files under Application Support (JSON, YAML, INI). Common for Electron and cross-platform apps. A profile can't reach them, so they go in apply-settings.sh.",
        useFor: ["Electron apps such as chat, editor and AI desktop apps whose settings live in a JSON file",
                 "Plugin lists, templates, key bindings and connector settings"],
        choose: ["Files marked off by default are runtime state (marks, queues, downloads): leave them off unless you know the app needs them.",
                 "JSON is merged into the target's file, so the target keeps its own other keys and sign-ins.",
                 "Paths in your home folder are written as each target user's home."],
        cannot: ["Carry secrets or account IDs (left out)", "Reach settings in SQLite or LevelDB databases or the keychain"],
        links: [HelpLink(title: "Jamf Pro: scripts", url: Docs.jamfScripts),
                HelpLink(title: "Intune: shell scripts", url: Docs.intuneScripts)])

    public static let privacy = ExportHelpTopic(
        id: "privacy", title: "Privacy permissions (PPPC)",
        summary: "Grants the app access to folders, calendars, contacts and similar without a prompt, pinned to its code signature so a look-alike app doesn't get it.",
        useFor: ["Apps that open the Desktop, Documents or Downloads folders", "Backup, security and sync tools that need Full Disk Access",
                 "Automation tools that need Accessibility"],
        choose: ["Services come from the app's own usage descriptions; turn on only what the app does for your users.",
                 "Full Disk Access and Accessibility are offered for every app and off by default: turn them on only when the vendor says so."],
        cannot: ["Grant Camera or Microphone (MDM can only deny them)", "Grant Screen Recording (MDM can only let standard users approve it)",
                 "Work when installed by double-click: only an MDM can deliver this payload"],
        links: [HelpLink(title: "Apple: PPPC payload", url: Docs.applePPPC)])

    public static let background = ExportHelpTopic(
        id: "background", title: "Background items and extensions",
        summary: "Allows the app's launchd jobs, login items and system extensions ahead of time.",
        useFor: ["Sync clients, agents and helpers that run at login", "VPN, security and network filter apps with system extensions"],
        choose: ["Managed login items stop the \u{201C}background item added\u{201D} alert and stop users turning the item off.",
                 "Leave system extensions on for apps that ship one; users can't approve them on a managed Mac without it."],
        cannot: ["Load the extension or job by itself: the app still has to be installed"],
        links: [HelpLink(title: "Apple: managed login items", url: Docs.appleLoginItems)])

    public static let package = ExportHelpTopic(
        id: "package", title: "Installer package",
        summary: "One .pkg that installs apply-settings.sh and a login agent: the user logged in now gets the setup at once, and every other user at their first login.",
        useFor: ["Macs with several users, or users who haven't logged in yet", "MDMs that deploy packages more easily than scripts",
                 "Putting this Mac's copy of the app in the same package (--with-app), when its licence allows"],
        choose: ["Unsigned works for Jamf Pro and Intune's macOS app (PKG) type.",
                 "Sign it (a Developer ID Installer certificate) for Intune's line-of-business type, MDMs that install through Apple's InstallEnterpriseApplication command, and double-click installs.",
                 "Leave the app out when the vendor has its own installer or an App Installers or App Store route: the vendor's updates then keep working."],
        cannot: ["Update the app later: the vendor's updater or your MDM does that"],
        links: [HelpLink(title: "Jamf Pro: packages", url: Docs.jamfPackages),
                HelpLink(title: "Intune: macOS app (PKG)", url: Docs.intunePkg),
                HelpLink(title: "Developer ID Installer certificate", url: Docs.installerCert)])

    public static let needs = ExportHelpTopic(
        id: "needs", title: "What the other Macs need",
        summary: "The app version, CPU types, minimum macOS, outside libraries and helpers the export depends on, and how the app got onto this Mac.",
        useFor: ["Choosing how to get the app onto the other Macs before the settings arrive", "Spotting a Mac that is too old or the wrong CPU type"],
        choose: ["Deploy the app first, then the profile and settings.", "An Intel-only app on Apple silicon needs Rosetta installed."],
        cannot: ["Install the app: it says how"],
        links: [HelpLink(title: "Jamf Pro: App Installers", url: Docs.jamfAppInstallers),
                HelpLink(title: "Intune: macOS app (DMG)", url: Docs.intuneDMG),
                HelpLink(title: "Apple: distribute managed apps", url: Docs.appleManagedApps)])

    public static let guide = ExportHelpTopic(
        id: "guide", title: "Deployment guide",
        summary: "guide.html: a one-page guide to this export. What each file holds, what it can't do, the route for Jamf Pro, Intune, another MDM or no MDM, and what the other Macs need.",
        useFor: ["Handing the export to whoever runs Jamf or Intune", "Attaching to a change request (README.txt has the same as text)"],
        choose: ["Leave it on unless you only want the files; README.txt is always written."],
        cannot: [],
        links: [])

    public static let checks = ExportHelpTopic(
        id: "checks", title: "Check scripts",
        summary: "jamf-extension-attribute.sh and intune-custom-attribute.sh run on each target Mac with nothing but macOS and report PASS, NOT INSTALLED, or what differs.",
        useFor: ["A Jamf smart group of Macs that don't match", "Intune device status for the same", "Proof for a ticket that a rollout landed"],
        choose: ["They are always written; use the one for your MDM."],
        cannot: ["Fix what they find"],
        links: [HelpLink(title: "Jamf Pro: extension attributes", url: Docs.jamfEA),
                HelpLink(title: "Intune: custom attributes", url: Docs.intuneScripts)])

    public static let all = [preferences, configFiles, privacy, background, package, needs, checks, guide]
}
