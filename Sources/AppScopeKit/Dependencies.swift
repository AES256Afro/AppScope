import Foundation
import MachO

public struct Dependency: Codable, Hashable, Sendable, Identifiable {
    public var id: String { (resolvedPath ?? installName) + "|" + (requiredBy ?? "") }

    public enum Kind: String, Codable, Sendable {
        /// macOS itself (usually inside the dyld shared cache, so no file on disk).
        case system
        /// Inside the app's own bundle.
        case bundled
        /// Elsewhere on disk, e.g. Homebrew or /usr/local.
        case thirdParty
        /// Not found: dyld will refuse to launch the app.
        case missing
        /// Weak link not found: the app launches without it.
        case missingWeak
    }

    /// As written in the binary, e.g. `@rpath/libssl.3.dylib`.
    public var installName: String
    public var resolvedPath: String?
    public var kind: Kind
    public var link: String
    /// Library that needs this one; `nil` = the main executable.
    public var requiredBy: String?
    /// 1 = linked directly by the executable.
    public var depth: Int
    /// Homebrew formula owning a third-party library.
    public var homebrewFormula: String?
}

public struct DependencyReport: Codable, Sendable {
    public var architectures: [String]
    public var slice: String?
    public var rpaths: [String]
    public var libraries: [Dependency]

    public func count(_ kind: Dependency.Kind) -> Int { libraries.filter { $0.kind == kind }.count }
    public var missing: [Dependency] { libraries.filter { $0.kind == .missing } }
}

enum DependencyScanner {
    /// Walks direct dependencies, then recurses into non-system ones (system
    /// libraries live in the shared cache and are always present).
    static func scan(executable: String, bundlePath: String?, preferredArch: String?,
                     maxLibraries: Int = 400) -> DependencyReport? {
        guard let main = MachOFile.read(path: executable, preferredArch: preferredArch) else { return nil }
        let execDir = (executable as NSString).deletingLastPathComponent
        let bundleRoot = bundlePath.map { $0.resolvedPath + "/" }

        struct Pending { var path: String; var file: MachOFile; var rpaths: [String]; var depth: Int }
        var queue = [Pending(path: executable, file: main,
                             rpaths: expand(main.rpaths, executableDir: execDir, loaderDir: execDir),
                             depth: 1)]
        var seen = Set<String>()
        var visited: Set<String> = [executable.resolvedPath]
        var result: [Dependency] = []

        while !queue.isEmpty, result.count < maxLibraries {
            let node = queue.removeFirst()
            let loaderDir = (node.path as NSString).deletingLastPathComponent
            for dep in node.file.dylibs {
                let candidates = Self.candidates(for: dep.installName, executableDir: execDir,
                                                 loaderDir: loaderDir, rpaths: node.rpaths)
                let found = candidates.first(where: exists)
                let key = found?.resolvedPath ?? dep.installName
                guard seen.insert(key).inserted else { continue }

                let kind = classify(found, link: dep.link, bundleRoot: bundleRoot)
                result.append(Dependency(
                    installName: dep.installName, resolvedPath: found, kind: kind, link: dep.link.rawValue,
                    requiredBy: node.depth == 1 ? nil : node.path, depth: node.depth,
                    homebrewFormula: found.flatMap { Homebrew.formula(forPath: $0.resolvedPath)?.name }))

                // Recurse into libraries we can actually read from disk.
                if let found, kind != .system, visited.insert(found.resolvedPath).inserted,
                   let file = MachOFile.read(path: found, preferredArch: main.slice) {
                    let dir = (found as NSString).deletingLastPathComponent
                    let own = expand(file.rpaths, executableDir: execDir, loaderDir: dir)
                    // dyld searches the library's own rpaths, then each loader's up the chain.
                    queue.append(Pending(path: found, file: file, rpaths: own + node.rpaths, depth: node.depth + 1))
                }
            }
        }
        return DependencyReport(architectures: main.architectures, slice: main.slice,
                                rpaths: main.rpaths, libraries: result)
    }

    static func candidates(for installName: String, executableDir: String, loaderDir: String,
                           rpaths: [String]) -> [String] {
        if installName.hasPrefix("@rpath/") {
            let rest = installName.dropFirst("@rpath/".count)
            return rpaths.map { ($0 as NSString).appendingPathComponent(String(rest)) }
        }
        return [substitute(installName, executableDir: executableDir, loaderDir: loaderDir)]
    }

    static func expand(_ rpaths: [String], executableDir: String, loaderDir: String) -> [String] {
        rpaths.map { substitute($0, executableDir: executableDir, loaderDir: loaderDir) }
    }

    private static func substitute(_ path: String, executableDir: String, loaderDir: String) -> String {
        let p: String
        if path.hasPrefix("@executable_path") {
            p = executableDir + path.dropFirst("@executable_path".count)
        } else if path.hasPrefix("@loader_path") {
            p = loaderDir + path.dropFirst("@loader_path".count)
        } else {
            p = path
        }
        return (p as NSString).standardizingPath
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path) || _dyld_shared_cache_contains_path(path)
    }

    static func classify(_ path: String?, link: MachOFile.LinkKind, bundleRoot: String?) -> Dependency.Kind {
        guard let path else { return link == .weak ? .missingWeak : .missing }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/lib/") { return .system }
        if let bundleRoot, path.resolvedPath.hasPrefix(bundleRoot) { return .bundled }
        return .thirdParty
    }
}
