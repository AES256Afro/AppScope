import AppKit
import AppScopeKit
import SwiftUI

/// The branding and appearance in use. Re-reads the settings every 2 seconds, so a change
/// made with `appscope config` (or pushed by MDM) shows up without restarting.
@MainActor
final class BrandStore: ObservableObject {
    @Published private(set) var branding = Branding.current()
    private var timer: Timer?

    init() {
        apply()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func reload() {
        let now = Branding.current()
        guard now != branding else { return }
        branding = now
        apply()
    }

    /// Saves one setting; returns an error message to show, or nil.
    @discardableResult
    func set(_ key: Branding.Key, _ value: String?) -> String? {
        do {
            try Branding.set(key, value)
            reload()
            return nil
        } catch {
            return "\(error)"
        }
    }

    func resetAll() {
        Branding.resetAll()
        reload()
    }

    func isManaged(_ key: Branding.Key) -> Bool { Branding.source(key) == .managed }

    private func apply() {
        switch branding.appearance {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Colors

    var primary: Color { Self.color(branding.primaryHex) }
    var accent: Color { Self.color(branding.accentHex) }
    /// Text and mark color on the brand bar: white or black, whichever reads better.
    var onPrimary: Color { Branding.prefersLightText(on: branding.primaryHex) ? .white : .black }
    var primaryIsDark: Bool { Branding.prefersLightText(on: branding.primaryHex) }

    var logo: NSImage? { branding.logoPath.flatMap { NSImage(contentsOfFile: $0) } }

    static func color(_ hex: String) -> Color {
        let c = Branding.rgb(hex)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

    static func hex(_ color: Color) -> String? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
