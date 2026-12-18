import Darwin
import Foundation

public struct InstallInfo: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Part of macOS (/System, /usr/bin, Cryptex apps like Safari).
        case system
        case appStore
        case homebrewFormula
        case homebrewCask
        /// Installed by a .pkg (directly, or via MDM such as Jamf/Kandji/Intune).
        case package
        /// Dragged in from a download (has a quarantine record, no receipt).
        case downloaded
        /// Copied, built locally, or otherwise untraceable.
        case unknown
    }

    public var kind: Kind
    public var summary: String
    public var location: String
    public var packageReceipts: [PackageReceipt]
    public var homebrew: HomebrewInfo?
    public var hasAppStoreReceipt: Bool
    public var quarantine: QuarantineInfo?
    /// Running from a randomized read-only copy because it was never moved out of
    /// Downloads/a DMG. Updates and relative paths often break.
    public var isTranslocated: Bool
    public var managedPreferences: [String]
}

public struct PackageReceipt: Codable, Hashable, Sendable {
    public var identifier: String
    public var version: String?
    public var installDate: Date?
    public var volume: String?
    /// `file`: pkgutil maps this exact file to the package. `receipt`: the package's
    /// file list contains the app (pkgutil's file lookup misses apps that updated themselves).
    /// `receipt-moved`: the package installed it to `installedTo`, and it was moved after.
    public var matchedBy: String?
    public var installedTo: String?
}

public struct HomebrewInfo: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case formula, cask }
    public var kind: Kind
    public var name: String
    public var version: String?
    public var prefix: String
}

public struct QuarantineInfo: Codable, Hashable, Sendable {
    /// App that downloaded it ("Safari", "Google Chrome", "curl" doesn't set one).
    public var agent: String?
    public var date: Date?
    public var whereFroms: [String]
    /// Gatekeeper "Open" approved by a user.
    public var userApproved: Bool
}

public enum InstallSource {
    static let systemPrefixes = ["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/usr/lib/",
                                 "/bin/", "/sbin/", "/Library/Apple/"]

    static func detect(executable: String, bundle: BundleInfo?, user: String?) -> InstallInfo {
        let real = executable.resolvedPath
        let bundlePath = bundle.map { outermostApp(containing: $0.path) }
        let location = bundlePath ?? executable
        var receipts = packageReceipts(for: executable)
        if receipts.isEmpty {
            receipts = receiptsFromDatabase(installedPath: location, bundleID: bundle?.identifier)
        }
        let brew = Homebrew.formula(forPath: real) ?? bundlePath.flatMap(Homebrew.cask(forApp:))
        let mas = bundlePath.map { FileManager.default.fileExists(atPath: $0 + "/Contents/_MASReceipt/receipt") } ?? false
        let quarantine = quarantineInfo(path: location)
        let managed = bundle?.identifier.map { managedPreferences(bundleID: $0, user: user) } ?? []

        var info = InstallInfo(kind: .unknown, summary: "", location: location, packageReceipts: receipts,
                               homebrew: brew, hasAppStoreReceipt: mas, quarantine: quarantine,
                               isTranslocated: real.contains("/AppTranslocation/"), managedPreferences: managed)

        if systemPrefixes.contains(where: real.hasPrefix) || receipts.contains(where: { $0.identifier.hasPrefix("com.apple.pkg.") }) {
            info.kind = .system
            info.summary = "Part of macOS"
        } else if mas {
            info.kind = .appStore
            info.summary = "Mac App Store"
        } else if let brew {
            info.kind = brew.kind == .formula ? .homebrewFormula : .homebrewCask
            info.summary = "Homebrew \(brew.kind.rawValue) '\(brew.name)'" + (brew.version.map { " \($0)" } ?? "")
        } else if let r = receipts.first {
            info.kind = .package
            info.summary = "Package receipt \(r.identifier)" + (r.version.map { " \($0)" } ?? "")
        } else if let q = quarantine {
            info.kind = .downloaded
            info.summary = "Downloaded" + (q.agent.map { " with \($0)" } ?? "") + ", no installer receipt"
        } else {
            info.summary = "No receipt or download record (copied, built locally, or installed by a script)"
        }
        return info
    }

