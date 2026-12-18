import Foundation

/// What an installer will do, read before running it: who signed it, whether Gatekeeper accepts
/// it, its components, where they install, the files they write, and their scripts.
public struct PackagePreflight: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case pkg, dmg, app, zip }

    public var path: String
    public var kind: Kind
    public var name: String
    public var sizeBytes: UInt64
    public var signature: PackageSignature
    /// `spctl` verdict ("accepted (Notarized Developer ID)").
    public var gatekeeper: String?
    public var gatekeeperAccepted: Bool?
    public var title: String?
    public var architectures: [String]
    public var minimumOS: String?
    public var components: [Component]
    /// For disk images: the apps and packages inside.
    public var contents: [String]
    public var nested: [PackagePreflight]
    public var appSignatures: [AppSignature]
    public var warnings: [String]

    public struct PackageSignature: Codable, Sendable {
        /// "signed by a developer certificate issued by Apple for distribution", "no signature", …
        public var status: String
        public var notarized: Bool?
        public var certificates: [String]
        public var teamID: String?
        public var trusted: Bool
    }

    public struct Component: Codable, Sendable {
        public var identifier: String
        public var version: String?
        public var installLocation: String
        /// "root" when it installs with admin rights.
        public var auth: String?
        public var fileCount: Int
        public var installKBytes: Int?
        public var bundles: [String]
        public var topLevelItems: [String]
        public var scripts: [Script]
        public var postinstallAction: String?
    }

    public struct Script: Codable, Sendable {
        public var name: String
        public var size: Int
        /// The script text (first 64 KB), for review.
        public var text: String?
    }

    public struct AppSignature: Codable, Sendable {
        public var path: String
        public var bundleID: String?
        public var version: String?
        public var signer: String
        public var teamID: String?
        public var notarized: Bool?
        public var valid: Bool
    }
}

public enum InstallError: Error, CustomStringConvertible {
    case notFound(String)
    case unsupported(String)
    case mountFailed(String)
    case nothingToInstall(String)
    case needsRoot
    case failed(String)

    public var description: String {
        switch self {
        case .notFound(let p): return "no file at \(p)"
        case .unsupported(let p): return "\(p) isn't a .pkg, .dmg, .zip, or .app"
        case .mountFailed(let s): return "couldn't mount the disk image: \(s)"
        case .nothingToInstall(let p): return "\(p) has no app or package to install"
        case .needsRoot: return "installing a package needs admin rights: run with sudo, or use --gui to install with Installer.app"
        case .failed(let s): return "the install failed: \(s)"
        }
    }
}

extension PackagePreflight {
    public static func inspect(_ path: String, scratch: URL? = nil) throws -> PackagePreflight {
        let full = CaptureRoot.absolute(path)
        guard FileManager.default.fileExists(atPath: full) else { throw InstallError.notFound(full) }
        let ext = (full as NSString).pathExtension.lowercased()
        let size = ((try? FileManager.default.attributesOfItem(atPath: full))?[.size] as? NSNumber)?.uint64Value ?? 0
        let scratch = scratch ?? FileManager.default.temporaryDirectory.appendingPathComponent("appscope-preflight-\(UUID().uuidString)")
        switch ext {
        case "pkg", "mpkg": return inspectPackage(full, size: size, scratch: scratch)
        case "dmg": return try inspectImage(full, size: size, scratch: scratch)
        case "app":
            var p = empty(full, .app, size: size)
            p.appSignatures = [appSignature(full)]
            p.gatekeeper = gatekeeper(full, type: "execute")
            p.gatekeeperAccepted = p.gatekeeper?.hasPrefix("accepted")
            return p
        case "zip": return empty(full, .zip, size: size)
        default: throw InstallError.unsupported(full)
        }
    }

