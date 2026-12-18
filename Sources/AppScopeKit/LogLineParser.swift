import Foundation

/// Heuristics for plain-text log lines: find a timestamp and guess a level.
/// Log files have no standard format, so this covers the common ones and
/// never fails: unparseable lines just get no timestamp and level `info`.
public enum LogLineParser {
    // 2026-10-28T07:12:03.123Z · 2026-10-28 07:12:03,123 · 2026/10/28 07:12:03.123456-0500
    private static let iso = try! NSRegularExpression(pattern:
        #"^\[?(\d{4})[-/](\d{2})[-/](\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:[.,](\d{1,9}))?\s?(Z|[+-]\d{2}:?\d{2})?"#)
    // Oct 28 07:12:03 (syslog; no year)
    private static let syslog = try! NSRegularExpression(pattern: #"^\[?([A-Z][a-z]{2}) +(\d{1,2}) (\d{2}):(\d{2}):(\d{2})"#)
    // [28/Oct/2026:07:12:03 +0000] (nginx/Apache access logs; anywhere in the line)
    private static let clf = try! NSRegularExpression(pattern: #"\[(\d{2})/([A-Z][a-z]{2})/(\d{4}):(\d{2}):(\d{2}):(\d{2}) ([+-]\d{4})\]"#)

    // An explicit level near the start: [error], <warn>, level=info, " ERROR ", "E/".
    private static let explicitLevel = try! NSRegularExpression(pattern:
        #"(?i)(?:^|[\[<(\s|]|level[=:]\s?"?)(fatal|panic|critical|crit|fault|error|err|warning|warn|notice|info|debug|trace|verbose)(?:$|[\]>)\s|:,"])"#)
    private static let errorWords = try! NSRegularExpression(pattern: #"(?i)\b(fatal|panic|exception|error|fault|segfault|traceback)\b"#)
    private static let warningWords = try! NSRegularExpression(pattern: #"(?i)\b(warn|warning|failed|failure|deprecated|timed out|timeout)\b"#)
    // Access-log status codes after the quoted request: "GET / HTTP/1.1" 503 12
    private static let httpStatus = try! NSRegularExpression(pattern: #"" ([1-5]\d\d) (?:\d+|-)"#)

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let calendar = Calendar(identifier: .gregorian)

    public static func timestamp(in line: String, now: Date = Date()) -> Date? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: min(ns.length, 160))
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }

        if let m = iso.firstMatch(in: line, range: range) {
            var c = DateComponents()
            c.year = Int(g(m, 1)!); c.month = Int(g(m, 2)!); c.day = Int(g(m, 3)!)
            c.hour = Int(g(m, 4)!); c.minute = Int(g(m, 5)!); c.second = Int(g(m, 6)!)
            if let frac = g(m, 7) {
                c.nanosecond = Int(frac.padding(toLength: 9, withPad: "0", startingAt: 0))
            }
            c.timeZone = zone(g(m, 8)) ?? .current
            return calendar.date(from: c)
        }
        if let m = clf.firstMatch(in: line, range: NSRange(location: 0, length: min(ns.length, 400))),
           let month = months.firstIndex(of: g(m, 2)!) {
            var c = DateComponents()
            c.day = Int(g(m, 1)!); c.month = month + 1; c.year = Int(g(m, 3)!)
            c.hour = Int(g(m, 4)!); c.minute = Int(g(m, 5)!); c.second = Int(g(m, 6)!)
            c.timeZone = zone(g(m, 7))
            return calendar.date(from: c)
        }
        if let m = syslog.firstMatch(in: line, range: range), let month = months.firstIndex(of: g(m, 1)!) {
            var c = calendar.dateComponents(in: .current, from: now)
            c.month = month + 1; c.day = Int(g(m, 2)!)
            c.hour = Int(g(m, 3)!); c.minute = Int(g(m, 4)!); c.second = Int(g(m, 5)!); c.nanosecond = 0
            guard var date = calendar.date(from: c) else { return nil }
            // No year in syslog lines: a date "in the future" belongs to last year.
            if date > now.addingTimeInterval(86_400), let prev = calendar.date(byAdding: .year, value: -1, to: date) { date = prev }
            return date
        }
        return nil
    }

    // A level token right after the timestamp: "[info] ", "[WARNING] ", "ERROR ", "<warn> ", "W ".
    private static let leadingLevel = try! NSRegularExpression(pattern:
        #"^\s*[\[<(]?(?i:fatal|panic|critical|crit|fault|error|err|warning|warn|notice|info|debug|trace|verbose)[\]>)]?:?\s+"#)
    private static let leadingSeparator = try! NSRegularExpression(pattern: #"^[\]\s:|-]+"#)

    /// The line without its leading timestamp and level token, which are shown in
    /// their own columns. Lines without a leading timestamp are returned unchanged.
    public static func stripPrefix(_ line: String) -> String {
        let ns = line as NSString
        guard let ts = (iso.firstMatch(in: line, range: NSRange(location: 0, length: min(ns.length, 160)))
                        ?? syslog.firstMatch(in: line, range: NSRange(location: 0, length: min(ns.length, 160)))) else { return line }
        var rest = ns.substring(from: ts.range.upperBound)
        if let sep = leadingSeparator.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
            rest = (rest as NSString).substring(from: sep.range.upperBound)
        }
        if let lvl = leadingLevel.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
            rest = (rest as NSString).substring(from: lvl.range.upperBound)
        }
        return rest.isEmpty ? line : rest
    }

    public static func level(of line: String) -> LogLevel {
        let ns = line as NSString
        let head = NSRange(location: 0, length: min(ns.length, 120))
        if let m = explicitLevel.firstMatch(in: line, range: head),
           let level = LogLevel(name: ns.substring(with: m.range(at: 1))) {
            // A bare "err"/"info" deep in the head is too ambiguous; require it near the start.
            if m.range.location < 60 { return level }
        }
        if let m = httpStatus.firstMatch(in: line, range: NSRange(location: 0, length: min(ns.length, 600))),
           let code = Int(ns.substring(with: m.range(at: 1))) {
            return code >= 500 ? .error : code >= 400 ? .warning : .info
        }
        let all = NSRange(location: 0, length: ns.length)
        if errorWords.firstMatch(in: line, range: all) != nil { return .error }
        if warningWords.firstMatch(in: line, range: all) != nil { return .warning }
        return .info
    }

    /// `Z`, `-0500`, `+05:30`
    private static func zone(_ s: String?) -> TimeZone? {
        guard let s else { return nil }
        if s == "Z" { return TimeZone(secondsFromGMT: 0) }
        let digits = s.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count == 4, let h = Int(digits.prefix(2)), let m = Int(digits.suffix(2)) else { return nil }
        let seconds = (h * 3600 + m * 60) * (s.hasPrefix("-") ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    /// `30s`, `10m`, `2h`, `1d`, `2026-10-28 07:00`, `2026-10-28T07:00:00Z`, `07:00` (today).
    public static func parseSince(_ text: String, now: Date = Date()) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let unit = t.last, let n = Double(t.dropLast()), n >= 0 {
            switch unit {
            case "s": return now.addingTimeInterval(-n)
            case "m": return now.addingTimeInterval(-n * 60)
            case "h": return now.addingTimeInterval(-n * 3600)
            case "d": return now.addingTimeInterval(-n * 86_400)
            default: break
            }
        }
        if let d = timestamp(in: t, now: now) { return d }
        if let d = timestamp(in: t + ":00", now: now) { return d } // 2026-10-28 07:00
        if t.count == 10, let d = timestamp(in: t + " 00:00:00", now: now) { return d } // 2026-10-28
        let hm = t.split(separator: ":").compactMap { Int($0) }
        if (2...3).contains(hm.count), t.count <= 8 { // 07:00 or 07:00:30, today
            var c = calendar.dateComponents(in: .current, from: now)
            c.hour = hm[0]; c.minute = hm[1]; c.second = hm.count == 3 ? hm[2] : 0; c.nanosecond = 0
            return calendar.date(from: c)
        }
        return nil
    }
}
