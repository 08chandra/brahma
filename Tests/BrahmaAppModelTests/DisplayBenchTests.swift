import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaAppModel

/// Plan G (spec §9): the display gate's budgets (`DisplayBudgets`). Run with `BRAHMA_BENCH=1` (release build for the pinned
/// numbers); each prints its measurement.
@Suite(.scratch, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_BENCH"] == "1")) struct DisplayBenchTests {
    static func values(_ n: Int) -> [(name: String, value: String)] {
        (0..<n).map { ("SECRET_\($0)", "Qz\($0)x" + String(repeating: "k", count: 8) + "\($0 * 7919)") }
    }

    static func ms(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Until G6 builds the backlog projection, its stand-in: 2000 rows of a title, an assignee and a blocked reason, each
    /// `line`d, cold and then from the memo.
    /// The budgets are pinned for a release build (spec §9); a debug build is about ten times slower, so it gets ten times
    /// the room (the numbers are printed either way and recorded in spec §14).
    static func within(_ ms: Double, _ budget: Double) -> Bool {
        #if DEBUG
        return ms <= budget * 20
        #else
        return ms <= budget * 2
        #endif
    }

    @Test func backlogProjection() {
        let gate = DisplayGate(knownValues: Self.values(10))
        let rows = (0..<DisplayBudgets.backlogRows).map { ["Item \($0): wire the deploy key for staging", "agent-\($0 % 40)", "waits on R-\($0)"] }
        let memo = ShownMemo<[[Shown]]>()
        let raw = rows.description
        func project() -> [[Shown]] { memo.value(fingerprint: gate.fingerprint, raw: raw) { rows.map { $0.map { gate.line($0) } } } }
        let cold = Self.ms { _ = project() }
        let warm = Self.ms { _ = project() }
        print("DisplayBench backlog cold \(cold) ms, warm \(warm) ms")
        #expect(Self.within(cold, DisplayBudgets.backlogColdMs) && Self.within(warm, DisplayBudgets.backlogWarmMs))
    }

    @Test func tail() {
        let gate = DisplayGate(knownValues: Self.values(10))
        let lines = (0..<DisplayBudgets.tailLines).map { "[\($0)] GET /api/items/\($0) 200 in \($0 % 17) ms" }
        let t = Self.ms { _ = gate.lines(lines) }
        print("DisplayBench tail \(t) ms")
        #expect(Self.within(t, DisplayBudgets.tailMs))
    }

    @Test func rebuild() {
        let values = Self.values(DisplayBudgets.rebuildValues)
        let t = Self.ms { _ = DisplayGate(knownValues: values) }
        print("DisplayBench rebuild \(t) ms")
        #expect(Self.within(t, DisplayBudgets.rebuildMs))
    }
}
