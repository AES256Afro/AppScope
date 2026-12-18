import Foundation
import AppScopeKit

enum Targets {
    /// Pick one process for a text search: prefer an app's top process (not its
    /// helpers), and an exact name match among those.
    static func resolve(_ text: String) throws -> Int32 {
        let all = ProcessSampler.snapshot(interval: 0)
        let matches = ProcessQuery(text: text, sort: .pid).apply(all)
        guard !matches.isEmpty else { throw UsageError("no running process matches '\(text)'") }
        if matches.count == 1 { return matches[0].pid }

        let pids = Set(matches.map(\.pid))
        let roots = matches.filter { !pids.contains($0.ppid) }
        // Exact name with the same capitalization wins ("Claude" the app over `claude` CLIs), then any case.
        let caseExact = roots.filter { $0.name == text || $0.bundle?.identifier == text }
        if caseExact.count == 1 { return caseExact[0].pid }
        let exact = roots.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        if exact.count == 1 { return exact[0].pid }
        if roots.count == 1 { return roots[0].pid }

        let list = (exact.isEmpty ? roots : exact).prefix(12)
            .map { "  \(String($0.pid).padding(toLength: 7, withPad: " ", startingAt: 0)) \($0.name)  \($0.executablePath ?? "")" }
            .joined(separator: "\n")
        throw UsageError("'\(text)' matches \(matches.count) processes; pick a PID:\n\(list)")
    }
}
