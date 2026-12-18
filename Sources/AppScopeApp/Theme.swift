import AppKit
import AppScopeKit
import SwiftUI

/// Status colors and fonts. Brand colors come from `BrandStore` (changeable in Settings);
/// everything else uses system colors so data stays readable in light and dark mode.
enum Theme {
    static let ok = Color(red: 0x3F / 255, green: 0xB9 / 255, blue: 0x50 / 255)
    static let warn = Color(red: 0xD2 / 255, green: 0x99 / 255, blue: 0x22 / 255)
    static let err = Color(red: 0xF8 / 255, green: 0x51 / 255, blue: 0x49 / 255)
    static let brandFont = "Helvetica Neue"

    static func color(_ s: CheckResult.Status) -> Color {
        switch s {
        case .pass: return ok
        case .info: return .secondary
        case .warn: return warn
        case .fail: return err
        }
    }

    static func color(_ level: LogLevel) -> Color {
        switch level {
        case .fault, .error: return err
        case .warning: return warn
        case .debug: return .secondary
        default: return .primary
        }
    }
}

struct BrandBar: View {
    @EnvironmentObject var brand: BrandStore

    var body: some View {
        let b = brand.branding
        HStack(spacing: 12) {
            Group {
                if let logo = brand.logo {
                    Image(nsImage: logo).resizable().scaledToFit().frame(maxWidth: 80, maxHeight: 22)
                } else {
                    BrandMark(color: brand.onPrimary, accent: brand.accent).frame(width: 26, height: 20)
                }
            }
            .tip("\(b.productName): inspect how apps are installed and running, and capture evidence")
            Text(b.productName).font(.custom(Theme.brandFont, size: 14).weight(.bold)).tracking(0.3)
            Text(b.organization).font(.custom(Theme.brandFont, size: 12)).foregroundStyle(brand.onPrimary.opacity(0.8))
            Spacer()
            if !b.label.isEmpty {
                Text(b.label).font(.custom(Theme.brandFont, size: 11)).foregroundStyle(brand.onPrimary.opacity(0.75))
            }
        }
        .foregroundStyle(brand.onPrimary)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(brand.primary)
        .overlay(alignment: .bottom) { brand.accent.frame(height: 3) }
    }
}

struct BrandFooter: View {
    @EnvironmentObject var brand: BrandStore
    let status: String
    var body: some View {
        HStack(spacing: 10) {
            Text(brand.branding.productName).fontWeight(.semibold)
            Text("Built under \(brand.branding.organization)").foregroundStyle(.secondary)
            Spacer()
            Text(status).foregroundStyle(.secondary)
            Text("v\(AppScope.version)").foregroundStyle(.secondary)
        }
        .font(.custom(Theme.brandFont, size: 11))
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .overlay(alignment: .top) { Divider() }
    }
}

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(0.5)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }
}

/// A label/value row; paths get a reveal-in-Finder button.
struct KV: View {
    let key: String
    let value: String
    var path: String? = nil
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(key).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            Text(value).font(.system(size: 12, design: .monospaced)).foregroundStyle(color)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if let path { RevealButton(path: path) }
        }
        .font(.system(size: 12))
    }
}

struct RevealButton: View {
    let path: String
    var body: some View {
        Button { Actions.reveal(path) } label: { Image(systemName: "folder") }
            .buttonStyle(.borderless)
            .tip("Show in Finder")
            .disabled(!FileManager.default.fileExists(atPath: path))
    }
}

struct Badge: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(color == .secondary ? Color.primary : color)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

struct StatusDot: View {
    let status: CheckResult.Status?
    var body: some View {
        Circle().fill(status.map(Theme.color) ?? Color.clear).frame(width: 7, height: 7)
    }
}