    static func empty(_ path: String, _ kind: Kind, size: UInt64) -> PackagePreflight {
        PackagePreflight(path: path, kind: kind, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, sizeBytes: size,
                         signature: PackageSignature(status: "not checked", notarized: nil, certificates: [], teamID: nil, trusted: false),
                         gatekeeper: nil, gatekeeperAccepted: nil, title: nil, architectures: [], minimumOS: nil, components: [],
                         contents: [], nested: [], appSignatures: [], warnings: [])
    }

    // MARK: Packages

    static func inspectPackage(_ path: String, size: UInt64, scratch: URL) -> PackagePreflight {
        var p = empty(path, .pkg, size: size)
        p.signature = packageSignature(path)
        p.gatekeeper = gatekeeper(path, type: "install")
        p.gatekeeperAccepted = p.gatekeeper?.hasPrefix("accepted")
        if p.gatekeeper?.contains("Notarized") == true { p.signature.notarized = true }

        let expanded = scratch.appendingPathComponent("expanded-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: expanded) }
        guard Shell.run("/usr/sbin/pkgutil", ["--expand", path, expanded.path], timeout: 300)?.succeeded == true else {
            p.warnings.append("Couldn't expand the package to read its contents (pkgutil --expand).")
            return p
        }
        let fm = FileManager.default
        if let dist = try? String(contentsOf: expanded.appendingPathComponent("Distribution"), encoding: .utf8) {
            p.title = firstMatch(dist, #"<title>([^<]+)</title>"#)
            p.architectures = firstMatch(dist, #"hostArchitectures="([^"]+)""#).map { $0.split(separator: ",").map(String.init) } ?? []
            p.minimumOS = firstMatch(dist, #"<os-version[^>]*min="([^"]+)""#)
            if dist.contains("<installation-check") || dist.contains("<volume-check") {
                p.warnings.append("The Distribution file runs JavaScript checks before installing (installation-check / volume-check).")
            }
        }
        // A flat component package has PackageInfo at the top; a product archive has one per component.
        var componentDirs: [URL] = []
        if fm.fileExists(atPath: expanded.appendingPathComponent("PackageInfo").path) { componentDirs = [expanded] }
        for name in ((try? fm.contentsOfDirectory(atPath: expanded.path)) ?? []).sorted() where name.hasSuffix(".pkg") {
            componentDirs.append(expanded.appendingPathComponent(name))
        }
        for dir in componentDirs { p.components.append(component(dir, scratch: scratch)) }
        if p.components.contains(where: { !$0.scripts.isEmpty }) {
            p.warnings.append("Runs install scripts (as root): " + p.components.flatMap { c in c.scripts.map { "\(c.identifier)/\($0.name)" } }.joined(separator: ", ") + ". Review them in the report.")
        }
        if !p.signature.trusted { p.warnings.append("The package isn't signed by a trusted Developer ID Installer certificate.") }
        if p.signature.notarized == false, p.signature.trusted { p.warnings.append("The package isn't notarized.") }
        if p.gatekeeperAccepted == false { p.warnings.append("Gatekeeper rejects it: \(p.gatekeeper ?? "?")") }
        return p
    }

    static func component(_ dir: URL, scratch: URL) -> Component {
        let info = (try? String(contentsOf: dir.appendingPathComponent("PackageInfo"), encoding: .utf8)) ?? ""
        let head = firstMatch(info, #"<pkg-info([^>]*)>"#) ?? ""
        func attr(_ name: String, _ text: String = "") -> String? { firstMatch(text.isEmpty ? head : text, name + #"="([^"]*)""#) }
        var files: [String] = []
        if let r = Shell.run("/usr/bin/lsbom", ["-s", "-f", dir.appendingPathComponent("Bom").path], timeout: 60), r.succeeded {
            files = r.stdout.split(separator: "\n").map { String($0.hasPrefix("./") ? $0.dropFirst(2) : $0[...]) }
        }
        let top = Array(Set(files.compactMap { $0.split(separator: "/").first.map(String.init) })).filter { !$0.hasPrefix("._") && $0 != "." }.sorted()
        let bundles = matches(info, #"<bundle [^>]*path="([^"]+)""#)

        var scripts: [Script] = []
        let scriptsArchive = dir.appendingPathComponent("Scripts")
        if FileManager.default.fileExists(atPath: scriptsArchive.path) {
            let out = scratch.appendingPathComponent("scripts-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: scriptsArchive.path, isDirectory: &isDir)
            let source: URL
            if isDir.boolValue { source = scriptsArchive }
            else if Shell.run("/usr/bin/tar", ["-xzf", scriptsArchive.path, "-C", out.path], timeout: 60)?.succeeded == true { source = out }
            else { source = out }
            let names = (FileManager.default.enumerator(atPath: source.path)?.allObjects as? [String] ?? []).sorted()
            for n in names {
                let url = source.appendingPathComponent(n)
                // attributesOfItem doesn't follow symlinks: a package could ship `postinstall` as a
                // link to ~/.ssh/id_ed25519 and get that file's text into the report.
                guard (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular,
                      let data = FileManager.default.contents(atPath: url.path) else { continue }
                let text = String(data: data.prefix(65_536), encoding: .utf8)
                scripts.append(Script(name: n, size: data.count, text: text))
            }
            try? FileManager.default.removeItem(at: out)
        }
        return Component(identifier: attr("identifier") ?? dir.deletingPathExtension().lastPathComponent, version: attr("version"),
                         installLocation: attr("install-location") ?? "/", auth: attr("auth"),
                         fileCount: files.count, installKBytes: firstMatch(info, #"installKBytes="(\d+)""#).flatMap { Int($0) },
                         bundles: bundles, topLevelItems: Array(top.prefix(20)), scripts: scripts, postinstallAction: attr("postinstall-action"))
    }

    static func packageSignature(_ path: String) -> PackageSignature {
        guard let r = Shell.run("/usr/sbin/pkgutil", ["--check-signature", path], timeout: 60) else {
            return PackageSignature(status: "couldn't check", notarized: nil, certificates: [], teamID: nil, trusted: false)
        }
        let lines = r.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let status = lines.first { $0.hasPrefix("Status:") }.map { String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) } ?? "unknown"
        let notarization = lines.first { $0.hasPrefix("Notarization:") }
        let certs = lines.filter { $0.first?.isNumber == true && $0.contains(". ") }.map { String($0.split(separator: " ", maxSplits: 1).last ?? "") }
        let team = certs.first.flatMap { firstMatch($0, #"\(([A-Z0-9]{10})\)$"#) }
        let trusted = status.contains("signed by a developer certificate issued by Apple") || status.contains("signed Apple Software")
            || status.contains("signed by a certificate trusted by")
        return PackageSignature(status: status, notarized: notarization.map { $0.lowercased().contains("trusted") },
                                certificates: certs, teamID: team, trusted: trusted)
    }

    static func gatekeeper(_ path: String, type: String) -> String? {
        var args = ["-a", "-vv", "-t", type]
        if type == "open" { args += ["--context", "context:primary-signature"] }
        guard let r = Shell.run("/usr/sbin/spctl", args + [path], timeout: 60) else { return nil }
        // "Claude.pkg: accepted\nsource=Notarized Developer ID"
        let text = (r.stderr + r.stdout).split(separator: "\n").map(String.init)
        guard let verdict = text.first(where: { $0.contains(": accepted") || $0.contains(": rejected") }) else { return text.first }
        let v = verdict.contains(": accepted") ? "accepted" : "rejected"
        let source = text.first { $0.hasPrefix("source=") }.map { String($0.dropFirst(7)) }
        return source.map { "\(v) (\($0))" } ?? v
    }

    static func appSignature(_ path: String) -> AppSignature {
        let s = CodeSignature.inspect(path: path, pid: nil, deep: false)
        let info = Bundle(path: path)?.infoDictionary
        return AppSignature(path: path, bundleID: info?["CFBundleIdentifier"] as? String, version: info?["CFBundleShortVersionString"] as? String,
                            signer: s.signer.rawValue, teamID: s.teamID, notarized: s.isNotarized, valid: s.isValid)
    }

    // MARK: Disk images

    /// Mounts read-only, records what's inside, and detaches (unless `keepMounted` is used by the installer).
    static func inspectImage(_ path: String, size: UInt64, scratch: URL) throws -> PackagePreflight {
        var p = empty(path, .dmg, size: size)
        p.gatekeeper = gatekeeper(path, type: "open")
        p.gatekeeperAccepted = p.gatekeeper?.hasPrefix("accepted")
        let sig = CodeSignature.inspect(path: path, pid: nil, deep: false)
        p.signature = PackageSignature(status: sig.signer == .unsigned ? "no signature" : "signed (\(sig.signer.rawValue))",
                                       notarized: nil, certificates: sig.authorities, teamID: sig.teamID, trusted: sig.isValid && sig.signer != .unsigned)
        let mount = try DiskImage.attach(path)
        defer { DiskImage.detach(mount) }
        for item in DiskImage.installables(in: mount) {
            p.contents.append((item as NSString).lastPathComponent)
            if item.hasSuffix(".app") { p.appSignatures.append(appSignature(item)) }
            if item.hasSuffix(".pkg") || item.hasSuffix(".mpkg") { p.nested.append(inspectPackage(item, size: 0, scratch: scratch)) }
        }
        if p.contents.isEmpty { p.warnings.append("No app or package at the top of the disk image.") }
        // Unsigned disk images are normal: Gatekeeper judges the app or package inside instead.
        if p.gatekeeperAccepted == false, p.signature.status == "no signature" {
            let inner = p.appSignatures.map { $0.valid && $0.notarized == true } + p.nested.map { $0.gatekeeperAccepted == true }
            if !inner.isEmpty {
                p.gatekeeperAccepted = inner.allSatisfy { $0 } ? nil : false
                p.gatekeeper = "disk image not signed (normal); judged by its contents: " + (inner.allSatisfy { $0 } ? "notarized" : "not all notarized")
            }
        }
        for a in p.appSignatures where !a.valid || a.notarized == false {
            p.warnings.append("\((a.path as NSString).lastPathComponent): \(a.valid ? "not notarized" : "invalid signature")")
        }
        return p
    }

    static func firstMatch(_ text: String, _ pattern: String) -> String? { matches(text, pattern).first }

    static func matches(_ text: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            $0.numberOfRanges > 1 ? Range($0.range(at: 1), in: text).map { String(text[$0]) } : nil
        }
    }
}

/// hdiutil helpers.
public enum DiskImage {
    /// Mounts read-only without showing it in Finder; answers "Y" to a license prompt.
    public static func attach(_ path: String) throws -> String {
        guard let r = Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-noautoopen", "-readonly", "-plist", path], input: Data("Y\n".utf8), timeout: 300) else {
            throw InstallError.mountFailed("hdiutil didn't run")
        }
        guard r.succeeded, let start = r.stdout.range(of: "<?xml"),
              let plist = try? PropertyListSerialization.propertyList(from: Data(r.stdout[start.lowerBound...].utf8), format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mount = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw InstallError.mountFailed(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "no volume mounted" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return mount
    }

    public static func detach(_ mount: String) {
        if Shell.run("/usr/bin/hdiutil", ["detach", mount, "-quiet"], timeout: 60)?.succeeded != true {
            _ = Shell.run("/usr/bin/hdiutil", ["detach", mount, "-force", "-quiet"], timeout: 60)
        }
    }

    /// Apps and packages at the top of a mounted volume (not the /Applications symlink).
    public static func installables(in mount: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: mount)) ?? []).sorted()
            .filter { $0.hasSuffix(".app") || $0.hasSuffix(".pkg") || $0.hasSuffix(".mpkg") }
            .map { mount + "/" + $0 }
            .filter { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == nil }
    }
}
