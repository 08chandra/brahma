import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 14: the turn-end accounting of gateway turns. A gateway turn's cost is the gateway's charges (`meteredUSD`), never
/// the CLI's list-equivalent figure (`costLE`/`costUSD` nil), and it never feeds the subscription's calibration or the mode-cost
/// EMA; a subscription turn is accounted as before. An item's metered dollars count the same turns its `costLE` does.
@Suite(.scratch) struct GatewayAccountingTests {
    struct Fixture {
        let store: Store
        let company: Company
        let agent: Agent
        let item: WorkItem

        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            agent = try store.hire(companyId: company.id, name: "eng", role: "engineer", model: "sonnet")
            item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "T", ownerId: agent.id,
                                                                                                status: .ready), now: Date())
        }

        /// A started turn of the agent (ready, then running), its kind and item set.
        func begin(kind: TurnKind = .work) throws -> Turn {
            try store.transition(agentId: agent.id, to: .ready, now: Date()) { _ in true }
            let (_, turn) = try #require(try store.beginTurn(agentId: agent.id, now: Date()))
            try store.setTurnContext(turnId: turn.id, kind: kind, itemId: item.id)
            return turn
        }

        func charge(_ usd: Double, turnId: String?) throws {
            _ = try store.recordCharge(GatewayCharge(companyId: company.id, turnId: turnId, itemId: item.id, agentId: agent.id, provider: "anthropic",
                                                     model: "claude-sonnet-5-5", inputTokens: 1, outputTokens: 1, cacheReadTokens: 0,
                                                     cacheWriteTokens: 0, usd: usd, estimated: false, state: .settled, at: Date()))
        }

        func end(_ turn: Turn, cost: Double, telemetry: TurnTelemetry) throws -> Turn {
            let result = TurnResult(isError: false, subtype: "success", text: "done", costUSD: cost, apiErrorStatus: nil,
                                    sessionId: "s-\(turn.id)", usage: TurnUsage(inputTokens: 10, outputTokens: 20))
            try store.endTurn(agentId: agent.id, turn: turn, end: .succeeded(result, usageHold: nil), deliveredItemIds: [],
                              telemetry: telemetry, now: Date())
            return try #require(try store.turn(id: turn.id))
        }
    }

    @Test func gatewayTurnIsMeteredNeverCalibrated() throws {
        let f = try Fixture()
        let calibration = try f.store.usageCalibration()
        let turn = try f.begin()
        try f.charge(0.25, turnId: turn.id)
        try f.charge(0.5, turnId: turn.id)
        var t = TurnTelemetry(modeModel: "sonnet", modeEffort: .medium)
        t.auth = .gateway; t.gatewayProvider = "anthropic"; t.routedModel = "claude-sonnet-5-5"
        let ended = try f.end(turn, cost: 9.99, telemetry: t)
        #expect(ended.authRoute == "gateway" && ended.runtime == "claude" && ended.provider == "anthropic" && ended.routedModel == "claude-sonnet-5-5")
        #expect(ended.meteredUSD == 0.75)
        #expect(ended.costLE == nil && ended.costUSD == nil)
        #expect(ended.inputTokens == 10 && ended.outputTokens == 20, "tokens are still the turn's")
        // Neither the spend calibration nor the mode-cost EMA (both in the owner's calibration) moved.
        #expect(try f.store.usageCalibration() == calibration, "the subscription's calibration and EMA are untouched")
        #expect(try f.store.costToday(now: Date()) == 0)
    }

    @Test func subscriptionTurnIsAccountedAsBefore() throws {
        let f = try Fixture()
        let turn = try f.begin()
        var t = TurnTelemetry(modeModel: "sonnet", modeEffort: .medium)
        t.auth = .subscription
        let ended = try f.end(turn, cost: 1.5, telemetry: t)
        #expect(ended.authRoute == "subscription" && ended.runtime == "claude" && ended.provider == nil && ended.meteredUSD == nil)
        #expect(ended.costLE == 1.5 && ended.costUSD == 1.5)
        let calibration = try f.store.usageCalibration()
        #expect(calibration.fiveHour.cost == 1.5 && calibration.week.cost == 1.5)
        #expect(calibration.modes != nil, "a completed subscription work turn teaches the mode-cost EMA")
        // A turn that never launched records no route.
        let other = try f.begin()
        let unlaunched = try f.end(other, cost: 0, telemetry: TurnTelemetry())
        #expect(unlaunched.authRoute == nil && unlaunched.runtime == nil)
    }

    /// Ruling X1-44: the item's metered dollars are every gateway charge carrying it, whatever turn made it (billed is billed);
    /// the report-only `meteredUSDCounted` is the part from the turns `costLE` counts, plus charges with no turn row.
    @Test func itemMeteredIsEveryChargeAndTheCountedPartIsReportOnly() throws {
        let f = try Fixture()
        let work = try f.begin()
        try f.charge(1, turnId: work.id)
        var t = TurnTelemetry(); t.auth = .gateway
        _ = try f.end(work, cost: 0, telemetry: t)
        let review = try f.begin(kind: .review)
        try f.charge(2, turnId: review.id)
        _ = try f.end(review, cost: 0, telemetry: t)
        try f.charge(4, turnId: nil)
        try f.charge(8, turnId: "no-such-turn")
        let usage = try f.store.itemUsage(itemId: f.item.id)
        #expect(usage.meteredUSD == 15)
        #expect(usage.meteredUSDCounted == 13)
        #expect(usage.cost == usage.costLE + 15, "the cap is held against the full total")
    }

    /// Ruling X1-44: an item that spends through an infra turn and a session-reset turn reaches its cost cap at the full total:
    /// the next counted work turn takes it over and it is blocked over budget.
    @Test func itemCapCountsInfraAndSessionResetDollars() throws {
        let f = try Fixture()   // tier M: a $10 cap
        var t = TurnTelemetry(); t.auth = .gateway
        let infra = try f.begin()
        try f.charge(4, turnId: infra.id)
        _ = try f.end(infra, cost: 0, telemetry: t)
        let reset = try f.begin()
        try f.charge(5, turnId: reset.id)
        _ = try f.end(reset, cost: 0, telemetry: t)
        try f.store.writer.write { db in
            try db.execute(sql: "UPDATE turn SET infra = 1 WHERE id = ?", arguments: [infra.id])
            try db.execute(sql: "UPDATE turn SET sessionResetReason = 'session not found' WHERE id = ?", arguments: [reset.id])
        }
        #expect(try f.store.itemUsage(itemId: f.item.id).meteredUSD == 9)
        #expect(try f.store.workItem(id: f.item.id)?.status != .blocked)
        let work = try f.begin()
        try f.charge(1.5, turnId: work.id)
        _ = try f.end(work, cost: 0, telemetry: t)
        let item = try #require(try f.store.workItem(id: f.item.id))
        #expect(item.status == .blocked && item.blockedReason?.hasPrefix("over budget") == true, "\(item.status) \(item.blockedReason ?? "")")
    }
}