/// What each built-in check means, for hover descriptions.
enum HealthTips {
    static func text(_ c: CheckResult) -> String {
        let why: String
        switch c.id {
        case "signature": why = "The code signature proves who built it and that it hasn't been altered."
        case "notarized": why = "Apple scanned it for malware; Gatekeeper expects this for apps from outside the App Store."
        case "hardened": why = "Hardened runtime blocks code injection; Apple requires it for notarization."
        case "running-copy": why = "Checks the code in memory still matches its signature, e.g. it wasn't replaced on disk after launch."
        case "libraries": why = "Every library it links to must exist, or it can't launch."
        case "translocation", "location": why = "Apps run from Downloads or a disk image may run from a temporary copy and fail to update."
        case "architecture": why = "Intel builds run under Rosetta on Apple silicon: slower, and Rosetta must be installed."
        case "launchd": why = "Background agents and daemons should be loaded and running under their launchd job."
        case "crashes": why = "Crash, hang, and resource reports from macOS in the last 24 hours."
        default: why = "How it got onto this Mac."
        }
        if let source = c.source {
            let note = c.status == .info ? "Couldn't be checked here; it doesn't count as a pass or a failure."
                : c.status == .warn ? "A preference (prefer:), so it warns instead of failing."
                : c.status == .fail ? "An expectation (expect:) that isn't met: `appscope check` exits 1."
                : "Meets the profile."
            return "\(c.status.rawValue.uppercased()): \(c.detail)\nFrom the check profile “\(source)”. \(note)"
        }
        return "\(c.status.rawValue.uppercased()): \(c.detail)\n\(why)"
    }
}

/// App or executable icon, cached per bundle.
enum Icons {
    private static var cache: [String: NSImage] = [:]
    static func icon(for p: ProcessSnapshot) -> NSImage {
        let key = p.bundle.map { InstallSource.outermostAppPath($0.path) } ?? "exec"
        if let cached = cache[key] { return cached }
        let image = key == "exec" ? NSWorkspace.shared.icon(for: .unixExecutable) : NSWorkspace.shared.icon(forFile: key)
        cache[key] = image
        return image
    }
}

/// A short message at the bottom of the window, with an optional action.
struct Toast: Equatable {
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var isError = false
    static func == (a: Toast, b: Toast) -> Bool { a.message == b.message && a.actionTitle == b.actionTitle }
}

struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.warn : Theme.ok)
            Text(toast.message).lineLimit(3)
            if let title = toast.actionTitle, let action = toast.action {
                Button(title) { action(); dismiss() }
            }
            Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
        .shadow(radius: 8)
        .padding(.bottom, 36)
    }
}

/// The AppScope mark (process rows under a lens, one row in accent orange), drawn in code so it
/// needs no image resources. Same geometry as branding/make-brand.swift.
struct BrandMark: View {
    var color: Color = .white
    /// The highlighted row (accent orange by default).
    var accent: Color = BrandStore.color("#E8590C")

    var body: some View {
        Canvas { ctx, size in
            // The glyph's box on the 1024 canvas: x 190…840, y 270…750.
            let box = CGRect(x: 190, y: 270, width: 650, height: 480)
            let k = min(size.width / box.width, size.height / box.height)
            ctx.translateBy(x: (size.width - box.width * k) / 2, y: (size.height - box.height * k) / 2)
            ctx.scaleBy(x: k, y: k)
            ctx.translateBy(x: -box.minX, y: -box.minY)

            let rows: [(CGFloat, CGFloat, CGFloat)] = [(214, 286, 470), (214, 386, 560), (214, 486, 400), (214, 586, 190)]
            let lens = CGRect(x: 590 - 178, y: 500 - 178, width: 356, height: 356)
            func drawRows(alpha: Double) {
                for (i, r) in rows.enumerated() {
                    let path = Path(roundedRect: CGRect(x: r.0, y: r.1, width: r.2, height: 58), cornerRadius: 29)
                    ctx.fill(path, with: .color(i == 1 ? accent : color.opacity(alpha)))
                }
            }
            drawRows(alpha: 0.38)
            ctx.drawLayer { inner in
                inner.clip(to: Path(ellipseIn: lens))
                for (i, r) in rows.enumerated() {
                    let path = Path(roundedRect: CGRect(x: r.0, y: r.1, width: r.2, height: 58), cornerRadius: 29)
                    inner.fill(path, with: .color(i == 1 ? accent : color.opacity(0.85)))
                }
            }
            ctx.stroke(Path(ellipseIn: lens), with: .color(color), lineWidth: 46)
            var handle = Path()
            handle.move(to: CGPoint(x: 590 + 214 * 0.7071, y: 500 + 214 * 0.7071))
            handle.addLine(to: CGPoint(x: 806, y: 716))
            ctx.stroke(handle, with: .color(color), style: StrokeStyle(lineWidth: 66, lineCap: .round))
        }
        .accessibilityLabel("App mark")
    }
}

// MARK: Hover descriptions

extension View {
    /// A description shown when the pointer rests on the view, until it leaves. Drawn by
    /// AppScope itself (`HoverTip`), not macOS's tooltip system: that one is shared by the
    /// whole window and drops the current tooltip whenever any view re-registers its tooltip
    /// areas, which the process list does on every refresh. Also given to VoiceOver as a hint.
    func tip(_ text: String) -> some View {
        overlay(HoverArea(text: text)).accessibilityHint(text)
    }
}

