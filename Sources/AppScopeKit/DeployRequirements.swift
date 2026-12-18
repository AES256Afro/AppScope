import Foundation

/// What a target Mac needs before an exported setup can work there, and where the app itself
/// came from: an export moves settings, so the app has to arrive some other way.
public struct AppRequirements: Codable, Sendable {
    public var version: String?
    public var build: String?
    /// LSMinimumSystemVersion.
    public var minimumMacOS: String?
    /// CPU types in the main executable (arm64, x86_64).
    public var architectures: [String]
    public var installKind: String
    public var installSummary: String
    public var packageIDs: [String]
    public var homebrewCask: String?
    public var fromAppStore: Bool
    /// Host the app was downloaded from (quarantine record), without path or query.
    public var downloadedFrom: String?
    public var signer: String
    public var notarized: Bool?
    public var teamID: String?
    /// Libraries outside the bundle and outside macOS: they must already be on the target.
    public var externalLibraries: [String]
    public var missingLibraries: [String]
    public var launchdLabel: String?
    /// Login items and privileged helpers shipped inside the bundle.
    public var bundledHelpers: [String]

    /// How to get the app onto other Macs, per platform, from what is known about its source.
    public var howToGetTheApp: [Step] {
        var out: [Step] = []
        if fromAppStore {
            out.append(Step(platform: "Jamf Pro", text: "Buy the app in Apple Business Manager (Apps and Books), then Computers › Mac App Store Apps › New, and scope it."))
            out.append(Step(platform: "Intune", text: "Sync Apple Business Manager apps (Tenant administration › Connectors › Apple VPP tokens), then assign the app as required."))
        } else if let cask = homebrewCask {
            out.append(Step(platform: "Jamf Pro", text: "Homebrew isn't a Jamf source. Download the vendor's .pkg or .dmg and add it under Settings › Computer management › Packages, or use App Installers if the app is in Jamf's catalogue."))
            out.append(Step(platform: "Intune", text: "Download the vendor's .pkg or .dmg and add it under Apps › macOS › Add (macOS app (PKG) or (DMG))."))
            out.append(Step(platform: "By hand", text: "brew install --cask \(cask)"))
        } else if !packageIDs.isEmpty {
            out.append(Step(platform: "Jamf Pro", text: "Upload the vendor's installer package (receipt \(packageIDs[0])) under Settings › Computer management › Packages and install it from a policy."))
            out.append(Step(platform: "Intune", text: "Apps › macOS › Add › macOS app (PKG), using the vendor's signed .pkg."))
        } else {
            let from = downloadedFrom.map { " from \($0)" } ?? ""
            out.append(Step(platform: "Jamf Pro", text: "Download the app\(from); if it is in Jamf App Installers, use that. Otherwise wrap it in a package (or export with --pkg --with-app) and upload it under Settings › Computer management › Packages."))
            out.append(Step(platform: "Intune", text: "Download the app\(from) as a .dmg or .pkg and add it under Apps › macOS › Add (macOS app (DMG) or (PKG)). Export with --pkg --with-app to get a .pkg holding this exact copy."))
        }
        return out
    }

    public struct Step: Codable, Sendable, Hashable {
        public var platform: String
        public var text: String
        /// Vendor documentation for this step.
        public var link: String? = nil
    }

    /// Plain-language problems a target Mac could hit.
    public var risks: [String] {
        var out: [String] = []
        if architectures == ["arm64"] { out.append("Apple silicon only: it won't run on Intel Macs.") }
        if architectures == ["x86_64"] { out.append("Intel only: Apple silicon Macs need Rosetta 2 (softwareupdate --install-rosetta).") }
        if let m = minimumMacOS { out.append("Needs macOS \(m) or later.") }
        if !externalLibraries.isEmpty { out.append("Loads \(externalLibraries.count) librar\(externalLibraries.count == 1 ? "y" : "ies") from outside the app (for example \(externalLibraries[0])); install those first or the app won't start.") }
        if !missingLibraries.isEmpty { out.append("\(missingLibraries.count) librar\(missingLibraries.count == 1 ? "y is" : "ies are") already missing on this Mac; fix that before copying the setup.") }
        if signer == "adhoc" || signer == "unsigned" || signer == "development" { out.append("Not signed with Developer ID: Gatekeeper blocks it on other Macs, and privacy payloads can't name it.") }
        else if notarized == false { out.append("Not notarized: Gatekeeper may block the first launch on other Macs.") }
        return out
    }
}

extension AppRequirements {
    static func from(profile p: InstallProfile, appPath: String, info: [String: Any], signature s: SignatureInfo) -> AppRequirements {
        let deps = p.dependencies
        let helpers = ["Contents/Library/LoginItems", "Contents/Library/LaunchServices", "Contents/Library/SystemExtensions"].flatMap { sub in
            ((try? FileManager.default.contentsOfDirectory(atPath: "\(appPath)/\(sub)")) ?? []).sorted().filter { !$0.hasPrefix(".") }
        }
        let host = p.install.quarantine?.whereFroms.compactMap { URL(string: $0)?.host }.first
        return AppRequirements(
            version: info["CFBundleShortVersionString"] as? String ?? p.bundle?.version,
            build: info["CFBundleVersion"] as? String ?? p.bundle?.build,
            minimumMacOS: info["LSMinimumSystemVersion"] as? String,
            architectures: deps?.architectures ?? [],
            installKind: p.install.kind.rawValue,
            installSummary: p.install.summary,
            packageIDs: p.install.packageReceipts.map(\.identifier),
            homebrewCask: p.install.homebrew.flatMap { $0.kind == .cask ? $0.name : nil },
            fromAppStore: p.install.kind == .appStore || p.install.hasAppStoreReceipt,
            downloadedFrom: host,
            signer: s.signer.rawValue,
            notarized: s.isNotarized,
            teamID: s.teamID,
            externalLibraries: (deps?.libraries ?? []).filter { $0.kind == .thirdParty }.map { ($0.resolvedPath ?? $0.installName).abbreviatingHome },
            missingLibraries: (deps?.missing ?? []).map(\.installName),
            launchdLabel: p.launchd?.label,
            bundledHelpers: helpers)
    }
}
