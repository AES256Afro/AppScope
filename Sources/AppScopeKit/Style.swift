import Foundation

/// ANSI styling; `enabled: false` gives plain text (pipes, files, `NO_COLOR`, the app).
public struct Style: Sendable {
    public let enabled: Bool

    public init(enabled: Bool) { self.enabled = enabled }

    private func wrap(_ s: String, _ code: String) -> String { enabled ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    public func bold(_ s: String) -> String { wrap(s, "1") }
    public func dim(_ s: String) -> String { wrap(s, "2") }
    public func red(_ s: String) -> String { wrap(s, "31") }
    public func green(_ s: String) -> String { wrap(s, "32") }
    public func yellow(_ s: String) -> String { wrap(s, "33") }

    public var ok: String { green("✓") }
    public var bad: String { red("✗") }
    public var warn: String { yellow("!") }
}

extension String {
    /// `/Users/alice/Library/Logs` → `~/Library/Logs` (for the current user only).
    public var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
