import Foundation
import GRDB

extension Liveness {
    /// Company-active seconds a company has stood still before each step of `Store.breakStandstill`.
    static let standstillAfter: TimeInterval = 120
}

extension Store {
    /// The reason that keys the owner's alert, and the subjects of the marks in `agingNotice` (`sweepAging` leaves them alone).
    static func standstillReason(_ companyId: String) -> String { "standstill:\(companyId)" }
    private static func standstillMark(_ whose: String) -> String { "standstill:\(whose)" }

    /// The net under a company that stands still: items are unfinished, nobody runs or is ready, and nobody waits for a time, a limit, an
    /// ask that the owner has or a hold of the engine's. Nothing in it moves by itself any more. One call is one step, the first of these
    /// that finds somebody:
    ///   1. whoever sleeps although there is something for them,
    ///   2. whoever waits for a teammate that sleeps with nothing pending, for an item whose holder or assignee sleeps, or, through
    ///      other items, for an item of their own,
    ///   3. whoever sleeps on an item they hold: the last turn said that it is stuck, and named nobody,
    ///   4. the owner, once: an alert that says who waits for what.
    ///
    /// Nobody is woken twice before an item has been handed in or finished since (`moves`). So the net costs at most one turn per agent for
    /// each time that happens, and one before the first. What a woken agent says or asks counts for nothing.
    func breakStandstill(companyId: String, now: Date = Store.now()) throws {
        guard try writer.read({ try Self.nothingOnItsWay($0, companyId: companyId) }) else { return }
        try writer.write { db in
            guard let company = try Company.fetchOne(db, key: companyId), company.status == .running,
                  try Self.nothingOnItsWay(db, companyId: companyId) else { return }
            let all = try Agent.filter(Column("companyId") == companyId && Column("state") != AgentState.killed.rawValue).order(Column("name")).fetchAll(db)
            let live = all.filter { !$0.paused }
            guard !live.contains(where: { $0.state == .ready || $0.state == .running }) else { return }
            let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

            var waits: [String] = [], involved = Set<String>()
            var waiters: [(agent: Agent, line: String?)] = []
            for a in live where a.state == .blocked {
                guard try !Store.engineHolds(db: db, a.blocker, of: a) else { return }
                involved.insert(a.id)
                var item: WorkItem?
                let mateId: String?
                switch a.blocker {
                case .usageLimit?, .turnBudget?, .retry?, nil: return
                case .owner(_, let askId)?:
                    if let askId, try Ask.fetchOne(db, key: askId)?.status.isPending == true { return }
                    waits.append("@\(a.name) waits for you")
                    continue
                case .agent(let id)?: mateId = id
                case .workItem(let id, _)?:
                    guard let found = try WorkItem.fetchOne(db, key: id), found.status != .done else { return }   // `sweepEndedWaits`
                    if let own = try Store.ownItemBelow(db: db, itemId: id, agentId: a.id) {
                        waits.append("@\(a.name) waits for \(found.key), which waits on \(own.key), an item of its own")
                        waiters.append((a, "\(found.key) waits on \(own.key), which is yours: go on with \(own.key), or name who or what it waits for."))
                        continue
                    }
                    item = found
                    mateId = found.status == .inReview ? found.reviewerId : try Store.leaseHolderId(db: db, itemId: id) ?? found.ownerId
                }
                guard let mateId, mateId != a.id, let mate = byId[mateId] else {
                    waits.append("@\(a.name) waits for \(item.map { "\($0.key), which nobody has" } ?? "somebody who left")")
                    continue
                }
                involved.insert(mate.id)
                let rests = mate.paused ? "paused" : mate.state == .sleeping ? "asleep" : nil
                let line: String
                if let item {
                    waits.append("@\(a.name) waits for \(item.key) (@\(mate.name)\(rests.map { ", \($0)" } ?? ""))")
                    line = "@\(mate.name), who \(item.status == .inReview ? "reviews" : "has") \(item.key), is \(rests ?? "")"
                } else {
                    waits.append("@\(a.name) waits for @\(mate.name)\(rests.map { " (\($0))" } ?? "")")
                    line = "@\(mate.name) \(mate.paused ? "is paused" : "has nothing pending from you")"
                }
                if rests != nil { waiters.append((a, "\(line): go on, ask \(mate.paused ? "somebody else" : "again"), or name what is missing.")) }
            }
            var holders: [(agent: Agent, line: String?)] = []
            for lease in try WorkLease.filter(Column("companyId") == companyId).order(Column("acquiredAt")).fetchAll(db) {
                guard let a = byId[lease.agentId], !a.paused, a.state == .sleeping, let item = try WorkItem.fetchOne(db, key: lease.itemId),
                      item.status == .inProgress else { continue }
                involved.insert(a.id)
                waits.append("@\(a.name) has \(item.key) and is asleep")
                holders.append((a, "You hold \(item.key) and named nobody you wait for: go on with it, or say with set_blocked who or what is missing."))
            }
            // What they wait for is with the owner: that is no standstill.
            guard try Ask.filter(Column("companyId") == companyId && Column("status") == AskStatus.pendingOwner && Column("kind") != AskKind.engineAlert
                                 && involved.contains(Column("requesterId"))).fetchCount(db) == 0 else { return }

            let lost = try live.filter { try $0.state == .sleeping && Store.hasPendingWork(db: db, agentId: $0.id) }.map { (agent: $0, line: String?.none) }
            let moves = try Self.moves(db, companyId: companyId)
            for step in [lost, waiters, holders] {
                let wake = try step.filter { try (Self.standstillLevel(db, companyId: companyId, $0.agent.id) ?? -1) < moves }
                guard !wake.isEmpty else { continue }
                for (agent, line) in wake {
                    try db.execute(sql: "INSERT OR REPLACE INTO agingNotice(companyId, subject, level) VALUES (?, ?, ?)",
                                   arguments: [companyId, Self.standstillMark(agent.id), moves])
                    try Store.transition(db: db, agentId: agent.id, to: .ready, now: now)
                    guard let line else { continue }
                    try MessageRouter(store: self).sendDM(db: db, companyId: companyId, from: .system, to: agent.name, text: line, now: now,
                                                          parseMentions: false)
                }
                return
            }
            // One alert. A deadlock that has one of its own (`deadlock:…`) is not told twice.
            guard !waits.isEmpty, try Self.standstillLevel(db, companyId: companyId, "owner") == nil,
                  try Ask.filter(Column("companyId") == companyId && Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner
                                 && Column("subjectId").like(Self.engineAlertKey("deadlock:") + "%")).fetchCount(db) == 0 else { return }
            try db.execute(sql: "INSERT INTO agingNotice(companyId, subject, level) VALUES (?, ?, ?)",
                           arguments: [companyId, Self.standstillMark("owner"), moves])
            let more = waits.count > 8 ? "; and \(waits.count - 8) more" : ""
            try EngineAlerts.raise(
                store: self, db: db,
                text: "\(Store.flat(company.name, max: 100)) stands still: \(waits.prefix(8).joined(separator: "; "))\(more). "
                    + "A direct message from you to one of them gets it going again.",
                now: now, reason: Self.standstillReason(companyId), scope: .company(companyId))
        }
    }

