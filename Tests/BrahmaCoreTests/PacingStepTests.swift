import Foundation
import GRDB
import Testing
@testable import BrahmaCore

/// Plan X1 Task 15: the pacing preset in the tick — the concurrency ceiling over every company, the daily share under
/// `conservative` (weekly-only accounts included), idle audits skipped, and `standard` as today's behaviour. `World` pins
/// `standard` (the fixture of every test written before the preset); these tests set the preset they exercise.
@Suite(.scratch) struct PacingStepTests {
    private func world(_ preset: PacingPresetName, zone: String = "UTC") throws -> World {
        let w = try World()
        try w.store.setPacingPreset(preset)
        try w.store.setOwnerTimeZone(zone)
        return w
    }

    /// A weekly-only snapshot (no five-hour window, as on Ultra), its week resetting in a day and a half so the weekly pace
    /// stays open below 46%.
    private func weekly(_ w: World, _ util: Double) throws {
        let now = w.clock.now
        try w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                fiveHourUtilization: nil, sevenDayUtilization: util, observedAt: now,
                                                sevenDayResetsAt: now.addingTimeInterval(1.5 * 86_400)))
    }

    private func usageTexts(_ w: World) throws -> [String] {
        try w.store.events(afterId: 0).filter { $0.kind == .usage }.map(\.text)
    }

    @Test func conservativeCapsConcurrencyAtTwo() async throws {
        let w = try world(.conservative)
        let hold = Gate()
        w.fake.defaultScript = .init(gate: hold)
        var agents: [Agent] = []
        for (name, n) in [("Acme", 4), ("Beta", 3), ("Gamma", 3)] {
            let c = try w.company(name, mode: .max)
            for i in 0..<n {
                let a = try w.hire(c, "\(name.lowercased())-\(i)", role: "engineer")
                try w.dm(c, a)
                agents.append(a)
            }
        }
        #expect(agents.count == 10)
        await w.orchestrator.tick()
        #expect(await eventually { w.fake.requests.count == 2 })
        await w.orchestrator.tick()
        await w.orchestrator.tick()
        #expect(await w.orchestrator.runningCount() == 2, "two turns across all three companies")
        #expect(Set(w.fake.requests.map(\.company.id)).count == 2, "fair share: one turn each in two companies")
        hold.open()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(w.fake.maxConcurrent == 2)

        // standard: today's caps (16, max mode) — the rest start at once.
        try w.store.setPacingPreset(.standard)
        let second = Gate()
        w.fake.defaultScript = .init(gate: second)
        await w.orchestrator.tick()
        #expect(await eventually { w.fake.requests.count == 10 })
        second.open()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
    }

    /// A weekly-only account under `conservative`: once the day's use reaches the share, nothing of the company runs — the
    /// critical path included — until the owner's midnight; the next day starts from its own baseline.
    @Test func weeklyOnlyUsesDailyShareUnderConservative() async throws {
        let w = try world(.conservative, zone: "Asia/Kolkata")
        let c = try w.company("Acme", mode: .max)
        let boss = try w.hire(c, "boss", role: "engineer")
        let waiter = try w.hire(c, "waiter", role: "engineer")
        _ = try w.store.transition(agentId: waiter.id, to: .blocked, blocker: .agent(boss.id), now: w.clock.now)
        try weekly(w, 0.20)                       // the day's first snapshot: the baseline
        try weekly(w, 0.20 + DailyShare.share(reserve: 0.5, burst: 0.05) + 0.01)
        try w.dm(c, boss)
        try await w.cycle()
        #expect(w.fake.requests.isEmpty, "the daily share closes the critical path too")
        let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let midnight = DailyShare.nextMidnight(w.clock.now, timeZone: zone)
        let texts = try usageTexts(w)
        #expect(texts.filter { $0.hasPrefix("daily share used (") }.count == 1, "\(texts)")
        #expect(texts.contains { $0.contains("until \(midnight.ISO8601Format())") }, "\(texts)")
        // Nothing persisted: the agent is ready, and the closure is logged once.
        #expect(try w.agent(boss).state == .ready)
        try await w.cycle()
        #expect(try usageTexts(w).filter { $0.hasPrefix("daily share used") }.count == 1)
        // Past the owner's midnight the stale baseline no longer applies: the turn runs.
        w.clock.advance(midnight.timeIntervalSince(w.clock.now) + 60)
        try await w.cycle()
        #expect(w.fake.requests.map(\.agent.name) == ["boss"])
    }

    /// The same day under `standard` (today): no daily share; only the weekly pace and the five-hour gate apply.
    @Test func standardHasNoDailyShare() async throws {
        let w = try world(.standard)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        try w.dm(c, a)
        try await w.cycle()
        #expect(w.fake.requests.map(\.agent.name) == ["eng"])
        #expect(try usageTexts(w).allSatisfy { !$0.hasPrefix("daily share") })
    }

    /// conservative's five-hour threshold is 60% in every mode; standard keeps the mode's (low: 80%).
    @Test func fiveHourThresholdNarrowsUnderConservative() async throws {
        for (preset, runs) in [(PacingPresetName.standard, true), (.conservative, false)] {
            let w = try world(preset)
            let c = try w.company("Acme", mode: .low)
            let a = try w.hire(c, "eng", role: "engineer")
            let now = w.clock.now
            try w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                    fiveHourUtilization: 0.65, sevenDayUtilization: nil, observedAt: now,
                                                    fiveHourResetsAt: now.addingTimeInterval(3600)))
            try w.dm(c, a)
            try await w.cycle()
            #expect(w.fake.requests.isEmpty == !runs, "\(preset)")
            if !runs {
                guard case .usageLimit? = try w.agent(a).blocker else { Issue.record("not held at 65% under conservative"); continue }
            }
        }
    }

    /// An auto-merge sample whose auditor was killed: the audit step releases it (`scheduleAudit`), which is what the tests
    /// observe. The company has nobody else to route it to, so no audit turn starts.
    private func strandedSample(_ w: World) throws -> (Company, String) {
        let c = try w.company("Acme", mode: .max)
        let author = try w.hire(c, "eng", role: "engineer")
        let gone = try w.hire(c, "gone", role: "engineer")
        _ = try w.store.transition(agentId: gone.id, to: .killed, now: w.clock.now)
        let item = try w.store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "landed earlier"),
                                              now: w.clock.now)
        try w.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO reviewAudit (itemId, companyId, sampledActive, authorId, baseCommit, mergedCommit, auditorId)
                VALUES (?, ?, 0, ?, 'a', 'b', ?)
                """, arguments: [item.id, c.id, author.id, gone.id])
        }
        return (c, item.id)
    }

    private func auditor(_ w: World, _ itemId: String) throws -> String? {
        try w.store.writer.read { db in try String.fetchOne(db, sql: "SELECT auditorId FROM reviewAudit WHERE itemId = ?", arguments: [itemId]) }
    }

    private func land(_ w: World, _ c: Company, _ itemId: String, at: Date) throws {
        try w.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive) VALUES (?, ?, 'system', 'merged', '', ?, 0)
                """, arguments: [c.id, itemId, at])
        }
    }

    @Test func skipsAuditsWithoutLanding() async throws {
        let w = try world(.conservative)
        let (c, itemId) = try strandedSample(w)
        let gone = try auditor(w, itemId)
        // A landing yesterday (before the owner's midnight) does not count.
        let zone = try #require(TimeZone(identifier: "UTC"))
        try land(w, c, itemId, at: DailyShare.midnight(w.clock.now, timeZone: zone).addingTimeInterval(-60))
        #expect(try w.store.landedCount(companyId: c.id, since: DailyShare.midnight(w.clock.now, timeZone: zone)) == 0)
        try await w.cycle()
        #expect(try auditor(w, itemId) == gone, "no landing today: the audit step did nothing")
        #expect(await w.orchestrator.idleRitualCompanies(.conservative, companies: [c], timeZone: zone, now: w.clock.now) == [c.id])
        // standard: the audit step runs on idle days as today.
        try w.store.setPacingPreset(.standard)
        try await w.cycle()
        #expect(try auditor(w, itemId) == nil)
        #expect(await w.orchestrator.idleRitualCompanies(.standard, companies: [c], timeZone: zone, now: w.clock.now).isEmpty)
    }

    @Test func auditsRunAfterALanding() async throws {
        let w = try world(.conservative)
        let (c, itemId) = try strandedSample(w)
        try await w.cycle()
        #expect(try auditor(w, itemId) != nil)
        try land(w, c, itemId, at: w.clock.now)
        #expect(try w.store.landedCount(companyId: c.id, since: w.clock.now.addingTimeInterval(-1)) == 1)
        try await w.cycle()
        #expect(try auditor(w, itemId) == nil, "a landing today: the audit step runs")
        let zone = try #require(TimeZone(identifier: "UTC"))
        #expect(await w.orchestrator.idleRitualCompanies(.conservative, companies: [c], timeZone: zone, now: w.clock.now).isEmpty,
                "the standups run with it")
    }

    /// `standard` is today's behaviour: its effective values are today's for every mode and reserve, its gate equals today's gate
    /// on every usage case of `SchedulerTests`/`PacingTests` (`UsageGate` defaults), and the orchestrator fixtures written before
    /// the preset (`World`, `PacingOrchestratorTests`, `HealthTests`, `OrgStoreTests`) pin it and pass unchanged.
    @Test func standardIsTodayBehaviour() async throws {
        let s = PacingPreset.standard
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [RateLimitInfo?] = [
            nil,
            RateLimitInfo(status: "rejected", resetsAt: now.addingTimeInterval(3600), rateLimitType: "five_hour", isUsingOverage: false,
                          fiveHourUtilization: 1, sevenDayUtilization: 0.2, observedAt: now),
            RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: true, fiveHourUtilization: 0.1,
                          sevenDayUtilization: 0.1, observedAt: now),
            RateLimitInfo(status: "allowed_warning", resetsAt: nil, rateLimitType: "seven_day", isUsingOverage: false,
                          fiveHourUtilization: 0.85, sevenDayUtilization: 0.6, observedAt: now,
                          fiveHourResetsAt: now.addingTimeInterval(1800), sevenDayResetsAt: now.addingTimeInterval(3.5 * 86_400)),
            RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false, fiveHourUtilization: 0.95,
                          sevenDayUtilization: 0.3, observedAt: now.addingTimeInterval(-3600), overageStatus: "allowed"),
            RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false, fiveHourUtilization: 0.86,
                          sevenDayUtilization: 0.69, observedAt: now, fiveHourResetsAt: now.addingTimeInterval(60),
                          sevenDayResetsAt: now.addingTimeInterval(86_400), overageStatus: "allowed"),
        ]
        for info in cases {
            for mode in UsageMode.allCases {
                for today in [0.0, 0.3, 0.5, 0.9] {
                    let paced = UsageGate.evaluateParts(info, mode: mode, now: now, reserve: s.reserve(today: today),
                                                        threshold: s.fiveHourThreshold(mode), burst: s.weeklyBurst)
                    #expect(paced == UsageGate.evaluateParts(info, mode: mode, now: now, reserve: today))
                    #expect(UsageGate.pace(info, reserve: s.reserve(today: today), now: now, burst: s.weeklyBurst)
                        == UsageGate.pace(info, reserve: today, now: now))
                }
            }
        }
        for cap in 1...32 { #expect(s.hardCap(cap) == cap) }
        #expect(!s.dailyShare && !s.skipIdleRituals)
        // The fixture: a World tick under standard runs the 2/6/16 mode caps exactly as before the preset.
        let w = try World()
        #expect(try w.store.pacingPreset() == .standard)
        let c = try w.company("Acme", mode: .low)
        let hold = Gate()
        w.fake.defaultScript = .init(gate: hold)
        for n in ["a", "b", "c"] { try w.dm(c, try w.hire(c, n, role: "engineer")) }
        await w.orchestrator.tick()
        #expect(await eventually { w.fake.requests.count == 2 }, "max20x low mode: two turns, as in Plan 1")
        hold.open()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
    }

    /// A store nobody configured is conservative (the default), and an unreadable preset falls back to it (fail closed).
    @Test func conservativeIsTheDefault() throws {
        let store = try Store.inMemory()
        #expect(try store.pacingPreset() == .conservative)
        try store.writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET pacingPreset = 'bogus' WHERE id = 1")
        }
        #expect(try store.pacingPreset() == .conservative)
    }
}
