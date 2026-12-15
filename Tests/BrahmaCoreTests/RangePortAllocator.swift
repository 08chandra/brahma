import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A test process's own slice of the preview range (Plan P Task 1): ten ports picked by pid, so two test processes (two
/// worktrees) rarely share one, and a test never takes a port another process's test is about to bind.
struct RangePortAllocator: PortAllocating {
    let base: Int
    let width: Int

    init(base: Int = 47100 + Int(getpid() % 80) * 10, width: Int = 10) {
        self.base = base
        self.width = width
    }

    var range: ClosedRange<Int> { base...(base + width - 1) }

    func allocate(excluding: Set<Int>) throws -> Int {
        try SystemPortAllocator(range: range).allocate(excluding: excluding)
    }
}
