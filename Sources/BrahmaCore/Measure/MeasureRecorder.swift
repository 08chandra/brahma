import Foundation
import GRDB

/// Plan X6a Task 5 (the plan's `MeasureStep`): the two engine-side recorders `measure` needs and no other record holds, run
/// last in the tick (`Orchestrator.measureTick`). Per running company, the tick's company-active delta goes to the daily
/// counter `activeSeconds`, and also to `idleActionableSeconds` when no turn ran for it while work was actionable: an agent
/// blocked by a usage limit or a cap closure, or a ready agent held by the usage gate or pacing. A paused or stopped company
/// accrues nothing (stopped time is not actionable-idle). Once per usage snapshot at or past the owner's reserve, the
/// owner-wide counter `reserveBreaches` gains 1. It writes counters only; it changes no scheduling.
struct MeasureRecorder {
    static let idleCounter = "idleActionableSeconds"
    static let activeSecondsCounter = "activeSeconds"
    static let breachCounter = "reserveBreaches"
    /// Owner-wide counters of finished sandbox canary runs (controller ruling on T5): one per run, by outcome.
    static let canaryPassCounter = "canaryPasses"
    static let canaryFailCounter = "canaryFailures"
    /// The `measureMeta` key holding the last snapshot counted as a breach (its `observedAt`, unix seconds): one per snapshot,
    /// across restarts.
    static let breachSnapshotKey = "reserveBreachObservedAt"

    /// What the tick decided for one company.
    struct CompanyTick {
        var company: Company
        var agents: [Agent]
        /// Turns running for the company now.
        var runningTurns: Int
        /// The company's usage decision is closed (the five-hour gate, a cap, the daily share, policy or the owner away).
        var usageClosed: Bool
        /// Pacing holds the company's new work.
        var paceClosed: Bool

        /// Work the engine would run but for a usage limit, a cap or pacing.
        var actionable: Bool {
            let blockedByUsage = agents.contains { agent in
                guard agent.state == .blocked, case .usageLimit? = agent.blocker else { return false }
                return true
            }
            let waiting = agents.contains { $0.state == .ready && !$0.paused }
            return blockedByUsage || ((usageClosed || paceClosed) && waiting)
        }
    }

    /// Each company's active seconds at the last tick; the first tick of a process only sets it.
    private var lastActive: [String: Double] = [:]

    mutating func record(store: Store, ticks: [CompanyTick], now: Date) throws {
        let day = Store.day(now, store.ownerTimeZone())
        for tick in ticks {
            let id = tick.company.id
            let active = store.activeNow(companyId: id)
            let last = lastActive[id]
            lastActive[id] = active
            guard tick.company.status == .running, let last else { continue }
            let delta = active - last
            guard delta > 0 else { continue }
            try store.addCounter(companyId: id, name: Self.activeSecondsCounter, day: day, delta: delta)
            if tick.runningTurns == 0, tick.actionable {
                try store.addCounter(companyId: id, name: Self.idleCounter, day: day, delta: delta)
            }
        }
    }

    /// Counts the snapshot as a reserve breach when its weekly utilization is at or past `1 − reserve` and it was not counted
    /// before. Returns whether it counted it.
    @discardableResult
    static func recordBreach(store: Store, info: RateLimitInfo?, reserve: Double) throws -> Bool {
        guard let info, let util = info.sevenDayUtilization, util >= 1 - reserve else { return false }
        let stamp = String(info.observedAt.timeIntervalSince1970)
        let day = Store.day(info.observedAt, store.ownerTimeZone())
        return try store.writer.write { db in
            let last = try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [breachSnapshotKey])
            guard last != stamp else { return false }
            try db.execute(sql: "INSERT OR REPLACE INTO measureMeta (key, value) VALUES (?, ?)", arguments: [breachSnapshotKey, stamp])
            try db.execute(sql: """
                INSERT INTO measureCounter (companyId, name, day, value) VALUES ('', ?, ?, 1)
                ON CONFLICT (companyId, name, day) DO UPDATE SET value = value + 1
                """, arguments: [breachCounter, day])
            return true
        }
    }

    /// Counts one finished canary run, owner-wide, on the owner-calendar day of `now`.
    static func recordCanary(store: Store, passed: Bool, now: Date) throws {
        try store.addCounter(companyId: "", name: passed ? canaryPassCounter : canaryFailCounter, day: Store.day(now, store.ownerTimeZone()),
                             delta: 1)
    }
}
