import Foundation

/// Maps an executable path to its innermost enclosing bundle and reads its Info.plist.
/// Cached, because many processes share one bundle (Electron helpers, for example).
public final class BundleResolver {
    private static let markers = [".app/Contents/", ".xpc/Contents/", ".appex/Contents/"]
    private var cache: [String: BundleInfo?] = [:]
    /// By executable too: the app resolves every process every 2 s, and finding the bundle
    /// path (three backward string searches) was most of that.
    private var byExecutable: [String: BundleInfo?] = [:]

    public init() {}

    public func resolve(executablePath: String) -> BundleInfo? {
        if let cached = byExecutable[executablePath] { return cached }
        let info = Self.bundlePath(forExecutable: executablePath).flatMap(resolve(bundlePath:))
        byExecutable[executablePath] = info
        return info
    }

    private func resolve(bundlePath: String) -> BundleInfo? {
        if let cached = cache[bundlePath] { return cached }
        let info = Self.readBundle(at: bundlePath)
        cache[bundlePath] = info
        return info
    }

    /// `/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper`
    /// → `/Applications/Slack.app/Contents/Frameworks/Slack Helper.app`
    public static func bundlePath(forExecutable path: String) -> String? {
        var best: Range<String.Index>?
        for marker in markers {
            if let r = path.range(of: marker, options: .backwards),
               best == nil || r.lowerBound > best!.lowerBound {
                best = r
            }
        }
        guard let r = best else { return nil }
        // Keep the ".app" part and drop "/Contents/...".
        let end = path.index(r.upperBound, offsetBy: -"/Contents/".count)
        return String(path[..<end])
    }

    static func readBundle(at bundlePath: String) -> BundleInfo {
        let plistURL = URL(fileURLWithPath: bundlePath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return BundleInfo(path: bundlePath) }
        return BundleInfo(
            path: bundlePath,
            identifier: plist["CFBundleIdentifier"] as? String,
            name: (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String),
            version: plist["CFBundleShortVersionString"] as? String,
            build: plist["CFBundleVersion"] as? String)
    }
}
