import Foundation
import AppScopeKit

struct ConfigCommand {
    static var usage: String {
        let keys = Branding.Key.allCases.map { "  \($0.cliName.padding(toLength: 14, withPad: " ", startingAt: 0)) \($0.summary)" }
            .joined(separator: "\n")
        return """
        USAGE: appscope config [<setting> [<value> | --reset]]
               appscope config --reset-branding

        Show or change saved settings. The app (Settings, ⌘,) changes the same ones.

          appscope config                          Show every setting and where it comes from
          appscope config <setting>                Show one
          appscope config <setting> <value>        Save it
          appscope config <setting> --reset        Go back to the default
          appscope config --reset-branding         Reset every brand.* setting and appearance

        SETTINGS:
          captures-dir   Where evidence folders are saved (relative paths are made absolute)
          checks-dir     Where check profiles are read from (`appscope check`, the Health tab)
        \(keys)

        EXAMPLES:
          appscope config brand.name "Acme AppScope"
          appscope config brand.color "#1A5276"
          appscope config brand.label none
          appscope config appearance dark

        All settings live in the \(AppScope.preferencesDomain) preferences domain. An MDM configuration
        profile for the same domain sets them for every Mac, and managed values can't be changed here.
        The captures directory is resolved: --out, then $APPSCOPE_CAPTURES, then the setting, then
        ~/AppScope/Captures.
        """
    }

    enum Action {
        case showAll
        case show(String)
        case set(String, String)
        case reset(String)
        case resetBranding
    }
    var action: Action

    init(_ args: inout Arguments) throws {
        if args.flag("--reset-branding") {
            try args.finish()
            action = .resetBranding
            return
        }
        guard let key = args.popCommand() else {
            try args.finish()
            action = .showAll
            return
        }
        guard key == "captures-dir" || key == "checks-dir" || Branding.Key(cliName: key) != nil else {
            throw UsageError("unknown setting '\(key)' (try: captures-dir, checks-dir, \(Branding.Key.allCases.map(\.cliName).joined(separator: ", ")))")
        }
        if args.flag("--reset") {
            action = .reset(key)
        } else if let value = args.popCommand() {
            action = .set(key, value)
        } else {
            action = .show(key)
        }
        try args.finish()
    }

    func run() throws -> Int32 {
        switch action {
        case .showAll:
            printCaptures()
            printChecks()
            for k in Branding.Key.allCases { printBrand(k) }
        case .show(let key):
            if key == "captures-dir" { printCaptures() } else if key == "checks-dir" { printChecks() } else { printBrand(Branding.Key(cliName: key)!) }
        case .set("captures-dir", let path):
            let saved = try CaptureRoot.save(path)
            print("Saved: evidence folders now go to \(saved.abbreviatingHome)")
            if ProcessInfo.processInfo.environment["APPSCOPE_CAPTURES"].map({ !$0.isEmpty }) == true {
                print(Style.terminal.yellow("! ") + "APPSCOPE_CAPTURES is set in this shell and takes precedence.")
            }
        case .reset("captures-dir"):
            try CaptureRoot.reset()
            print("Reset: evidence folders go to \(CaptureRoot.resolve().url.path.abbreviatingHome)")
        case .set("checks-dir", let path):
            let saved = try CheckFolder.save(path)
            print("Saved: check profiles are now read from \(saved.abbreviatingHome)")
            if ProcessInfo.processInfo.environment["APPSCOPE_CHECKS"].map({ !$0.isEmpty }) == true {
                print(Style.terminal.yellow("! ") + "APPSCOPE_CHECKS is set in this shell and takes precedence.")
            }
        case .reset("checks-dir"):
            try CheckFolder.reset()
            print("Reset: check profiles are read from \(CheckFolder.resolve().url.path.abbreviatingHome)")
        case .set(let key, let value):
            let k = Branding.Key(cliName: key)!
            try Branding.set(k, value)
            printBrand(k, prefix: "Saved: ")
        case .reset(let key):
            let k = Branding.Key(cliName: key)!
            try Branding.set(k, nil)
            printBrand(k, prefix: "Reset: ")
        case .resetBranding:
            Branding.resetAll()
            let managed = Branding.Key.allCases.filter { Branding.source($0) == .managed }
            print("Reset branding and appearance to the defaults" + (managed.isEmpty ? "." : " (except MDM-managed: \(managed.map(\.cliName).joined(separator: ", ")))."))
        }
        return 0
    }

    private func printCaptures() {
        let root = CaptureRoot.resolve()
        let origin: String
        switch root.source {
        case .saved, .managed: origin = "\(root.source.rawValue): \(AppScope.preferencesDomain) \(Settings.capturesDirectoryKey)"
        default: origin = root.source.rawValue
        }
        print(row("captures-dir", root.url.path.abbreviatingHome, origin))
    }

    private func printChecks() {
        let folder = CheckFolder.resolve()
        let origin: String
        switch folder.source {
        case .saved, .managed: origin = "\(folder.source.rawValue): \(AppScope.preferencesDomain) \(CheckFolder.settingKey)"
        default: origin = folder.source.rawValue
        }
        print(row("checks-dir", folder.url.path.abbreviatingHome, origin))
    }

    private func printBrand(_ k: Branding.Key, prefix: String = "") {
        let b = Branding.current()
        let value: String
        switch k {
        case .productName: value = b.productName
        case .organization: value = b.organization
        case .label: value = b.label.isEmpty ? "(hidden)" : b.label
        case .primaryColor: value = b.primaryHex
        case .accentColor: value = b.accentHex
        case .logoPath: value = b.logoPath?.abbreviatingHome ?? "(built-in mark)"
        case .appearance: value = b.appearance.rawValue
        }
        let src = Branding.source(k)
        print(prefix + row(k.cliName, value, src == .defaultValue ? "default" : "\(src.rawValue): \(AppScope.preferencesDomain) \(k.rawValue)"))
    }

    private func row(_ key: String, _ value: String, _ origin: String) -> String {
        key.padding(toLength: 14, withPad: " ", startingAt: 0) + value + "  " + Style.terminal.dim("(\(origin))")
    }
}
