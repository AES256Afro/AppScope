import Foundation

/// The state and drawing for `appscope tui`, kept apart from the terminal so it can be tested.
/// The CLI owns raw mode, the alternate screen and the refresh loop; this only turns key presses
/// into state changes and state into lines of text.
public enum TUIKey: Equatable, Sendable {
    case up, down, pageUp, pageDown, home, end, enter, escape, backspace, tab
    case char(Character)
    case ctrlC

    /// Decodes the bytes of one read from a raw-mode terminal. A read can hold several keys
    /// (fast typing, a paste), so this returns all of them in order.
    public static func decode(_ bytes: [UInt8]) -> [TUIKey] {
        var keys: [TUIKey] = []
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x1B {
                // CSI (ESC [) or SS3 (ESC O) sequences for arrows, Home, End, Page Up/Down.
                if i + 2 < bytes.count, bytes[i + 1] == 0x5B || bytes[i + 1] == 0x4F {
                    let c = bytes[i + 2]
                    switch c {
                    case 0x41: keys.append(.up); i += 3; continue
                    case 0x42: keys.append(.down); i += 3; continue
                    case 0x48: keys.append(.home); i += 3; continue
                    case 0x46: keys.append(.end); i += 3; continue
                    case 0x43, 0x44: i += 3; continue // right/left: unused
                    default:
                        // ESC [ n ~ : 1/7 Home, 4/8 End, 5 Page Up, 6 Page Down.
                        var j = i + 2
                        var n = 0
                        while j < bytes.count, (0x30...0x39).contains(bytes[j]) { n = n * 10 + Int(bytes[j] - 0x30); j += 1 }
                        if j < bytes.count, bytes[j] == 0x7E {
                            switch n {
                            case 1, 7: keys.append(.home)
                            case 4, 8: keys.append(.end)
                            case 5: keys.append(.pageUp)
                            case 6: keys.append(.pageDown)
                            default: break
                            }
                            i = j + 1
                            continue
                        }
                    }
                }
                keys.append(.escape)
                i += 1
                continue
            }
            switch b {
            case 0x03: keys.append(.ctrlC)
            case 0x0D, 0x0A: keys.append(.enter)
            case 0x7F, 0x08: keys.append(.backspace)
            case 0x09: keys.append(.tab)
            case 0x20...0x7E: keys.append(.char(Character(UnicodeScalar(b))))
            default:
                // UTF-8 text typed into the filter: take the whole scalar.
                let len = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
                if len > 1, i + len <= bytes.count,
                   let s = String(bytes: bytes[i..<(i + len)], encoding: .utf8), let ch = s.first {
                    keys.append(.char(ch))
                    i += len
                    continue
                }
            }
            i += 1
        }
        return keys
    }
}

public struct TUIState: Sendable {
    public enum Mode: Equatable, Sendable {
        case list
        /// Typing into the filter; Enter keeps it, Escape restores the previous text.
        case filtering(previous: String)
        case detail(pid: Int32, page: DetailPage)
    }

    public enum DetailPage: Equatable, Sendable { case profile, logs }

    /// What the loop should do after a key.
    public enum Effect: Equatable, Sendable {
        case none, quit
        /// Load the profile (or logs) of this process in the background.
        case load(pid: Int32, page: DetailPage)
    }

    public var mode: Mode = .list
    public var query: ProcessQuery
    public var onlyMine = false
    /// Every process from the last sample, before filtering.
    public private(set) var all: [ProcessSnapshot] = []
    /// Filtered and sorted.
    public private(set) var rows: [ProcessSnapshot] = []
    /// The selected PID follows its process when the order changes between samples.
    public private(set) var selectedPID: Int32?
    public private(set) var top = 0
    /// Lines of the detail page and how far it is scrolled.
    public var detailLines: [String] = []
    public var detailTop = 0
    public var message: String?

    public init(query: ProcessQuery = ProcessQuery()) { self.query = query }

    public var filterText: String { query.text ?? "" }

    public var selectedIndex: Int? {
        guard let selectedPID else { return rows.isEmpty ? nil : 0 }
        return rows.firstIndex { $0.pid == selectedPID } ?? (rows.isEmpty ? nil : 0)
    }

    public mutating func update(_ processes: [ProcessSnapshot], now: Date = Date()) {
        all = processes
        applyQuery(now: now)
    }

    mutating func applyQuery(now: Date = Date()) {
        var q = query
        q.limit = nil
        if onlyMine { q.user = NSUserName() }
        rows = q.apply(all, now: now)
        if let pid = selectedPID, !rows.contains(where: { $0.pid == pid }) { selectedPID = rows.first?.pid }
        if selectedPID == nil { selectedPID = rows.first?.pid }
    }

