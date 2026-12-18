import Foundation

public enum SortKey: String, CaseIterable, Sendable {
    case cpu, mem, pid, name, user, uptime

    /// Resource columns sort biggest-first; the rest sort A→Z or low→high.
    var defaultDescending: Bool { self == .cpu || self == .mem || self == .uptime }
}

/// Filtering and sorting, kept separate from sampling so it's easy to test
/// and the GUI can reuse it.
public struct ProcessQuery: Sendable {
    /// Case-insensitive match on name, path, bundle ID, or user; exact match on PID.
    public var text: String?
    public var user: String?
    public var sort: SortKey
    public var descending: Bool?
    public var limit: Int?

    public init(text: String? = nil, user: String? = nil, sort: SortKey = .cpu,
                descending: Bool? = nil, limit: Int? = nil) {
        self.text = text; self.user = user; self.sort = sort
        self.descending = descending; self.limit = limit
    }

    public func matches(_ p: ProcessSnapshot) -> Bool {
        if let user, p.user != user { return false }
        guard let text, !text.isEmpty else { return true }
        if let pid = Int32(text) { return p.pid == pid }
        let needle = text.lowercased()
        return [p.name, p.executablePath, p.bundle?.identifier, p.bundle?.name, p.user]
            .contains { $0?.lowercased().contains(needle) ?? false }
    }

    public func sorted(_ procs: [ProcessSnapshot], now: Date = Date()) -> [ProcessSnapshot] {
        let desc = descending ?? sort.defaultDescending
        return procs.sorted { a, b in
            let order = compare(a, b, now: now)
            if order == .orderedSame { return a.pid < b.pid }
            return desc ? order == .orderedDescending : order == .orderedAscending
        }
    }

    public func apply(_ procs: [ProcessSnapshot], now: Date = Date()) -> [ProcessSnapshot] {
        let result = sorted(procs.filter(matches), now: now)
        return limit.map { Array(result.prefix($0)) } ?? result
    }

    private func compare(_ a: ProcessSnapshot, _ b: ProcessSnapshot, now: Date) -> ComparisonResult {
        switch sort {
        case .cpu: return compareOptional(a.cpuPercent, b.cpuPercent)
        case .mem: return compareOptional(a.memoryBytes, b.memoryBytes)
        case .uptime: return compareOptional(a.uptime(now: now), b.uptime(now: now))
        case .pid: return compareOptional(a.pid, b.pid)
        case .name: return a.name.localizedCaseInsensitiveCompare(b.name)
        case .user: return a.user.localizedCaseInsensitiveCompare(b.user)
        }
    }

    /// Missing values count as smallest, so they land at the bottom of a
    /// descending sort (unknown CPU after 0.0%).
    private func compareOptional<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case let (x?, y?): return x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        }
    }
}
