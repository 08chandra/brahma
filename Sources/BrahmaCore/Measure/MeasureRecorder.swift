import Foundation
import GRDB

/// Plan X6a Task 5 (the plan's `MeasureStep`): the two engine-side recorders `measure` needs and no other record holds, run
/// last in the tick (`Orchestrator.measureTick`). Per running company, the tick's company-active delta goes to the daily
/// counter `activeSeconds`, and also to `idleActionableSeconds` when no turn ran for it while work was actionable: an agent
/// blocked by a usage limit or a cap closure, or a ready agent held by the usage gate or pacing. A paused or stopped company
/// accrues nothing (stopped time is not actionable-idle). Each time the weekly utilization crosses into the owner's reserve
/// (from below to at or past `1 − reserve`), the owner-wide counter `reserveBreaches` gains 1 (fix round 1: a transition, not
/// a snapshot). A tick that changes nothing writes nothing; one that does writes once. It changes no scheduling.
struct MeasureRecorder {
    static let idleCounter = "idleActionableSeconds"
    static let activeSecondsCounter = "activeSeconds"
    static let breachCounter = "reserveBreaches"
    /// Owner-wide counters of finished sandbox canary runs (controller ruling on T5): one per run, by outcome.
    static let canaryPassCounter = "canaryPasses"
    static let canaryFailCounter = "canaryFailures"
    /// The `measureMeta` row with the last failed run's time (seconds since 1970).
    static let canaryFailedAtKey = "canaryFailedAt"
    /// The `measureMeta` key holding whether the reserve is breached now ('1') or not ('0'), so a breach counts once per
    /// crossing, across restarts.
    static let breachStateKey = "reserveBreachActive"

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
    /// Whether the reserve was breached at the last snapshot seen (nil until read from `measureMeta`).
    private var breached: Bool?
    /// Database writes made (tests: a tick that changes nothing makes none).
    private(set) var writes = 0

    mutating func record(store: Store, ticks: [CompanyTick], now: Date) throws {
        // X6a final review should-fix 3: the throwing read. A read that fails skips the tick (it throws before any state
        // changes); read as 0, it would make the next tick's delta the company's lifetime active time.
        let actives = try store.writer.read { db in try ticks.map { try Store.activeNow(db: db, companyId: $0.company.id) } }
        var deltas: [(companyId: String, name: String, delta: Double)] = []
        // X6a final review minor: the memory moves only after the write succeeded, so a failed write loses no active time.
        var next = lastActive
        for (tick, active) in zip(ticks, actives) {
            let id = tick.company.id
            let last = lastActive[id]
            next[id] = active
            guard tick.company.status == .running, let last else { continue }
            let delta = active - last
            guard delta > 0 else { continue }
            deltas.append((id, Self.activeSecondsCounter, delta))
            if tick.runningTurns == 0, tick.actionable { deltas.append((id, Self.idleCounter, delta)) }
        }
        guard !deltas.isEmpty else { lastActive = next; return }
        let day = Store.day(now, store.ownerTimeZone())
        try store.writer.write { db in
            for d in deltas {
                try db.execute(sql: """
                    INSERT INTO measureCounter (companyId, name, day, value) VALUES (?, ?, ?, ?)
                    ON CONFLICT (companyId, name, day) DO UPDATE SET value = value + excluded.value
                    """, arguments: [d.companyId, d.name, day, d.delta])
            }
        }
        lastActive = next
        writes += 1
    }

    /// Counts a reserve breach when the snapshot's weekly utilization is at or past `1 − reserve` and the last one seen was
    /// not (the state persists in `measureMeta`, so a restart does not count the same breach again). Writes only when the state
    /// changes. Returns whether it counted one.
    @discardableResult
    mutating func recordBreach(store: Store, info: RateLimitInfo?, reserve: Double) throws -> Bool {
        guard let info, let util = info.sevenDayUtilization else { return false }
        let now = util >= 1 - reserve
        if breached == nil {
            breached = try store.writer.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [Self.breachStateKey]) == "1"
            }
        }
        guard now != breached else { return false }
        let day = Store.day(info.observedAt, store.ownerTimeZone())
        try store.writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO measureMeta (key, value) VALUES (?, ?)", arguments: [Self.breachStateKey, now ? "1" : "0"])
            guard now else { return }
            try db.execute(sql: """
                INSERT INTO measureCounter (companyId, name, day, value) VALUES ('', ?, ?, 1)
                ON CONFLICT (companyId, name, day) DO UPDATE SET value = value + 1
                """, arguments: [Self.breachCounter, day])
        }
        // Only after the write: a failed one counts the breach at the next snapshot (X6a final review minor).
        breached = now
        writes += 1
        return now
    }

    /// Counts one finished canary run, owner-wide, on the owner-calendar day of `now`; a failed one's time is kept too.
    static func recordCanary(store: Store, passed: Bool, now: Date) throws {
        try store.addCounter(companyId: "", name: passed ? canaryPassCounter : canaryFailCounter, day: Store.day(now, store.ownerTimeZone()),
                             delta: 1)
        guard !passed else { return }
        try store.writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO measureMeta (key, value) VALUES (?, ?)",
                           arguments: [canaryFailedAtKey, String(now.timeIntervalSince1970)])
        }
    }

    /// When a canary run last failed, as far as it was noted.
    static func canaryFailedAt(_ db: Database) throws -> Date? {
        try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [canaryFailedAtKey])
            .flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }
}
