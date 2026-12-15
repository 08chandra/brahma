import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 4: the turn-containment logic that needs no real process (unit tier): the registry's waits on a manual clock,
/// records, sweeps over a given table, and the self-test's backoff. The real-process containment tests (escapees, sessions,
/// Seatbelt markers) are `TurnContainmentTests` (process tier, serialized).
@Suite(.scratch) struct TurnContainmentLogicTests {
    /// Fix round 2 (B-N2): a process table that cannot be read rules nothing out: a survivor, and the record is kept.
    @Test func unreadableProcessTableKeepsTheRecord() throws {
        let dir = try tempDir()
        let records = dir.appending(path: "turns")
        let record = TurnRecord(leader: 4242, leaderStart: 1, since: 1, machMarker: "dev.brahma.turn.0123456789abcdef")
        try TurnRecords.add(record, agentId: "a1", in: records)
        let left = try TurnRecords.reap(agentId: "a1", in: records, snapshot: { [] })
        #expect(left.survivors == [-1])
        #expect(try TurnRecords.load(agentId: "a1", in: records) == [record])
        // S4 fix round 1 (I2): a table that could not be read at all (nil, not empty) is the same.
        let unread = try TurnRecords.reap(agentId: "a1", in: records, snapshot: { nil })
        #expect(unread.survivors == [-1])
        #expect(try TurnRecords.load(agentId: "a1", in: records) == [record])
    }


    /// S4 fix round 1 (I2): a finished turn's sweep that cannot read the process table is inconclusive (`-1`), never "nothing
    /// left".
    @Test func sweepWithUnreadableTableIsInconclusive() {
        let containment = TurnContainment(leader: 4242, markerValue: "m", since: 0)
        #expect(containment.sweep(rounds: 2, snapshot: { nil }) == [-1])
        #expect(containment.sweep(rounds: 1, snapshot: { ProcessTable.snapshot() }).isEmpty, "a readable table with nothing of the turn")
    }


    /// Fix round 2 (B-N5): a record that cannot be read is moved aside (never left to block the agent forever); the caller is
    /// told which file it was.
    @Test func corruptRecordIsQuarantined() throws {
        let dir = try tempDir()
        let records = dir.appending(path: "turns")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: records.appending(path: "a1.turn"))
        do {
            _ = try TurnRecords.reap(agentId: "a1", in: records)
            Issue.record("a corrupt record was read")
        } catch let e as TurnRecords.Corrupt {
            #expect(e.path.hasSuffix("a1.turn"))
            #expect(FileManager.default.fileExists(atPath: e.quarantinedTo))
        }
        #expect(!FileManager.default.fileExists(atPath: records.appending(path: "a1.turn").path))
        #expect(try TurnRecords.reap(agentId: "a1", in: records) == TurnLeftovers())
    }


    /// Fix round 2 (B-N6): a failed containment self-test is retried after a backoff, not remembered for the engine's life.
    @Test func selfTestRetriesAfterABackoff() {
        let runs = Counter(), ok = Counter()
        let test = ContainmentSelfTest(run: { runs.add(); return ok.value > 0 }, backoff: 10)
        #expect(!test.check(now: 0)); #expect(runs.value == 1)
        #expect(!test.check(now: 5)); #expect(runs.value == 1, "within the backoff: not re-run")
        ok.add()
        #expect(test.check(now: 11)); #expect(runs.value == 2)
        #expect(test.check(now: 1000)); #expect(runs.value == 2, "a pass is kept")
    }


    @Test func processTableSeesThisProcess() throws {
        let me = try #require(ProcessTable.entry(getpid()))
        #expect(me.pid == getpid()); #expect(me.ppid == getppid()); #expect(me.uid == getuid())
        #expect(ProcessTable.snapshot()?.contains { $0.pid == getpid() } == true)
        #expect(ProcessTable.entry(-5) == nil)
    }


    /// M2: a wait that cannot finish fails closed: on its deadline, or when the waiting task is cancelled (Plan P Task 4: on
    /// a manual awake clock, each poll step moving it, so the deadline is exact and nothing waits).
    @Test func waitFailsClosedOnDeadlineAndCancellation() async throws {
        let clock = ManualAwakeClock()
        let registry = TurnRegistry(clock: clock, sleep: { step in
            try Task.checkCancellation()
            clock.advance(by: step)
            await Task.yield()
        })
        try await registry.claim("a1", deadline: .seconds(5))   // an in-flight turn that never ends
        let before = clock.now
        await #expect(throws: TurnError.self) { _ = try await registry.waitUntilGone("a1", records: nil, deadline: .milliseconds(200)) }
        #expect(clock.now - before >= .milliseconds(200) && clock.now - before < .milliseconds(260), "failed on its deadline, not before")
        let cancelled = Signal()
        let waiter = Task {
            await cancelled.wait()
            return try await registry.waitUntilGone("a1", records: nil, deadline: .seconds(30))
        }
        waiter.cancel()
        cancelled.fire()
        await #expect(throws: CancellationError.self) { _ = try await waiter.value }
        // M3: claiming is "nothing running, then begin" in one step: a second claim waits for the first to end.
        await #expect(throws: TurnError.self) { try await registry.claim("a1", deadline: .milliseconds(200)) }
        registry.end("a1", survivors: [])
        try await registry.claim("a1", deadline: .seconds(1))
        registry.end("a1", survivors: [])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
