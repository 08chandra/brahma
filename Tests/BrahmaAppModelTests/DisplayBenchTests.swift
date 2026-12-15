import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G (spec §9): the display gate's budgets (`DisplayBudgets`). Run with `BRAHMA_BENCH=1` (release build for the pinned
/// numbers); each prints its measurement.
@Suite(.scratch, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_BENCH"] == "1"))
struct DisplayBenchTests {
    static func values(_ n: Int) -> [(name: String, value: String)] {
        (0..<n).map { ("SECRET_\($0)", "Qz\($0)x" + String(repeating: "k", count: 8) + "\($0 * 7919)") }
    }

    static func ms(_ body: () -> Void) -> Double {
        let start = SuspendingClock.now
        body()
        let d = SuspendingClock.now - start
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

    /// The gate build with the 3 KB PEM in a debug build (`backlogRowsWithPEM`).
    static let gateBuildDebugMs = 200.0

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

    /// Plan G6: the real backlog projection (`ShownRows.backlog` through `ShownMemo`, as `AppModel.backlogRows`): 2000 rows
    /// with a unique key and title, 40 handles, 4 teams, 3 types, a review flag on every tenth; cold, then from the memo
    /// (the memo key built each time, as every render builds it).
    @Test func backlogRows() {
        let gate = DisplayGate(knownValues: Self.values(10))
        let rows: [ItemRow] = (0..<DisplayBudgets.backlogRows).map { i in
            ItemRow(id: "id-\(i)", key: "ACME-\(i)", title: "Item \(i): wire the deploy key for staging", type: ["task", "bug", "story"][i % 3],
                    depth: i % 3, status: .ready, statusTitle: "Ready", priority: i % 4, priorityLabel: "P\(i % 4)", tier: "M",
                    assignee: "agent-\(i % 40)", reviewer: i % 2 == 0 ? "lead-\(i % 5)" : nil, team: "team-\(i % 4)", sprintName: nil,
                    checkLabel: "Check passed", intensityChip: nil, intensity: .auto, unconfirmedNote: nil,
                    reviewFlags: i % 10 == 0 ? ["touches CI config"] : [], blockedReason: nil, hasChildren: false)
        }
        let memo = ShownMemo<[ShownItemRow]>()
        func project() -> [ShownItemRow] {
            memo.value(fingerprint: gate.fingerprint, raw: ShownRows.memoKey(rows)) { ShownRows.backlog(rows, gate: gate) }
        }
        let cold = Self.ms { _ = project() }
        let warm = Self.ms { _ = project() }
        print("DisplayBench backlogRows cold \(cold) ms, warm \(warm) ms")
        #expect(Self.within(cold, DisplayBudgets.backlogColdMs) && Self.within(warm, DisplayBudgets.backlogWarmMs))
    }

    /// G6–G9 fix round 1 (MUST 2): a 3 KB PEM key (64-column body, deterministic) as a stored value.
    static let pem3k: String = {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var x: UInt64 = 0x9E3779B97F4A7C15
        let body = (0..<46).map { _ in
            String((0..<64).map { _ in
                x ^= x << 13; x ^= x >> 7; x ^= x << 17
                return alphabet[Int(x % 64)]
            })
        }
        return (["-----BEGIN RSA PRIVATE KEY-----"] + body + ["-----END RSA PRIVATE KEY-----"]).joined(separator: "\n")
    }()

    static func benchRows(_ n: Int = DisplayBudgets.backlogRows) -> [ItemRow] {
        (0..<n).map { i in
            ItemRow(id: "id-\(i)", key: "ACME-\(i)", title: "Item \(i): wire the deploy key for staging", type: ["task", "bug", "story"][i % 3],
                    depth: i % 3, status: .ready, statusTitle: "Ready", priority: i % 4, priorityLabel: "P\(i % 4)", tier: "M",
                    assignee: "agent-\(i % 40)", reviewer: i % 2 == 0 ? "lead-\(i % 5)" : nil, team: "team-\(i % 4)", sprintName: nil,
                    checkLabel: "Check passed", intensityChip: nil, intensity: .auto, unconfirmedNote: nil,
                    reviewFlags: i % 10 == 0 ? ["touches CI config"] : [], blockedReason: nil, hasChildren: false)
        }
    }

    /// G6–G9 fix round 1 (MUST 2): the backlog projection through a gate holding a 3 KB PEM and 10 short values, as
    /// `AppModel.backlogRows` makes it (the per-row memo): cold, warm, and after one row changed.
    @Test func backlogRowsWithPEM() {
        let gateBuild = Self.ms { _ = DisplayGate(knownValues: Self.values(10) + [("PEM", Self.pem3k)]) }
        let gate = DisplayGate(knownValues: Self.values(10) + [("PEM", Self.pem3k)])
        var rows = Self.benchRows()
        let memo = ShownRowMemo<ShownItemRow>()
        func project() -> [ShownItemRow] { ShownRows.backlog(rows, gate: gate, memo: memo) }
        let cold = Self.ms { _ = project() }
        let warm = Self.ms { _ = project() }
        rows[1234].title = "Item 1234: renamed"
        let one = Self.ms { _ = project() }
        print("DisplayBench backlogRowsWithPEM cold \(cold) ms, warm \(warm) ms, one row changed \(one) ms (re-projected \(memo.lastMade)), gate build \(gateBuild) ms")
        #expect(memo.lastMade == 1)
        // Final fix wave (should-fix 8): the gate build with the 3 KB PEM is held to the rebuild budget too.
        // Final fix wave 2: in debug, not `within`'s 20× (600 ms, four times what it costs): the release stop line (2×, 60 ms)
        // scaled by this build's measured debug/release ratio (141–143 ms debug against 47.8 ms release, about 3×), rounded
        // up to 200 ms for a shared machine. A regression of a third breaks it.
        #if DEBUG
        #expect(gateBuild <= Self.gateBuildDebugMs, "gate build \(gateBuild) ms")
        #else
        #expect(Self.within(gateBuild, DisplayBudgets.rebuildMs), "gate build \(gateBuild) ms")
        #endif
        #expect(Self.within(cold, DisplayBudgets.backlogColdMs) && Self.within(warm, DisplayBudgets.backlogWarmMs)
                && Self.within(one, DisplayBudgets.backlogWarmMs))
    }

    /// Re-review minor 7: a 200-line tail through a gate holding a PEM key (the pieces path on every line).
    @Test func tailWithMultiLineValue() {
        let pem = (["-----BEGIN RSA PRIVATE KEY-----"] + LineGateTests.pemBody + ["-----END RSA PRIVATE KEY-----"]).joined(separator: "\n")
        let gate = DisplayGate(knownValues: Self.values(10) + [("PEM", pem)])
        let lines = (0..<DisplayBudgets.tailLines).map { "[\($0)] GET /api/items/\($0) 200 in \($0 % 17) ms" }
        let t = Self.ms { _ = gate.lines(lines) }
        let rebuild = Self.ms { _ = DisplayGate(knownValues: Self.values(DisplayBudgets.rebuildValues) + [("PEM", pem)]) }
        print("DisplayBench tail+PEM \(t) ms, rebuild 50+PEM \(rebuild) ms")
        #expect(Self.within(t, DisplayBudgets.tailMs) && Self.within(rebuild, DisplayBudgets.rebuildMs))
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
