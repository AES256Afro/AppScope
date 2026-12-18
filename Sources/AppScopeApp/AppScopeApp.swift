import AppKit
import AppScopeKit
import SwiftUI

@main
struct AppScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @StateObject private var brand = BrandStore()
    @StateObject private var watch = InstallWatchController()

    var body: some Scene {
        WindowGroup(AppScope.productName) {
            ContentView().environmentObject(state).environmentObject(brand).environmentObject(watch)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .saveItem) {
                Button("Snapshot Selected Process") { state.snapshotSelected() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(state.detail == nil || state.busy != nil)
                Button("Snapshot Frontmost App (3 s)") { state.snapshotFrontmost() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(state.busy != nil)
                Button("Install & Monitor…") { state.chooseInstaller() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button(watch.watching ? "Stop Watching for Installs" : "Watch for Installs") { watch.toggle() }
                    .keyboardShortcut("w", modifiers: [.command, .option])
                Button("Export Configuration…") { state.showingDeploy = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(state.detail?.profile?.bundle == nil)
                Divider()
                Button("Show Captures Folder") {
                    let root = CaptureRoot.resolve().url
                    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(root)
                }
            }
            CommandGroup(after: .toolbar) {
                Button("Run All Checks") { state.showingAllChecks = true }.keyboardShortcut("k", modifiers: [.command, .shift])
                Divider()
                Button("Refresh Process List") { state.refresh() }.keyboardShortcut("r", modifiers: .command)
                Toggle("Only My Processes", isOn: $state.onlyMine).keyboardShortcut("m", modifiers: [.command, .option])
                Toggle("Group by App", isOn: $state.groupByApp).keyboardShortcut("g", modifiers: [.command, .option])
                Menu("Sort By") { SortMenuItems().environmentObject(state) }
            }
            CommandGroup(replacing: .help) { GuideMenuButton() }
        }

        Window("\(AppScope.productName) Guide", id: GuideWebView.windowID) {
            GuideWindow()
        }
        .defaultSize(width: 1100, height: 800)

        Settings {
            SettingsRoot().environmentObject(state).environmentObject(brand)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Show hover descriptions after 0.25 s instead of macOS's default of about 1 s.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 250])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when run as a bare executable (swift run); harmless inside AppScope.app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !QuitGuard.reasons.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit \(AppScope.productName)?"
        alert.informativeText = QuitGuard.reasons.sorted().joined(separator: "\n")
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

/// Work that a quit would cut short without a trace (an install recording, the install watcher).
@MainActor
enum QuitGuard {
    private(set) static var reasons: Set<String> = []
    static func set(_ reason: String, active: Bool) {
        if active { reasons.insert(reason) } else { reasons.remove(reason) }
    }
}

struct SettingsRoot: View {
    @State private var tab = UserDefaults.standard.string(forKey: "AppScopeSettingsTab") ?? "general"
    var body: some View {
        // Diagnostics: `-AppScopeSettingsTab branding` opens on that tab.
        TabView(selection: $tab) {
            GeneralSettingsView().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            BrandingSettingsView().tabItem { Label("Branding", systemImage: "paintpalette") }.tag("branding")
            AppearanceSettingsView().tabItem { Label("Appearance", systemImage: "circle.lefthalf.filled") }.tag("appearance")
        }
        .frame(width: 600)
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var brand: BrandStore
    @State private var root = CaptureRoot.resolve()
    @State private var checks = CheckFolder.resolve()
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Captures folder") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(root.url.path.abbreviatingHome).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text(source).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Choose…", action: choose).disabled(managed)
                    Button("Use Default") { reset() }.disabled(managed || root.source == .defaultLocation)
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(root.url)
                    }
                }
                if let error { Text(error).foregroundStyle(Theme.err).font(.caption) }
                Text("Snapshots go to <folder>/<app>/<date_time>/ with a .zip beside each. The `appscope` command uses the same setting (`appscope config captures-dir`).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent("Checks folder") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(checks.url.path.abbreviatingHome).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text(checksSource).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Choose…", action: chooseChecks).disabled(checks.source == .managed)
                        .tip("Read check profiles from another folder, e.g. a shared or synced one your team commits profiles to")
                    Button("Use Default") {
                        do { try CheckFolder.reset(); error = nil } catch { self.error = "\(error)" }
                        checks = CheckFolder.resolve()
                    }
                    .disabled(checks.source == .managed || checks.source == .defaultLocation)
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: checks.url, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(checks.url)
                    }
                }
                Text("Every .yaml file in this folder is a check profile. The Health tab and Run All Checks use them, and so does `appscope check` (`appscope config checks-dir`).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            PermissionsSection()
            Section {
                LabeledContent("Version", value: AppScope.version)
                LabeledContent("Owner", value: brand.branding.organization)
                LabeledContent("Preferences domain", value: AppScope.preferencesDomain)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private var managed: Bool { root.source == .managed }

    private var source: String {
        switch root.source {
        case .managed: return "Set by your organization (MDM); can't be changed here"
        case .saved: return "Saved setting"
        case .environment: return "From $APPSCOPE_CAPTURES (overrides the saved setting)"
        case .flag: return "From --out"
        case .defaultLocation: return "Default"
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = root.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CaptureRoot.save(url.path)
            error = nil
        } catch {
            self.error = "\(error)"
        }
        root = CaptureRoot.resolve()
    }

    private var checksSource: String {
        switch checks.source {
        case .managed: return "Set by your organization (MDM); can't be changed here"
        case .saved: return "Saved setting"
        case .environment: return "From $APPSCOPE_CHECKS (overrides the saved setting)"
        case .flag: return "From --checks"
        case .defaultLocation: return "Default"
        }
    }

    private func chooseChecks() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = checks.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CheckFolder.save(url.path); error = nil } catch { self.error = "\(error)" }
        checks = CheckFolder.resolve()
    }

    private func reset() {
        do { try CaptureRoot.reset(); error = nil } catch { self.error = "\(error)" }
        root = CaptureRoot.resolve()
    }
}

// MARK: Branding

struct BrandingSettingsView: View {
    @EnvironmentObject var brand: BrandStore
    @State private var name = ""
    @State private var org = ""
    @State private var label = ""
    @State private var primary = Color.blue
    @State private var accent = Color.red
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 0) {
                    BrandBar()
                    HStack {
                        Text("Overview").padding(.horizontal, 12).padding(.vertical, 6)
                            .overlay(alignment: .bottom) { brand.accent.frame(height: 2) }
                        Text("Output").foregroundStyle(.secondary).padding(.horizontal, 12)
                        Spacer()
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.top, 4)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                .tip("Preview of the brand bar and a selected tab with these settings")
            } header: { Text("Preview") }

            Section {
                field("Product name", text: $name, key: .productName)
                field("Owner", text: $org, key: .organization)
                field("Label", text: $label, key: .label, prompt: "e.g. IT tools (leave empty to hide)")
            } header: { Text("Names") } footer: {
                Text("The product name and owner also appear in exports, evidence manifests, and the `appscope` command.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                colorRow("Brand color", selection: $primary, key: .primaryColor,
                         help: "Brand bar and title bar. Text on it switches between white and black to stay readable.")
                colorRow("Accent color", selection: $accent, key: .accentColor,
                         help: "The rule under the brand bar, the selected tab, and the highlighted row in the mark.")
            } header: { Text("Colors") }

            Section {
                LabeledContent("Logo") {
                    HStack {
                        Group {
                            if let logo = brand.logo {
                                Image(nsImage: logo).resizable().scaledToFit()
                            } else {
                                BrandMark(color: brand.onPrimary, accent: brand.accent).padding(4).background(brand.primary)
                            }
                        }
                        .frame(width: 44, height: 30).clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(brand.branding.logoPath.map { ($0 as NSString).lastPathComponent } ?? "Built-in mark")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose Image…", action: chooseLogo).disabled(brand.isManaged(.logoPath))
                            .tip("Show your own image in the brand bar: PNG, PDF, JPEG, or SVG, about 3:2, transparent background")
                        Button("Use Built-in") { report(brand.set(.logoPath, nil)) }
                            .disabled(brand.branding.logoPath == nil || brand.isManaged(.logoPath))
                    }
                }
                managedNote(.logoPath)
            } header: { Text("Logo") } footer: {
                Text("Only use logo artwork your organization has the rights to use.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    if let error { Text(error).foregroundStyle(Theme.err).font(.caption) }
                    Spacer()
                    Button("Reset to Defaults") { brand.resetAll(); load(); error = nil }
                        .tip("Go back to \(AppScope.defaultProductName), \(AppScope.defaultOrganization), brand blue and orange, and the built-in mark")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if !loaded { load(); loaded = true } }
        .onChange(of: brand.branding) { _ in load() }
    }

    private func load() {
        let b = brand.branding
        name = b.productName; org = b.organization; label = b.label
        primary = BrandStore.color(b.primaryHex); accent = BrandStore.color(b.accentHex)
    }

    private func field(_ title: String, text: Binding<String>, key: Branding.Key, prompt: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(title, text: text, prompt: prompt.map { Text($0) })
                .disabled(brand.isManaged(key))
                .onSubmit { save(key, text.wrappedValue) }
                .onChange(of: text.wrappedValue) { v in save(key, v) }
                .tip(key.summary)
            managedNote(key)
        }
    }

    private func save(_ key: Branding.Key, _ value: String) {
        // Saving the default text clears the setting, so a later change of default applies.
        let isDefault = (key == .productName && value == AppScope.defaultProductName)
            || (key == .organization && value == AppScope.defaultOrganization)
            || (key == .label && value.isEmpty)
        let empty = value.trimmingCharacters(in: .whitespaces).isEmpty
        if empty, key != .label { return } // a name can't be blank: wait for more typing
        let next: String? = isDefault ? nil : (empty ? "none" : value) // an empty label hides it
        guard next != Branding.value(key) else { return }
        report(brand.set(key, next))
    }

    private func colorRow(_ title: String, selection: Binding<Color>, key: Branding.Key, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                ColorPicker(title, selection: selection, supportsOpacity: false)
                    .disabled(brand.isManaged(key))
                    .onChange(of: selection.wrappedValue) { c in
                        guard let hex = BrandStore.hex(c),
                              hex != (key == .primaryColor ? brand.branding.primaryHex : brand.branding.accentHex) else { return }
                        report(brand.set(key, hex))
                    }
                Text(key == .primaryColor ? brand.branding.primaryHex : brand.branding.accentHex)
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                Button("Default") { report(brand.set(key, nil)) }
                    .disabled(Branding.value(key) == nil || brand.isManaged(key))
                    .controlSize(.small)
            }
            .tip(help)
            managedNote(key)
        }
    }

    @ViewBuilder private func managedNote(_ key: Branding.Key) -> some View {
        if brand.isManaged(key) {
            Label("Set by your organization (MDM)", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .pdf, .jpeg, .tiff, .svg, .image]
        panel.canChooseDirectories = false
        panel.prompt = "Use Image"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard NSImage(contentsOf: url) != nil else { error = "Couldn't read that image."; return }
        report(brand.set(.logoPath, url.path))
    }

    private func report(_ message: String?) { error = message }
}

