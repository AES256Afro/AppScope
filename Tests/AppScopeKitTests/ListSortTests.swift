import Testing
@testable import AppScopeKit

@Suite struct ListSortTests {
    struct Row: Equatable { var name: String; var pid: Int32; var cpu: Double; var mem: UInt64 }
    let rows = [
        Row(name: "zsh", pid: 30, cpu: 0, mem: 2),
        Row(name: "Claude", pid: 10, cpu: 9.5, mem: 900),
        Row(name: "claude", pid: 20, cpu: 0, mem: 50),
        Row(name: "Activity Monitor", pid: 40, cpu: 0, mem: 50),
        Row(name: "app10", pid: 50, cpu: 1, mem: 1),
        Row(name: "app9", pid: 60, cpu: 1, mem: 1),
    ]

    func sorted(_ key: ListSort, _ ascending: Bool) -> [Int32] {
        rows.sorted(by: key.order(ascending: ascending, name: \.name, pid: \.pid, cpu: \.cpu, memory: \.mem)).map(\.pid)
    }

    @Test func nameIgnoresCaseAndReadsNumbers() {
        // Finder's order: "Activity Monitor", "app9" before "app10", "claude" and "Claude" side by side.
        #expect(sorted(.name, true) == [40, 60, 50, 20, 10, 30])
        #expect(sorted(.name, false).first == 30)
    }

    @Test func numbersBreakTiesByPIDInBothDirections() {
        #expect(sorted(.cpu, false) == [10, 50, 60, 20, 30, 40])
        #expect(sorted(.cpu, true) == [20, 30, 40, 50, 60, 10])
        #expect(sorted(.memory, false) == [10, 20, 40, 30, 50, 60])
        #expect(sorted(.pid, true) == [10, 20, 30, 40, 50, 60])
    }

    @Test func heldRowsKeepTheirPlacesAndNewOnesGoLast() {
        let before = ListSort.ranks([3, 1, 2], key: \Int.self)
        // A refresh sorted them differently and a new row (4) appeared first.
        #expect(ListSort.held([4, 1, 2, 3], rank: before, key: \Int.self) == [3, 1, 2, 4])
        // A row that left is simply gone.
        #expect(ListSort.held([2, 3], rank: before, key: \Int.self) == [3, 2])
    }

    @Test func naturalDirections() {
        #expect(ListSort.name.naturalAscending && ListSort.pid.naturalAscending)
        #expect(!ListSort.cpu.naturalAscending && !ListSort.memory.naturalAscending)
    }
}
