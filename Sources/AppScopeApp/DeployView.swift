import AppKit
import AppScopeKit
import SwiftUI
import UniformTypeIdentifiers

/// Export Configuration: pick which settings, files, and permissions go into the
/// .mobileconfig / .plist / deploy script, then write them.
struct DeployView: View {
    let profile: InstallProfile
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var plan: DeployPlan?
    @State private var error: String?
    @State private var showState = false
    @State private var buildPackage = false
    @State private var includeApp = false
    @State private var includeGuide = true
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(16)
            Divider()
            if let error {
                Text(error).foregroundStyle(Theme.err).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if plan != nil {
                ScrollView { content.padding(16) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer.padding(12)
        }
        .frame(width: 820, height: 640)
        .onAppear(perform: load)
    }

    private func load() {
        // Reads plists across containers and checks the app's signature: not on the main thread.
        let profile = self.profile
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DeployPlan.make(from: profile) }
            Task { @MainActor in
                switch result {
                case .success(let p): plan = p
                case .failure(let e): error = "\(e)"
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Export Configuration").font(.title2.weight(.semibold))
            Text("Give other Macs \(plan?.appName ?? "this app")'s current setup: a configuration profile for Jamf or Intune, a script (or installer package) for the settings a profile can't set, and check scripts that report whether each Mac matches. Every export includes guide.html, which explains each file.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Sections

    @ViewBuilder private var content: some View {
        if let binding = Binding($plan) {
            VStack(alignment: .leading, spacing: 18) {
                preferencesSection(binding)
                filesSection(binding)
                privacySection(binding)
                backgroundSection(binding)
                packageSection(binding)
                needsSection(binding)
                artifactsSection(binding)
                guideSection
                otherSection(binding)
                notesSection(binding)
            }
        }
    }

    @ViewBuilder private func preferencesSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        section("Preferences", subtitle: "Read by the app through macOS preferences, so a profile can set them.", help: ExportHelp.preferences) {
            Picker("Apply as", selection: binding.options.preferenceMode) {
                Text("Managed (users can't change them)").tag(DeployPlan.PreferenceMode.managed)
                Text("Set once (users can change them)").tag(DeployPlan.PreferenceMode.setOnce)
            }
            .pickerStyle(.radioGroup)
            .tip("Managed: the profile enforces these values. Set once: they're applied as the user's own values the first time, and the user can change them afterwards.")
            Toggle("Show per-Mac state and framework keys", isOn: $showState)
                .tip("Window positions, timestamps, IDs, and keys macOS frameworks write. Left out by default because they belong to this Mac.")
            let domains = plan.settings.domains
            if domains.isEmpty || domains.allSatisfy({ $0.items.isEmpty }) {
                Text("No preferences found for \(plan.bundleID).").foregroundStyle(.secondary)
            }
            ForEach(domains) { d in
                let items = d.items.filter { showState || $0.kind != .state }
                if !items.isEmpty || showState {
                    Text("\(d.name) · \(d.scope.rawValue)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        .tip(d.path.abbreviatingHome + (d.scope == .managed ? ": already set by MDM, so it isn't exported" : ""))
                    if items.isEmpty { Text("Only per-Mac state").font(.caption).foregroundStyle(.secondary) }
                    ForEach(items) { item in preferenceRow(item, domain: d, plan: binding) }
                }
            }
            if domains.contains(where: { d in d.items.contains { $0.kind == .state } }) && !showState {
                let n = domains.flatMap(\.items).filter { $0.kind == .state }.count
                Text("\(n) per-Mac key\(n == 1 ? "" : "s") hidden.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func filesSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        if !plan.settings.files.isEmpty {
            section("Config files", subtitle: "Kept in files, which a profile can't set. They go in apply-settings.sh: JSON is merged into the target's file, so its other keys and its own secrets stay, and paths in this home folder become each target user's.", help: ExportHelp.configFiles) {
                ForEach(plan.settings.files) { f in
                    Toggle(isOn: Binding(
                        get: { binding.wrappedValue.selectedFiles.contains(f.path) },
                        set: { on in
                            if on { binding.wrappedValue.selectedFiles.append(f.path) } else { binding.wrappedValue.selectedFiles.removeAll { $0 == f.path } }
                        })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.path.abbreviatingHome).font(.system(size: 12, design: .monospaced))
                            Text(fileSummary(f))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tip(([f.stateKeys.isEmpty ? nil : "Left out (this Mac's state): " + f.stateKeys.joined(separator: ", "),
                           f.secretKeys.isEmpty ? nil : "Secrets left out: " + f.secretKeys.joined(separator: ", ")].compactMap { $0 })
                        .joined(separator: "\n").nonEmpty ?? "Deployed as-is")
                }
            }
        }
    }
    @ViewBuilder private func privacySection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        section("Privacy permissions (PPPC)", subtitle: plan.codeRequirement == nil ? "The app isn't signed, so a privacy payload can't identify it." : "From the usage descriptions in its Info.plist. Pinned to its code signature (team \(plan.teamID ?? "?")).", help: ExportHelp.privacy) {
            Toggle("Include a privacy payload", isOn: binding.options.includePrivacy).disabled(plan.codeRequirement == nil)
            ForEach(binding.privacy) { $p in
                Toggle(isOn: $p.included) {
                    HStack {
                        Text(p.title)
                        Text(p.mdmLimit ?? p.evidence).font(.caption).foregroundStyle(p.mdmLimit == nil ? Color.secondary : Theme.warn)
                    }
                }
                .disabled(!plan.options.includePrivacy || plan.codeRequirement == nil)
                .padding(.leading, 18)
                .tip(p.service == "Camera" || p.service == "Microphone" ? "On means DENY: MDM can't grant \(p.title), only block it."
                     : p.service == "ScreenCapture" ? "On lets standard users approve screen recording themselves (MDM can't grant it)."
                     : "\(p.service): allowed without asking the user. Evidence: \(p.evidence).")
            }
        }
    }
    @ViewBuilder private func backgroundSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        if !plan.backgroundItems.isEmpty || !plan.systemExtensions.isEmpty {
            section("Background items and extensions", subtitle: "So users don't get “background item added” alerts or have to approve extensions.", help: ExportHelp.background) {
                if !plan.backgroundItems.isEmpty {
                    Toggle("Managed login items: " + plan.backgroundItems.map { "\($0.ruleType) \($0.value)" }.joined(separator: ", "), isOn: binding.options.includeBackgroundItems)
                        .tip("A com.apple.servicemanagement payload: these launchd jobs and login items are allowed and users can't turn them off")
                }
                if !plan.systemExtensions.isEmpty {
                    Toggle("Allow system extensions: " + plan.systemExtensions.map { "\($0.bundleID) (\($0.type))" }.joined(separator: ", "), isOn: binding.options.includeSystemExtensions)
                        .tip("A system-extension policy payload for team \(plan.teamID ?? "?")")
                }
            }
        }
    }
    @ViewBuilder private func packageSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        section("Installer package", subtitle: "One .pkg that installs the settings script and a login agent, so the user logged in now gets the setup at once and every other user at their first login. Jamf and Intune (macOS app (PKG)) take it unsigned.", help: ExportHelp.package) {
            Toggle("Build an installer package", isOn: $buildPackage)
            Toggle("Put this Mac's copy of \(plan.appName) in the package", isOn: $includeApp)
                .disabled(!buildPackage).padding(.leading, 18)
                .tip("Repackages the app as it is here (version \(plan.requirements.version ?? "?")). Check the vendor's license allows it; the vendor's updater still handles updates.")
        }
    }
    @ViewBuilder private func needsSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        section("What the other Macs need", subtitle: plan.requirements.installSummary, help: ExportHelp.needs) {
            let risks = plan.requirements.risks
            if risks.isEmpty { Text("Nothing found that would stop it running on another Mac of the same kind.").font(.callout).foregroundStyle(.secondary) }
            ForEach(risks, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.warn) }
            ForEach(plan.requirements.howToGetTheApp, id: \.self) { s in
                Text("\(s.platform): ").font(.callout.weight(.semibold)) + Text(s.text).font(.callout)
            }
        }
    }
    @ViewBuilder private func artifactsSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        section("What you'll get", subtitle: "Each file, what it's for, and what it can't do. guide.html in the export says the same with the steps for Jamf, Intune and by hand.", help: ExportHelp.checks) {
            ForEach(artifacts(plan)) { a in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(a.holds, id: \.self) { Text("• " + $0).font(.caption) }
                        if !a.useFor.isEmpty { Text("Use it for: " + a.useFor.joined(separator: "; ")).font(.caption).foregroundStyle(.secondary) }
                        if !a.cannot.isEmpty { Text("It can't: " + a.cannot.joined(separator: "; ")).font(.caption).foregroundStyle(Theme.warn) }
                        ForEach(a.howTo, id: \.self) { s in
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(s.platform + ":").font(.caption.weight(.semibold))
                                Text(s.text).font(.caption)
                                if let link = s.link, let url = URL(string: link) { Link("Docs", destination: url).font(.caption) }
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
                } label: {
                    HStack {
                        Text(a.title).font(.callout.weight(.semibold))
                        Text(a.file).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(a.what).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }
    private var guideSection: some View {
        section("Deployment guide", subtitle: "A one-page guide to this export for whoever runs Jamf or Intune: what each file holds, the route for each MDM, and what the other Macs need. README.txt has the same as text and is always written.", help: ExportHelp.guide) {
            Toggle("Write guide.html and open it after exporting", isOn: $includeGuide)
            GuideLink(label: "How other kinds of apps export and deploy, and signing", anchor: "kinds")
        }
    }
    @ViewBuilder private func otherSection(_ binding: Binding<DeployPlan>) -> some View {
        section("Other", subtitle: nil) {
            Toggle("Allow notifications (alerts, badges, sounds)", isOn: binding.options.includeNotifications)
                .tip("A notification settings payload, so users aren't asked")
            Toggle("Include secrets", isOn: binding.options.includeSecrets)
                .tip("Values that look like tokens, passwords, or keys. Leave this off unless every Mac should share them; profiles and scripts are readable by admins.")
        }
    }
    @ViewBuilder private func notesSection(_ binding: Binding<DeployPlan>) -> some View {
        let plan = binding.wrappedValue
        if !plan.settings.notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(plan.settings.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }


    /// The export's files as they would be written, with the package if it's chosen.
    private func artifacts(_ plan: DeployPlan) -> [ExportArtifact] {
        var preview = plan
        preview.options.package = buildPackage
        return ExportArtifact.all(for: preview).filter { !$0.howTo.isEmpty }
    }

    private func fileSummary(_ f: AppSettings.ConfigFile) -> String {
        var parts = ["\(f.format), \(Format.bytes(UInt64(f.size)))", "\(f.settingCount) setting\(f.settingCount == 1 ? "" : "s")"]
        if !f.stateKeys.isEmpty { parts.append("leaves out \(f.stateKeys.count) per-Mac key\(f.stateKeys.count == 1 ? "" : "s")") }
        if !f.secretKeys.isEmpty { parts.append("\(f.secretKeys.count) secret\(f.secretKeys.count == 1 ? "" : "s") left out") }
        if f.homePathCount > 0 { parts.append("\(f.homePathCount) home path\(f.homePathCount == 1 ? "" : "s") rewritten per user") }
        if let why = f.skipReason { parts.append("off by default: \(why)") }
        return parts.joined(separator: " · ")
    }

    private func preferenceRow(_ item: AppSettings.Item, domain d: AppSettings.Domain, plan: Binding<DeployPlan>) -> some View {
        let selected = Binding(
            get: { plan.wrappedValue.selectedKeys[d.name]?.contains(item.key) == true },
            set: { on in
                var keys = Set(plan.wrappedValue.selectedKeys[d.name] ?? [])
                if on { keys.insert(item.key) } else { keys.remove(item.key) }
                plan.wrappedValue.selectedKeys[d.name] = keys.sorted()
            })
        return Toggle(isOn: selected) {
            HStack {
                Text(item.key).font(.system(size: 12, design: .monospaced))
                Spacer()
                Text(item.kind == .secret ? "(hidden)" : item.value.summary).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(item.kind == .secret ? Theme.err : .secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .disabled(d.scope == .managed || (item.kind == .secret && !plan.wrappedValue.options.includeSecrets))
        .padding(.leading, 18)
        .tip("\(item.value.typeName)" + (item.reason.map { " · \($0)" } ?? " · a setting"))
    }

    private func section<C: View>(_ title: String, subtitle: String?, help: ExportHelpTopic? = nil, @ViewBuilder _ body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                if let help { ExportHelpButton(topic: help) }
            }
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            body()
        }
    }

    // MARK: Export

    private var footer: some View {
        HStack {
            if let plan {
                let prefs = plan.preferences().values.reduce(0) { $0 + $1.count }
                Text("\(prefs) preference\(prefs == 1 ? "" : "s") · \(plan.options.includePrivacy ? plan.privacy.filter(\.included).count : 0) privacy · \(plan.selectedFiles.count) file\(plan.selectedFiles.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save .mobileconfig…") { saveOne(mobileconfig: true) }.disabled(plan == nil)
                .tip("Save just the configuration profile")
            if working { ProgressView().controlSize(.small) }
            Button("Export All…") { exportAll() }.keyboardShortcut(.defaultAction).disabled(plan == nil || working)
                .tip("Write the profile, settings script, check scripts, guide and README (and the package, if chosen) to <captures>/<app>/Deploy/<date_time>/, then open the guide (or the folder, without one)")
        }
    }

    private func exportAll() {
        guard let plan else { return }
        let profile = self.profile
        let package = buildPackage ? DeployPackage.Request(includeApp: includeApp) : nil
        let guide = includeGuide
        working = true
        // Building a package (and copying the app into it) takes seconds to minutes: off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> (URL, [URL]) in
                let app = EvidenceFolder.appName(bundle: profile.bundle, processName: plan.appName)
                let folder = try EvidenceFolder(app: "Deploy", root: CaptureRoot.resolve().url.appendingPathComponent(EvidenceFolder.safeName(app))).url
                return (folder, try plan.write(to: folder, profile: profile, package: package, guide: guide))
            }
            Task { @MainActor in
                working = false
                switch result {
                case .success(let (folder, files)):
                    dismiss()
                    if guide {
                        NSWorkspace.shared.open(folder.appendingPathComponent(DeployPlan.FileName.guide))
                        state.show("Exported \(files.count) files for \(plan.appName) and opened the guide.", actionTitle: "Show") { NSWorkspace.shared.open(folder) }
                    } else {
                        NSWorkspace.shared.open(folder)
                        state.show("Exported \(files.count) files for \(plan.appName).")
                    }
                case .failure(let e):
                    self.error = "Couldn't export: \(e)"
                }
            }
        }
    }

    private func saveOne(mobileconfig: Bool) {
        guard let plan else { return }
        let panel = NSSavePanel()
        let type = UTType(filenameExtension: "mobileconfig") ?? .propertyList
        panel.nameFieldStringValue = "\(plan.bundleID).mobileconfig"
        panel.allowedContentTypes = [type]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, var url = panel.url else { return }
        // Without the extension macOS doesn't know it's a profile (double-clicking it archives it instead).
        if url.pathExtension.lowercased() != "mobileconfig" { url.appendPathExtension("mobileconfig") }
        do {
            let h = try EvidenceFolder.createForWriting(url)
            h.write(try plan.mobileconfig())
            try h.close()
            dismiss()
            state.show("Saved \(url.lastPathComponent).", actionTitle: "Show") { Actions.reveal(url.path) }
        } catch {
            self.error = "Couldn't save: \(error)"
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