    /// Keeps the selection on screen for a list area of `height` rows.
    public mutating func scroll(height: Int) {
        guard height > 0, let i = selectedIndex else { top = 0; return }
        if i < top { top = i }
        if i >= top + height { top = i - height + 1 }
        top = max(0, min(top, max(0, rows.count - height)))
    }

    private mutating func move(by delta: Int) {
        guard !rows.isEmpty else { return }
        let i = min(max(0, (selectedIndex ?? 0) + delta), rows.count - 1)
        selectedPID = rows[i].pid
    }

    /// Applies a key. `pageSize` is the number of list rows on screen.
    public mutating func handle(_ key: TUIKey, pageSize: Int) -> Effect {
        message = nil
        if key == .ctrlC { return .quit }
        switch mode {
        case .filtering(let previous):
            switch key {
            case .enter: mode = .list
            case .escape:
                query.text = previous.isEmpty ? nil : previous
                mode = .list
                applyQuery()
            case .backspace:
                var t = filterText
                if !t.isEmpty { t.removeLast() }
                query.text = t.isEmpty ? nil : t
                applyQuery()
            case .char(let c):
                query.text = filterText + String(c)
                applyQuery()
            default: break
            }
            return .none

        case .detail(let pid, let page):
            switch key {
            case .escape, .char("q"), .char("h"), .backspace: mode = .list
            case .up, .char("k"): detailTop = max(0, detailTop - 1)
            case .down, .char("j"): detailTop += 1
            case .pageUp: detailTop = max(0, detailTop - pageSize)
            case .pageDown, .char(" "): detailTop += pageSize
            case .home, .char("g"): detailTop = 0
            case .end, .char("G"): detailTop = max(0, detailLines.count - pageSize)
            case .char("l") where page == .profile, .tab where page == .profile:
                return open(pid, .logs)
            case .char("p") where page == .logs, .tab where page == .logs:
                return open(pid, .profile)
            case .char("r"): return open(pid, page)
            default: break
            }
            detailTop = min(detailTop, max(0, detailLines.count - pageSize))
            return .none

        case .list:
            switch key {
            case .char("q"), .escape: return .quit
            case .up, .char("k"): move(by: -1)
            case .down, .char("j"): move(by: 1)
            case .pageUp: move(by: -max(1, pageSize - 1))
            case .pageDown, .char(" "): move(by: max(1, pageSize - 1))
            case .home, .char("g"): move(by: -rows.count)
            case .end, .char("G"): move(by: rows.count)
            case .char("/"): mode = .filtering(previous: filterText)
            case .char("s"):
                let all = SortKey.allCases
                let next = all[((all.firstIndex(of: query.sort) ?? 0) + 1) % all.count]
                query.sort = next
                query.descending = nil
                message = "Sorted by \(next.rawValue)"
                applyQuery()
            case .char("r"):
                query.descending = !(query.descending ?? query.sort.defaultDescending)
                applyQuery()
            case .char("m"):
                onlyMine.toggle()
                message = onlyMine ? "Only your processes" : "All users"
                applyQuery()
            case .enter, .char("p"):
                if let pid = selectedPID { return open(pid, .profile) }
            case .char("l"):
                if let pid = selectedPID { return open(pid, .logs) }
            default: break
            }
            return .none
        }
    }

    private mutating func open(_ pid: Int32, _ page: DetailPage) -> Effect {
        mode = .detail(pid: pid, page: page)
        detailLines = [page == .profile ? "Profiling PID \(pid)…" : "Reading the last 10 minutes of logs for PID \(pid)…"]
        detailTop = 0
        return .load(pid: pid, page: page)
    }

    /// Called when a background load finishes. Ignored if the user has moved on.
    public mutating func loaded(_ lines: [String], pid: Int32, page: DetailPage) {
        guard mode == .detail(pid: pid, page: page) else { return }
        detailLines = lines.isEmpty ? ["(nothing to show)"] : lines
        if page == .logs { detailTop = 0; detailTop = max(0, detailLines.count - 1) }
    }
}

public enum TUIScreen {
    /// Rows the process list gets on a screen of `height` lines: title, header, status and help.
    public static func listHeight(_ height: Int) -> Int { max(1, height - 4) }

