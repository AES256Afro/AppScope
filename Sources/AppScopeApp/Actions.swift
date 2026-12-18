import AppKit
import AppScopeKit
import UniformTypeIdentifiers

enum Actions {
    static func reveal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    static func open(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }

    /// Opens a check profile in the editor the user has for .yaml files, else TextEdit.
    static func openProfile(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let editor = NSWorkspace.shared.urlForApplication(toOpen: url)
            ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Save panel for check reports: .xml (JUnit), .json, or .txt.
    @MainActor
    static func exportCheckReports(_ reports: [CheckReport], state: AppState) {
        let panel = NSSavePanel()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = f.string(from: Date())
        panel.nameFieldStringValue = "appscope-checks-\(stamp).xml"
        panel.allowedContentTypes = [.xml, .json, .plainText]
        panel.allowsOtherFileTypes = true
        panel.message = "Export as .xml (JUnit, for CI dashboards), .json, or .txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data: Data
            switch url.pathExtension.lowercased() {
            case "json": data = try CheckReportFormat.json(reports)
            case "txt", "log": data = Data(CheckReportFormat.text(reports, style: Style(enabled: false)).utf8)
            default: data = Data(CheckReportFormat.junit(reports).utf8)
            }
            let handle = try EvidenceFolder.createForWriting(url)
            handle.write(data)
            try handle.close()
            state.show("Exported \(url.lastPathComponent).", actionTitle: "Show") { reveal(url.path) }
        } catch {
            state.show("Couldn't export: \(error.localizedDescription)", isError: true)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Save panel for log exports; the format follows the chosen extension.
    @MainActor
    static func exportLogs(_ events: [LogEvent], model: DetailModel, state: AppState) {
        let panel = NSSavePanel()
        let base = EvidenceFolder.safeName(model.snapshot.name) + "-\(model.pid)"
        panel.nameFieldStringValue = base + ".txt"
        panel.allowedContentTypes = [.plainText, .json, UTType(filenameExtension: "ndjson") ?? .data, .zip]
        panel.allowsOtherFileTypes = true
        panel.message = "Export as .txt, .log, .json, .ndjson, or .zip (format follows the extension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let format = ExportFormat(path: url.path) else {
            state.show("Use a .txt, .log, .json, .ndjson, or .zip file name.", isError: true); return
        }
        do {
            switch format {
            case .text: try LogExport.text(events, header: model.header).write(to: url)
            case .json: try LogExport.json(events).write(to: url)
            case .ndjson: try LogExport.ndjson(events).write(to: url)
            case .zip:
                // ditto can take a while on a big export: keep the window responsive.
                let (header, target, since, notes) = (model.header, model.target, model.since, model.logNotes)
                state.show("Exporting \(events.count) entries…")
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try LogExport.writeZip(events, header: header, target: target, since: since, notes: notes, to: url)
                        Task { @MainActor in
                            state.show("Exported \(events.count) entries to \(url.lastPathComponent)", actionTitle: "Show in Finder") { reveal(url.path) }
                        }
                    } catch {
                        Task { @MainActor in state.show("Export failed: \(error.localizedDescription)", isError: true) }
                    }
                }
                return
            }
            state.show("Exported \(events.count) entries to \(url.lastPathComponent)", actionTitle: "Show in Finder") { reveal(url.path) }
        } catch {
            state.show("Export failed: \(error.localizedDescription)", isError: true)
        }
    }

    @MainActor
    static func exportProfile(_ profile: InstallProfile, state: AppState) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = EvidenceFolder.safeName(profile.process?.name ?? "profile") + "-profile.txt"
        panel.allowedContentTypes = [.plainText, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if url.pathExtension.lowercased() == "json" {
                try LogExport.encoder(pretty: true).encode(profile).write(to: url)
            } else {
                let header = EvidenceContents.header(title: "Install profile · \(profile.executable)", since: nil, until: nil)
                let text = ProfileRenderer(profile: profile, style: Style(enabled: false), allDeps: true).render()
                try Data((header + "\n\n" + text + "\n").utf8).write(to: url)
            }
            state.show("Exported profile to \(url.lastPathComponent)", actionTitle: "Show in Finder") { reveal(url.path) }
        } catch {
            state.show("Export failed: \(error.localizedDescription)", isError: true)
        }
    }
}
