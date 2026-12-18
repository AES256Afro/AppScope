import Foundation

public enum Format {
    /// Activity Monitor style: 512K, 18M, 1.2G.
    public static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "-" }
        let units: [(String, Double)] = [("T", 0x1p40), ("G", 0x1p30), ("M", 0x1p20), ("K", 0x1p10)]
        let v = Double(value)
        for (suffix, size) in units where v >= size {
            let n = v / size
            return n < 10 && suffix != "K" ? String(format: "%.1f%@", n, suffix) : String(format: "%.0f%@", n, suffix)
        }
        return "\(value)B"
    }

    public static func percent(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.1f", value)
    }

    /// Compact duration: 45s, 12m, 2h14m, 3d4h.
    public static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds >= 0 else { return "-" }
        let s = Int(seconds)
        switch s {
        case ..<60: return "\(s)s"
        case ..<3600: return "\(s / 60)m"
        case ..<86400: return "\(s / 3600)h\(String(format: "%02d", (s % 3600) / 60))m"
        default: return "\(s / 86400)d\(String(format: "%02d", (s % 86400) / 3600))h"
        }
    }

    /// `/Applications/Very Long Name.app/Contents/MacOS/x` → `/Applications/Ve…/MacOS/x`
    public static func truncateMiddle(_ s: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        guard s.count > width else { return s }
        guard width > 1 else { return "…" }
        let tail = (width - 1) / 2 + (width - 1) % 2
        let head = width - 1 - tail
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }
}

/// Plain-text table with per-column alignment. The flexible column absorbs
/// whatever width remains and is middle-truncated (paths keep both ends readable).
public struct TextTable {
    public enum Align { case left, right }
    public struct Column {
        public var title: String
        public var align: Align
        public var flexible: Bool
        public init(_ title: String, align: Align = .left, flexible: Bool = false) {
            self.title = title; self.align = align; self.flexible = flexible
        }
    }

    public var columns: [Column]
    public var rows: [[String]] = []

    public init(columns: [Column]) { self.columns = columns }

    public mutating func add(_ row: [String]) { rows.append(row) }

    /// `maxWidth == nil` means never truncate (piped output, `--wide`).
    public func render(maxWidth: Int? = nil, boldHeader: Bool = false) -> [String] {
        var widths = columns.indices.map { i in
            max(columns[i].title.count, rows.map { $0[i].count }.max() ?? 0)
        }
        if let maxWidth, let flex = columns.firstIndex(where: \.flexible) {
            let fixed = widths.enumerated().filter { $0.offset != flex }.map(\.element).reduce(0, +)
            let gaps = (columns.count - 1) * 2
            widths[flex] = max(min(widths[flex], maxWidth - fixed - gaps), columns[flex].title.count)
        }

        func line(_ cells: [String]) -> String {
            cells.enumerated().map { i, cell in
                let w = widths[i]
                let text = columns[i].flexible ? Format.truncateMiddle(cell, to: w) : cell
                let pad = String(repeating: " ", count: max(0, w - text.count))
                if i == cells.count - 1 && columns[i].align == .left { return text }
                return columns[i].align == .right ? pad + text : text + pad
            }.joined(separator: "  ")
        }

        let header = line(columns.map(\.title))
        return [boldHeader ? "\u{1B}[1m\(header)\u{1B}[0m" : header] + rows.map(line)
    }
}