// MARK: Appearance

struct AppearanceSettingsView: View {
    @EnvironmentObject var brand: BrandStore

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: Binding(
                    get: { brand.branding.appearance },
                    set: { brand.set(.appearance, $0.rawValue) })) {
                    Text("System").tag(Branding.Appearance.system)
                    Text("Light").tag(Branding.Appearance.light)
                    Text("Dark").tag(Branding.Appearance.dark)
                }
                .pickerStyle(.segmented)
                .disabled(brand.isManaged(.appearance))
                .tip("System follows your Mac's setting (System Settings › Appearance); Light or Dark always uses that look in this app")
                if brand.isManaged(.appearance) {
                    Label("Set by your organization (MDM)", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    preview(.light)
                    preview(.dark)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } footer: {
                Text("The brand bar keeps its brand color in both. Status colors (pass, warning, fail) are the same in both.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func preview(_ mode: Branding.Appearance) -> some View {
        let selected = brand.branding.appearance == mode
        return VStack(spacing: 6) {
            VStack(spacing: 0) {
                brand.primary.frame(height: 10).overlay(alignment: .bottom) { brand.accent.frame(height: 2) }
                HStack(spacing: 4) {
                    VStack(spacing: 3) { ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 1).fill(.secondary.opacity(0.4)).frame(height: 4) } }
                        .frame(width: 40).padding(4)
                    RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.15)).padding(4)
                }
            }
            .frame(width: 140, height: 80)
            .background(mode == .dark ? Color(white: 0.12) : Color(white: 0.97))
            .environment(\.colorScheme, mode == .dark ? .dark : .light)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 2 : 1))
            .onTapGesture { brand.set(.appearance, mode.rawValue) }
            Text(mode == .dark ? "Dark" : "Light").font(.caption).foregroundStyle(selected ? .primary : .secondary)
        }
        .tip("Use the \(mode.rawValue) look in this app")
    }
}
