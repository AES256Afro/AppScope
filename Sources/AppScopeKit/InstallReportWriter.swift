import Foundation

/// Writes an install report folder:
///
///     report.html            the report to share (opens in any browser)
///     report.txt             the same as text
///     report.json            everything, machine-readable
///     files-changed.txt      every file the install created, changed, or removed
///     install.log            installer lines from /var/log/install.log
///     scripts/<component>/   the package's install scripts, for review
///     apps/<App>/            per installed app: .mobileconfig, .plist, deploy script, check profile
///     check-profiles/        one check profile per installed app (copy to your checks folder)
public enum InstallReportWriter {
    /// `<captures>/<title>/Install/<date_time>/`.
    public static func defaultFolder(for report: InstallReport) throws -> URL {
        let root = CaptureRoot.resolve().url.appendingPathComponent(EvidenceFolder.safeName(report.apps.first?.name ?? report.title))
        return try EvidenceFolder(app: "Install", root: root, date: report.startedAt).url
    }

    @discardableResult
    public static func write(_ input: InstallReport, to folder: URL, exportConfig: Bool = true) throws -> InstallReport {
        var report = input
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ rel: String, _ data: Data) throws {
            let url = folder.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let h = try EvidenceFolder.createForWriting(url)
            h.write(data)
            try h.close()
        }

        // Per-app deployment files and check profiles.
        if exportConfig {
            for i in report.apps.indices {
                let app = report.apps[i]
                guard let profile = try? Profiler.profile(path: app.path, options: .init(cpuInterval: 0, includeOpenFiles: false)) else { continue }
                let dir = "apps/" + EvidenceFolder.safeName(app.name)
                if let plan = try? DeployPlan.make(from: profile) {
                    _ = try? plan.write(to: folder.appendingPathComponent(dir), profile: profile)
                    report.apps[i].deployFolder = dir
                    report.apps[i].deploySummary = plan.summary()
                }
                try save("check-profiles/\(CheckFolder(url: folder, source: .flag).newFileURL(for: app.name).lastPathComponent)",
                         Data(CheckProfile.baseline(from: profile).utf8))
            }
        }

