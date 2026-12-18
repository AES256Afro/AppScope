import AppKit
import AppScopeKit
import SwiftUI

/// Install & Monitor: inspect a .pkg/.dmg/.zip/.app, install it while recording every change,
/// then show the report (with configuration profiles for what it installed).
@MainActor
final class InstallModel: ObservableObject {
    enum Phase: Equatable { case inspecting, ready, installing, done, failed(String) }

    let path: String
    @Published private(set) var phase: Phase = .inspecting {
        didSet { QuitGuard.set("An install is being recorded; quitting now loses its report.", active: phase == .installing) }
    }
    @Published private(set) var preflight: PackagePreflight?
    @Published private(set) var status = ""
    @Published private(set) var report: InstallReport?
    @Published private(set) var folder: URL?
    @Published var useInstallerApp = true

    init(path: String) { self.path = path }

    func inspect() {
        let path = self.path
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try PackagePreflight.inspect(path) }
            Task { @MainActor in
                switch result {
                case .success(let p): self.preflight = p; self.phase = .ready
                case .failure(let e): self.phase = .failed("\(e)")
                }
            }
        }
    }

    func install() {
        phase = .installing
        let session = InstallSession(path: path, options: InstallSession.Options(method: nil))
        session.progress = { msg in Task { @MainActor in self.status = msg } }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var report = try session.run()
                Task { @MainActor in self.status = "Writing the report…" }
                let folder = try InstallReportWriter.defaultFolder(for: report)
                report = try InstallReportWriter.write(report, to: folder)
                Task { @MainActor in self.report = report; self.folder = folder; self.phase = .done }
            } catch {
                Task { @MainActor in self.phase = .failed("\(error)") }
            }
        }
    }
}

