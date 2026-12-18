import AppScopeKit
import SwiftUI

/// Shown while the profile loads (or if it failed).
struct ProfilePending: View {
    @ObservedObject var model: DetailModel
    var body: some View {
        VStack(spacing: 8) {
            if let e = model.profileError { Text(e).foregroundStyle(Theme.err) }
            else { ProgressView(); Text("Profiling (signature, dependencies, launchd, open files)…").foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Overview

struct OverviewPane: View {
    @ObservedObject var model: DetailModel
    @EnvironmentObject var state: AppState

    var body: some View {
        let _ = RenderLog.hit("Overview")
        if let p = model.profile {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Spacer()
                        Button("Export Configuration…") { state.showingDeploy = true }
                            .disabled(p.appPath == nil && p.bundle == nil)
                            .tip("Export this app's settings and permissions as a .mobileconfig / .plist for Jamf or Intune, so other Macs get the same setup. ⇧⌘E")
                        Button("Copy") { Actions.copy(text(p)); state.show("Copied the profile.") }
                            .tip("Copy this profile as text, as `appscope profile` prints it")
                        Button("Export…") { Actions.exportProfile(p, state: state) }
                            .tip("Save this profile as a .txt or .json file")
                    }
                    Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                        GridRow {
                            identity(p)
                            installation(p)
                        }
                        GridRow {
                            signature(p)
                            resources(p)
                        }
                    }
                    if !p.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(p.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                .padding(20)
            }
        } else {
            ProfilePending(model: model)
        }
    }

    private func text(_ p: InstallProfile) -> String {
        ProfileRenderer(profile: p, style: Style(enabled: false), allDeps: false).render()
    }

    private func identity(_ p: InstallProfile) -> some View {
        Card(title: "Identity") {
            KV(key: "Executable", value: p.executable.abbreviatingHome, path: p.executable)
            if let b = p.bundle {
                KV(key: "Bundle ID", value: b.identifier ?? "-")
                KV(key: "Version", value: [b.version, b.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
            }
            KV(key: "Architecture", value: (p.dependencies?.slice ?? "?") + (model.base.isTranslated ? " · Rosetta" : ""),
               color: model.base.isTranslated ? Theme.warn : .primary)
            KV(key: "Parent", value: "\(model.base.ppid)" + (p.parentName.map { " (\($0))" } ?? ""))
            if model.base.startTime != nil { StartedRow(live: model.live) }
            if let args = p.arguments, args.count > 1 { KV(key: "Arguments", value: args.dropFirst().joined(separator: " ")) }
        }
    }

    private func installation(_ p: InstallProfile) -> some View {
        Card(title: "Installation") {
            KV(key: "Installed via", value: p.install.summary)
            KV(key: "Location", value: p.install.location.abbreviatingHome, path: p.install.location)
            ForEach(p.install.packageReceipts, id: \.identifier) { r in
                KV(key: "Receipt", value: [r.identifier, r.version, r.installDate?.formatted(date: .abbreviated, time: .omitted)]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if let q = p.install.quarantine {
                KV(key: "Downloaded", value: [q.agent, q.date?.formatted(date: .abbreviated, time: .omitted), q.whereFroms.first]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if p.install.isTranslocated { KV(key: "Translocated", value: "Running from a temporary copy", color: Theme.warn) }
            ForEach(p.install.managedPreferences, id: \.self) { KV(key: "Managed prefs", value: $0, path: $0) }
            KV(key: "launchd job", value: p.launchd.map { "\($0.label) (\($0.domain))" } ?? "none")
        }
    }

    private func signature(_ p: InstallProfile) -> some View {
        let s = p.signature
        return Card(title: "Code signature") {
            KV(key: "Status", value: s.isValid ? "✓ Valid" : "✗ " + (s.validationError ?? "Invalid"), color: s.isValid ? Theme.ok : Theme.err)
            KV(key: "Authority", value: s.authorities.first ?? s.signer.rawValue)
            if let t = s.teamID { KV(key: "Team ID", value: t) }
            if let n = s.isNotarized { KV(key: "Notarized", value: n ? "✓ yes" : "✗ no", color: n ? Theme.ok : Theme.err) }
            if s.signer != .apple {
                KV(key: "Hardened runtime", value: s.hardenedRuntime ? "✓ yes" : "no", color: s.hardenedRuntime ? Theme.ok : Theme.warn)
            }
            if let r = s.runningCodeValid {
                KV(key: "Running copy", value: r ? "✓ matches signature" : "✗ " + (s.runningCodeError ?? "modified"), color: r ? Theme.ok : Theme.err)
            }
            if !s.entitlementKeys.isEmpty { KV(key: "Entitlements", value: "\(s.entitlementKeys.count)") }
        }
    }

    /// Counts the whole app: an Electron app's main process usually holds no sockets itself.
    private func networkSummary(_ p: InstallProfile) -> String {
        let helpers = (model.network?.helpers ?? p.helperNetwork ?? []).count
        guard let main = (model.network?.main ?? p.network)?.count else {
            return helpers > 0 ? "\(helpers) sockets in helpers (this process needs the privileged helper)" : "needs the privileged helper"
        }
        return helpers > 0 ? "\(main + helpers) sockets (\(helpers) in helper processes)" : "\(main) sockets"
    }

    private func resources(_ p: InstallProfile) -> some View {
        ResourcesCard(live: model.live, profile: p, network: networkSummary(p))
    }
}

// MARK: Output

struct OutputPane: View {
    @ObservedObject var model: DetailModel
    @ObservedObject var logs: LogStore
    @EnvironmentObject var state: AppState
    @State private var minLevel: LogLevel = .info
    @State private var search = ""
    @State private var hiddenSources: Set<String> = []
    @State private var hideApple = false

    var body: some View {
        let _ = RenderLog.hit("Output")
        VStack(alignment: .leading, spacing: 10) {
            // New log lines redraw this pane; the controls redraw only when their own state
            // changes, so their tooltips stay up while a busy app keeps logging.
            Stable(key: ControlsKey(paused: logs.paused, loading: logs.loading, exited: model.exited,
                                    busy: state.busy != nil, level: minLevel, search: search, hideApple: hideApple)) { toolbar }
                .equatable()
            Stable(key: ChipsKey(sources: logs.sources, hidden: hiddenSources)) { sourceChips }
                .equatable()
            logView
            ForEach(logs.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(20)
    }

    private var filtered: [LogLine] {
        let regex = search.isEmpty ? nil : (try? NSRegularExpression(pattern: search, options: .caseInsensitive))
        return logs.lines.filter { line in
            let e = line.event
            guard e.level >= minLevel || e.source.kind == .appscope else { return false }
            guard !hiddenSources.contains(e.source.tag) else { return false }
            if hideApple, e.source.kind == .unified, e.subsystem?.hasPrefix("com.apple.") == true { return false }
            if !search.isEmpty {
                if let regex { return regex.firstMatch(in: e.message, range: NSRange(location: 0, length: (e.message as NSString).length)) != nil }
                return e.message.localizedCaseInsensitiveContains(search)
            }
            return true
        }
    }

    private var toolbar: some View {
        let _ = RenderLog.hit("OutputControls")
        return HStack(spacing: 8) {
            Picker("Level", selection: $minLevel) {
                Text("Debug +").tag(LogLevel.debug)
                Text("Info +").tag(LogLevel.info)
                Text("Notice +").tag(LogLevel.notice)
                Text("Warnings +").tag(LogLevel.warning)
                Text("Errors").tag(LogLevel.error)
            }
            .labelsHidden().frame(width: 120)
            .tip("Minimum level to show. Debug entries are only collected for some sources.")
            TextField("Search / regex", text: $search).textFieldStyle(.roundedBorder).frame(width: 220)
                .tip("Show only entries containing this text. Regular expressions work too, e.g. error|timeout")
            Toggle("Hide Apple frameworks", isOn: $hideApple).toggleStyle(.checkbox)
                .tip("Hide unified-log entries from Apple's own frameworks (com.apple.* subsystems) to focus on the app's messages")
            Button(logs.paused ? "Resume" : "Pause") { logs.paused.toggle() }
                .tip(logs.paused ? "Resume: show entries that arrived while paused, and keep following"
                                  : "Pause the live view to read; new entries are kept and shown when you resume")
            Spacer()
            Button("Copy") {
                let f = LogFormatter(withDate: true)
                let lines = filtered
                Actions.copy(lines.map { f.line($0.event) }.joined(separator: "\n"))
                state.show("Copied \(lines.count) entries.")
            }
            .tip("Copy the entries shown (with current filters) as text")
            Button("Export…") { Actions.exportLogs(filtered.map(\.event), model: model, state: state) }
                .tip("Save the entries shown as .txt, .json, .ndjson, or a .zip with a manifest")
            Button("Save to Evidence Folder") { state.snapshot(pid: model.pid, profile: model.profile) }
                .buttonStyle(.borderedProminent)
                .tip("Save a full snapshot to the captures folder: profile, logs, raw log files, crash reports, config, and a .zip (same as ⌘S)")
                .disabled(state.busy != nil)
            if model.exited {
                Text("● Exited").font(.caption).foregroundStyle(Theme.err)
                    .tip("The process has exited. Its logs up to now stay here; a crash report appears if it crashed.")
            } else if !logs.paused && !logs.loading {
                Text("● Live").font(.caption).foregroundStyle(Theme.ok)
                    .tip("Following: new entries appear as they're written")
            }
        }
    }

    private var sourceChips: some View {
        HStack(spacing: 6) {
            ForEach(logs.sources, id: \.self) { src in
                let on = !hiddenSources.contains(src.tag)
                Button {
                    if on { hiddenSources.insert(src.tag) } else { hiddenSources.remove(src.tag) }
                } label: {
                    Text(src.kind == .unified ? "unified log" : src.kind == .crashReport ? "crash reports" : src.tag)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(on ? Color.accentColor.opacity(0.2) : Color.clear))
                        .overlay(Capsule().stroke(on ? Color.accentColor : Color(nsColor: .separatorColor)))
                }
                .buttonStyle(.plain)
                .tip((on ? "Click to hide entries from " : "Click to show entries from ")
                     + (src.kind == .unified ? "the unified log (os_log, NSLog)" : src.kind == .crashReport ? "crash reports" : (src.path ?? src.tag)))
            }
        }
    }

    private var logView: some View {
        let lines = filtered
        let formatter = LogFormatter(withDate: false)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if logs.loading {
                        HStack { ProgressView().controlSize(.small); Text("Reading logs (last 10 minutes)…").foregroundStyle(.secondary) }
                    } else if lines.isEmpty {
                        Text(logs.lines.isEmpty ? "No entries yet. New ones appear here as they're written." : "No entries match the filters.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lines) { line in
                        Text(formatter.line(line.event))
                            .foregroundStyle(Theme.color(line.event.level))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            .onChange(of: lines.last?.id) { id in
                if let id, !logs.paused { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }
}

// MARK: Dependencies

struct DependenciesPane: View {
    @ObservedObject var model: DetailModel
    @EnvironmentObject var state: AppState
    @State private var showSystem = false

    var body: some View {
        if let p = model.profile, let d = p.dependencies {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(d.libraries.count) libraries · \(d.count(.system)) system · \(d.count(.bundled)) bundled · \(d.count(.thirdParty)) third-party · \(d.missing.count) missing")
                        .foregroundStyle(d.missing.isEmpty ? Color.secondary : Theme.err)
                    Spacer()
                    Toggle("Show system libraries", isOn: $showSystem).toggleStyle(.checkbox)
                        .tip("Also list macOS's own libraries (they're always present, so hidden by default)")
                    Button("Copy") {
                        Actions.copy(d.libraries.map { "\($0.kind.rawValue)\t\($0.resolvedPath ?? $0.installName)" }.joined(separator: "\n"))
                        state.show("Copied \(d.libraries.count) libraries.")
                    }
                    .tip("Copy every library and its type as text")
                }
                Table(rows(d)) {
                    TableColumn("Library") { dep in
                        Text(dep.resolvedPath.map { short($0, app: p.appPath) } ?? dep.installName)
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled).tip(dep.installName)
                    }
                    TableColumn("Type") { dep in Text(kind(dep)).font(.system(size: 11)) }.width(130)
                    TableColumn("Needed by") { dep in
                        Text(dep.requiredBy.map { ($0 as NSString).lastPathComponent } ?? "executable").font(.system(size: 11)).foregroundStyle(.secondary)
                    }.width(150)
                    TableColumn("Status") { dep in
                        let missing = dep.kind == .missing
                        Text(missing ? "✗ missing" : dep.kind == .missingWeak ? "weak, absent" : "✓ resolves")
                            .foregroundStyle(missing ? Theme.err : dep.kind == .missingWeak ? Theme.warn : Theme.ok).font(.system(size: 11))
                    }.width(90)
                }
            }
            .padding(20)
        } else {
            ProfilePending(model: model)
        }
    }

    private func rows(_ d: DependencyReport) -> [Dependency] {
        d.libraries.filter { showSystem || $0.kind != .system }
            .sorted { ($0.kind == .missing ? 0 : 1, $0.depth) < ($1.kind == .missing ? 0 : 1, $1.depth) }
    }

    private func kind(_ d: Dependency) -> String {
        switch d.kind {
        case .system: return "system"
        case .bundled: return "bundled"
        case .thirdParty: return d.homebrewFormula.map { "third-party (brew: \($0))" } ?? "third-party"
        case .missing: return "missing"
        case .missingWeak: return "weak link"
        }
    }

    private func short(_ path: String, app: String?) -> String {
        if let app, path.hasPrefix(app + "/") { return (app as NSString).lastPathComponent + path.dropFirst(app.count) }
        return path.abbreviatingHome
    }
}


// MARK: Logs & Files

struct FilesPane: View {
    @ObservedObject var model: DetailModel

    var body: some View {
        if let p = model.profile {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Card(title: "Logs and data") {
                        ForEach(p.links.filter { $0.kind != .crashReport }, id: \.self) { link in row(link) }
                    }
                    Card(title: "Crash reports") {
                        if p.crashes.total == 0 {
                            Text("None on file").foregroundStyle(.secondary).font(.system(size: 12))
                        } else {
                            Text("\(p.crashes.total) total · \(p.crashes.last24Hours) in the last 24 hours")
                                .font(.system(size: 12)).foregroundStyle(p.crashes.last24Hours > 0 ? Theme.warn : .secondary)
                            ForEach(p.links.filter { $0.kind == .crashReport }, id: \.self) { link in row(link) }
                        }
                    }
                }
                .padding(20)
            }
        } else {
            ProfilePending(model: model)
        }
    }

    private func row(_ link: FileLink) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label(link.kind)).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.path.abbreviatingHome).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .foregroundStyle(link.exists ? Color.primary : Theme.err)
                if let d = link.detail { Text(d).font(.system(size: 11)).foregroundStyle(.secondary) }
                if !link.exists { Text("missing").font(.system(size: 11)).foregroundStyle(Theme.err) }
            }
            Spacer()
            if link.exists {
                Button("Open") { Actions.open(link.path) }.controlSize(.small)
                    .tip("Open with its default app (logs and crash reports open in Console)")
                RevealButton(path: link.path)
            }
        }
        .font(.system(size: 12))
    }

    private func label(_ k: FileLink.Kind) -> String {
        switch k {
        case .executable: return "Executable"
        case .bundle: return "App"
        case .workingDirectory: return "Working dir"
        case .stdout: return "stdout"
        case .stderr: return "stderr"
        case .openLog: return "Open log"
        case .launchdPlist: return "launchd plist"
        case .launchdStdout: return "launchd stdout"
        case .launchdStderr: return "launchd stderr"
        case .logDirectory: return "Log folder"
        case .crashReport: return "Report"
        case .preferences: return "Preferences"
        case .managedPreferences: return "Managed prefs"
        case .container: return "Container"
        case .applicationSupport: return "App Support"
        case .caches: return "Caches"
        }
    }
}

// MARK: Network

struct NetworkPane: View {
    @ObservedObject var model: DetailModel
    @State private var scope: Scope?

    enum Scope: Hashable { case process, app }

    var body: some View {
        if model.profile != nil, let net = model.network {
            // Apps with helpers default to the whole app: Electron and Chromium apps
            // do their networking in a helper, so the main process alone looks empty.
            let current = scope ?? (net.hasHelpers ? .app : .process)
            let sockets = current == .app ? net.all : (net.main ?? [])
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if net.hasHelpers {
                        Picker("Scope", selection: Binding(get: { current }, set: { scope = $0 })) {
                            Text("This process (\(net.main?.count ?? 0))").tag(Scope.process)
                            Text("Whole app (\(net.helperPIDs.count + 1) processes)").tag(Scope.app)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Text(summary(sockets, net: net, scope: current)).foregroundStyle(.secondary)
                    Spacer()
                    Text("as of \(net.asOf.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                    Button { model.refreshNetwork() } label: {
                        if model.networkRefreshing { ProgressView().controlSize(.small) } else { Label("Refresh", systemImage: "arrow.clockwise") }
                    }
                    .disabled(model.networkRefreshing)
                    .tip("Read the sockets again now")
                }
                if current == .process, net.main == nil {
                    HStack {
                        Label("Sockets of another user's process need the privileged helper.", systemImage: "lock")
                            .foregroundStyle(.secondary)
                        Button("Turn On in Settings…") { openAppSettings() }
                    }
                } else {
                    table(sockets)
                }
            }
            .padding(20)
        } else {
            ProfilePending(model: model)
        }
    }

    private func summary(_ sockets: [NetworkSocket], net: NetworkState, scope: Scope) -> String {
        if sockets.isEmpty {
            return scope == .process && !net.helpers.isEmpty
                ? "No sockets in this process; its helpers hold \(net.helpers.count)."
                : "No network sockets."
        }
        return "\(sockets.filter(\.isListening).count) listening · \(sockets.count) total"
    }

    private func table(_ sockets: [NetworkSocket]) -> some View {
        let ordered = sockets.sorted { ($0.isListening ? 0 : 1, $0.local) < ($1.isListening ? 0 : 1, $1.local) }
        return Table(ordered) {
            TableColumn("State") { s in
                Text(s.isListening ? "LISTEN" : (s.state ?? "-")).foregroundStyle(s.isListening ? Theme.ok : .primary)
            }.width(110)
            TableColumn("Proto") { s in Text(s.proto) }.width(50)
            TableColumn("Local") { s in Text(s.local).textSelection(.enabled) }
            TableColumn("Remote") { s in Text(s.remote ?? "").textSelection(.enabled) }
            TableColumn("Process") { s in
                Text(processLabel(s)).foregroundStyle(s.pid == model.pid ? Color.primary : Color.secondary).lineLimit(1)
            }
            .width(min: 120, ideal: 200, max: 320)
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private func processLabel(_ s: NetworkSocket) -> String {
        let name = s.pid == model.pid ? model.base.name : (s.processName ?? "?")
        return "\(name) (\(s.pid.map(String.init) ?? "?"))"
    }
}

// MARK: Health

struct HealthPane: View {
    @ObservedObject var model: DetailModel
    @EnvironmentObject var state: AppState

    var body: some View {
        if let profile = model.profile {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Built-in checks").font(.headline)
                        Spacer()
                        Button("Re-run") { model.runProfileChecks(); state.show("Checked again.") }
                            .tip("Run the checks again with the latest memory and CPU, and re-read the check profiles (after you edit one)")
                        Button("Copy") {
                            Actions.copy(model.allChecks.map { "\($0.status.rawValue.uppercased())\t\($0.title)\t\($0.detail)" }.joined(separator: "\n"))
                            state.show("Copied \(model.allChecks.count) checks.")
                        }
                        .tip("Copy every check result as text: status, check, and detail, tab-separated")
                    }
                    .padding(.bottom, 4)
                    CheckRows(results: model.checks)

                    ForEach(model.profileReports) { report in
                        ProfileSectionHeader(report: report).padding(.top, 22)
                        CheckRows(results: report.results)
                    }

                    if model.profileReports.isEmpty {
                        NoProfileCard(model: model, profile: profile).padding(.top, 22)
                    }

                    if !model.profileErrors.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("\(model.profileErrors.count) profile\(model.profileErrors.count == 1 ? "" : "s") in the checks folder can't be read",
                                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                            ForEach(model.profileErrors, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                        .padding(.top, 18)
                        .tip("Fix these files, then click Re-run. `appscope check --lint` shows the same errors.")
                    }
                }
                .padding(20)
            }
            .onAppear { model.runProfileChecks() }
        } else {
            ProfilePending(model: model)
        }
    }
}

struct CheckRows: View {
    let results: [CheckResult]

    var body: some View {
        ForEach(results) { c in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(c.status.rawValue.uppercased()).font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.color(c.status)).frame(width: 44, alignment: .leading)
                Text(c.title)
                Spacer(minLength: 20)
                Text(c.detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            .padding(.vertical, 9)
            .tip(HealthTips.text(c))
            Divider()
        }
    }
}

struct ProfileSectionHeader: View {
    let report: CheckReport

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checklist").foregroundStyle(.secondary)
            Text("Check profile: \(report.profile)").font(.headline)
            if let file = report.file {
                Text((file as NSString).lastPathComponent).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            if let file = report.file {
                Button("Edit") { Actions.openProfile(file) }
                    .tip("Open \((file as NSString).lastPathComponent) in your text editor. Save it, then click Re-run.")
                RevealButton(path: file)
            }
        }
        .padding(.bottom, 4)
    }
}

/// Shown when no check profile matches: offers to write one from this (known-good) process.
struct NoProfileCard: View {
    @ObservedObject var model: DetailModel
    @EnvironmentObject var state: AppState
    let profile: InstallProfile

    var body: some View {
        let folder = CheckFolder.resolve()
        let name = profile.bundle?.name ?? model.base.name
        VStack(alignment: .leading, spacing: 8) {
            Label("No check profile for \(name)", systemImage: "checklist").font(.headline)
            Text("A check profile says what correct looks like for this app: its version, who signed it, its launchd job, the ports it listens on. Make one from this process while it's working, review it, and the same checks run here, in `appscope check`, and in CI or MDM scripts.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Create Profile from This Process") { create(folder: folder) }
                    .tip("Write \(folder.newFileURL(for: name).lastPathComponent) to \(folder.url.path.abbreviatingHome) from what this process looks like now, then open it for review")
                Button("Show Checks Folder") {
                    try? FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder.url)
                }
                .tip("Open \(folder.url.path.abbreviatingHome). Every .yaml file there is a check profile. Change the folder in Settings › General.")
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private func create(folder: CheckFolder) {
        var p = profile
        if !model.exited { p.process = model.snapshot }
        let url = folder.newFileURL(for: profile.bundle?.name ?? model.base.name)
        do {
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            let handle = try EvidenceFolder.createForWriting(url)
            handle.write(Data(CheckProfile.baseline(from: p).utf8))
            try handle.close()
            model.runProfileChecks()
            Actions.openProfile(url.path)
            state.show("Created \(url.lastPathComponent). Review it, save, then click Re-run.")
        } catch {
            state.show("Couldn't create the profile: \(error.localizedDescription)", isError: true)
        }
    }
}

/// The live part of Overview: redraws every 2 s without redrawing the rest of the tab.
struct ResourcesCard: View {
    @ObservedObject var live: LiveStats
    let profile: InstallProfile
    /// Worked out by Overview from the latest network scan (changes only on Refresh).
    let network: String

    var body: some View {
        let _ = RenderLog.hit("Resources")
        let s = live.snapshot
        let p = profile
        Card(title: "Resources (live)") {
            KV(key: "CPU", value: s.cpuPercent.map { Format.percent($0) + "%" } ?? "needs the privileged helper")
            KV(key: "Memory", value: Format.bytes(s.memoryBytes))
            KV(key: "Threads", value: s.threadCount.map(String.init) ?? "-")
            KV(key: "Open files", value: p.openFileCount.map(String.init) ?? "needs the privileged helper")
            KV(key: "Dependencies", value: p.dependencies.map { "\($0.libraries.count) linked · \($0.missing.count) missing" } ?? "-",
               color: (p.dependencies?.missing.isEmpty ?? true) ? .primary : Theme.err)
            KV(key: "Network", value: network)
        }
    }
}

struct StartedRow: View {
    @ObservedObject var live: LiveStats
    var body: some View {
        if let start = live.snapshot.startTime {
            KV(key: "Started", value: start.formatted(date: .abbreviated, time: .standard) + " · up " + Format.duration(live.snapshot.uptime()))
        }
    }
}

private struct ControlsKey: Equatable {
    var paused, loading, exited, busy: Bool
    var level: LogLevel
    var search: String
    var hideApple: Bool
}

private struct ChipsKey: Equatable {
    var sources: [LogSource]
    var hidden: Set<String>
}
