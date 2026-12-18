import AppKit
import AppScopeKit
import SwiftUI

/// Runs every check profile in the checks folder, like `appscope check`.
@MainActor
final class AllChecksModel: ObservableObject {
    @Published private(set) var reports: [CheckReport] = []
    @Published private(set) var running = false
    @Published private(set) var folder = CheckFolder.resolve()
    @Published private(set) var finishedAt: Date?

    func run() {
        guard !running else { return }
        running = true
        let folder = CheckFolder.resolve()
        self.folder = folder
        DispatchQueue.global(qos: .userInitiated).async {
            let (profiles, errors) = folder.load()
            let processes = ProcessSampler.snapshot(interval: 0)
            let reports = errors.map(CheckReport.failedToLoad) + profiles.map { CheckRunner.run($0, processes: processes) }
            Task { @MainActor in
                self.reports = reports
                self.running = false
                self.finishedAt = Date()
            }
        }
    }

    var exitStatus: Int32 { CheckRunner.exitStatus(reports) }
}

struct AllChecksView: View {
    @StateObject private var model = AllChecksModel()
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(16)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer.padding(12)
        }
        .frame(width: 760, height: 560)
        .onAppear { model.run() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("All Checks").font(.title2.weight(.semibold))
                Text("Every check profile in \(model.folder.url.path.abbreviatingHome), the same as `appscope check`.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !model.reports.isEmpty, !model.running {
                let status = model.exitStatus
                Badge(text: status == 0 ? "Passing (exit 0)" : status == 1 ? "Failing (exit 1)" : "Profile errors (exit 2)",
                      color: status == 0 ? Theme.ok : Theme.err)
                    .tip("What `appscope check` would return here: 0 all passed, 1 a check failed, 2 a profile couldn't be read")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.running && model.reports.isEmpty {
            VStack(spacing: 8) { ProgressView(); Text("Checking…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.reports.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checklist").font(.system(size: 30)).foregroundStyle(.secondary)
                Text("No check profiles yet").font(.title3)
                Text("Select a working app, open its Health tab, and click Create Profile from This Process.\nOr run `appscope check --init <app> --write`.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.reports) { r in row(r) }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
    }

    private func row(_ r: CheckReport) -> some View {
        let isOpen = expanded.contains(r.id) || (r.status == .fail && !expanded.contains("closed:" + r.id))
        let fails = r.results.filter { $0.status == .fail }.count
        let warns = r.results.filter { $0.status == .warn }.count
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { expanded.remove(r.id); expanded.insert("closed:" + r.id) }
                else { expanded.insert(r.id); expanded.remove("closed:" + r.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 12)
                    StatusDot(status: r.status)
                    Text(r.profile).font(.system(size: 13, weight: .semibold))
                    if let file = r.file { Text((file as NSString).lastPathComponent).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
                    Spacer()
                    Text(r.error != nil ? "can't read profile"
                         : r.pid.map { "PID \($0)" } ?? (r.path == nil ? "not found" : "not running"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(r.error != nil ? "error" : fails > 0 ? "\(fails) failed" : warns > 0 ? "\(warns) warning\(warns == 1 ? "" : "s")" : "passed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(r.error != nil || fails > 0 ? Theme.err : warns > 0 ? Theme.warn : Theme.ok)
                        .frame(width: 80, alignment: .trailing)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip(r.path.map { "\($0.abbreviatingHome). Click to \(isOpen ? "hide" : "show") its checks." } ?? "Click to \(isOpen ? "hide" : "show") details.")

            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if let error = r.error {
                        Text(error).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.err).textSelection(.enabled).padding(.vertical, 6)
                    }
                    CheckRows(results: r.results)
                    if let file = r.file {
                        HStack {
                            Spacer()
                            Button("Edit Profile") { Actions.openProfile(file) }.controlSize(.small)
                                .tip("Open \((file as NSString).lastPathComponent) in your text editor; click Run Again when you've saved it")
                        }
                        .padding(.vertical, 6)
                    }
                }
                .padding(.leading, 34)
            }
            Divider()
        }
    }

    private var footer: some View {
        HStack {
            Button("Show Checks Folder") {
                try? FileManager.default.createDirectory(at: model.folder.url, withIntermediateDirectories: true)
                NSWorkspace.shared.open(model.folder.url)
            }
            .tip("Open \(model.folder.url.path.abbreviatingHome): every .yaml file there is a check profile")
            Button("Export Report…") { Actions.exportCheckReports(model.reports, state: state) }
                .disabled(model.reports.isEmpty)
                .tip("Save these results as JUnit XML (for CI dashboards), JSON, or text")
            if model.running { ProgressView().controlSize(.small).padding(.leading, 6) }
            Spacer()
            if let at = model.finishedAt {
                Text("Checked \(at.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
            }
            Button("Run Again") { model.run() }.disabled(model.running)
                .tip("Re-read the profiles and check every app again")
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}
