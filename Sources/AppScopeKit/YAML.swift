import Foundation

/// The subset of YAML that check profiles use: nested mappings, lists (block `- item` and
/// inline `[a, b]`), inline maps (`{ a: 1, b: 2 }`), quoted and plain scalars, and comments.
/// Not supported (rejected with a line number): anchors, tags, multi-line strings, tabs.
public indirect enum YAML: Equatable, Sendable {
    case scalar(String)
    case list([YAML])
    case map([Entry])

    public struct Entry: Equatable, Sendable {
        public var key: String
        public var value: YAML
        public var line: Int
    }

    public subscript(key: String) -> YAML? {
        if case .map(let entries) = self { return entries.first { $0.key == key }?.value }
        return nil
    }

    public var string: String? { if case .scalar(let s) = self { return s }; return nil }
    public var entries: [Entry] { if case .map(let e) = self { return e }; return [] }
    /// A list, or a single scalar treated as a one-item list (`listening: 7010`).
    public var items: [YAML] {
        switch self {
        case .list(let l): return l
        case .scalar: return [self]
        case .map: return []
        }
    }

    public var bool: Bool? {
        switch string?.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }

    public static func parse(_ text: String) throws -> YAML {
        var lines: [Line] = []
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            if raw.contains("\t"), raw.trimmingCharacters(in: .whitespaces).hasPrefix("#") == false,
               raw.prefix(while: { $0 == " " || $0 == "\t" }).contains("\t") {
                throw YAMLError(line: i + 1, message: "tabs can't be used for indentation; use spaces")
            }
            let content = stripComment(raw)
            guard !content.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if content.trimmingCharacters(in: .whitespaces) == "---" { continue }
            let indent = content.prefix(while: { $0 == " " }).count
            lines.append(Line(indent: indent, text: content.trimmingCharacters(in: .whitespaces), number: i + 1))
        }
        guard !lines.isEmpty else { return .map([]) }
        var p = Parser(lines: lines)
        let value = try p.block(indent: lines[0].indent)
        if p.i < p.lines.count {
            throw YAMLError(line: p.lines[p.i].number, message: "unexpected indentation")
        }
        return value
    }

    struct Line { var indent: Int; var text: String; var number: Int }

    /// Removes a `#` comment that isn't inside quotes. A quote opens a quoted scalar only where
    /// a value can start (after `: `, `- `, `[`, `{`, `,` or at the line start), so the
    /// apostrophe in `/Applications/Bob's Tool.app` is plain text. `\"` stays inside "…".
    static func stripComment(_ s: String) -> String {
        var quote: Character?
        var prev: Character = " "
        var escaped = false
        let starts: Set<Character> = [" ", "\t", ":", "-", "[", "{", ","]
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            if let q = quote {
                if escaped { escaped = false }
                else if q == "\"" && c == "\\" { escaped = true }
                else if q == "'" && c == "'" && i + 1 < chars.count && chars[i + 1] == "'" { escaped = true } // 'it''s'
                else if c == q { quote = nil }
            } else if (c == "\"" || c == "'") && starts.contains(prev) {
                quote = c
            } else if c == "#", prev == " " || prev == "\t" {
                return String(s.prefix(i))
            }
            prev = c
        }
        return s
    }

    private struct Parser {
        var lines: [Line]
        var i = 0

        mutating func block(indent: Int) throws -> YAML {
            guard i < lines.count else { return .scalar("") }
            return lines[i].text.hasPrefix("- ") || lines[i].text == "-" ? try list(indent: indent) : try map(indent: indent)
        }

        mutating func list(indent: Int) throws -> YAML {
            var items: [YAML] = []
            while i < lines.count, lines[i].indent == indent, lines[i].text.hasPrefix("- ") || lines[i].text == "-" {
                let line = lines[i]
                let rest = line.text == "-" ? "" : String(line.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    i += 1
                    guard i < lines.count, lines[i].indent > indent else { items.append(.scalar("")); continue }
                    items.append(try block(indent: lines[i].indent))
                } else if YAML.keyValue(rest) != nil, !rest.hasPrefix("\""), !rest.hasPrefix("'"), !rest.hasPrefix("[") {
                    // "- key: value" starts a mapping; its other keys line up with "key".
                    lines[i] = Line(indent: indent + 2, text: rest, number: line.number)
                    items.append(try map(indent: indent + 2))
                } else {
                    items.append(try YAML.inline(rest, line: line.number))
                    i += 1
                }
            }
            return .list(items)
        }

        mutating func map(indent: Int) throws -> YAML {
            var entries: [Entry] = []
            while i < lines.count, lines[i].indent == indent {
                let line = lines[i]
                if line.text.hasPrefix("- ") || line.text == "-" {
                    throw YAMLError(line: line.number, message: "a list item here needs a key above it (key:)")
                }
                guard let (key, value) = YAML.keyValue(line.text) else {
                    throw YAMLError(line: line.number, message: "expected 'key: value', found '\(line.text)'")
                }
                if entries.contains(where: { $0.key == key }) {
                    throw YAMLError(line: line.number, message: "'\(key)' appears twice")
                }
                i += 1
                let child: YAML
                if !value.isEmpty {
                    child = try YAML.inline(value, line: line.number)
                } else if i < lines.count, lines[i].indent > indent {
                    child = try block(indent: lines[i].indent)
                } else if i < lines.count, lines[i].indent == indent, lines[i].text.hasPrefix("- ") || lines[i].text == "-" {
                    child = try list(indent: indent) // "key:" then "- item" at the same indent
                } else {
                    child = .scalar("")
                }
                entries.append(Entry(key: key, value: child, line: line.number))
            }
            if i < lines.count, lines[i].indent > indent {
                throw YAMLError(line: lines[i].number, message: "unexpected indentation")
            }
            return .map(entries)
        }
    }

    /// `key: value` or `key:` (value may be empty). Keys may be quoted.
    static func keyValue(_ s: String) -> (String, String)? {
        var quote: Character?
        var chars = Array(s)
        for (i, c) in chars.enumerated() {
            if let q = quote { if c == q { quote = nil }; continue }
            if c == "\"" || c == "'" { quote = c; continue }
            if c == "[" || c == "{" { return nil }
            if c == ":", i + 1 == chars.count || chars[i + 1] == " " {
                var key = String(chars[..<i]).trimmingCharacters(in: .whitespaces)
                if key.count >= 2, let f = key.first, f == "\"" || f == "'", key.last == f { key = String(key.dropFirst().dropLast()) }
                guard !key.isEmpty else { return nil }
                chars = Array(chars[(i + 1)...])
                return (key, String(chars).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// A value on one line: `"quoted"`, `plain`, `[a, b]`, or `{ a: 1, b: 2 }`.
    static func inline(_ s: String, line: Int) throws -> YAML {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") {
            guard t.hasSuffix("]") else { throw YAMLError(line: line, message: "unclosed '['") }
            let inner = String(t.dropFirst().dropLast())
            return .list(try splitTopLevel(inner, line: line).map { try inline($0, line: line) })
        }
        if t.hasPrefix("{") {
            guard t.hasSuffix("}") else { throw YAMLError(line: line, message: "unclosed '{'") }
            var entries: [Entry] = []
            for part in try splitTopLevel(String(t.dropFirst().dropLast()), line: line) {
                guard let (k, v) = keyValue(part) else { throw YAMLError(line: line, message: "expected 'key: value' in '{…}', found '\(part)'") }
                entries.append(Entry(key: k, value: try inline(v, line: line), line: line))
            }
            return .map(entries)
        }
        if let f = t.first, f == "\"" || f == "'" {
            guard t.count >= 2, t.last == f else { throw YAMLError(line: line, message: "unclosed quote") }
            var inner = String(t.dropFirst().dropLast())
            if f == "\"" { inner = inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") }
            else { inner = inner.replacingOccurrences(of: "''", with: "'") }
            return .scalar(inner)
        }
        if t.hasPrefix("&") || t.hasPrefix("*") || t.hasPrefix("!") || t.hasPrefix("|") || t.hasPrefix(">") {
            throw YAMLError(line: line, message: "anchors, tags and multi-line strings aren't supported; quote the value")
        }
        return .scalar(t)
    }

    private static func splitTopLevel(_ s: String, line: Int) throws -> [String] {
        var parts: [String] = []
        var depth = 0
        var quote: Character?
        var current = ""
        for c in s {
            if let q = quote { if c == q { quote = nil }; current.append(c); continue }
            switch c {
            case "\"", "'": quote = c; current.append(c)
            case "[", "{": depth += 1; current.append(c)
            case "]", "}": depth -= 1; current.append(c)
            case "," where depth == 0:
                parts.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            default: current.append(c)
            }
        }
        if quote != nil { throw YAMLError(line: line, message: "unclosed quote") }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { parts.append(last) }
        return parts
    }
}

public struct YAMLError: Error, CustomStringConvertible, Equatable {
    public var line: Int
    public var message: String
    public var description: String { "line \(line): \(message)" }
}