    /// Public form of `outermostApp(containing:)`, for the app's icons and labels.
    public static func outermostAppPath(_ path: String) -> String { outermostApp(containing: path) }

    /// `/Applications/Slack.app/Contents/Frameworks/Slack Helper.app` → `/Applications/Slack.app`.
    static func outermostApp(containing path: String) -> String {
        guard let r = path.range(of: ".app/") else { return path }
        return String(path[..<r.lowerBound]) + ".app"
    }

    static func packageReceipts(for path: String) -> [PackageReceipt] {
        guard let result = Shell.run("/usr/sbin/pkgutil", ["--file-info", path], timeout: 15),
              result.succeeded else { return [] }
        return parsePkgutil(result.stdout)
    }

    /// `pkgutil --file-info` prints one block per owning package.
    static func parsePkgutil(_ text: String) -> [PackageReceipt] {
        var receipts: [PackageReceipt] = []
        var current: [String: String] = [:]
        var headerVolume: String?
        func flush() {
            if let id = current["pkgid"] {
                receipts.append(PackageReceipt(
                    identifier: id, version: current["pkg-version"],
                    installDate: current["install-time"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)),
                    volume: current["volume"], matchedBy: "file", installedTo: nil))
            }
            current = headerVolume.map { ["volume": $0] } ?? [:]
        }
        // One `volume`/`path` header, then a block per owning package (blank-line separated); older
        // macOS repeated the header per block. A new pkgid or volume closes the previous block.
        for line in text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "volume" {
                if current["pkgid"] != nil { flush() }
                headerVolume = value
            }
            if key == "pkgid", current["pkgid"] != nil { flush() }
            current[key] = value
        }
        flush()
        return receipts
    }

    /// Finds packages in the receipt database whose file list contains `installedPath`.
    /// Only checks plausible packages (same vendor or name) to keep pkgutil calls few.
    static func receiptsFromDatabase(installedPath: String, bundleID: String?,
                                     directory: String = "/var/db/receipts") -> [PackageReceipt] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        let vendor = bundleID.map { $0.split(separator: ".").prefix(2).joined(separator: ".") }
        let token = ((installedPath as NSString).lastPathComponent as NSString).deletingPathExtension
            .lowercased().replacingOccurrences(of: " ", with: "")

        var found: [PackageReceipt] = []
        for name in names where name.hasSuffix(".plist") {
            guard let data = fm.contents(atPath: "\(directory)/\(name)"),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = plist["PackageIdentifier"] as? String
            else { continue }
            let prefix = plist["InstallPrefixPath"] as? String ?? ""
            // Some updaters (Microsoft AutoUpdate) install into a staging folder, then move
            // the app into place; then only the app's top-level name matches.
            let inPlace = relativePath(installedPath, prefix: prefix)
            let relative = inPlace ?? (installedPath as NSString).lastPathComponent
            let lower = id.lowercased()
            let plausible = id == bundleID || vendor.map { lower.hasPrefix($0.lowercased() + ".") } == true
                || (token.count >= 4 && lower.contains(token))
            guard plausible,
                  let files = Shell.run("/usr/sbin/pkgutil", ["--files", id], timeout: 15), files.succeeded,
                  files.stdout.split(separator: "\n").contains(where: { $0 == relative || $0 == "./" + relative })
            else { continue }
            found.append(PackageReceipt(identifier: id, version: plist["PackageVersion"] as? String,
                                        installDate: plist["InstallDate"] as? Date, volume: "/",
                                        matchedBy: inPlace != nil ? "receipt" : "receipt-moved",
                                        installedTo: inPlace != nil ? nil : "/" + prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))))
        }
        return found.sorted { ($0.installDate ?? .distantPast) > ($1.installDate ?? .distantPast) }
    }

    /// `/Applications/X.app` with prefix `Applications` → `X.app`; nil if outside the prefix.
    static func relativePath(_ path: String, prefix: String) -> String? {
        let trimmed = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmed.isEmpty ? "/" : "/" + trimmed + "/"
        guard path.hasPrefix(base), path.count > base.count else { return nil }
        return String(path.dropFirst(base.count))
    }

    static func quarantineInfo(path: String) -> QuarantineInfo? {
        guard let raw = xattr(path, "com.apple.quarantine").map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        var q = parseQuarantine(raw)
        if let data = xattr(path, "com.apple.metadata:kMDItemWhereFroms"),
           let froms = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] {
            q.whereFroms = froms.filter { !$0.isEmpty }
        }
        return q
    }

    /// `0083;6720f1a2;Safari;F1A2…` → flags;hex-epoch;agent;event-uuid
    static func parseQuarantine(_ raw: String) -> QuarantineInfo {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let flags = parts.first.flatMap { UInt32($0, radix: 16) } ?? 0
        let date = parts.count > 1 ? UInt64(parts[1], radix: 16).map { Date(timeIntervalSince1970: TimeInterval($0)) } : nil
        let agent = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
        return QuarantineInfo(agent: agent, date: date, whereFroms: [], userApproved: flags & 0x40 != 0)
    }

    static func managedPreferences(bundleID: String, user: String?) -> [String] {
        let base = "/Library/Managed Preferences"
        return ([base] + (user.map { ["\(base)/\($0)"] } ?? []))
            .map { "\($0)/\(bundleID).plist" }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func xattr(_ path: String, _ name: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard getxattr(path, name, &buf, size, 0, 0) == size else { return nil }
        return Data(buf)
    }
}