        for c in report.preflight.map(allComponents) ?? [] {
            for s in c.scripts { if let t = s.text { try save("scripts/\(EvidenceFolder.safeName(c.identifier))/\(s.name)", Data(t.utf8)) } }
        }
        try save("files-changed.txt", Data(filesText(report).utf8))
        if !report.installLog.isEmpty { try save("install.log", Data((report.installLog.joined(separator: "\n") + "\n").utf8)) }
        try save("report.txt", Data(text(report, style: Style(enabled: false)).utf8))
        try save("report.html", Data(html(report).utf8))
        try save("report.json", try LogExport.encoder(pretty: true).encode(report))
        return report
    }

    static func allComponents(_ p: PackagePreflight) -> [PackagePreflight.Component] { p.components + p.nested.flatMap(allComponents) }

    static func filesText(_ r: InstallReport) -> String {
        guard r.filesRecorded else { return "File changes weren't recorded.\n" }
        var out = "\(r.fileCount) file changes" + (r.fileCount > r.files.count ? " (first \(r.files.count) listed)" : "") + "\n\n"
        for (group, entries) in FileChangeRecorder.Entry.grouped(r.files) {
            out += "\(group)  (\(entries.count))\n"
            for e in entries { out += "  \(e.action.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(e.path)\n" }
            out += "\n"
        }
        if !r.otherFiles.isEmpty {
            out += "OTHER ACTIVITY DURING THE INSTALL (\(r.otherFiles.count)): other apps writing at the same time; usually unrelated.\n\n"
            for e in r.otherFiles { out += "  \(e.action.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(e.path)\n" }
        }
        return out
    }

    // MARK: Text

    public static func text(_ r: InstallReport, style s: Style) -> String {
        var out: [String] = []
        func h(_ t: String) { out.append(""); out.append(s.bold(t)) }
        let df = ISO8601DateFormatter()
        out.append(s.bold("Install report: \(r.title)"))
        out.append("\(r.succeeded ? s.ok + " Succeeded" : s.bad + " Failed")\(r.exitStatus.map { " (exit \($0))" } ?? "") · \(methodText(r.method)) · \(Format.duration(r.duration))")
        out.append(s.dim("\(r.host) · macOS \(r.macOS) · \(r.user) · \(df.string(from: r.startedAt)) · \(AppScope.productName) \(r.appscopeVersion)"))
        if let src = r.source { out.append(s.dim("Source: \(src.abbreviatingHome)")) }

        for m in r.relocations {
            out.append("")
            out.append(s.red("! Relocated: ") + "PackageKit installed \(m.intended) at \(m.actual.abbreviatingHome) instead,")
            out.append("  because another copy with the same bundle ID was there. Remove or rename that copy, then reinstall.")
        }

        if let p = r.preflight { preflightText(p, style: s, into: &out) }

        let c = r.changes
        h("What changed")
        if c.isEmpty && r.fileCount == 0 { out.append("  Nothing.") }
        func list(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out.append("  \(title) (\(items.count))")
            for i in items.prefix(40) { out.append("    " + i) }
            if items.count > 40 { out.append(s.dim("    … \(items.count - 40) more in report.json")) }
        }
        list("Packages installed", c.receiptsAdded.map { "\($0.id) \($0.version ?? "")" })
        list("Packages updated", c.receiptsUpdated.map { $0.before.version == $0.after.version
            ? "\($0.after.id) \($0.after.version ?? "") (reinstalled)" : "\($0.after.id) \($0.before.version ?? "?") → \($0.after.version ?? "?")" })
        list("Packages removed", c.receiptsRemoved.map(\.id))
        list("Apps added", c.appsAdded.map { "\($0.path)  \($0.version ?? "")" })
        list("Apps updated", c.appsUpdated.map { "\($0.after.path)  \($0.before.version ?? "?") → \($0.after.version ?? "?")" })
        list("Apps removed", c.appsRemoved.map(\.path))
        list("launchd jobs added", c.launchdAdded.map { "\($0.label ?? "?")  \($0.path)" + ($0.runAtLoad == true ? "  RunAtLoad" : "") + ($0.keepAlive == true ? "  KeepAlive" : "") })
        list("launchd jobs changed", c.launchdChanged.map { "\($0.after.label ?? "?")  \($0.after.path)" })
        list("launchd jobs removed", c.launchdRemoved.map { "\($0.label ?? "?")  \($0.path)" })
        list("Helpers, tools, and extensions added", c.filesAdded.map { "\($0.path)  (\($0.kind))" })
        list("Helpers, tools, and extensions changed", c.filesChanged.map { "\($0.after.path)  (\($0.after.kind))" })
        list("Helpers, tools, and extensions removed", c.filesRemoved.map(\.path))
        list("System extensions added", c.systemExtensionsAdded)
        list("Configuration profiles added", c.profilesAdded)
        list("launchd jobs now loaded", c.labelsLoaded)
        list("Preference files written", c.preferencesChanged.map(\.abbreviatingHome))
        if r.filesRecorded {
            out.append("  Files from this install: \(r.fileCount) created, changed, or removed (files-changed.txt)")
            for (group, entries) in FileChangeRecorder.Entry.grouped(r.files).sorted(by: { $0.entries.count > $1.entries.count }).prefix(12) {
                let created = entries.filter { $0.action == .created }.count, removed = entries.filter { $0.action == .removed }.count
                out.append("    \(group.abbreviatingHome)  " + s.dim("\(entries.count) (\(created) new, \(removed) removed)"))
            }
            if r.otherFileCount > 0 || !r.otherFiles.isEmpty {
                out.append(s.dim("  Other activity during the install: \(max(r.otherFileCount, r.otherFiles.count)) changes by other apps (files-changed.txt, end)"))
            }
        } else {
            out.append(s.dim("  Files: not recorded"))
        }

        for a in r.apps {
            h("\(a.name) \(a.version ?? "")  (\(a.change))")
            out.append("  \(a.path)  \(a.bundleID ?? "")")
            out.append("  Signed: \(a.signer)\(a.teamID.map { " · team \($0)" } ?? "") · \(a.notarized == true ? "notarized" : a.notarized == false ? s.red("not notarized") : "notarization n/a") · \(a.signatureValid ? "valid" : s.red("invalid signature"))")
            if !a.architectures.isEmpty {
                out.append("  Architectures: \(a.architectures.joined(separator: ", ")) · libraries: \(a.librariesLinked.map(String.init) ?? "?") linked" + (a.librariesMissing.isEmpty ? "" : s.red(", missing \(a.librariesMissing.joined(separator: ", "))")))
            } else {
                out.append(s.dim("  Main executable isn't a Mach-O binary (a script?)"))
            }
            if let l = a.launchdLabel { out.append("  launchd: \(l)") }
            let bad = a.checks.filter { $0.status == .fail || $0.status == .warn }
            out.append("  Checks: " + (bad.isEmpty ? s.green("all pass") : bad.map { "\($0.status == .fail ? s.red($0.title) : s.yellow($0.title)): \($0.detail)" }.joined(separator: "; ")))
            if let d = a.deployFolder {
                out.append("  Deploy: \(d)/  " + s.dim("(.mobileconfig for Jamf/Intune, .plist, deploy script, check profile)"))
                for line in a.deploySummary { out.append(s.dim("    " + line)) }
            }
        }

        if !r.installerOutput.isEmpty {
            h("Installer output")
            for l in r.installerOutput.suffix(30) { out.append("  " + l) }
        }
        if !r.notes.isEmpty { h("Notes"); for n in r.notes { out.append("  " + n) } }
        return out.joined(separator: "\n") + "\n"
    }

    public static func preflightText(_ p: PackagePreflight, style s: Style, into out: inout [String]) {
        out.append("")
        out.append(s.bold("Before installing: \((p.path as NSString).lastPathComponent)") + s.dim("  \(p.kind.rawValue), \(Format.bytes(p.sizeBytes))"))
        out.append("  Signature: \(p.signature.status)" + (p.signature.teamID.map { " · team \($0)" } ?? ""))
        if let first = p.signature.certificates.first { out.append(s.dim("    " + first)) }
        if let n = p.signature.notarized { out.append("  Notarized: \(n ? "yes" : s.red("no"))") }
        if let g = p.gatekeeper { out.append("  Gatekeeper: \(p.gatekeeperAccepted == false ? s.red(g) : g)") }
        if !p.architectures.isEmpty { out.append("  Architectures: \(p.architectures.joined(separator: ", "))") }
        if let os = p.minimumOS { out.append("  Requires macOS \(os) or later") }
        for c in p.components {
            out.append("  Component \(c.identifier) \(c.version ?? "")")
            out.append("    installs \(c.fileCount) files (\(c.installKBytes.map { Format.bytes(UInt64($0) * 1024) } ?? "?")) to \(c.installLocation)" + (c.auth == "root" ? " as root" : ""))
            if !c.topLevelItems.isEmpty { out.append(s.dim("    " + c.topLevelItems.prefix(8).joined(separator: ", "))) }
            if !c.scripts.isEmpty { out.append("    scripts: " + c.scripts.map { "\($0.name) (\(Format.bytes(UInt64($0.size))))" }.joined(separator: ", ")) }
        }
        if !p.contents.isEmpty { out.append("  Contains: " + p.contents.joined(separator: ", ")) }
        for a in p.appSignatures { out.append("  \((a.path as NSString).lastPathComponent): \(a.signer)\(a.teamID.map { " · \($0)" } ?? "")\(a.notarized == true ? " · notarized" : "")") }
        for n in p.nested { preflightText(n, style: s, into: &out) }
        for w in p.warnings { out.append("  " + s.warn + " " + w) }
    }

    static func methodText(_ m: InstallReport.Method) -> String {
        switch m {
        case .installer: return "installer -pkg (root)"
        case .gui: return "Installer.app"
        case .copy: return "copied to Applications"
        case .observed: return "observed (watch)"
        }
    }

    // MARK: HTML

    public static func html(_ r: InstallReport) -> String {
        func e(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let brand = Branding.current()
        let plain = text(r, style: Style(enabled: false))
        var sections = ""
        // Text report, split into headed sections.
        var current = ""
        for line in plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if !line.hasPrefix(" "), !line.isEmpty, !current.isEmpty || sections.isEmpty {
                if !current.isEmpty { sections += "<pre>\(e(current))</pre>\n" }
                current = ""
                sections += "<h2>\(e(line))</h2>\n"
            } else {
                current += line + "\n"
            }
        }
        if !current.isEmpty { sections += "<pre>\(e(current))</pre>\n" }
        let status = r.succeeded ? "<span class=ok>Succeeded</span>" : "<span class=bad>Failed</span>"
        let scripts = (r.preflight.map(allComponents) ?? []).flatMap { c in c.scripts.map { (c.identifier, $0) } }
        let scriptHTML = scripts.map { "<details><summary>\(e($0.0)) / \(e($0.1.name))</summary><pre>\(e($0.1.text ?? "(binary)"))</pre></details>" }.joined(separator: "\n")
        let fileHTML = FileChangeRecorder.Entry.grouped(r.files).map { g in
            "<details><summary>\(e(g.group)) (\(g.entries.count))</summary><pre>\(e(g.entries.prefix(2000).map { "\($0.action.rawValue)  \($0.path)" }.joined(separator: "\n")))</pre></details>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Install report: \(e(r.title))</title>
        <style>
        body{font:14px -apple-system,system-ui,sans-serif;margin:0;color:#1d1d1f;background:#fafafa}
        header{background:\(brand.primaryHex);color:#fff;padding:14px 24px;border-bottom:3px solid \(brand.accentHex)}
        header b{font-size:18px} header span{opacity:.8;margin-left:12px}
        main{padding:8px 24px 40px;max-width:1100px} h2{font-size:15px;margin:22px 0 6px}
        pre{background:#fff;border:1px solid #ddd;border-radius:6px;padding:10px 12px;white-space:pre-wrap;font:12px ui-monospace,Menlo,monospace}
        details{margin:4px 0} summary{cursor:pointer;font:12px ui-monospace,Menlo,monospace}
        .ok{color:#1f8a3a;font-weight:600} .bad{color:#c62828;font-weight:600} footer{color:#888;font-size:12px;margin-top:30px}
        </style></head><body>
        <header><b>\(e(brand.productName))</b><span>Install report · \(e(r.title)) · \(status)</span></header>
        <main>
        \(sections)
        \(scriptHTML.isEmpty ? "" : "<h2>Install scripts</h2>\n" + scriptHTML)
        \(fileHTML.isEmpty ? "" : "<h2>Files changed (\(r.fileCount))</h2>\n" + fileHTML)
        <footer>\(e(brand.organization)) · generated by \(e(brand.productName)) \(e(r.appscopeVersion))</footer>
        </main></body></html>
        """
    }
}