    /// Work goes on: the owner's alert of the standstill closes, and the next standstill may raise one again.
    func endStandstill(companyId: String, now: Date = Store.now()) throws {
        guard try writer.read({ try Self.standstillLevel($0, companyId: companyId, "owner") }) != nil else { return }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM agingNotice WHERE companyId = ? AND subject = ?", arguments: [companyId, Self.standstillMark("owner")])
            try resolveEngineAlerts(db, reasons: [Self.standstillReason(companyId)], now: now)
        }
    }

    private static func standstillLevel(_ db: Database, companyId: String, _ whose: String) throws -> Int? {
        try Int.fetchOne(db, sql: "SELECT level FROM agingNotice WHERE companyId = ? AND subject = ?", arguments: [companyId, standstillMark(whose)])
    }

    /// How often an item of the company was handed in or finished: what a turn that changed nothing does not move.
    private static func moves(_ db: Database, companyId: String) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT (SELECT COUNT(*) FROM workItemEvent WHERE companyId = ? AND kind = 'submitted')
                 + (SELECT COUNT(*) FROM workItem WHERE companyId = ? AND status = 'done')
            """, arguments: [companyId, companyId]) ?? 0
    }

    /// Items are unfinished, and none of them is in the engine's hands or the owner's: no check or merge, no pull request out, no item
    /// blocked on an open ask, no notice that wakes a sleeping agent by itself later.
    private static func nothingOnItsWay(_ db: Database, companyId: String) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM workItem WHERE companyId = :c AND status NOT IN ('done', 'backlog'))
            AND NOT EXISTS(SELECT 1 FROM verificationRun WHERE companyId = :c AND status IN ('queued', 'running'))
            AND NOT EXISTS(SELECT 1 FROM mergeRequest WHERE companyId = :c AND status IN ('queued', 'running', 'landing', 'handedToPR'))
            AND NOT EXISTS(SELECT 1 FROM workItem JOIN ask ON ask.id = workItem.blockedAskId
                           WHERE workItem.companyId = :c AND workItem.status = 'blocked' AND ask.status IN ('pendingInternal', 'pendingOwner'))
            AND NOT EXISTS(SELECT 1 FROM workNotice JOIN agent ON agent.id = workNotice.agentId
                           WHERE agent.companyId = :c AND agent.state = 'sleeping' AND agent.paused = 0
                           AND workNotice.deliveredTurnId IS NULL AND workNotice.wakes = 1)
            """, arguments: ["c": companyId]) == true
    }
}

extension Orchestrator {
    /// Looks at each running company once per tick, from the agents the tick has read: no database work while anybody is ready or runs.
    /// A company that has stood still for `Liveness.standstillAfter` gets one step of `Store.breakStandstill`, then as long again.
    func standstillTick(now: Date, companies: [Company], agents: [Agent]) {
        let byCompany = Dictionary(grouping: agents, by: \.companyId)
        for c in companies where c.status == .running {
            let works = runningByCompany[c.id] != nil || mergeTasks[c.id] != nil || smokeTasks[c.id] != nil || releaseTasks[c.id] != nil
                || (byCompany[c.id] ?? []).contains { dispatching.contains($0.id) || !$0.paused && ($0.state == .ready || $0.state == .running) }
            if works {
                standstillSince[c.id] = nil
                if goingCompanies.insert(c.id).inserted { attempt { try store.endStandstill(companyId: c.id, now: now) } }
                continue
            }
            goingCompanies.remove(c.id)
            let active = store.activeNow(companyId: c.id)
            guard let since = standstillSince[c.id] else { standstillSince[c.id] = active; continue }
            guard active - since >= Liveness.standstillAfter else { continue }
            standstillSince[c.id] = active
            attempt { try store.breakStandstill(companyId: c.id, now: now) }
        }
    }
}
