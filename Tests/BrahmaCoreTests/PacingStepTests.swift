import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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

    /// Moves the test clock (which starts at the real time) an hour past the owner's midnight when midnight (UTC) is less than
    /// two hours away, so a test that advances the clock stays on one owner day.
    private func awayFromMidnight(_ w: World) {
        let zone = TimeZone(identifier: "UTC") ?? .gmt
        let left = DailyShare.nextMidnight(w.clock.now, timeZone: zone).timeIntervalSince(w.clock.now)
        if left < 7200 { w.clock.advance(left + 3600) }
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

    // MARK: Fix round 1

    /// Important 1 (controller ruling 2): the ceiling caps model turns only. With two turns holding conservative's ceiling, an
    /// approved item still merges (the merge step keeps the engine's own caps).
    @Test func ceilingLeavesMergesTheirSlots() async throws {
        let m = try MergeFixture()
        let i = try await m.verified()
        try m.store.setPacingPreset(.conservative)
        let hold = Gate()
        m.world.fake.defaultScript = .init(gate: hold)
        for a in [m.eng2, m.eng3] { try m.world.dm(m.company, a) }
        let before = m.world.fake.requests.count
        await m.world.orchestrator.tick()
        #expect(await eventually { m.world.fake.requests.count >= before + 2 })
        #expect(await m.world.orchestrator.runningCount() == 2, "the ceiling is full")
        try m.approve(i)
        var landed = false
        for _ in 0..<20 where !landed {
            await m.world.orchestrator.tick()
            landed = await eventually(within: 5) { (try? m.fresh(i).status) == .done }
        }
        #expect(landed, "the merge ran beside two turns at the ceiling")
        #expect(await m.world.orchestrator.runningCount() == 2)
        hold.open()
        try await m.world.orchestrator.waitUntilIdle(timeout: .seconds(300))
    }

    /// Important 1: a running check does not take a model turn's slot under the ceiling.
    @Test func runningCheckKeepsTurnSlots() async throws {
        let m = try MergeFixture()
        try m.store.setPacingPreset(.conservative)
        m.world.checks.gate(true)
        let i = try m.item()
        try m.claimAndSubmit(i)
        await m.world.orchestrator.tick()
        #expect(await eventually { m.world.checks.inFlight == 1 }, "the check runs")
        let hold = Gate()
        m.world.fake.defaultScript = .init(gate: hold)
        for a in [m.eng2, m.eng3] { try m.world.dm(m.company, a) }
        await m.world.orchestrator.tick()
        #expect(await eventually { m.world.fake.requests.count >= 2 })
        #expect(await m.world.orchestrator.runningCount() == 2, "two turns beside the check")
        #expect(m.world.checks.inFlight == 1)
        m.world.checks.gate(false)
        hold.open()
        try await m.world.orchestrator.waitUntilIdle(timeout: .seconds(300))
    }

    /// Important 2: once closed, the daily share stays closed until the owner's midnight: a later snapshot without the weekly
    /// window (as the engine writes on a 429) never reopens it.
    @Test func dailyShareStaysClosedWithoutAWeeklyReading() async throws {
        let w = try world(.conservative)
        awayFromMidnight(w)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        #expect(w.orchestrator.dailyShareClosed(company: c, now: w.clock.now))
        try w.store.saveRateLimit(RateLimitInfo(status: "rejected", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                fiveHourUtilization: nil, sevenDayUtilization: nil, observedAt: w.clock.now))
        w.clock.advance(20 * 60)                 // past the 15-minute fallback of that reading
        try w.dm(c, a)
        try await w.cycle()
        try await w.cycle()
        #expect(w.fake.requests.isEmpty, "a reading without the weekly window keeps the share closed")
        #expect(try usageTexts(w).filter { $0.hasPrefix("daily share used") }.count == 1)
    }

    /// Important 2: a weekly reset during the day (the baseline drops) clears the closure.
    @Test func dailyShareReopensOnAWeeklyReset() async throws {
        let w = try world(.conservative)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        try w.dm(c, a)
        try await w.cycle()
        #expect(w.fake.requests.isEmpty)
        try weekly(w, 0.01)                      // the week rolled over: the day's baseline drops
        try await w.cycle()
        #expect(w.fake.requests.map(\.agent.name) == ["eng"])
    }

    /// Important 3: the mode policy sees what the tick applies — the daily share closed is a closed pace, and conservative's
    /// threshold lowers the five-hour effort step; standard reads today's values.
    @Test func modePolicySeesTheDailyShare() async throws {
        let w = try world(.conservative)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        func inputs() throws -> ModeInputs {
            let company = try #require(try w.store.company(id: c.id))
            return w.orchestrator.modeInputs(kind: .work, agent: a, company: company,
                                             template: w.store.catalog.template(role: a.role, pack: company.packId),
                                             deciding: ModelContext(), facts: nil, hasItem: false, itemBudget: false,
                                             sessionModel: nil, sessionTokens: 0)
        }
        try weekly(w, 0.20)
        #expect(try inputs().pace != .closed)
        #expect(try inputs().fiveHourHigh == 0.50)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        #expect(try inputs().pace == .closed, "the tick closed the company: the policy sees it closed")
        try w.store.setPacingPreset(.standard)
        await w.orchestrator.tick()
        #expect(try inputs().pace != .closed)
        #expect(try inputs().fiveHourHigh == ModePolicy.fiveHourHigh)
    }

    /// Fix round 2 (Ruling 77): `brahma why` and the digest read the ONE persisted closure: named, with its midnight, while the
    /// latest reading has no weekly figure; gone under standard.
    @Test func whyNamesTheClosureWithoutAWeeklyFigure() async throws {
        let w = try world(.conservative)
        awayFromMidnight(w)
        let c = try w.company("Acme", mode: .max)
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        let closure = try #require(try w.store.dailyShareClosure(companyId: c.id))
        let zone = try #require(TimeZone(identifier: "UTC"))
        #expect(closure.reopensAt == DailyShare.nextMidnight(w.clock.now, timeZone: zone))
        #expect(closure.baseline == 0.20 && closure.reason.hasPrefix("daily share used ("))
        // The digest names the preset with the weekly pace.
        let paced = try DigestBuilder.build(store: w.store, companyId: c.id, since: w.clock.now.addingTimeInterval(-86_400), now: w.clock.now, tz: zone)
        #expect(paced.markdown.contains("conservative pacing"), "\(paced.markdown)")
        try w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                fiveHourUtilization: 0.1, sevenDayUtilization: nil, observedAt: w.clock.now))
        let text = "paused: today's share of the weekly limit is used; resumes \(w.store.formatTime(closure.reopensAt))"
        let why = try w.store.stallReport(companyId: c.id, now: w.clock.now)
        #expect(why.reasons.first == text, "\(why.reasons)")
        let digest = try DigestBuilder.build(store: w.store, companyId: c.id, since: w.clock.now.addingTimeInterval(-86_400), now: w.clock.now, tz: zone)
        #expect(digest.dailyShareText == text)
        #expect(digest.markdown.contains("- " + text), "\(digest.markdown)")
        try w.store.setPacingPreset(.standard)
        #expect(!(try w.store.stallReport(companyId: c.id, now: w.clock.now)).reasons.contains { $0.contains("today's share") })
        #expect(try DigestBuilder.build(store: w.store, companyId: c.id, since: w.clock.now, now: w.clock.now, tz: zone).dailyShareText == nil)
    }

    /// Fix round 2 (Ruling 77): a closure survives an engine restart (a new orchestrator on the same store), even when the next
    /// reading has no weekly figure; it holds until the owner's midnight.
    @Test func closureSurvivesAnEngineRestart() async throws {
        let w = try world(.conservative)
        awayFromMidnight(w)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        #expect(try w.store.dailyShareClosure(companyId: c.id) != nil)
        _ = await w.orchestrator.shutdown()
        // The engine restarts on the same store, and the latest reading has no weekly figure.
        let restarted = try World(store: w.store)
        try w.store.setPacingPreset(.conservative)
        restarted.clock.advance(w.clock.now.timeIntervalSince(restarted.clock.now))
        try w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                fiveHourUtilization: 0.1, sevenDayUtilization: nil, observedAt: restarted.clock.now))
        try restarted.dm(c, a)
        try await restarted.cycle()
        try await restarted.cycle()
        #expect(restarted.fake.requests.isEmpty, "still closed after the restart")
        #expect(restarted.orchestrator.dailyShareClosed(company: c, now: restarted.clock.now))
        // The owner's midnight reopens it.
        let zone = try #require(TimeZone(identifier: "UTC"))
        restarted.clock.advance(DailyShare.nextMidnight(restarted.clock.now, timeZone: zone).timeIntervalSince(restarted.clock.now) + 60)
        try await restarted.cycle()
        #expect(restarted.fake.requests.map(\.agent.name) == ["eng"])
        #expect(try w.store.dailyShareClosure(companyId: c.id) == nil, "cleared at midnight")
    }

    /// Fix round 2 (Ruling 77): a restore never reopens a closure closed live — the stricter (later-reopening) one wins, and a
    /// closure of a company the snapshot lacks is not carried.
    @Test func restoreKeepsTheStricterClosure() throws {
        let store = try Store.inMemory()
        let root = try tempDir()
        let acme = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: root)
        let beta = try store.createCompany(name: "Beta", goal: "g", workspacesRoot: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func closure(_ id: String, _ hours: Double) -> DailyShareClosure {
            DailyShareClosure(companyId: id, closedAt: now, reopensAt: now.addingTimeInterval(hours * 3600), baseline: 0.2,
                              baselineDate: "2027-01-15", reason: "daily share used")
        }
        try store.closeDailyShare(closure(acme.id, 1))          // the snapshot's, older
        try store.closeDailyShare(closure(beta.id, 9))          // the snapshot's, stricter than live
        try store.writer.write { db in
            try RestoreCarry.carryDailyShareClosures([closure(acme.id, 6), closure(beta.id, 2), closure("gone", 9)], into: db)
        }
        #expect(try store.dailyShareClosure(companyId: acme.id)?.reopensAt == now.addingTimeInterval(6 * 3600), "live is stricter")
        #expect(try store.dailyShareClosure(companyId: beta.id)?.reopensAt == now.addingTimeInterval(9 * 3600), "the snapshot is")
        #expect(try store.dailyShareClosure(companyId: "gone") == nil)
        // A snapshot's baseline of another day never reads as a weekly reset.
        #expect(closure(acme.id, 6).holds(now: now, dayStart: Store.DayStart(util: 0.01, date: "2027-01-14")))
        #expect(!closure(acme.id, 6).holds(now: now, dayStart: Store.DayStart(util: 0.01, date: "2027-01-15")))
        #expect(!closure(acme.id, 6).holds(now: now.addingTimeInterval(6 * 3600), dayStart: nil))
    }

    /// Important 3: Ultra's gates read the preset — its five-hour threshold lowers gate 6, its reserve and burst gate 5's weekly
    /// allowance, its daily share gate 5's room today. A fan-out standard approves, conservative refuses.
    @Test func conservativeRefusesAnUltraRunStandardApproves() throws {
        let store = try Store.inMemory()
        try store.setOwnerTimeZone("UTC")
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                              fiveHourUtilization: 0.5, sevenDayUtilization: 0.20, observedAt: now,
                                              sevenDayResetsAt: now.addingTimeInterval(3.5 * 86_400)))
        func inputs(_ preset: PacingPresetName) throws -> UltraGateInputs {
            try store.setPacingPreset(preset)
            return store.ultraGateInputs(company: company, profile: .sandboxed, fingerprint: nil, running: 0, now: now)
        }
        let standard = try inputs(.standard), conservative = try inputs(.conservative)
        #expect(standard.pacedFiveHour == nil && standard.dailyShareLeft == nil)
        #expect(standard.allowedWeek == UsageGate.pace(try store.latestRateLimit(), reserve: 0.3, now: now)?.allowed, "today's allowance")
        #expect(conservative.pacedFiveHour == 0.60)
        #expect(conservative.allowedWeek == UsageGate.pace(try store.latestRateLimit(), reserve: 0.5, now: now)?.allowed)
        #expect(conservative.dailyShareLeft == DailyShare.share(reserve: 0.5, burst: 0.05), "nothing used since the day's baseline")

        // A full run at 50% of five hours projects to 65%: under the gate's own 85%, over conservative's 60%.
        var g = passingUltraGates()
        g.freshFiveHourUtil = 0.50
        #expect(UltraGate.failures(.full, g).isEmpty, "standard approves")
        g.pacedFiveHour = conservative.pacedFiveHour
        g.dailyShareLeft = conservative.dailyShareLeft
        #expect(UltraGate.failures(.full, g).map(\.gate) == [6], "\(UltraGate.failures(.full, g))")
        g.freshFiveHourUtil = 0.30
        #expect(UltraGate.failures(.full, g).isEmpty)
        g.dailyShareLeft = 0
        #expect(UltraGate.failures(.full, g).map(\.reason) == ["today's share of the weekly limit is used"])
        g.dailyShareLeft = 0.01          // $15 is 1.5% of the week: more than today's room
        #expect(UltraGate.failures(.full, g).first?.reason.hasPrefix("the run would pass today's share") == true)
    }

    /// Round-1 re-review: `brahma why` says when the preset's turn ceiling, full with other companies' turns, is why a company
    /// runs nothing.
    @Test func whyNamesAFullCeiling() async throws {
        let w = try world(.conservative)
        let acme = try w.company("Acme", mode: .max), beta = try w.company("Beta", mode: .max)
        let hold = Gate()
        w.fake.defaultScript = .init(gate: hold)
        for n in ["a", "b"] { try w.dm(acme, try w.hire(acme, n, role: "engineer")) }
        await w.orchestrator.tick()
        #expect(await eventually { w.fake.requests.count == 2 })
        try w.dm(beta, try w.hire(beta, "c", role: "engineer"))
        await w.orchestrator.tick()
        let why = try w.store.stallReport(companyId: beta.id, now: w.clock.now)
        #expect(why.reasons.contains("pacing conservative: at most 2 turns at once across all companies (2 running)"), "\(why.reasons)")
        #expect(!(try w.store.stallReport(companyId: acme.id, now: w.clock.now)).reasons.contains { $0.hasPrefix("pacing ") },
                "a company with turns running is not held by the ceiling")
        hold.open()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
    }

    /// Round-1 re-review: the daily share never holds a company on its key — a fallback company switching to its key drops the
    /// stored closure, so its gateway turns never read a closed pace.
    @Test func keyTurnsNeverSeeTheDailyShare() async throws {
        let w = try world(.conservative)
        awayFromMidnight(w)
        let c = try w.company("Acme", mode: .max)
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        #expect(try w.store.dailyShareClosure(companyId: c.id) != nil)
        try w.store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
        try w.store.setBillingMode(.apiKey, companyId: c.id)
        await w.orchestrator.tick()
        // Fix round 3: the row stays (until midnight or a weekly reset); nothing of an api-key company reads it.
        #expect(try w.store.dailyShareClosure(companyId: c.id) != nil)
        let company = try #require(try w.store.company(id: c.id))
        #expect(!w.orchestrator.dailyShareClosed(company: company, now: w.clock.now), "the mode policy never sees it")
        #expect(try w.store.stallReport(companyId: c.id, now: w.clock.now).reasons.allSatisfy { !$0.contains("today's share") })
    }

    /// Fix round 3 (Minor C): a fallback company keeps its closure while it runs on its key; when the subscription reopens the
    /// same day — on a reading without the weekly figure — the company is still closed.
    @Test func fallbackKeepsItsClosureOnKey() async throws {
        let w = try world(.conservative)
        awayFromMidnight(w)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try w.store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
        try w.store.setBillingMode(.fallback, companyId: c.id)
        try weekly(w, 0.20)
        try weekly(w, 0.40)
        await w.orchestrator.tick()
        #expect(try w.store.dailyShareClosure(companyId: c.id) != nil, "closed on the subscription")
        // The five-hour window closes: the company runs on its key; the daily share is not its gate there, its row stays.
        let now = w.clock.now
        try w.store.saveRateLimit(RateLimitInfo(status: "rejected", resetsAt: now.addingTimeInterval(600), rateLimitType: "five_hour",
                                                isUsingOverage: false, fiveHourUtilization: 1, sevenDayUtilization: nil, observedAt: now))
        await w.orchestrator.tick()
        let company = try #require(try w.store.company(id: c.id))
        #expect(try w.store.dailyShareClosure(companyId: c.id) != nil, "kept while on key")
        #expect(!w.orchestrator.dailyShareClosed(company: company, now: w.clock.now), "key turns never see it")
        #expect(try w.store.stallReport(companyId: c.id, now: w.clock.now).reasons.allSatisfy { !$0.contains("today's share") })
        // The subscription reopens the same day, the latest reading without the weekly figure: still closed.
        w.clock.advance(700)
        try w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                                fiveHourUtilization: 0.1, sevenDayUtilization: nil, observedAt: w.clock.now))
        try w.dm(c, a)
        try await w.cycle()
        #expect(w.fake.requests.isEmpty, "the subscription's closure holds again")
        #expect(w.orchestrator.dailyShareClosed(company: company, now: w.clock.now))
        #expect(try w.store.stallReport(companyId: c.id, now: w.clock.now).reasons.first?.hasPrefix("paused: today's share") == true)
    }

    /// Fix round 3 (Minor B): a closure that cannot be read counts as closed for admission (Ultra's gate 5, the mode policy, the
    /// tick) and shows as unknown, never open, in `why` and the digest.
    @Test func unreadableClosureCountsAsClosed() async throws {
        let w = try world(.conservative)
        let c = try w.company("Acme", mode: .max)
        let a = try w.hire(c, "eng", role: "engineer")
        try weekly(w, 0.20)
        try await w.store.writer.write { db in try db.execute(sql: "DROP TABLE dailyShareClosure") }
        let company = try #require(try w.store.company(id: c.id))
        #expect(w.orchestrator.dailyShareClosed(company: company, now: w.clock.now))
        let ultra = w.store.ultraGateInputs(company: company, profile: .sandboxed, fingerprint: nil, running: 0, now: w.clock.now)
        #expect(ultra.dailyShareLeft == 0)
        let inputs = w.orchestrator.modeInputs(kind: .work, agent: a, company: company,
                                               template: w.store.catalog.template(role: a.role, pack: company.packId),
                                               deciding: ModelContext(), facts: nil, hasItem: false, itemBudget: false,
                                               sessionModel: nil, sessionTokens: 0)
        #expect(inputs.pace == .closed)
        #expect(try w.store.stallReport(companyId: c.id, now: w.clock.now).reasons.first == DailyShare.unknownText)
        let zone = try #require(TimeZone(identifier: "UTC"))
        #expect(try DigestBuilder.build(store: w.store, companyId: c.id, since: w.clock.now, now: w.clock.now, tz: zone).dailyShareText
                == DailyShare.unknownText)
        try w.dm(c, a)
        try await w.cycle()
        #expect(w.fake.requests.isEmpty, "the tick holds the company too")
        // Under standard there is no daily share to read: nothing is unknown.
        try w.store.setPacingPreset(.standard)
        #expect(!w.orchestrator.dailyShareClosed(company: company, now: w.clock.now))
    }
}
