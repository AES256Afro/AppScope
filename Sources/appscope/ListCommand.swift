import Foundation
import AppScopeKit

struct ListCommand {
    static let usage = """
    USAGE: appscope list [options]

    List running processes, like a terminal Activity Monitor.

    OPTIONS:
      -s, --sort <key>      cpu | mem | pid | name | user | uptime   (default: cpu)
          --asc / --desc    Override the sort direction
      -f, --filter <text>   Match name, path, bundle ID, or user (case-insensitive), or an exact PID
      -u, --user <name>     Only processes owned by <name>
          --mine            Only your processes
      -n, --limit <N>       Show the top N rows (ignored with --tree)
      -t, --tree            Parent/child tree; filtered matches keep their ancestors
      -a, --by-app          One row per app with its helpers under it, each labelled by role
                            (renderer, GPU, network, XPC service, login item); totals on the app row
          --json            Machine-readable output (all fields, ISO-8601 dates)
          --wide            Don't truncate paths to the terminal width
      -w, --watch           Refresh continuously (Ctrl-C to quit)
          --every <sec>     Refresh interval for --watch (default: 2)
          --interval <sec>  CPU sampling window for one-shot runs (default: 0.5; 0 skips CPU %)
      -h, --help            Show this help

    NOTES:
      CPU and memory for other users' or system processes may show "-" unless run with sudo.
    """

    var query = ProcessQuery()
    var tree = false
    var byApp = false
    var json = false
    var wide = false
    var watch = false
    var every: TimeInterval = 2
    var interval: TimeInterval = 0.5

    init(_ args: inout Arguments) throws {
        if let raw = try args.option("-s", "--sort") {
            guard let key = SortKey(rawValue: raw.lowercased()) else {
                throw UsageError("unknown sort key '\(raw)' (use: \(SortKey.allCases.map(\.rawValue).joined(separator: ", ")))")
            }
            query.sort = key
        }
        if args.flag("--asc") { query.descending = false }
        if args.flag("--desc") { query.descending = true }
        query.text = try args.option("-f", "--filter")
        query.user = try args.option("-u", "--user")
        if args.flag("--mine") {
            if query.user != nil { throw UsageError("use either --user or --mine, not both") }
            query.user = NSUserName()
        }
        if let n = try args.number("-n", "--limit") { query.limit = Int(n) }
        tree = args.flag("-t", "--tree")
        byApp = args.flag("-a", "--by-app")
        if tree && byApp { throw UsageError("use either --tree or --by-app, not both") }
        json = args.flag("--json")
        wide = args.flag("--wide")
        watch = args.flag("-w", "--watch")
        if let s = try args.number("--every") {
            guard s >= 0.2 else { throw UsageError("--every must be at least 0.2 seconds") }
            every = s
        }
        if let s = try args.number("--interval") { interval = s }
        try args.finish()
        if watch && json { throw UsageError("--watch can't be combined with --json") }
    }

    func run() throws -> Int32 {
        if json {
            try printJSON(ProcessSampler.snapshot(interval: interval))
            return 0
        }
        guard watch else {
            print(render(ProcessSampler.snapshot(interval: interval), maxRows: nil).joined(separator: "\n"))
            return 0
        }

        let sampler = ProcessSampler()
        sampler.prime()
        Thread.sleep(forTimeInterval: min(every, 0.5))
        while true {
            let procs = sampler.sample()
            let size = Terminal.size()
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            var out = "\u{1B}[H\u{1B}[2J"
            out += "appscope list · every \(Format.duration(every)) · \(time) · Ctrl-C to quit\n"
            // Title + header + footer lines.
            out += render(procs, maxRows: size.map { max(1, $0.rows - 4) }).joined(separator: "\n")
            print(out)
            fflush(stdout)
            Thread.sleep(forTimeInterval: every)
        }
    }

    private func render(_ all: [ProcessSnapshot], maxRows: Int?) -> [String] {
        let now = Date()
        var table = TextTable(columns: [
            .init("PID", align: .right), .init("PPID", align: .right), .init("USER"),
            .init("CPU%", align: .right), .init("MEM", align: .right), .init("THR", align: .right),
            .init("UPTIME", align: .right), .init("NAME"), .init("PATH", flexible: true),
        ])

        var rows: [(ProcessSnapshot, String)]
        if byApp {
            rows = []
            // A group is shown whole when any of its processes matches the filter.
            var q = query
            q.limit = nil
            let matched = Set(q.apply(all, now: now).map(\.pid))
            for g in AppGroups.group(all) where g.all.contains(where: { matched.contains($0.pid) }) {
                if var r = g.root {
                    r.cpuPercent = g.cpuPercent
                    if !g.members.isEmpty { r.footprintBytes = g.memoryBytes; r.residentBytes = nil }
                    rows.append((r, g.members.isEmpty ? "" : "▾ "))
                } else {
                    rows.append((ProcessSnapshot(pid: 0, ppid: 0, uid: 0, user: "", name: g.name + " (not running)", executablePath: g.key, cpuPercent: g.cpuPercent, footprintBytes: g.memoryBytes), "▾ "))
                }
                for (i, m) in g.members.enumerated() {
                    var s = m.process
                    s.name += "  [\(m.role.rawValue)]"
                    rows.append((s, i == g.members.count - 1 ? "  └─ " : "  ├─ "))
                }
            }
            if let maxRows { rows = Array(rows.prefix(maxRows)) }
        } else if tree {
            rows = ProcessTree.rows(from: all, query: query).map { ($0.process, $0.prefix) }
        } else {
            var q = query
            if let maxRows { q.limit = min(q.limit ?? maxRows, maxRows) }
            rows = q.apply(all, now: now).map { ($0, "") }
        }

        for (p, prefix) in rows.prefix(maxRows ?? .max) {
            table.add([
                String(p.pid), String(p.ppid), p.user,
                Format.percent(p.cpuPercent), Format.bytes(p.memoryBytes),
                p.threadCount.map(String.init) ?? "-",
                Format.duration(p.uptime(now: now)),
                prefix + p.name + (p.isTranslated ? " [Rosetta]" : ""),
                p.executablePath ?? "-",
            ])
        }

        let width = wide || !Terminal.isTTY ? nil : Terminal.size()?.columns
        var lines = table.render(maxWidth: width, boldHeader: Terminal.useColor)

        if Terminal.isTTY {
            let restricted = rows.filter(\.0.isRestricted).count
            var footer = "\(rows.count) of \(all.count) processes"
            if restricted > 0 { footer += " · \(restricted) restricted (CPU/memory need sudo)" }
            lines.append(Terminal.useColor ? "\u{1B}[2m\(footer)\u{1B}[0m" : footer)
        }
        return lines
    }

    private func printJSON(_ all: [ProcessSnapshot]) throws {
        var q = query
        if tree { q.limit = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(q.apply(all))
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}
