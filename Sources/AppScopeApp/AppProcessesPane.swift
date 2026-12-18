import AppScopeKit
import SwiftUI

/// How the processes of one app connect: the app's own process on top, its helpers by role
/// under it, then every process with what it does. Electron and Chromium apps run many
/// processes with the same name; this shows which one is the app and why the rest exist.
struct AppProcessesPane: View {
    let pid: Int32
    @EnvironmentObject var state: AppState
    @State private var roleFilter: Role?

    var body: some View {
        ScrollView {
            if let g = state.groupOf[pid] {
                VStack(alignment: .leading, spacing: 16) {
                    summary(g)
                    diagram(g)
                    members(g)
                }
                .padding(20)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This process runs on its own").font(.headline)
                    Text("No other running process belongs to the same app or was started by it from outside a bundle. Apps built on Electron or Chromium (Slack, Teams, Chrome, VS Code, Claude) show their renderer, GPU and network helpers here.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Group by App in the toolbar (⌥⌘G) puts each app's processes under one row in the list.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
        }
    }

    // MARK: Summary

    @ViewBuilder private func summary(_ g: AppGroup) -> some View {
        let isRoot = g.root?.pid == pid
        let mine = g.members.first { $0.process.pid == pid }
        Card(title: "\(g.name): \(g.all.count) processes") {
            VStack(alignment: .leading, spacing: 8) {
                if isRoot {
                    Label("This is the app itself. Export Configuration works on this process; its helpers share its settings and permissions.", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(Theme.ok)
                } else if let mine {
                    Label("This is a \(mine.role.rawValue.lowercased()) process of \(g.name). \(mine.role.meaning).", systemImage: "info.circle")
                    if let root = g.root {
                        HStack {
                            Text("Export Configuration works on the app's own process, \(root.name) (PID \(String(root.pid))).")
                                .foregroundStyle(.secondary)
                            Button("Select the App") { state.selection = root.pid }
                                .tip("Select \(root.name), the process Export Configuration and Health checks are meant for")
                        }
                    } else {
                        Text("The app's own process isn't running; these processes outlived it or were started without it.")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 14) {
                    KV(key: "CPU", value: g.cpuPercent.map { Format.percent($0) + "%" } ?? "-")
                    KV(key: "Memory", value: Format.bytes(g.memoryBytes))
                }
                Text(g.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .font(.system(size: 12))
        }
    }

    // MARK: Diagram

    private func diagram(_ g: AppGroup) -> some View {
        let roles = g.roleCounts
        return Card(title: "How they connect") {
            VStack(spacing: 0) {
                node(title: g.root?.name ?? g.name, subtitle: g.root.map { "PID \(String($0.pid)) · the app" } ?? "not running",
                     tip: "The app's own process (Contents/MacOS). macOS launches it; it starts the helpers below.",
                     highlighted: g.root?.pid == pid, prominent: true, action: g.root.map { r in { state.selection = r.pid } })
                Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 1, height: 14)
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(roles.enumerated()), id: \.element.role) { i, rc in
                        VStack(spacing: 0) {
                            connector(first: i == 0, last: i == roles.count - 1)
                            let procs = g.members.filter { $0.role == rc.role }.map(\.process)
                            let cpu = procs.compactMap(\.cpuPercent).reduce(0, +)
                            node(title: rc.role.rawValue,
                                 subtitle: "×\(rc.count)\n" + Format.percent(cpu) + "% · " + Format.bytes(procs.compactMap(\.memoryBytes).reduce(0, +)),
                                 tip: rc.role.meaning + "\nClick to list only these.",
                                 highlighted: procs.contains { $0.pid == pid } || roleFilter == rc.role,
                                 prominent: false,
                                 action: { roleFilter = roleFilter == rc.role ? nil : rc.role })
                                .padding(.horizontal, 4)
                        }
                        .frame(minWidth: 96, maxWidth: 170)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            Text("Lines show what belongs to what: helpers inside the app's bundle and processes it started from outside it (a shell, node). Click a box to list only that kind.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The org-chart joint above each role box: a horizontal bar across the row, cut at the
    /// outer halves of the first and last box, and a drop to the box.
    private func connector(first: Bool, last: Bool) -> some View {
        HStack(spacing: 0) {
            Rectangle().fill(first ? Color.clear : Color.secondary.opacity(0.5)).frame(height: 1)
            Rectangle().fill(last ? Color.clear : Color.secondary.opacity(0.5)).frame(height: 1)
        }
        .overlay(Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 1, height: 14), alignment: .top)
        .frame(height: 14, alignment: .top)
    }

    private func node(title: String, subtitle: String, tip: String, highlighted: Bool, prominent: Bool, action: (() -> Void)?) -> some View {
        let box = VStack(spacing: 2) {
            Text(title).font(.system(size: prominent ? 13 : 11, weight: .semibold)).lineLimit(2)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(minWidth: prominent ? 160 : 0)
        .background(RoundedRectangle(cornerRadius: 6).fill(prominent ? Color.accentColor.opacity(0.15) : Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(highlighted ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: highlighted ? 2 : 1))
        return Button { action?() } label: { box }
            .buttonStyle(.plain).disabled(action == nil)
            .tip(tip)
    }

    // MARK: Members

    private func members(_ g: AppGroup) -> some View {
        let shown = g.members.filter { roleFilter == nil || $0.role == roleFilter }
        return Card(title: roleFilter.map { "\($0.rawValue) processes" } ?? "Every process") {
            VStack(alignment: .leading, spacing: 4) {
                if roleFilter == nil, let r = g.root { row(r, role: nil, g: g) }
                ForEach(shown, id: \.process.pid) { m in row(m.process, role: m.role, g: g) }
                if roleFilter != nil {
                    Button("Show all") { roleFilter = nil }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func row(_ p: ProcessSnapshot, role: Role?, g: AppGroup) -> some View {
        let parent = p.ppid == g.root?.pid ? "started by the app" : (p.ppid <= 1 ? "started by launchd" : "started by PID \(p.ppid)")
        return Button { state.selection = p.pid } label: {
            HStack(spacing: 8) {
                Image(nsImage: Icons.icon(for: p)).resizable().frame(width: 14, height: 14)
                Text(p.name).lineLimit(1).fontWeight(role == nil ? .semibold : .regular)
                Text(role?.rawValue ?? "App").font(.system(size: 9)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)))
                if p.pid == pid { Text("viewing").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.accentColor) }
                Spacer()
                Text(String(p.pid)).frame(width: 50, alignment: .trailing)
                Text(Format.percent(p.cpuPercent)).frame(width: 44, alignment: .trailing)
                Text(Format.bytes(p.memoryBytes)).frame(width: 54, alignment: .trailing)
            }
            .font(.system(size: 11)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip("\(role.map { "\($0.rawValue): \($0.meaning)" } ?? "The app's own process") \n\(parent)\n\(p.executablePath ?? "")")
    }
}
