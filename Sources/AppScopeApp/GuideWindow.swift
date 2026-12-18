import AppKit
import AppScopeKit
import SwiftUI
import WebKit

/// Help › AppScope Guide: AppGuide's page in a window of its own.
struct GuideWindow: View {
    @ObservedObject private var nav = GuideNavigator.shared
    var body: some View {
        GuideWebView(anchor: nav.anchor, request: nav.request)
            .frame(minWidth: 720, minHeight: 520)
    }
}

/// Lets the export sheet open the guide at a section.
@MainActor
final class GuideNavigator: ObservableObject {
    static let shared = GuideNavigator()
    @Published private(set) var anchor: String?
    /// Changes on every request, so asking for the same section twice still scrolls.
    @Published private(set) var request = 0
    func go(_ anchor: String?) { self.anchor = anchor; request += 1 }
}

/// Opens the guide window, at a section if given.
struct GuideLink: View {
    let label: String
    var anchor: String?
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(label) {
            GuideNavigator.shared.go(anchor)
            openWindow(id: GuideWebView.windowID)
        }
        .buttonStyle(.link)
        .font(.callout)
    }
}

/// The ⓘ beside an export section: what it is for, how to choose, what it can't do, and docs.
struct ExportHelpButton: View {
    let topic: ExportHelpTopic
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle") }
            .buttonStyle(.borderless)
            .help("What \(topic.title.lowercased()) are for")
            .popover(isPresented: $shown, arrowEdge: .trailing) { ExportHelpPopover(topic: topic) }
    }
}

struct ExportHelpPopover: View {
    let topic: ExportHelpTopic
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(topic.title).font(.headline)
                Text(topic.summary).font(.callout)
                block("Use it for", topic.useFor)
                block("Choosing", topic.choose)
                block("It can't", topic.cannot)
                if !topic.links.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Documentation").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(topic.links, id: \.self) { l in
                            if let url = URL(string: l.url) { Link(l.title, destination: url).font(.callout) }
                        }
                    }
                }
                Divider()
                GuideLink(label: "More in the AppScope guide", anchor: topic.id)
            }
            .padding(16)
            .frame(width: 380, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: 520)
    }

    @ViewBuilder private func block(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items, id: \.self) { Text("• " + $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

struct GuideWebView: NSViewRepresentable {
    static let windowID = "guide"
    var anchor: String?
    var request: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        context.coordinator.pending = anchor
        view.loadHTMLString(AppGuide.html(), baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastRequest != request else { return }
        context.coordinator.lastRequest = request
        if context.coordinator.loaded { Coordinator.scroll(view, to: anchor) } else { context.coordinator.pending = anchor }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = false
        var pending: String?
        var lastRequest = -1

        static func scroll(_ view: WKWebView, to anchor: String?) {
            // The anchor comes from ExportHelpTopic ids (letters and hyphens), never from the page.
            let target = anchor.map { "document.getElementById('\($0)')" } ?? "document.body"
            view.evaluateJavaScript("(\(target) || document.body).scrollIntoView()")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if let pending { Self.scroll(webView, to: pending) }
            pending = nil
        }

        // Links to the web open in the default browser; links within the page scroll it.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow) }
            if url.scheme == "about" { return decisionHandler(.allow) }
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }
}

/// Help menu entry.
struct GuideMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("\(AppScope.productName) Guide") {
            GuideNavigator.shared.go(nil)
            openWindow(id: GuideWebView.windowID)
        }
        .keyboardShortcut("?", modifiers: .command)
    }
}
