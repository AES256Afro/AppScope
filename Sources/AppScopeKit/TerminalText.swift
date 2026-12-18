import Foundation

/// Turns raw terminal bytes into readable lines.
public enum TerminalText {
    /// Removes ANSI escapes and applies `\r` (keeps what a progress bar ends on)
    /// and backspace, as the line would look on screen.
    public static func clean(_ raw: String) -> String {
        var out: [Character] = []
        var chars = Array(raw)
        var i = 0
        // A trailing \r is just the CR of a CRLF ending.
        if chars.last == "\r" { chars.removeLast() }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\u{1B}":
                i = skipEscape(chars, from: i)
                continue
            case "\r": // carriage return: the rest overwrites the line
                out.removeAll()
            case "\u{08}":
                if !out.isEmpty { out.removeLast() }
            case "\t":
                out.append(c)
            default:
                if let a = c.asciiValue, a < 0x20 || a == 0x7F { break } // other control characters
                out.append(c)
            }
            i += 1
        }
        return String(out)
    }

    /// Index just past the escape sequence starting at `i` (CSI, OSC, or two-character).
    private static func skipEscape(_ c: [Character], from i: Int) -> Int {
        guard i + 1 < c.count else { return c.count }
        var j = i + 2
        switch c[i + 1] {
        case "[": // CSI: parameters, then a final byte @…~
            while j < c.count, let a = c[j].asciiValue, !(0x40...0x7E).contains(a) { j += 1 }
            return min(j + 1, c.count)
        case "]", "P", "_", "^": // OSC/DCS/APC/PM: until BEL or ESC \
            while j < c.count {
                if c[j] == "\u{07}" { return j + 1 }
                if c[j] == "\u{1B}", j + 1 < c.count, c[j + 1] == "\\" { return j + 2 }
                j += 1
            }
            return c.count
        case "(", ")", "*", "+": // charset selection: one more byte
            return min(i + 3, c.count)
        default:
            return i + 2
        }
    }
}

/// Splits a byte stream into timestamped, cleaned lines as it arrives.
public final class LineAssembler {
    private var pending = Data()
    private let source: LogSource

    public init(source: LogSource) { self.source = source }

    /// Complete lines in `chunk`; a trailing partial line waits for more data.
    public func feed(_ chunk: Data, at time: Date = Date()) -> [LogEvent] {
        pending.append(chunk)
        var events: [LogEvent] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            let raw = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...nl)
            if let e = event(raw, at: time) { events.append(e) }
        }
        return events
    }

    /// Whatever is left when the stream ends (output without a final newline).
    public func flush(at time: Date = Date()) -> [LogEvent] {
        defer { pending.removeAll() }
        guard !pending.isEmpty else { return [] }
        return event(String(decoding: pending, as: UTF8.self), at: time).map { [$0] } ?? []
    }

    private func event(_ raw: String, at time: Date) -> LogEvent? {
        let line = TerminalText.clean(raw)
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return LogEvent(timestamp: time, level: LogLineParser.level(of: line), source: source, message: line)
    }
}