enum Homebrew {
    static let prefixes = ["/opt/homebrew", "/usr/local"]

    /// `/opt/homebrew/Cellar/nginx/1.27.2/bin/nginx` → formula nginx 1.27.2.
    static func formula(forPath real: String) -> HomebrewInfo? {
        for prefix in prefixes {
            let cellar = prefix + "/Cellar/"
            guard real.hasPrefix(cellar) else { continue }
            let parts = real.dropFirst(cellar.count).split(separator: "/", maxSplits: 2)
            guard parts.count >= 2 else { continue }
            return HomebrewInfo(kind: .formula, name: String(parts[0]), version: String(parts[1]), prefix: prefix)
        }
        return nil
    }

    /// Finds the cask whose metadata mentions this app, e.g. `"Google Chrome.app"`.
    static func cask(forApp appPath: String) -> HomebrewInfo? {
        let appName = (appPath as NSString).lastPathComponent
        let fm = FileManager.default
        for prefix in prefixes {
            let caskroom = prefix + "/Caskroom"
            guard let tokens = try? fm.contentsOfDirectory(atPath: caskroom) else { continue }
            for token in tokens where !token.hasPrefix(".") {
                let dir = "\(caskroom)/\(token)"
                let versions = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }
                if let v = versions.first(where: { fm.fileExists(atPath: "\(dir)/\($0)/\(appName)") }) {
                    return HomebrewInfo(kind: .cask, name: token, version: v, prefix: prefix)
                }
                guard let meta = fm.enumerator(atPath: dir + "/.metadata") else { continue }
                while let rel = meta.nextObject() as? String {
                    guard rel.hasSuffix(".json") || rel.hasSuffix(".rb"), rel.contains("Casks/"),
                          let text = try? String(contentsOfFile: "\(dir)/.metadata/\(rel)", encoding: .utf8),
                          text.contains("\"\(appName)\"") else { continue }
                    let version = rel.split(separator: "/").first.map(String.init)
                    return HomebrewInfo(kind: .cask, name: token, version: version, prefix: prefix)
                }
            }
        }
        return nil
    }
}
