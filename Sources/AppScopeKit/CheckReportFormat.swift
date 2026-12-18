import Foundation

/// Check reports as terminal text, JSON, or JUnit XML (for CI dashboards: Jenkins, GitLab, GitHub).
public enum CheckReportFormat {
    public static func text(_ reports: [CheckReport], style: Style, quiet: Bool = false) -> String {
        var out: [String] = []
        for r in reports {
            var head = style.bold(r.profile)
            if let f = r.file { head += style.dim("  " + (f as NSString).lastPathComponent) }
            if let pid = r.pid { head += style.dim("  PID \(pid)") }
            if let path = r.path { head += style.dim("  " + path.abbreviatingHome) }
            out.append(head)
            if let error = r.error {
                out.append("  \(style.bad) \(style.red("Couldn't read this profile:")) \(error)")
                out.append("")
                continue
            }
            let width = min(40, (r.results.map(\.title.count).max() ?? 20) + 2)
            for c in r.results where !quiet || c.status == .fail || c.status == .warn {
                let mark: String
                switch c.status {
                case .pass: mark = style.ok
                case .fail: mark = style.bad
                case .warn: mark = style.warn
                case .info: mark = style.dim("·")
                }
                // Long titles (paths) keep their full text; the detail follows after two spaces.
                let title = c.title.count >= width ? c.title + "  " : c.title.padding(toLength: width, withPad: " ", startingAt: 0)
                let detail = c.status == .fail ? style.red(c.detail) : c.status == .warn ? style.yellow(c.detail) : style.dim(c.detail)
                out.append("  \(mark) \(title)\(detail)")
            }
            out.append("")
        }
        out.append(summary(reports, style: style))
        return out.joined(separator: "\n")
    }

    public static func summary(_ reports: [CheckReport], style: Style) -> String {
        let all = reports.flatMap(\.results)
        let pass = all.filter { $0.status == .pass }.count
        let warn = all.filter { $0.status == .warn }.count
        let fail = all.filter { $0.status == .fail }.count
        let broken = reports.filter { $0.error != nil }.count
        var parts = ["\(reports.count) profile\(reports.count == 1 ? "" : "s")", style.green("\(pass) passed")]
        if warn > 0 { parts.append(style.yellow("\(warn) warning\(warn == 1 ? "" : "s")")) }
        if fail > 0 { parts.append(style.red("\(fail) failed")) }
        if broken > 0 { parts.append(style.red("\(broken) unreadable")) }
        return parts.joined(separator: " · ")
    }

    public static func json(_ reports: [CheckReport], strict: Bool = false) throws -> Data {
        struct Envelope: Encodable {
            var appscopeVersion: String
            var host: String
            var checkedAt: Date
            var status: CheckResult.Status
            var exitStatus: Int32
            var reports: [CheckReport]
        }
        let env = Envelope(appscopeVersion: AppScope.version, host: ProcessInfo.processInfo.hostName, checkedAt: Date(),
                           status: reports.map(\.status).max() ?? .pass,
                           exitStatus: CheckRunner.exitStatus(reports, strict: strict), reports: reports)
        return try LogExport.encoder(pretty: true).encode(env)
    }

    /// One test suite per profile and one test case per check. Warnings are reported as
    /// passing (with a system-out note) unless `strict`, matching the exit status.
    public static func junit(_ reports: [CheckReport], strict: Bool = false) -> String {
        func x(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let host = ProcessInfo.processInfo.hostName
        let stamp = ISO8601DateFormatter().string(from: Date())
        var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>"]
        let failing = { (c: CheckResult) in c.status == .fail || (strict && c.status == .warn) }
        let totalTests = reports.reduce(0) { $0 + max($1.results.count, 1) }
        let totalFailures = reports.reduce(0) { $0 + $1.results.filter(failing).count }
        let totalErrors = reports.filter { $0.error != nil }.count
        out.append("<testsuites name=\"\(x(AppScope.productName)) checks\" tests=\"\(totalTests)\" failures=\"\(totalFailures)\" errors=\"\(totalErrors)\">")
        for r in reports {
            let failures = r.results.filter(failing).count
            let skipped = r.results.filter { $0.status == .info }.count
            out.append("  <testsuite name=\"\(x(r.profile))\" tests=\"\(max(r.results.count, 1))\" failures=\"\(failures)\" errors=\"\(r.error == nil ? 0 : 1)\" skipped=\"\(skipped)\" time=\"\(String(format: "%.3f", r.seconds))\" timestamp=\"\(stamp)\" hostname=\"\(x(host))\">")
            let className = "appscope." + (r.file.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? r.profile)
            if let error = r.error {
                out.append("    <testcase classname=\"\(x(className))\" name=\"Profile loads\"><error message=\"\(x(error))\"/></testcase>")
            }
            for c in r.results {
                let open = "    <testcase classname=\"\(x(className))\" name=\"\(x(c.title))\""
                switch c.status {
                case .pass: out.append(open + "/>")
                case .info: out.append(open + "><skipped message=\"\(x(c.detail))\"/></testcase>")
                case .warn where !strict: out.append(open + "><system-out>warning: \(x(c.detail))</system-out></testcase>")
                case .warn, .fail:
                    out.append(open + "><failure message=\"\(x(c.detail))\" type=\"\(c.status.rawValue)\">\(x(c.id)): \(x(c.detail))</failure></testcase>")
                }
            }
            out.append("  </testsuite>")
        }
        out.append("</testsuites>")
        return out.joined(separator: "\n") + "\n"
    }
}
