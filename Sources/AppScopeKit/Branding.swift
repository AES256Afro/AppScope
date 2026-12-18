import Foundation

/// Branding and appearance, changeable without rebuilding: in the app's Settings, with
/// `appscope config brand.* …`, or for every Mac with an MDM profile for the
/// `AppScope.preferencesDomain` domain (managed values win and can't be changed locally).
public struct Branding: Equatable, Sendable {
    public enum Key: String, CaseIterable, Sendable {
        case productName = "BrandProductName"
        case organization = "BrandOrganization"
        case label = "BrandLabel"
        case primaryColor = "BrandPrimaryColor"
        case accentColor = "BrandAccentColor"
        case logoPath = "BrandLogoPath"
        case appearance = "Appearance"

        /// Name used by `appscope config`.
        public var cliName: String {
            switch self {
            case .productName: return "brand.name"
            case .organization: return "brand.org"
            case .label: return "brand.label"
            case .primaryColor: return "brand.color"
            case .accentColor: return "brand.accent"
            case .logoPath: return "brand.logo"
            case .appearance: return "appearance"
            }
        }

        public var summary: String {
            switch self {
            case .productName: return "Product name (brand bar, window, exports, CLI)"
            case .organization: return "Owner line (brand bar, footer, exports, CLI)"
            case .label: return "Label at the right of the brand bar (none hides it)"
            case .primaryColor: return "Brand bar and title bar color, #RRGGBB"
            case .accentColor: return "Accent: brand bar rule, selected tab, the mark's highlighted row, #RRGGBB"
            case .logoPath: return "Image shown in the brand bar instead of the built-in mark (PNG, PDF, JPEG, SVG)"
            case .appearance: return "system | light | dark"
            }
        }

        public init?(cliName: String) {
            guard let k = Key.allCases.first(where: { $0.cliName == cliName }) else { return nil }
            self = k
        }

        var defaultValue: String? {
            switch self {
            case .productName: return AppScope.defaultProductName
            case .organization: return AppScope.defaultOrganization
            case .label: return "Internal tool"
            case .primaryColor: return "#1E3A5F" // brand blue
            case .accentColor: return "#E8590C"  // accent orange
            case .logoPath: return nil
            case .appearance: return Appearance.system.rawValue
            }
        }
    }

    public enum Appearance: String, CaseIterable, Sendable {
        case system, light, dark
    }

    public enum Source: String, Sendable { case defaultValue = "default", saved = "saved", managed = "managed (MDM)" }

    public var productName: String
    public var organization: String
    public var label: String
    public var primaryHex: String
    public var accentHex: String
    public var logoPath: String?
    public var appearance: Appearance

    public static var defaults: Branding { Branding(reading: { _ in nil }) }

    /// Current values (saved/managed, else defaults). Re-reads from disk so changes made by
    /// the other process (`appscope config` vs. the app) show up.
    public static func current() -> Branding {
        CFPreferencesAppSynchronize(AppScope.preferencesDomain as CFString)
        return Branding(reading: value)
    }

    private init(reading read: (Key) -> String?) {
        func v(_ k: Key) -> String { read(k) ?? k.defaultValue ?? "" }
        productName = v(.productName)
        organization = v(.organization)
        // "none" is a deliberately hidden label (an empty value would mean "use the default").
        label = v(.label).lowercased() == "none" ? "" : v(.label)
        primaryHex = Self.normalizedHex(v(.primaryColor)) ?? Key.primaryColor.defaultValue!
        accentHex = Self.normalizedHex(v(.accentColor)) ?? Key.accentColor.defaultValue!
        logoPath = read(.logoPath)
        appearance = Appearance(rawValue: v(.appearance).lowercased()) ?? .system
    }

    /// The saved or managed value, if any (nil = default).
    public static func value(_ key: Key) -> String? { Settings.string(key.rawValue) }

    public static func source(_ key: Key) -> Source {
        if Settings.isManaged(key.rawValue) { return .managed }
        return value(key) == nil ? .defaultValue : .saved
    }

    /// Saves a value (`nil` or empty resets to the default), validating it first.
    public static func set(_ key: Key, _ raw: String?) throws {
        if Settings.isManaged(key.rawValue) { throw BrandingError.managed(key.cliName) }
        var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        if value?.isEmpty == true { value = nil }
        if let v = value {
            switch key {
            case .primaryColor, .accentColor:
                guard let hex = normalizedHex(v) else { throw BrandingError.badColor(v) }
                value = hex
            case .appearance:
                guard Appearance(rawValue: v.lowercased()) != nil else { throw BrandingError.badAppearance(v) }
                value = v.lowercased()
            case .logoPath:
                let full = CaptureRoot.absolute(v)
                guard FileManager.default.fileExists(atPath: full) else { throw BrandingError.noFile(full) }
                value = full
            case .productName, .organization, .label:
                guard v.count <= 80 else { throw BrandingError.tooLong(key.cliName) }
            }
        }
        Settings.set(value, for: key.rawValue)
    }

    /// Resets every branding key that isn't managed.
    public static func resetAll() {
        for k in Key.allCases where !Settings.isManaged(k.rawValue) { Settings.set(nil, for: k.rawValue) }
    }

    /// `1e3a5f`, `#1E3A5F`, `#03f` → `#1E3A5F` / `#0033FF`; nil if not a color.
    public static func normalizedHex(_ s: String) -> String? {
        var h = s.trimmingCharacters(in: .whitespaces).uppercased()
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, h.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + h
    }

    /// sRGB components 0…1.
    public static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        let h = (normalizedHex(hex) ?? "#000000").dropFirst()
        let n = Int(h, radix: 16) ?? 0
        return (Double((n >> 16) & 0xFF) / 255, Double((n >> 8) & 0xFF) / 255, Double(n & 0xFF) / 255)
    }

    /// WCAG relative luminance, for choosing readable text on a brand color.
    public static func luminance(_ hex: String) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let c = rgb(hex)
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    /// True when white text reads better than black on `hex` (WCAG contrast).
    public static func prefersLightText(on hex: String) -> Bool {
        let l = luminance(hex)
        return (1.05 / (l + 0.05)) >= ((l + 0.05) / 0.05)
    }
}

public enum BrandingError: Error, CustomStringConvertible {
    case managed(String), badColor(String), badAppearance(String), noFile(String), tooLong(String)
    public var description: String {
        switch self {
        case .managed(let k): return "\(k) is set by a managed (MDM) profile and can't be changed here"
        case .badColor(let v): return "'\(v)' isn't a color; use #RRGGBB, e.g. #1E3A5F"
        case .badAppearance(let v): return "'\(v)' isn't an appearance; use system, light, or dark"
        case .noFile(let p): return "no file at \(p)"
        case .tooLong(let k): return "\(k) is too long (80 characters at most)"
        }
    }
}
