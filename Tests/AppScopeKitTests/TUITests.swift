import Foundation
import Testing
@testable import AppScopeKit

@Suite struct TUITests {
    func procs(_ cpu: [Double]) -> [ProcessSnapshot] {
        cpu.enumerated().map { i, c in
            ProcessSnapshot(pid: Int32(100 + i), ppid: 1, uid: 501, user: "demo", name: "proc\(i)",
                            executablePath: "/usr/bin/proc\(i)", cpuPercent: c)
        }
    }

    @Test func decodesKeysAndSequences() {
        #expect(TUIKey.decode([0x1B, 0x5B, 0x41, 0x1B, 0x5B, 0x42]) == [.up, .down])
        #expect(TUIKey.decode([0x1B, 0x5B, 0x35, 0x7E, 0x1B, 0x5B, 0x36, 0x7E]) == [.pageUp, .pageDown])
        #expect(TUIKey.decode([0x1B, 0x4F, 0x48]) == [.home])
        #expect(TUIKey.decode([0x1B]) == [.escape])
        #expect(TUIKey.decode([0x03, 0x0D, 0x7F]) == [.ctrlC, .enter, .backspace])
        #expect(TUIKey.decode(Array("q/é".utf8)) == [.char("q"), .char("/"), .char("é")])
    }

    @Test func selectionFollowsItsProcessAcrossResorts() {
        var s = TUIState()
        s.update(procs([5, 1, 3]))
        #expect(s.rows.map(\.pid) == [100, 102, 101])
        _ = s.handle(.down, pageSize: 10)
        #expect(s.selectedPID == 102)
        // proc2 becomes the busiest: the selection stays on it although its row moved.
        s.update(procs([5, 1, 9]))
        #expect(s.rows.first?.pid == 102)
        #expect(s.selectedPID == 102)
        #expect(s.selectedIndex == 0)
    }

    @Test func filterEditsAndCancels() {
        var s = TUIState()
        s.update(procs([1, 2, 3]))
        _ = s.handle(.char("/"), pageSize: 10)
        for c in "proc1" { _ = s.handle(.char(c), pageSize: 10) }
        #expect(s.rows.map(\.pid) == [101])
        _ = s.handle(.backspace, pageSize: 10)
        #expect(s.filterText == "proc")
        _ = s.handle(.escape, pageSize: 10)
        #expect(s.filterText.isEmpty)
        #expect(s.mode == .list)
        #expect(s.rows.count == 3)
    }

    @Test func enterLoadsAndLateResultsAreIgnored() {
        var s = TUIState()
        s.update(procs([1, 2]))
        #expect(s.handle(.enter, pageSize: 10) == .load(pid: 101, page: .profile))
        #expect(s.handle(.char("l"), pageSize: 10) == .load(pid: 101, page: .logs))
        s.loaded(["profile text"], pid: 101, page: .profile) // arrived after the switch to logs
        #expect(s.detailLines.first?.hasPrefix("Reading") == true)
        s.loaded(["a", "b"], pid: 101, page: .logs)
        #expect(s.detailLines == ["a", "b"])
        #expect(s.handle(.escape, pageSize: 10) == TUIState.Effect.none)
        #expect(s.handle(.char("q"), pageSize: 10) == .quit)
    }

    @Test func screenFitsTheTerminal() {
        var s = TUIState()
        s.update(procs(Array(repeating: 1, count: 200)))
        for _ in 0..<150 { _ = s.handle(.down, pageSize: TUIScreen.listHeight(24)) }
        let lines = TUIScreen.render(&s, width: 80, height: 24, color: false)
        #expect(lines.count == 24)
        #expect(lines.allSatisfy { $0.count <= 80 })
        // The selected row (marked with ">" without color) is on screen.
        #expect(lines.contains { $0.hasPrefix(">") && $0.contains("proc150") })
    }

    @Test func fitVisibleKeepsColorCodesOutOfTheCount() {
        let s = "\u{1B}[31mERROR\u{1B}[0m something long"
        let out = TUIScreen.fitVisible(s, width: 8)
        #expect(out.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression) == "ERROR so")
    }
}
