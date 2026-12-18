import Foundation

/// Saved settings in the `AppScope.preferencesDomain` preferences domain.
/// An MDM configuration profile for the same domain and key overrides them.
public enum Settings {
    public static let capturesDirectoryKey = "CapturesDirectory"

    /// The `AppScope.preferencesDomain` defaults. Inside AppScope.app that domain *is* the app's
    /// own (its bundle identifier), and macOS doesn't allow opening your own bundle ID as a
    /// suite (it silently reads nothing), so the app uses `.standard`: the same file and keys.
    private static var defaults: UserDefaults? {
        if Bundle.main.bundleIdentifier == AppScope.preferencesDomain { return .standard }
        return UserDefaults(suiteName: AppScope.preferencesDomain)
    }

    /// True when the key is forced by a managed (MDM) profile.
    public static func isManaged(_ key: String) -> Bool {
        CFPreferencesAppValueIsForced(key as CFString, AppScope.preferencesDomain as CFString)
    }

    public static func string(_ key: String) -> String? {
        // Pick up changes another process (the CLI, or the app) made since we last looked.
        CFPreferencesAppSynchronize(AppScope.preferencesDomain as CFString)
        return defaults?.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func set(_ value: String?, for key: String) {
        defaults?.set(value, forKey: key)
        defaults?.synchronize()
    }
}

/// Where evidence folders go, and why.
public struct CaptureRoot: Sendable {
    public enum Source: String, Sendable {
        case flag = "--out"
        case environment = "APPSCOPE_CAPTURES"
        case managed = "managed setting (MDM)"
        case saved = "saved setting"
        case defaultLocation = "default"
    }
    public var url: URL
    public var source: Source

    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppScope/Captures")

    /// `--out` → `$APPSCOPE_CAPTURES` → saved/managed `CapturesDirectory` → `~/AppScope/Captures`.
    public static func resolve(flag: URL? = nil) -> CaptureRoot {
        if let flag { return CaptureRoot(url: flag, source: .flag) }
        if let env = ProcessInfo.processInfo.environment["APPSCOPE_CAPTURES"], !env.isEmpty {
            return CaptureRoot(url: URL(fileURLWithPath: absolute(env)), source: .environment)
        }
        if let saved = Settings.string(Settings.capturesDirectoryKey) {
            return CaptureRoot(url: URL(fileURLWithPath: absolute(saved)),
                               source: Settings.isManaged(Settings.capturesDirectoryKey) ? .managed : .saved)
        }
        return CaptureRoot(url: defaultURL, source: .defaultLocation)
    }

    /// Saves the directory (made absolute, so it doesn't depend on where you ran the command).
    @discardableResult
    public static func save(_ path: String) throws -> String {
        if Settings.isManaged(Settings.capturesDirectoryKey) { throw SettingsError.managed }
        let full = absolute(path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue {
            throw SettingsError.notADirectory(full)
        }
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        Settings.set(full, for: Settings.capturesDirectoryKey)
        guard Settings.string(Settings.capturesDirectoryKey) == full else { throw SettingsError.notSaved }
        return full
    }

    public static func reset() throws {
        if Settings.isManaged(Settings.capturesDirectoryKey) { throw SettingsError.managed }
        Settings.set(nil, for: Settings.capturesDirectoryKey)
    }

    /// `~/x`, `./x`, `x` → absolute, standardized path.
    public static func absolute(_ path: String, cwd: String = FileManager.default.currentDirectoryPath) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded : (cwd as NSString).appendingPathComponent(expanded)
        return (full as NSString).standardizingPath
    }
}

public enum SettingsError: Error, CustomStringConvertible {
    case managed
    case notADirectory(String)
    case notSaved

    public var description: String {
        switch self {
        case .managed: return "this setting is set by a managed (MDM) profile and can't be changed here"
        case .notADirectory(let p): return "\(p) exists and isn't a directory"
        case .notSaved: return "couldn't save the setting (preferences not writable here?)"
        }
    }
}
