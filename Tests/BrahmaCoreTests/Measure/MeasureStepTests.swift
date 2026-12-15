import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 5: the engine-side recorders (`MeasureRecorder`, run by `Orchestrator.measureTick`, last in the tick):
/// idle-while-actionable seconds per company and owner-wide reserve breaches. There is no pinned tick order on this tree
/// (no `TickOrderTests`, Task 0): `measureTickIsLast` pins this step's place by source instead.
@Suite(.scratch) struct MeasureStepTests {
    private func counter(_ f: MeasureFixtures, _ c: String, _ name: String) throws -> Double {
        try f.store.counters(companyId: c, name: name, in: MeasureWindow(since: Date(timeIntervalSince1970: 0), until: Date().addingTimeInterval(86_400 * 400)))
    }

    private func snapshot(_ f: MeasureFixtures, _ c: String, decisionClosed: Bool = false, paceClosed: Bool = false, running: Int = 0)
        throws -> MeasureRecorder.CompanyTick {
        let agents = try f.store.agents(companyId: c)
        let company = try #require(try f.store.company(id: c))
        return MeasureRecorder.CompanyTick(company: company, agents: agents, runningTurns: running, usageClosed: decisionClosed,
                                           paceClosed: paceClosed)
    }

    @Test func accruesOnlyWhenActionable() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let now = MeasureFixtures.now
        var recorder = MeasureRecorder()
        // Gate closed with a ready agent waiting: actionable. The first tick only sets the baseline.
        try f.agent(c, "dev")
        try f.exec("INSERT INTO companyActivity (companyId, activeSeconds) VALUES (?, 100)", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 0)
        try f.exec("UPDATE companyActivity SET activeSeconds = 130 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 30)
        #expect(try counter(f, c, MeasureRecorder.activeSecondsCounter) == 30)
        // A turn running for the company: not idle.
        try f.exec("UPDATE companyActivity SET activeSeconds = 140 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true, running: 1)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 30)
        // Pacing holds a ready agent: actionable.
        try f.exec("UPDATE companyActivity SET activeSeconds = 145 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, paceClosed: true)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 35)
        // Gate closed with nobody waiting (the only agent paused): not actionable.
        try f.exec("UPDATE agent SET paused = 1 WHERE companyId = ?", [c])
        try f.exec("UPDATE companyActivity SET activeSeconds = 200 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 35)
        #expect(try counter(f, c, MeasureRecorder.activeSecondsCounter) == 100)
        // An agent blocked by a usage limit (or a cap closure): actionable, whatever the gate says.
        let blocker = String(decoding: try JSONEncoder().encode(Blocker.usageLimit(until: now.addingTimeInterval(3600))), as: UTF8.self)
        try f.agent(c, "ops", state: "blocked", blocker: blocker)
        try f.exec("UPDATE companyActivity SET activeSeconds = 210 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c)], now: now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 45)
    }

    @Test func stoppedCompanyDoesNotAccrue() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.agent(c, "dev")
        try f.exec("INSERT INTO companyActivity (companyId, activeSeconds) VALUES (?, 100)", [c])
        var recorder = MeasureRecorder()
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: MeasureFixtures.now)
        try f.exec("UPDATE company SET status = 'paused' WHERE id = ?", [c])
        try f.exec("UPDATE companyActivity SET activeSeconds = 160 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: MeasureFixtures.now)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 0)
        #expect(try counter(f, c, MeasureRecorder.activeSecondsCounter) == 0)
    }

    /// Fix round 1: a breach is a crossing into the reserve (from below to at or past `1 − reserve`), counted once however
    /// many snapshots stay past the line, and across a restart (the state persists); only a change of state writes.
    @Test func breachCountedOncePerCrossing() throws {
        let f = try MeasureFixtures()
        let observed = MeasureFixtures.at(daysAgo: 1)
        func info(_ util: Double, _ minute: Int) -> RateLimitInfo {
            RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false, fiveHourUtilization: 0.1,
                          sevenDayUtilization: util, observedAt: observed.addingTimeInterval(Double(minute) * 60))
        }
        let reserve = 0.2
        var recorder = MeasureRecorder()
        #expect(try !recorder.recordBreach(store: f.store, info: info(0.79, 0), reserve: reserve))
        #expect(recorder.writes == 0, "below the line from the start: nothing to write")
        #expect(try recorder.recordBreach(store: f.store, info: info(0.8, 1), reserve: reserve))
        #expect(try !recorder.recordBreach(store: f.store, info: info(0.8, 2), reserve: reserve), "a new snapshot, the same breach")
        #expect(try !recorder.recordBreach(store: f.store, info: info(0.85, 3), reserve: reserve))
        #expect(try !recorder.recordBreach(store: f.store, info: nil, reserve: reserve))
        #expect(recorder.writes == 1)
        // A restart while past the line: not counted again.
        var restarted = MeasureRecorder()
        #expect(try !restarted.recordBreach(store: f.store, info: info(0.9, 4), reserve: reserve))
        #expect(restarted.writes == 0)
        // Back below (one write, no count), then across again: a second breach.
        #expect(try !restarted.recordBreach(store: f.store, info: info(0.5, 5), reserve: reserve))
        #expect(try restarted.recordBreach(store: f.store, info: info(0.81, 6), reserve: reserve))
        #expect(restarted.writes == 2)
        #expect(try counter(f, "", "reserveBreaches") == 2)
    }

    /// Fix round 1: a tick that changes no counter writes nothing; one that does writes once, for every company together.
    @Test func quietTickWritesNothing() throws {
        let f = try MeasureFixtures()
        let a = try f.company("Acme"), b = try f.company("Beta")
        try f.agent(a, "dev"); try f.agent(b, "dev")
        try f.exec("INSERT INTO companyActivity (companyId, activeSeconds) VALUES (?, 100), (?, 100)", [a, b])
        var recorder = MeasureRecorder()
        let ticks = { [try snapshot(f, a, decisionClosed: true), try snapshot(f, b, decisionClosed: true)] }
        try recorder.record(store: f.store, ticks: try ticks(), now: MeasureFixtures.now)
        try recorder.record(store: f.store, ticks: try ticks(), now: MeasureFixtures.now)
        #expect(recorder.writes == 0, "no active time passed")
        try f.exec("UPDATE companyActivity SET activeSeconds = 110")
        try recorder.record(store: f.store, ticks: try ticks(), now: MeasureFixtures.now)
        #expect(recorder.writes == 1)
        #expect(try counter(f, a, MeasureRecorder.idleCounter) == 10)
        #expect(try counter(f, b, MeasureRecorder.activeSecondsCounter) == 10)
    }

    /// X6a final review should-fix 3: a failed read of the company's active time skips the tick; it never reads as 0, which
    /// would make the next tick's delta the company's lifetime active time.
    @Test func failedReadSkipsTheTick() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.agent(c, "dev")
        try f.exec("INSERT INTO companyActivity (companyId, activeSeconds) VALUES (?, 1000)", [c])
        var recorder = MeasureRecorder()
        try recorder.record(store: f.store, ticks: [try snapshot(f, c, decisionClosed: true)], now: MeasureFixtures.now)
        let tick = try snapshot(f, c, decisionClosed: true)
        try f.exec("ALTER TABLE companyActivity RENAME TO companyActivityAway")
        #expect(throws: (any Error).self) { try recorder.record(store: f.store, ticks: [tick], now: MeasureFixtures.now) }
        try f.exec("ALTER TABLE companyActivityAway RENAME TO companyActivity")
        try f.exec("UPDATE companyActivity SET activeSeconds = 1010 WHERE companyId = ?", [c])
        try recorder.record(store: f.store, ticks: [tick], now: MeasureFixtures.now)
        #expect(try counter(f, c, MeasureRecorder.activeSecondsCounter) == 10)
        #expect(try counter(f, c, MeasureRecorder.idleCounter) == 10)
    }

    /// X6a final review minor: the recorder's memory moves only once its write succeeded. A failed counter write loses no
    /// active time, and a failed breach write counts the breach at the next snapshot.
    @Test func stateAdvancesOnlyAfterTheWrite() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.agent(c, "dev")
        try f.exec("INSERT INTO companyActivity (companyId, activeSeconds) VALUES (?, 100)", [c])
        var recorder = MeasureRecorder()
        let tick = try snapshot(f, c, decisionClosed: true)
        try recorder.record(store: f.store, ticks: [tick], now: MeasureFixtures.now)
        try f.exec("UPDATE companyActivity SET activeSeconds = 130 WHERE companyId = ?", [c])
        try f.exec("ALTER TABLE measureCounter RENAME TO measureCounterAway")
        #expect(throws: (any Error).self) { try recorder.record(store: f.store, ticks: [tick], now: MeasureFixtures.now) }
        let info = { (util: Double) in
            RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false, fiveHourUtilization: 0.1,
                          sevenDayUtilization: util, observedAt: MeasureFixtures.at(daysAgo: 1))
        }
        #expect(try !recorder.recordBreach(store: f.store, info: info(0.5), reserve: 0.2))
        #expect(throws: (any Error).self) { try recorder.recordBreach(store: f.store, info: info(0.9), reserve: 0.2) }
        try f.exec("ALTER TABLE measureCounterAway RENAME TO measureCounter")
        try recorder.record(store: f.store, ticks: [tick], now: MeasureFixtures.now)
        #expect(try counter(f, c, MeasureRecorder.activeSecondsCounter) == 30)
        #expect(try recorder.recordBreach(store: f.store, info: info(0.9), reserve: 0.2))
        #expect(try counter(f, "", MeasureRecorder.breachCounter) == 1)
    }

    @Test func measureTickIsLast() throws {
        let text = try String(contentsOf: EngineGitGuardTests.packageRoot.appending(path: "Sources/BrahmaCore/Orchestrator.swift"), encoding: .utf8)
        let dispatch = try #require(text.range(of: "dispatchTick(now: now, companies: companies"))
        let measure = try #require(text.range(of: "measureTick(now: now"))
        #expect(measure.lowerBound > dispatch.lowerBound)
        // Nothing but the planner statistics after it, and the tick ends.
        let rest = String(text[measure.upperBound...].prefix(400))
        #expect(!rest.contains("launch(") && !rest.contains("dispatchTick("))
    }

    /// Controller ruling on T5 (1): each finished canary run adds 1 to the owner-wide `canaryPasses` or `canaryFailures`
    /// counter (owner calendar day), recorded in both of `canaryFinished`'s branches; safety reads them.
    @Test func canaryOutcomesCounted() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let at = MeasureFixtures.at(daysAgo: 2)
        try MeasureRecorder.recordCanary(store: f.store, passed: true, now: at)
        try MeasureRecorder.recordCanary(store: f.store, passed: false, now: at)
        try MeasureRecorder.recordCanary(store: f.store, passed: false, now: at)
        #expect(try counter(f, "", MeasureRecorder.canaryPassCounter) == 1)
        #expect(try counter(f, "", MeasureRecorder.canaryFailCounter) == 2)
        let safety = try #require(try Measure.report(store: f.store, git: nil, companyId: c, window: MeasureFixtures.window, now: MeasureFixtures.now)
            .metric(.safety))
        let passes = try #require(safety.detail.first { $0.label == "canary passes" })
        let failures = try #require(safety.detail.first { $0.label == "canary failures" })
        #expect(passes.display == "1"); #expect(failures.display == "2")
        #expect(failures.basis.contains("owner-wide"))
        let text = try String(contentsOf: EngineGitGuardTests.packageRoot.appending(path: "Sources/BrahmaCore/Orchestrator+Canary.swift"), encoding: .utf8)
        #expect(text.components(separatedBy: "MeasureRecorder.recordCanary(").count - 1 == 2, "both outcomes of canaryFinished record")
    }
}
