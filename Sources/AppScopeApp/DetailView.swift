import AppScopeKit
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case overview = "Overview", output = "Output", dependencies = "Dependencies"
    case files = "Logs & Files", network = "Network", health = "Health", processes = "Processes"
    var id: String { rawValue }

    var tip: String {
        switch self {
        case .overview: return "Identity, how it was installed, its code signature, and live resource use"
        case .output: return "Live logs, merged: unified log, stdout/stderr, log files, and crash reports. Copy, export, or save them."
        case .dependencies: return "Libraries and frameworks it links to. A missing one stops the app from launching."
        case .files: return "Where its logs, settings, data, launchd job, and crash reports are on disk"
        case .network: return "Ports it listens on and connections it has open"
        case .health: return "Pass/warn/fail checks: built-in ones (signature, notarization, libraries, launchd, crashes) plus this app's check profile (version, ports, team ID…)"
        case .processes: return "Every process this app runs, how they connect, and what each one does. Shows which one is the app itself."
        }
    }
}

struct DetailView: View {
    @ObservedObject var model: DetailModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var brand: BrandStore
    /// Diagnostics: `-AppScopeTab output` opens on that tab.
    @State private var tab: DetailTab = DetailTab.allCases.first {
        $0.rawValue.lowercased().hasPrefix(UserDefaults.standard.string(forKey: "AppScopeTab")?.lowercased() ?? "~")
    } ?? .overview

    var body: some View {
        let _ = RenderLog.hit("Detail")
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 16)
            tabBar.padding(.horizontal, 20).padding(.top, 12)
            Divider()
            Group {
                switch tab {
                case .overview: OverviewPane(model: model)
                case .output: OutputPane(model: model, logs: model.logs)
                case .dependencies: DependenciesPane(model: model)
                case .files: FilesPane(model: model)
                case .network: NetworkPane(model: model)
                case .health: HealthPane(model: model)
                case .processes: AppProcessesPane(pid: model.pid)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var header: some View {
        let s = model.base
        return HStack(alignment: .center, spacing: 14) {
            Image(nsImage: Icons.icon(for: s)).resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.profile?.bundle?.name ?? s.name).font(.system(size: 18, weight: .semibold))
                    if model.exited { Badge(text: "Exited", color: Theme.err) }
                }
                Text("PID \(s.pid) · \(s.user) · \(s.executablePath ?? "path not visible")")
                    .tip(s.executablePath ?? "The executable path isn't visible for this process")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 12)
            badges
        }
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 6) {
            if let p = model.profile {
                switch p.signature.signer {
                case .developerID: Badge(text: p.signature.isNotarized == true ? "Notarized" : "Not notarized",
                                         color: p.signature.isNotarized == true ? Theme.ok : Theme.err)
                    .tip(p.signature.isNotarized == true
                         ? "Signed with a Developer ID (\(p.signature.teamID ?? "?")) and notarized by Apple"
                         : "Signed with a Developer ID but not notarized: Gatekeeper may block it on other Macs")
                case .apple: Badge(text: "Apple", color: Theme.ok).tip("Signed by Apple as part of macOS")
                case .appStore: Badge(text: "App Store", color: Theme.ok).tip("Signed by the Mac App Store")
                case .unsigned: Badge(text: "Unsigned", color: Theme.err).tip("Not code signed: macOS can't verify where it came from")
                default: Badge(text: p.signature.signer.rawValue).tip("Code signature: \(p.signature.authorities.first ?? p.signature.signer.rawValue)")
                }
                Badge(text: model.base.isTranslated ? "x86_64 (Rosetta)" : (p.dependencies?.slice ?? "arm64"),
                      color: model.base.isTranslated ? Theme.warn : .secondary)
                    .tip(model.base.isTranslated ? "Intel code running under Rosetta translation; a native Apple silicon build would run faster"
                                                    : "Running natively as \(p.dependencies?.slice ?? "arm64")")
                let fails = model.allChecks.filter { $0.status == .fail }.count
                let warns = model.allChecks.filter { $0.status == .warn }.count
                Badge(text: fails > 0 ? "\(fails) failing" : warns > 0 ? "\(warns) warning\(warns == 1 ? "" : "s")" : "All checks pass",
                      color: fails > 0 ? Theme.err : warns > 0 ? Theme.warn : Theme.ok)
                    .onTapGesture { tab = .health }
                    .tip(model.profileReports.isEmpty ? "Built-in health checks. Click for details."
                         : "Built-in checks plus the check profile\(model.profileReports.count == 1 ? "" : "s") \(model.profileReports.map { "“\($0.profile)”" }.joined(separator: ", ")). Click for details.")
            } else if let error = model.profileError {
                Badge(text: error, color: Theme.err)
            } else {
                ProgressView().controlSize(.small)
                Text("Profiling…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(DetailTab.allCases) { t in
                Button { tab = t } label: {
                    Text(t.rawValue)
                        .foregroundStyle(tab == t ? Color.primary : Color.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .overlay(alignment: .bottom) {
                            (tab == t ? brand.accent : Color.clear).frame(height: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(t.tip)
            }
        }
    }
}
