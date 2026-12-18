import AppScopeKit

extension Style {
    /// Color when stdout is a terminal and `NO_COLOR` isn't set.
    static let terminal = Style(enabled: Terminal.useColor)
}
