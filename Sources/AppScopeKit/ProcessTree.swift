import Foundation

public struct ProcessTreeRow: Sendable {
    public var process: ProcessSnapshot
    public var depth: Int
    /// Box-drawing prefix, e.g. "│  ├─ ".
    public var prefix: String
    /// False for ancestors kept only to give a match its context.
    public var isMatch: Bool
}

public enum ProcessTree {
    /// Parent/child rows in depth-first order. When `query` filters, each match
    /// keeps its ancestors so you can see what launched it.
    public static func rows(from all: [ProcessSnapshot], query: ProcessQuery = ProcessQuery()) -> [ProcessTreeRow] {
        let byPID = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let matched = Set(all.filter(query.matches).map(\.pid))

        var included = matched
        for pid in matched {
            var cur = byPID[pid]?.ppid
            while let p = cur, let parent = byPID[p], included.insert(p).inserted {
                cur = parent.ppid == parent.pid ? nil : parent.ppid
            }
        }

        let nodes = all.filter { included.contains($0.pid) }
        var children: [Int32: [ProcessSnapshot]] = [:]
        var roots: [ProcessSnapshot] = []
        for p in nodes {
            if p.ppid != p.pid, included.contains(p.ppid) {
                children[p.ppid, default: []].append(p)
            } else {
                roots.append(p)
            }
        }

        var rows: [ProcessTreeRow] = []
        func walk(_ p: ProcessSnapshot, depth: Int, indent: String, isLast: Bool) {
            let branch = depth == 0 ? "" : (isLast ? "└─ " : "├─ ")
            rows.append(ProcessTreeRow(process: p, depth: depth, prefix: indent + branch,
                                       isMatch: matched.contains(p.pid)))
            let kids = query.sorted(children[p.pid] ?? [])
            let childIndent = depth == 0 ? "" : indent + (isLast ? "   " : "│  ")
            for (i, kid) in kids.enumerated() {
                walk(kid, depth: depth + 1, indent: childIndent, isLast: i == kids.count - 1)
            }
        }
        for root in roots.sorted(by: { $0.pid < $1.pid }) {
            walk(root, depth: 0, indent: "", isLast: true)
        }
        return rows
    }
}