struct InstallView: View {
    @StateObject var model: InstallModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install & Monitor").font(.title2.weight(.semibold))
                Text((model.path as NSString).lastPathComponent).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            ScrollView { content.padding(16).frame(maxWidth: .infinity, alignment: .leading) }
            Divider()
            footer.padding(12)
        }
        .frame(width: 780, height: 600)
        .onAppear { model.inspect() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .inspecting:
            HStack { ProgressView().controlSize(.small); Text("Checking the signature, Gatekeeper, and contents…") }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(Theme.err).textSelection(.enabled)
        case .ready, .installing:
            VStack(alignment: .leading, spacing: 14) {
                if let p = model.preflight { PreflightCard(preflight: p) }
                if model.phase == .installing {
                    HStack { ProgressView().controlSize(.small); Text(model.status) }
                    Text("Recording every change. If Installer opened, finish the install there; this window updates when it quits.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(installNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        case .done:
            if let r = model.report { ReportSummary(report: r) }
        }
    }

    private var installNote: String {
        guard let p = model.preflight else { return "" }
        let target = p.kind == .pkg || !p.nested.isEmpty
            ? "Installer opens so you can authenticate; AppScope records from before it starts until a few seconds after it quits."
            : "The app is copied to /Applications (an older copy goes to the Trash)."
        return target + " Then you get a report of everything that changed, and a configuration profile for each installed app."
    }

    private var footer: some View {
        HStack {
            if model.phase == .done, let folder = model.folder {
                Button("Show Folder") { NSWorkspace.shared.open(folder) }
                    .tip("Open the report folder: report.html, files-changed.txt, install.log, scripts, and per-app .mobileconfig files")
                Button("Open Report") { NSWorkspace.shared.open(folder.appendingPathComponent("report.html")) }
                    .tip("Open report.html in your browser, to read or share")
            }
            Spacer()
            Button(model.phase == .done ? "Done" : "Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.phase == .installing)
            if model.phase == .ready {
                Button("Install") { model.install() }
                    .keyboardShortcut(.defaultAction)
                    .tip("Take a before snapshot, start recording file changes, install, then take an after snapshot and write the report")
            }
        }
    }
}

struct PreflightCard: View {
    let preflight: PackagePreflight

    var body: some View {
        let p = preflight
        VStack(alignment: .leading, spacing: 6) {
            Text("Before installing").font(.headline)
            KV(key: "Kind", value: "\(p.kind.rawValue), \(Format.bytes(p.sizeBytes))")
            if let t = p.title { KV(key: "Title", value: t) }
            KV(key: "Signature", value: p.signature.status + (p.signature.teamID.map { " · team \($0)" } ?? ""),
               color: p.signature.trusted || p.kind == .dmg ? .primary : Theme.err)
            if let n = p.signature.notarized { KV(key: "Notarized", value: n ? "yes" : "no", color: n ? .primary : Theme.err) }
            if let g = p.gatekeeper { KV(key: "Gatekeeper", value: g, color: p.gatekeeperAccepted == false ? Theme.err : .primary) }
            ForEach(Array((p.components + p.nested.flatMap(\.components)).enumerated()), id: \.offset) { _, c in
                KV(key: "Component", value: "\(c.identifier) \(c.version ?? ""): \(c.fileCount) files to \(c.installLocation)\(c.auth == "root" ? " as root" : "")"
                   + (c.scripts.isEmpty ? "" : " · scripts: " + c.scripts.map(\.name).joined(separator: ", ")))
            }
            ForEach(p.appSignatures, id: \.path) { a in
                KV(key: (a.path as NSString).lastPathComponent, value: "\(a.signer)\(a.teamID.map { " · \($0)" } ?? "")\(a.notarized == true ? " · notarized" : "")")
            }
            ForEach(p.warnings + p.nested.flatMap(\.warnings), id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ReportSummary: View {
    let report: InstallReport

    var body: some View {
        let r = report, c = report.changes
        VStack(alignment: .leading, spacing: 8) {
            Label(r.succeeded ? "Installed in \(Format.duration(r.duration))" : "The install didn't complete",
                  systemImage: r.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.headline).foregroundStyle(r.succeeded ? Theme.ok : Theme.err)
            ForEach(r.relocations, id: \.actual) { m in
                Label("Relocated: \((m.intended as NSString).lastPathComponent) went to \(m.actual.abbreviatingHome), not \(m.intended), because another copy with the same bundle ID was there.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
            KV(key: "Packages", value: (c.receiptsAdded.map(\.id) + c.receiptsUpdated.map { "\($0.after.id) (updated)" }).joined(separator: ", ").nonEmpty ?? "none")
            KV(key: "Apps", value: r.apps.map { "\($0.name) \($0.version ?? "") (\($0.change))" }.joined(separator: ", ").nonEmpty ?? "none")
            KV(key: "launchd jobs", value: c.launchdAdded.compactMap(\.label).joined(separator: ", ").nonEmpty ?? "none")
            KV(key: "Helpers & tools", value: c.filesAdded.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ").nonEmpty ?? "none")
            if !c.systemExtensionsAdded.isEmpty { KV(key: "System extensions", value: c.systemExtensionsAdded.joined(separator: ", ")) }
            KV(key: "Files", value: r.filesRecorded ? "\(r.fileCount) from this install · \(r.otherFileCount) by other apps meanwhile" : "not recorded")
            ForEach(r.apps, id: \.path) { a in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(a.name): configuration exported").font(.system(size: 12, weight: .semibold))
                    ForEach(a.deploySummary, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.top, 6)
            }
            if !r.notes.isEmpty { ForEach(r.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) } }
        }
    }
}

/// Watch for Installs, owned by AppState: reports land in the captures folder and show as toasts.
@MainActor
final class InstallWatchController: ObservableObject {
    @Published private(set) var watching = false {
        didSet { QuitGuard.set("Watch for Installs is on; quitting stops it.", active: watching) }
    }
    @Published private(set) var lastEvent = ""
    private var watcher: InstallWatcher?
    var onReport: ((InstallReport, URL) -> Void)?

    func toggle() { watching ? stop() : start() }

    func start() {
        let w = InstallWatcher()
        w.onEvent = { msg in Task { @MainActor in self.lastEvent = msg } }
        w.onReport = { report in
            guard let folder = try? InstallReportWriter.defaultFolder(for: report),
                  let written = try? InstallReportWriter.write(report, to: folder) else { return }
            Task { @MainActor in self.onReport?(written, folder) }
        }
        w.start()
        watcher = w
        watching = true
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        watching = false
        lastEvent = ""
    }
}
