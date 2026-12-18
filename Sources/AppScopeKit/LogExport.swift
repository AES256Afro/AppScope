import Foundation

public enum ExportFormat: String, Sendable {
    case text, json, ndjson, zip

    /// From a file name: `.txt`/`.log` → text, `.json`, `.ndjson`/`.jsonl`, `.zip`.
    public init?(path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "txt", "log": self = .text
        case "json": self = .json
        case "ndjson", "jsonl": self = .ndjson
        case "zip": self = .zip
        default: return nil
        }
    }
}

/// Text and JSON renderings of log events, shared by the terminal, exports, and
/// evidence folders so every copy reads the same.
public struct LogFormatter {
    /// Optional coloring hooks; identity for plain text.
    public var dim: (String) -> String = { $0 }
    public var red: (String) -> String = { $0 }
    public var yellow: (String) -> String = { $0 }
    public var withDate: Bool
    public static let tagWidth = 16
    private let dateFormatter: DateFormatter

    public init(withDate: Bool) {
        self.withDate = withDate
        dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = withDate ? "yyyy-MM-dd HH:mm:ss.SSS" : "HH:mm:ss.SSS"
    }

    /// `07:40:26.034  ERROR  stderr           [subsystem:category] message`
    /// Continuation lines are indented under the message. `~` marks an inferred time.
    public func line(_ e: LogEvent) -> String {
        let time = (e.timestampInferred ? "~" : " ") + dateFormatter.string(from: e.timestamp)
        let label = e.level.label.padding(toLength: 6, withPad: " ", startingAt: 0)
        let level: String
        switch e.level {
        case .fault, .error: level = red(label)
        case .warning: level = yellow(label)
        case .debug: level = dim(label)
        default: level = label
        }
        let tag = Format.truncateMiddle(e.source.tag, to: Self.tagWidth)
            .padding(toLength: Self.tagWidth, withPad: " ", startingAt: 0)
        let context = [e.subsystem, e.category].compactMap { $0 }.joined(separator: ":")
        let lines = Self.printable(e.message).split(separator: "\n", omittingEmptySubsequences: false)
        var out = dim(time) + "  " + level + " " + dim(tag) + " "
        if !context.isEmpty { out += dim("[\(context)] ") }
        out += lines.first.map(String.init) ?? ""
        let indent = String(repeating: " ", count: time.count + 2 + 7 + Self.tagWidth + 1)
        for l in lines.dropFirst() { out += "\n" + indent + l }
        return out
    }
}

extension LogFormatter {
    /// Any app can write escape sequences into its own log (OSC 52 sets the clipboard, others
    /// retitle the window). Shown as text, never passed to the reader's terminal.
    static func printable(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\n" && $0 != "\t") || (0x7F...0x9F).contains($0.value) }) else { return s }
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x1B: out.append("\u{241B}") // ␛
            case 0x0A, 0x09: out.append(u)
            case 0..<0x20, 0x7F...0x9F: out.append("\u{FFFD}")
            default: out.append(u)
            }
        }
        return String(out)
    }
}

public enum LogExport {
    public static func text(_ events: [LogEvent], withDate: Bool = true, header: String? = nil) -> Data {
        let f = LogFormatter(withDate: withDate)
        var out = header.map { $0 + "\n\n" } ?? ""
        for e in events { out += f.line(e) + "\n" }
        return Data(out.utf8)
    }

    public static func ndjsonLine(_ e: LogEvent) -> Data {
        guard var data = try? encoder(pretty: false).encode(e) else { return Data() }
        data.append(0x0A)
        return data
    }

    public static func ndjson(_ events: [LogEvent]) -> Data {
        events.reduce(into: Data()) { $0.append(ndjsonLine($1)) }
    }

    public static func json(_ events: [LogEvent]) -> Data {
        (try? encoder(pretty: true).encode(events)) ?? Data("[]".utf8)
    }

    /// ISO-8601 with milliseconds and the local offset (`2026-10-28T07:40:26.034-05:00`).
    public static func encoder(pretty: Bool) -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            f.timeZone = .current
            try c.encode(f.string(from: date))
        }
        return e
    }
}

public enum Clipboard {
    /// Copies text with `pbcopy`. Fails over SSH without a GUI session, or in sandboxes.
    public static func copy(_ text: String) -> Bool {
        Shell.run("/usr/bin/pbcopy", [], input: Data(text.utf8), timeout: 10)?.succeeded == true
    }
}

extension LogExport {
    /// A small shareable zip: logs.txt, logs.ndjson, manifest.json (built in a temp folder).
    public static func writeZip(_ events: [LogEvent], header: String, target: EvidenceManifest.Target,
                                since: Date?, notes: [String] = [], to url: URL) throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("appscope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let f = try EvidenceFolder(app: url.deletingPathExtension().lastPathComponent, root: tmp)
        try EvidenceContents.addLogs(events, header: header, to: f)
        var m = EvidenceManifest(kind: "logs", target: target, since: since, until: Date())
        m.notes = notes
        _ = try f.finalize(m)
        let zipped = try f.zip()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: zipped, to: url)
    }
}