/// A transparent view that tracks the pointer for `.tip` and lets every click through.
private struct HoverArea: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.text = text
        return v
    }

    func updateNSView(_ v: TrackingView, context: Context) {
        if v.text != text { v.text = text }
    }

    final class TrackingView: NSView {
        var text = "" { didSet { if HoverTip.shared.isShowing(for: self) { HoverTip.shared.update(text) } } }
        private var area: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { HoverTip.shared.begin(for: self, text: text) }
        override func mouseExited(with event: NSEvent) { HoverTip.shared.end(for: self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { HoverTip.shared.end(for: self) }
        }
    }
}

/// The one hover bubble: shown 0.25 s after the pointer enters a `.tip` view and kept up
/// until it leaves (or you click, type, or scroll), whatever else in the window updates.
@MainActor
final class HoverTip {
    static let shared = HoverTip()
    static let delay: TimeInterval = 0.25

    private weak var owner: NSView?
    private var pending: DispatchWorkItem?
    private var monitor: Any?
    private lazy var panel: NSPanel = makePanel()
    private let label = NSTextField(wrappingLabelWithString: "")

    func isShowing(for view: NSView) -> Bool { owner === view && panel.isVisible }

    func begin(for view: NSView, text: String) {
        pending?.cancel()
        owner = view
        guard !text.isEmpty else { return }
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, self.owner === view, view.window != nil else { return }
            self.show(text)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }

    func end(for view: NSView) {
        guard owner === view else { return }
        hide()
    }

    func update(_ text: String) {
        label.stringValue = text
        layout(near: NSEvent.mouseLocation)
    }

    private func hide() {
        pending?.cancel()
        pending = nil
        owner = nil
        panel.orderOut(nil)
    }

    private func show(_ text: String) {
        label.stringValue = text
        layout(near: NSEvent.mouseLocation)
        panel.orderFront(nil)
        if monitor == nil {
            // Like system tooltips: any click, key, or scroll dismisses it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] e in
                self?.hide()
                return e
            }
        }
    }

    /// Sizes the bubble to its text and puts it just below and right of the pointer, on screen.
    private func layout(near point: NSPoint) {
        let maxWidth: CGFloat = 360
        label.preferredMaxLayoutWidth = maxWidth
        let size = label.fittingSize
        let pad = NSSize(width: 16, height: 10)
        let frameSize = NSSize(width: min(size.width, maxWidth) + pad.width, height: size.height + pad.height)
        var origin = NSPoint(x: point.x + 10, y: point.y - 22 - frameSize.height)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main {
            let v = screen.visibleFrame
            origin.x = min(max(origin.x, v.minX + 4), v.maxX - frameSize.width - 4)
            if origin.y < v.minY + 4 { origin.y = point.y + 18 } // no room below: show above
        }
        panel.setFrame(NSRect(origin: origin, size: frameSize), display: true)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.level = .popUpMenu
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.material = .toolTip
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .labelColor
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: bg.topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -5),
        ])
        p.contentView = bg
        return p
    }
}

/// Hides the window's title text without removing the title itself.
struct WindowTitleHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HiderView() }
    func updateNSView(_ v: NSView, context: Context) {}

    /// Acts when it joins the window, which happens after `makeNSView`.
    final class HiderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
        }
    }
}

extension View {
    /// No title text in the toolbar (macOS 15+ API; older systems use `WindowTitleHider`).
    @ViewBuilder func hidingWindowTitle() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbar(removing: .title).background(WindowTitleHider())
        } else {
            self.background(WindowTitleHider())
        }
    }
}

/// Diagnostics: launch with `-AppScopeDebugRenders YES` to print, every 5 s, how often each
/// part of the window redrew (a redraw under the pointer dismisses its tooltip).
enum RenderLog {
    static let enabled = UserDefaults.standard.bool(forKey: "AppScopeDebugRenders")
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var started = false

    @MainActor static func hit(_ name: String) {
        guard enabled else { return }
        counts[name, default: 0] += 1
        guard !started else { return }
        started = true
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            let line = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            FileHandle.standardError.write(Data("renders/5s: \(line.isEmpty ? "none" : line)\n".utf8))
            counts.removeAll()
        }
    }
}

/// Redraws `content` only when `key` changes, even if the parent view redraws more often.
/// Used for controls inside fast-updating views, so their tooltips aren't dismissed.
struct Stable<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    var body: some View { content() }
}