    /// The whole screen as `height` lines, each at most `width` visible characters.
    public static func render(_ state: inout TUIState, width: Int, height: Int, color: Bool, now: Date = Date()) -> [String] {
        let width = max(20, width), height = max(6, height)
        func bold(_ s: String) -> String { color ? "\u{1B}[1m\(s)\u{1B}[0m" : s }
        func dim(_ s: String) -> String { color ? "\u{1B}[2m\(s)\u{1B}[0m" : s }
        func inverse(_ s: String) -> String { color ? "\u{1B}[7m\(s)\u{1B}[0m" : "> " + s.dropFirst(2) }
        func fit(_ s: String) -> String {
            let c = Array(s)
            return c.count > width ? String(c.prefix(width - 1)) + "…" : s + String(repeating: " ", count: width - c.count)
        }

        var lines: [String] = []
        let time = DateFormatter.localizedString(from: now, dateStyle: .none, timeStyle: .medium)

        if case .detail(let pid, let page) = state.mode {
            let name = state.all.first { $0.pid == pid }?.name ?? "exited"
            lines.append(bold(fit("\(AppScope.productName) · PID \(pid) \(name) · \(page == .profile ? "Profile" : "Logs (last 10 min)") · \(time)")))
            let body = height - 2
            let start = min(state.detailTop, max(0, state.detailLines.count - body))
            for l in state.detailLines.dropFirst(start).prefix(body) { lines.append(fitVisible(l, width: width)) }
            while lines.count < height - 1 { lines.append("") }
            let other = page == .profile ? "l logs" : "p profile"
            lines.append(dim(fit("↑↓ scroll · space page · \(other) · r reload · Esc back · Ctrl-C quit")))
            return lines
        }

        let sortArrow = (state.query.descending ?? state.query.sort.defaultDescending) ? "↓" : "↑"
        var title = "\(AppScope.productName) · \(state.rows.count) of \(state.all.count) processes · sort \(state.query.sort.rawValue)\(sortArrow)"
        if state.onlyMine { title += " · mine" }
        title += " · \(time)"
        lines.append(bold(fit(title)))

        let pathWidth = max(0, width - 61)
        func row(_ cols: [String]) -> String {
            let fixed = [(cols[0], 7, true), (cols[1], 10, false), (cols[2], 7, true), (cols[3], 7, true),
                         (cols[4], 8, true), (cols[5], 18, false)]
            var s = ""
            for (text, w, right) in fixed {
                let t = Format.truncateMiddle(text, to: w)
                let pad = String(repeating: " ", count: max(0, w - t.count))
                s += (right ? pad + t : t + pad) + " "
            }
            if pathWidth > 0 { s += Format.truncateMiddle(cols[6], to: pathWidth) }
            return fit(s)
        }
        lines.append(bold(row(["PID", "USER", "CPU%", "MEM", "UPTIME", "NAME", "PATH"])))

        let listHeight = listHeight(height)
        state.scroll(height: listHeight)
        let sel = state.selectedIndex
        for (i, p) in state.rows.enumerated().dropFirst(state.top).prefix(listHeight) {
            let text = row([String(p.pid), p.user, Format.percent(p.cpuPercent), Format.bytes(p.memoryBytes),
                            Format.duration(p.uptime(now: now)), p.name + (p.isTranslated ? " [Rosetta]" : ""),
                            p.executablePath ?? "-"])
            lines.append(i == sel ? inverse(text) : text)
        }
        while lines.count < height - 2 { lines.append("") }

        switch state.mode {
        case .filtering: lines.append(fit("Filter: \(state.filterText)▏  (Enter keep · Esc cancel)"))
        default:
            let restricted = state.rows.filter(\.isRestricted).count
            var status = state.message ?? (state.filterText.isEmpty ? "" : "Filter: \(state.filterText)")
            if state.message == nil, restricted > 0 {
                status += (status.isEmpty ? "" : " · ") + "\(restricted) restricted (other users' processes)"
            }
            lines.append(fit(status))
        }
        lines.append(dim(fit("↑↓ move · Enter profile · l logs · / filter · s sort · r reverse · m mine · q quit")))
        return lines
    }

    /// Clips a line that may hold ANSI color codes to `width` visible characters.
    static func fitVisible(_ line: String, width: Int) -> String {
        var out = ""
        var visible = 0
        var inEscape = false
        for ch in line {
            if inEscape {
                out.append(ch)
                if ch.isLetter { inEscape = false }
                continue
            }
            if ch == "\u{1B}" { inEscape = true; out.append(ch); continue }
            if ch == "\t" { let n = 4 - visible % 4; if visible + n > width { break }; out += String(repeating: " ", count: n); visible += n; continue }
            if visible >= width { break }
            out.append(ch)
            visible += 1
        }
        return out.contains("\u{1B}") ? out + "\u{1B}[0m" : out
    }
}
