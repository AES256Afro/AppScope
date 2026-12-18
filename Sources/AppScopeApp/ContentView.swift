import AppKit
import AppScopeKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var brand: BrandStore
    @EnvironmentObject var watch: InstallWatchController

    var body: some View {
        let _ = RenderLog.hit("Window")
        VStack(spacing: 0) {
            BrandBar()
            NavigationSplitView {
                ProcessListView(list: state.list)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 380, max: 520)
            } detail: {
                if let detail = state.detail {
                    DetailView(model: detail).id(detail.pid)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "sidebar.left").font(.system(size: 32)).foregroundStyle(.secondary)
                        Text("Select a process").font(.title3)
                        Text("Or capture whatever app you're using: Snapshot Frontmost App (⇧⌘S).")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            BrandFooter(status: footerStatus)
        }
        .searchable(text: $state.filter, placement: .toolbar, prompt: "Filter processes (name, PID, bundle ID)")
        .toolbar {
            // One item each: hover descriptions are more reliable on individual toolbar items.
            ToolbarItem {
                Toggle(isOn: $state.onlyMine) { Label("My Processes", systemImage: state.onlyMine ? "person.fill" : "person") }
                    .tip(state.onlyMine ? "Showing only your processes. Click to show everyone's (system and other users too). ⌥⌘M"
                                        : "My Processes: show only processes you own, hiding system and other users' processes. ⌥⌘M")
            }
            ToolbarItem {
                Toggle(isOn: $state.groupByApp) { Label("Group by App", systemImage: state.groupByApp ? "square.stack.3d.up.fill" : "square.stack.3d.up") }
                    .tip(state.groupByApp ? "Grouped by app: each app is one row (the seal marks the app itself), its helpers under it with what each one does. Click for one row per process. ⌥⌘G"
                                          : "Group by App: one row per app with its helpers under it, labelled by role (renderer, GPU, network, XPC service…), and the app's totals. ⌥⌘G")
            }
            ToolbarItem {
                SortMenu()
            }
            ToolbarItem {
                Toggle(isOn: $state.keepRowsInPlace) { Label("Keep Rows in Place", systemImage: state.keepRowsInPlace ? "pin.fill" : "pin") }
                    .tip(state.keepRowsInPlace ? "Rows are held in place while CPU and memory keep updating; new processes appear at the bottom. Click to sort again. ⌥⌘L"
                                               : "Keep Rows in Place: stop rows moving while you read the list. CPU and memory still update. ⌥⌘L")
            }
            ToolbarItem {
                Button { state.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .tip("Refresh the process list now. It also refreshes every 2 seconds. ⌘R")
            }
            ToolbarItem {
                Button { state.chooseInstaller() } label: { Label("Install & Monitor", systemImage: "shippingbox") }
                    .tip("Install & Monitor: pick a .pkg, .dmg, .zip, or app. AppScope checks it, installs it while recording every change, and writes a report with configuration profiles for what it installed. ⌥⌘I")
            }
            ToolbarItem {
                Toggle(isOn: Binding(get: { watch.watching }, set: { _ in watch.toggle() })) {
                    Label("Watch for Installs", systemImage: watch.watching ? "eye.fill" : "eye")
                }
                .tip(watch.watching ? "Watching for installs (Self Service, MDM, drag-installs, updates). A report is written when each one finishes. Click to stop. ⌥⌘W"
                                    : "Watch for Installs: notice installs AppScope didn't start and write the same before/after report. ⌥⌘W")
            }
            ToolbarItem {
                Button { state.showingAllChecks = true } label: { Label("Run All Checks", systemImage: "checklist") }
                    .tip("Run All Checks: check every app that has a check profile (version, signing, ports, launchd…), the same as `appscope check`. ⇧⌘K")
            }
            ToolbarItem {
                Button { state.snapshotFrontmost() } label: { Label("Snapshot Frontmost App", systemImage: "camera.viewfinder") }
                    .tip("Snapshot Frontmost App: starts a 3-second countdown; switch to the app you want and it's captured to the captures folder. ⇧⌘S")
                    .disabled(state.busy != nil)
            }
            ToolbarItem {
                Button { state.snapshotSelected() } label: { Label("Snapshot", systemImage: "camera") }
                    .tip("Snapshot: save the selected process's profile, logs, raw log files, and crash reports to the captures folder, with a .zip. ⌘S")
                    .disabled(state.detail == nil || state.busy != nil)
            }
        }
        .overlay(alignment: .bottom) {
            if let busy = state.busy {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text(busy) }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 36)
            } else if let toast = state.toast {
                ToastView(toast: toast) { state.toast = nil }
            }
        }
        .sheet(isPresented: $state.showingAllChecks) { AllChecksView().environmentObject(state) }
        .sheet(item: $state.installRequest) { req in InstallView(model: InstallModel(path: req.path)) }
        .onAppear {
            openSheetIfAsked()
            watch.onReport = { [weak state] report, folder in
                state?.show("Install recorded: \(report.title) (\(report.changes.count) changes).", actionTitle: "Open Report") {
                    NSWorkspace.shared.open(folder.appendingPathComponent("report.html"))
                }
            }
        }
        .sheet(isPresented: $state.showingDeploy) {
            if let profile = state.detail?.profile { DeployView(profile: profile).environmentObject(state) }
        }
        .animation(.easeOut(duration: 0.15), value: state.toast)
        .animation(.easeOut(duration: 0.15), value: state.busy)
        .navigationTitle("Process Inspector")
        // The brand color across the whole title bar, joining the brand bar below it.
        .toolbarBackground(brand.primary, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .toolbarColorScheme(brand.primaryIsDark ? .dark : .light, for: .windowToolbar)
        // The brand bar shows the name; macOS doesn't recolor the title text for a colored
        // title bar in light mode, so hide it (it stays in the Window menu and Mission Control).
        .hidingWindowTitle()
        .frame(minWidth: 1000, minHeight: 620)
    }

    /// Diagnostics (and screenshots): `-AppScopeSheet deploy|checks|settings|install:<path>`
    /// opens that sheet once the selected process's profile is ready.
    private func openSheetIfAsked() {
        guard let sheet = UserDefaults.standard.string(forKey: "AppScopeSheet"), !sheet.isEmpty else { return }
        func attempt(_ tries: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if sheet == "deploy", state.detail?.profile == nil, tries > 0 { attempt(tries - 1); return }
                switch sheet {
                case "deploy": state.showingDeploy = true
                case "checks": state.showingAllChecks = true
                case "settings":
                    NSApp.activate(ignoringOtherApps: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        // The app menu's "Settings…" (⌘,) item, whatever action macOS gives it.
                        if let appMenu = NSApp.mainMenu?.items.first?.submenu,
                           let i = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                            appMenu.performActionForItem(at: i)
                        }
                    }
                case let s where s.hasPrefix("install:"): state.installRequest = InstallRequest(path: String(s.dropFirst(8)))
                default: break
                }
            }
        }
        attempt(40)
    }

    private var footerStatus: String {
        let root = CaptureRoot.resolve()
        return "Captures: \(root.url.path.abbreviatingHome)"
    }
}

