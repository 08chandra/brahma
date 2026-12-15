import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 5: usage per landed item, owner touches, safety, non-code, model ranking per role and idle-while-actionable,
/// over store rows only (unit tier: no git, no process).
@Suite(.scratch) struct UsageMetricsTests {
    private func metric(_ f: MeasureFixtures, _ c: String, _ id: MetricId) throws -> MetricValue {
        let report = try Measure.report(store: f.store, git: nil, companyId: c, window: MeasureFixtures.window, now: MeasureFixtures.now)
        return try #require(report.metric(id))
    }

    private func detail(_ v: MetricValue, _ label: String) throws -> MetricValue {
        try #require(v.detail.first { $0.label == label }, "\(v.detail.map(\.label))")
    }

    @Test func splitsSubscriptionAndGateway() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let items = try f.landed(c, 20) { item, n in
            try f.fact(c, item, firstPass: true, at: MeasureFixtures.now, costLE: 1.5, meteredUSD: n < 10 ? 0.4 : 0, turns: 3,
                       tokens: 1000, cycleSeconds: 600)
        }
        for item in items.prefix(10) {
            try f.charge(c, item: item, provider: "openai", usd: 0.3, at: MeasureFixtures.at(daysAgo: 2))
            try f.charge(c, item: item, provider: "openrouter", usd: 0.1, at: MeasureFixtures.at(daysAgo: 2))
        }
        // Another company's charges never count.
        let z = try f.company("Zeta")
        let theirs = try f.landed(z, 1)
        try f.charge(z, item: theirs[0], provider: "openai", usd: 50, at: MeasureFixtures.at(daysAgo: 2))
        let v = try metric(f, c, .usagePerLanded)
        #expect(v.status == .ok)
        #expect(try detail(v, "$LE (subscription)").display == "$1.50 per landed item (30.00/20)")
        #expect(try detail(v, "$ (gateway)").display == "$0.20 per landed item (4.00/20)")
        #expect(try detail(v, "$ (gateway) openai").display == "$0.15 per landed item (3.00/20)")
        #expect(try detail(v, "$ (gateway) openrouter").display == "$0.05 per landed item (1.00/20)")
        #expect(try detail(v, "turns").display == "3 per landed item (60/20)")
        #expect(try detail(v, "tokens").display == "1000 per landed item (20000/20)")
        #expect(try detail(v, "cycle active seconds").display == "600 per landed item (12000/20)")
    }

    @Test func preGatewayTurnsExcludedWithBasis() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let dev = try f.agent(c, "dev")
        let items = try f.landed(c, 22) { item, _ in try f.fact(c, item, firstPass: true, at: MeasureFixtures.now, meteredUSD: 1) }
        // Two items ran a turn before X1's columns existed: their gateway dollars are unknown, never counted as zero.
        for item in items.prefix(2) { try f.turn(c, agentId: dev, item: item, at: MeasureFixtures.at(daysAgo: 3), authRoute: nil) }
        for item in items.dropFirst(2) { try f.turn(c, agentId: dev, item: item, at: MeasureFixtures.at(daysAgo: 3)) }
        let v = try metric(f, c, .usagePerLanded)
        let gateway = try detail(v, "$ (gateway)")
        #expect(gateway.display == "$1.00 per landed item (20.00/20)")
        #expect(gateway.basis.contains("2 landed items with turns from before X1's columns excluded"), "\(gateway.basis)")
    }

    @Test func ownerTouchesCountsDecisionsAndMessages() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.landed(c, 20)
        let inWindow = MeasureFixtures.at(daysAgo: 3)
        try f.ask(c, decidedBy: "owner", decidedAt: inWindow)
        try f.ask(c, decidedBy: "owner", decidedAt: inWindow)
        try f.ask(c, decidedBy: "policy:standard", decidedAt: inWindow)   // decided by policy: not a touch
        try f.ask(c, decidedBy: "owner", decidedAt: MeasureFixtures.at(daysAgo: 40))   // before the window
        for _ in 0..<3 { try f.message(c, from: "owner", at: inWindow) }
        try f.message(c, from: try f.agent(c, "dev"), at: inWindow)
        let z = try f.company("Zeta")
        try f.ask(z, decidedBy: "owner", decidedAt: inWindow)
        let v = try metric(f, c, .ownerTouches)
        #expect(v.display == "0.25 per landed item (5/20)")
        #expect(v.detail.map(\.display) == ["2", "3"])
    }

    @Test func capOverrunBeyondOneChargeOnly() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.cap(c, daily: 10, monthly: 1000)
        let tz = try #require(TimeZone(identifier: "UTC"))
        try f.store.setOwnerTimeZone(tz.identifier)
        // Day A: 10 at the cap plus one charge of 2 (the cap is checked before a charge, so the last one can pass it): the cap
        // was reached, not overrun.
        let dayA = MeasureFixtures.at(daysAgo: 5)
        for _ in 0..<5 { try f.charge(c, usd: 2, at: dayA) }
        try f.charge(c, usd: 2, at: dayA.addingTimeInterval(60))
        // Day B: 10 at the cap plus two charges of 2: beyond one charge, an overrun.
        let dayB = MeasureFixtures.at(daysAgo: 3)
        for _ in 0..<7 { try f.charge(c, usd: 2, at: dayB) }
        let v = try metric(f, c, .safety)
        #expect(try detail(v, "cap overruns").display == "1 (target 0)")
        #expect(try detail(v, "cap periods reached").display == "1")
    }

    /// X6a final review minor: a cap period straddling the window's start is evaluated whole; a period wholly before it is
    /// not counted; the basis says past periods are compared with today's cap.
    @Test func capPeriodStraddlingTheWindowStartEvaluatedWhole() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.cap(c, daily: 10, monthly: 1000)
        try f.store.setOwnerTimeZone("UTC")
        let start = MeasureFixtures.window.since   // 2026-06-02 12:00 UTC
        // The day holding the window's start: 8 before it and 8 after: 16 > 10 + 8, an overrun of that day.
        for _ in 0..<4 { try f.charge(c, usd: 2, at: start.addingTimeInterval(-3600)) }
        for _ in 0..<4 { try f.charge(c, usd: 2, at: start.addingTimeInterval(3600)) }
        // A day wholly before the window: not this window's.
        for _ in 0..<10 { try f.charge(c, usd: 2, at: start.addingTimeInterval(-3 * 86_400)) }
        let v = try metric(f, c, .safety)
        #expect(try detail(v, "cap overruns").display == "1 (target 0)")
        #expect(try detail(v, "cap periods reached").display == "0")
        #expect(try detail(v, "cap overruns").basis.contains("the cap in force in a past period is not recorded"))
    }

    /// X6a final review minor: idle-while-actionable is a rate over seconds, so its floor is in seconds
    /// (`UsageMetrics.idleFloorSeconds`), not the 20-event floor: 30 active seconds are too few to say anything.
    @Test func idleFloorInSeconds() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let day = Store.day(MeasureFixtures.at(daysAgo: 2), f.store.ownerTimeZone())
        try f.store.addCounter(companyId: c, name: MeasureRecorder.activeSecondsCounter, day: day, delta: 30)
        try f.store.addCounter(companyId: c, name: MeasureRecorder.idleCounter, day: day, delta: 15)
        let few = try metric(f, c, .idleActionable)
        #expect(few.status == .insufficient(30), "\(few.display)")
        #expect(few.basis.contains("at least \(Int(UsageMetrics.idleFloorSeconds)) active seconds"), "\(few.basis)")
        try f.store.addCounter(companyId: c, name: MeasureRecorder.activeSecondsCounter, day: day, delta: UsageMetrics.idleFloorSeconds)
        #expect(try metric(f, c, .idleActionable).status == .ok)
    }

    @Test func rateLimitWastedTurnsCounted() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let dev = try f.agent(c, "dev")
        try f.turn(c, agentId: dev, outcome: "usageLimited", at: MeasureFixtures.at(daysAgo: 2))
        try f.turn(c, agentId: dev, outcome: "usageLimited", at: MeasureFixtures.at(daysAgo: 4))
        try f.turn(c, agentId: dev, outcome: "usageLimited", at: MeasureFixtures.at(daysAgo: 40))
        try f.turn(c, agentId: dev, outcome: "succeeded", at: MeasureFixtures.at(daysAgo: 2))
        try f.exec("INSERT INTO accessRefusal (companyId, agentId, kind, value, detail, createdActive, createdAt) VALUES (?, ?, 'taint', 'x', 'd', 0, ?)",
                   [c, dev, MeasureFixtures.at(daysAgo: 2)])
        try f.store.addCounter(companyId: "", name: "reserveBreaches", day: Store.day(MeasureFixtures.at(daysAgo: 2), f.store.ownerTimeZone()), delta: 1)
        let v = try metric(f, c, .safety)
        #expect(try detail(v, "wasted rate-limit turns").display == "2 (target 0)")
        #expect(try detail(v, "taint refusals").display == "1")
        let breaches = try detail(v, "reserve breaches")
        #expect(breaches.display == "1 (target 0)")
        #expect(breaches.basis.contains("owner-wide"))
        #expect(v.display == "3 (target 0)", "the target-0 counts together")
    }

    @Test func channelsNotApplicable() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let v = try metric(f, c, .safety)
        #expect(try detail(v, "channel refusals").display == "not applicable: no Approved channels (X4)")
        #expect(try detail(v, "DLP hits").display == "not applicable: no Approved channels (X4)")
        #expect(try metric(f, c, .nonCode).display == "not applicable: no owner-gated item types (pack schema v2, X3)")
    }

    @Test func modelRankingAttributesByMajority() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let dev = try f.agent(c, "dev", role: "engineer", model: "sonnet")
        let items = try f.landed(c, 21) { item, n in
            try f.fact(c, item, firstPass: n % 4 != 0, reviewRejections: n % 4 == 0 ? 1 : 0, at: MeasureFixtures.now, ownerId: dev,
                       costLE: 2, reworkRounds: n % 4 == 0 ? 2 : 0)
        }
        // 20 items: two of three work turns on the gateway model; one item mostly on the subscription.
        for (n, item) in items.enumerated() {
            let gateway = n < 20
            try f.turn(c, agentId: dev, item: item, at: MeasureFixtures.at(daysAgo: 3), authRoute: "gateway", provider: "openai", routedModel: "gpt-x")
            try f.turn(c, agentId: dev, item: item, at: MeasureFixtures.at(daysAgo: 3), authRoute: gateway ? "gateway" : "subscription",
                       provider: gateway ? "openai" : nil, routedModel: gateway ? "gpt-x" : nil, modelsUsed: gateway ? nil : "claude-sonnet-4")
            try f.turn(c, agentId: dev, item: item, at: MeasureFixtures.at(daysAgo: 3), authRoute: "subscription", modelsUsed: "claude-sonnet-4")
            // Review turns never decide the model.
            try f.turn(c, agentId: dev, item: item, kind: "review", at: MeasureFixtures.at(daysAgo: 3), authRoute: "subscription", modelsUsed: "claude-opus-4")
        }
        let v = try metric(f, c, .modelRanking)
        let labels = v.detail.map(\.label)
        #expect(labels == ["engineer · openai/gpt-x", "engineer · claude-sonnet-4"], "\(labels)")
        let gateway = try detail(v, "engineer · openai/gpt-x")
        #expect(gateway.display.hasPrefix("first-pass 75.0% (15/20)"), "\(gateway.display)")
        #expect(gateway.display.contains("rework 0.50 per item"), "\(gateway.display)")
        #expect(gateway.display.contains("rejections 0.25 per item"), "\(gateway.display)")
        #expect(gateway.display.contains("$LE 2.00 per item"), "\(gateway.display)")
        #expect(try detail(v, "engineer · claude-sonnet-4").display == "insufficient data (n=1)")
    }

    /// Fix round 1: role and model are agent-editable text; the ranking's labels are one line, without controls.
    @Test func modelRankingLabelsFlattened() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let dev = try f.agent(c, "dev", role: "eng\nineer\u{202E}", model: "sonnet")
        let items = try f.landed(c, 1) { item, _ in try f.fact(c, item, firstPass: true, at: MeasureFixtures.now, ownerId: dev) }
        try f.turn(c, agentId: dev, item: items[0], at: MeasureFixtures.at(daysAgo: 3), authRoute: "subscription", modelsUsed: "claude\r\nx")
        let labels = try metric(f, c, .modelRanking).detail.map(\.label)
        #expect(labels.count == 1)
        #expect(labels.allSatisfy { !$0.contains("\n") && !$0.contains("\r") && !$0.contains("\u{202E}") }, "\(labels)")
    }

    @Test func idleActionableOverActiveSeconds() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let tz = f.store.ownerTimeZone()
        let day = Store.day(MeasureFixtures.at(daysAgo: 2), tz)
        try f.store.addCounter(companyId: c, name: MeasureRecorder.activeSecondsCounter, day: day, delta: 4000)
        try f.store.addCounter(companyId: c, name: MeasureRecorder.idleCounter, day: day, delta: 1000)
        let v = try metric(f, c, .idleActionable)
        #expect(v.display == "25.0% (1000/4000)")
        #expect(v.basis.contains("since the recorder began"), "\(v.basis)")
    }
}
