import Foundation

struct UsageError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Minimal argument parser (no dependencies, so the CLI builds on locked-down
/// machines without fetching packages). Supports `--opt value`, `--opt=value`,
/// short aliases, and flags. Commands pull what they need, then `finish()`
/// rejects anything left over.
struct Arguments {
    private var remaining: [String]

    init(_ args: [String]) { remaining = args }

    var isEmpty: Bool { remaining.isEmpty }

    /// Everything not yet consumed, in order (for commands that parse their own tail).
    mutating func takeAll() -> [String] {
        defer { remaining.removeAll() }
        return remaining
    }

    mutating func popCommand() -> String? {
        guard let first = remaining.first, !first.hasPrefix("-") else { return nil }
        remaining.removeFirst()
        return first
    }

    mutating func flag(_ names: String...) -> Bool {
        guard let i = remaining.firstIndex(where: names.contains) else { return false }
        remaining.remove(at: i)
        return true
    }

    mutating func option(_ names: String...) throws -> String? {
        try option(names)
    }

    mutating func number(_ names: String...) throws -> Double? {
        guard let raw = try option(names) else { return nil }
        guard let n = Double(raw), n >= 0 else { throw UsageError("\(names[0]) expects a non-negative number, got '\(raw)'") }
        return n
    }

    func finish() throws {
        if let extra = remaining.first { throw UsageError("unknown argument '\(extra)'") }
    }

    private mutating func option(_ names: [String]) throws -> String? {
        for (i, arg) in remaining.enumerated() {
            if names.contains(arg) {
                guard i + 1 < remaining.count else { throw UsageError("\(arg) needs a value") }
                let value = remaining[i + 1]
                remaining.removeSubrange(i...(i + 1))
                return value
            }
            if let name = names.first(where: { arg.hasPrefix($0 + "=") }) {
                remaining.remove(at: i)
                return String(arg.dropFirst(name.count + 1))
            }
        }
        return nil
    }
}

enum Terminal {
    static var isTTY: Bool { isatty(STDOUT_FILENO) == 1 }
    static var useColor: Bool { isTTY && getenv("NO_COLOR") == nil }

    static func size() -> (columns: Int, rows: Int)? {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 {
            return (Int(ws.ws_col), Int(ws.ws_row))
        }
        if let cols = ProcessInfo.processInfo.environment["COLUMNS"].flatMap(Int.init) {
            return (cols, ProcessInfo.processInfo.environment["LINES"].flatMap(Int.init) ?? 24)
        }
        return nil
    }
}

extension Terminal {
    /// Puts stdin in raw mode (keys, including Ctrl-C, go straight to the child) and
    /// returns a function that restores it. `nil` when stdin isn't a terminal.
    static func enterRawMode() -> (() -> Void)? {
        guard isatty(STDIN_FILENO) == 1 else { return nil }
        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else { return nil }
        var raw = original
        cfmakeraw(&raw)
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { return nil }
        return { var o = original; _ = tcsetattr(STDIN_FILENO, TCSANOW, &o) }
    }
}