struct ProcessListView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var list: ProcessListModel

    private func rowTip(_ row: ProcessRow) -> String {
        let s = row.snapshot
        var parts = [s.executablePath ?? s.name, "PID \(s.pid) · \(s.user)"]
        if s.isRestricted { parts.append("CPU and memory need the privileged helper (Settings › General)") }
        if s.isTranslated { parts.append("Intel code running under Rosetta") }
        switch state.health[s.pid] {
        case .fail?: parts.append("Health: a check is failing (see the Health tab)")
        case .warn?: parts.append("Health: a check has a warning (see the Health tab)")
        case .pass?, .info?: parts.append("Health: all checks pass")
        case nil: break
        }
        return parts.joined(separator: "\n")
    }

    private func cell(_ row: ProcessRow, members: Int = 0) -> some View {
        var tip = rowTip(row)
        if let r = row.role { tip = "\(r.rawValue): \(r.meaning)\n" + tip }
        if row.isAppRoot { tip = "The app itself, with \(members) more processes: Export Configuration works on this one.\n" + tip }
        // Equatable on what it shows, so a CPU or memory change in the same row
        // doesn't redraw the name and dismiss its tooltip.
        return ProcessNameCell(snapshot: row.snapshot, health: state.health[row.pid], tip: tip,
                               role: row.role, isAppRoot: row.isAppRoot, members: members).equatable()
    }

    private var rowSort: Binding<[KeyPathComparator<ProcessRow>]> {
        state.tableSort([.name: \ProcessRow.name, .pid: \ProcessRow.pid, .cpu: \ProcessRow.cpu, .memory: \ProcessRow.memory]) { key, order in
            switch key {
            case .name: return KeyPathComparator(\ProcessRow.name, order: order)
            case .pid: return KeyPathComparator(\ProcessRow.pid, order: order)
            case .cpu: return KeyPathComparator(\ProcessRow.cpu, order: order)
            case .memory: return KeyPathComparator(\ProcessRow.memory, order: order)
            }
        }
    }

    private var groupSort: Binding<[KeyPathComparator<GroupRow>]> {
        state.tableSort([.name: \GroupRow.name, .pid: \GroupRow.pid, .cpu: \GroupRow.cpu, .memory: \GroupRow.memory]) { key, order in
            switch key {
            case .name: return KeyPathComparator(\GroupRow.name, order: order)
            case .pid: return KeyPathComparator(\GroupRow.pid, order: order)
            case .cpu: return KeyPathComparator(\GroupRow.cpu, order: order)
            case .memory: return KeyPathComparator(\GroupRow.memory, order: order)
            }
        }
    }

    var body: some View {
        let _ = RenderLog.hit("ProcessList")
        VStack(spacing: 0) {
            Group { if state.groupByApp { groupedTable } else { flatTable } }
                .onHover { inside in if state.pointerInList != inside { state.pointerInList = inside } }
            Divider()
            HStack(spacing: 6) {
                if state.groupByApp {
                    Text("\(list.groups.filter { !$0.isMember }.count) apps and programs · \(list.rows.count) of \(list.totalCount) processes")
                } else {
                    Text("\(list.rows.count) of \(list.totalCount) processes")
                }
                if list.restrictedCount > 0 {
                    Text("· \(list.restrictedCount) need the privileged helper for CPU/memory")
                        .tip("macOS shows CPU, memory, and open files for other users' and system processes only to root. Their paths are still shown.")
                    Button("Turn On…") { openAppSettings() }
                        .buttonStyle(.link)
                        .tip("Settings › General › Privileged helper")
                }
                Spacer()
                SortStatus()
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private var groupedTable: some View {
        Table(list.groups, selection: $state.selection, sortOrder: groupSort) {
            TableColumn("App / process", value: \.name) { g in
                HStack(spacing: 2) {
                    if g.isMember {
                        Text(g.isLastMember ? "└" : "├").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary).frame(width: 14, alignment: .trailing)
                    } else if g.memberCount > 0 {
                        Button { state.toggleExpanded(g.groupKey) } label: {
                            Image(systemName: g.isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold)).frame(width: 12)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .tip(g.isExpanded ? "Hide this app's processes" : "Show the \(g.memberCount) processes that belong to this app and what each one does")
                    } else {
                        Color.clear.frame(width: 12)
                    }
                    cell(g.row, members: g.memberCount)
                }
            }
            TableColumn("PID", value: \.pid) { g in
                Text(g.id > 0 ? String(g.id) : "").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            .width(44)
            TableColumn("CPU %", value: \.cpu) { g in
                Text(Format.percent(g.row.snapshot.cpuPercent)).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(46)
            TableColumn("Mem", value: \.memory) { g in
                Text(g.row.memoryText).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(48)
        }
        .background(FixedRowHeight(rowCount: list.groups.count))
    }

    private var flatTable: some View {
            Table(list.rows, selection: $state.selection, sortOrder: rowSort) {
                TableColumn("Process", value: \.name) { row in cell(row) }
                TableColumn("PID", value: \.pid) { row in
                    Text(String(row.pid)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
                .width(52)
                TableColumn("CPU %", value: \.cpu) { row in
                    Text(Format.percent(row.snapshot.cpuPercent)).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(60)
                TableColumn("Mem", value: \.memory) { row in
                    Text(row.memoryText).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(54)
            }
            .background(FixedRowHeight(rowCount: list.rows.count))
    }
}

struct ProcessNameCell: View, Equatable {
    let snapshot: ProcessSnapshot
    let health: CheckResult.Status?
    let tip: String
    var role: Role?
    var isAppRoot = false
    /// Helpers under this row when the list is grouped by app.
    var members = 0

    static func == (a: Self, b: Self) -> Bool {
        a.tip == b.tip && a.health == b.health && a.snapshot.name == b.snapshot.name
            && a.snapshot.isTranslated == b.snapshot.isTranslated && a.snapshot.bundle?.path == b.snapshot.bundle?.path
            && a.role == b.role && a.isAppRoot == b.isAppRoot && a.members == b.members
    }

    var body: some View {
        HStack(spacing: 7) {
            StatusDot(status: health)
            Image(nsImage: Icons.icon(for: snapshot)).resizable().frame(width: 16, height: 16)
            // The name wins the narrow sidebar's width; the role tag gives way first.
            if let role, role != .child, role != .instance {
                // Helpers of one app share a name ("Claude Helper"); the role is what tells them apart.
                Text(role.rawValue).lineLimit(1).layoutPriority(1)
                Text(snapshot.name).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(snapshot.name).lineLimit(1).fontWeight(isAppRoot ? .semibold : .regular).layoutPriority(1)
                if let role { Text(role.rawValue).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
            }
            if isAppRoot {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 11)).foregroundStyle(Color.accentColor)
                    .fixedSize()
            }
            if snapshot.isTranslated { Text("Rosetta").font(.system(size: 9)).foregroundStyle(.secondary) }
        }
        // Only visible rows exist (the table reuses them), so a hover view per row is cheap.
        .tip(tip)
    }
}

/// SwiftUI's Table turns on `usesAutomaticRowHeights`, so every update (one every 2 s here)
/// re-measured each visible row with Auto Layout: most of the app's idle CPU. These rows are
/// all one line, so keep the height SwiftUI measured for the first row and stop measuring.
private struct FixedRowHeight: NSViewRepresentable {
    /// Only so SwiftUI calls `updateNSView` once rows arrive (and if it resets the table).
    let rowCount: Int

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ v: Marker, context: Context) {
        DispatchQueue.main.async { [weak v] in v?.apply() }
    }

    final class Marker: NSView {
        private weak var table: NSTableView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            if table == nil { table = nearestTable() }
            guard let table, table.usesAutomaticRowHeights, table.numberOfRows > 0 else { return }
            let height = table.rect(ofRow: 0).height - table.intercellSpacing.height
            guard height > 0 else { return }
            table.usesAutomaticRowHeights = false
            table.rowHeight = height
        }

        /// The table beside this view: the first one under the closest ancestor that has one
        /// (the detail pane's tables are in another split-view column).
        private func nearestTable() -> NSTableView? {
            var ancestor = superview
            while let a = ancestor {
                if let t = Self.firstTable(in: a) { return t }
                ancestor = a.superview
            }
            return nil
        }

        private static func firstTable(in view: NSView) -> NSTableView? {
            if let t = view as? NSTableView { return t }
            for sub in view.subviews { if let t = firstTable(in: sub) { return t } }
            return nil
        }
    }
}

/// Sort choices, shared by the toolbar and the View menu. A second pick of the current
/// sort flips its direction, like a column header.
struct SortMenuItems: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ForEach(ListSort.allCases) { key in
            Toggle(key.rawValue, isOn: Binding(get: { state.listSort == key }, set: { _ in state.sort(by: key) }))
                .keyboardShortcut(KeyEquivalent(key.shortcut), modifiers: [.command, .option])
        }
        Divider()
        Toggle("Ascending", isOn: Binding(get: { state.sortAscending }, set: { state.sort(by: state.listSort, ascending: $0) }))
        Divider()
        Toggle("Keep Rows in Place", isOn: $state.keepRowsInPlace).keyboardShortcut("l", modifiers: [.command, .option])
        Toggle("Hold Rows While the Pointer Is Over the List", isOn: $state.holdWhilePointing)
    }
}

struct SortMenu: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Menu { SortMenuItems() } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
            .tip("Sort by name, PID, CPU or memory (⌥⌘1 to ⌥⌘4; again to flip). Column headers sort too. Name and PID orders don't move as values change.")
    }
}

/// "Name ↑" in the list's footer, plus why rows aren't moving when they're held.
struct SortStatus: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 4) {
            if state.keepRowsInPlace {
                Button { state.keepRowsInPlace = false } label: { Label("Held", systemImage: "pin.fill") }
                    .buttonStyle(.link)
                    .tip("Rows are held in place. Click to sort them again.")
            } else if state.holdWhilePointing && state.pointerInList && (state.listSort == .cpu || state.listSort == .memory) {
                Image(systemName: "hand.point.up.left").tip("Rows hold still while the pointer is over the list, so they don't move under a click")
            }
            Text("\(state.listSort.rawValue) \(state.sortAscending ? "↑" : "↓")").monospacedDigit()
        }
        .lineLimit(1).fixedSize()
    }
}
