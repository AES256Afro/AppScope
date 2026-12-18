import Foundation

/// The list's sort, shared by the flat and grouped lists and kept between launches.
public enum ListSort: String, CaseIterable, Identifiable {
    case name = "Name", pid = "PID", cpu = "CPU", memory = "Memory"
    public var id: String { rawValue }
    /// Names and PIDs read best A to Z and low to high; CPU and memory busiest first.
    public var naturalAscending: Bool { self == .name || self == .pid }
    public var shortcut: Character {
        switch self { case .name: return "1"; case .pid: return "2"; case .cpu: return "3"; case .memory: return "4" }
    }

    /// A strict order for any row type. Ties fall back to PID so equal rows (hundreds of
    /// processes at 0.0 % CPU) keep their places between refreshes.
    public func order<T>(ascending: Bool, name: @escaping (T) -> String, pid: @escaping (T) -> Int32,
                  cpu: @escaping (T) -> Double, memory: @escaping (T) -> UInt64) -> (T, T) -> Bool {
        func by<V: Comparable>(_ key: @escaping (T) -> V) -> (T, T) -> Bool {
            { a, b in
                let ka = key(a), kb = key(b)
                if ka != kb { return ascending ? ka < kb : kb < ka }
                return pid(a) < pid(b)
            }
        }
        switch self {
        case .pid: return by(pid)
        case .cpu: return by(cpu)
        case .memory: return by(memory)
        case .name:
            return { a, b in
                switch name(a).localizedStandardCompare(name(b)) {
                case .orderedAscending: return ascending
                case .orderedDescending: return !ascending
                case .orderedSame: return pid(a) < pid(b)
                }
            }
        }
    }

    public static func ranks<T, K: Hashable>(_ items: [T], key: KeyPath<T, K>) -> [K: Int] {
        Dictionary(items.enumerated().map { ($1[keyPath: key], $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// `items` (already in sort order) put back in the order they were last shown; ones not
    /// shown before keep their sorted order after them, so new processes appear at the bottom.
    public static func held<T, K: Hashable>(_ items: [T], rank: [K: Int], key: KeyPath<T, K>) -> [T] {
        items.enumerated().sorted { a, b in
            let ra = rank[a.element[keyPath: key]] ?? Int.max, rb = rank[b.element[keyPath: key]] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }
}
