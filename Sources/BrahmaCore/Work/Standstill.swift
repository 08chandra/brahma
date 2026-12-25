import Foundation
import GRDB

extension Liveness {
    /// Company-active seconds a company has stood still before each step of `Store.breakStandstill`.
    static let standstillAfter: TimeInterval = 120
    /// So long without a further step, and the standstill is over: its alert closes. (An agent that is woken now and then, and changes
    /// nothing, does not end it.)
    static let standstillOver: TimeInterval = 600
    /// The owner is not told of the same waits again within these company-active seconds.
    static let standstillAgain: TimeInterval = 3 * 3600
}

/// What `Store.breakStandstill` finds.
private struct Standstill {
    struct Wait { var who: String?; var on: String?; var what: String; var text: String }
    /// Agents with what each is told when it is woken (nil: something of its own waits for it already).
    typealias Wakes = [(agent: Agent, line: String?)]

    /// For the owner: agents that the engine holds, items that nobody goes on with, and who waits for whom.
    var held: [Wait] = [], items: [Wait] = [], waits: [Wait] = []
    var lost: Wakes = [], hangsOn: Wakes = [], waiters: Wakes = []
    /// Whose open ask with the owner would explain it.
    var involved = Set<String>()
}

extension Store {
    /// The reason that keys the owner's alert, and the subjects of the marks in `agingNotice` (`sweepAging` leaves them alone).
    static func standstillReason(_ companyId: String) -> String { "standstill:\(companyId)" }
    private static func standstillMark(_ whose: String) -> String { "standstill:\(whose)" }

    /// The net under a company that stands still: items are unfinished, nobody runs or is ready, and nobody waits for a time, a limit or an
    /// ask that the owner has. Nothing in it moves by itself any more. One call is one step, the first of these that finds somebody:
    ///   1. whoever sleeps although there is something for them,
    ///   2. whoever it hangs on: the sleeping holder or assignee of an item, and who waits, through other items, for one of their own,
    ///   3. whoever waits for a teammate that sleeps with nothing pending, or for an item whose holder sleeps,
    ///   4. the owner, once: an alert that says who waits for what. An agent that the engine holds is named there, and never woken.
    ///
    /// Nobody is woken twice before an item has been handed in or finished since (`moves`). So the net costs at most one turn per agent for
    /// each time that happens, and one before the first. What a woken agent says or asks counts for nothing.
    ///
    /// Whether it is a standstill: a company that is quiet for another reason is not.
    @discardableResult
    func breakStandstill(companyId: String, now: Date = Store.now()) throws -> Bool {
        guard try writer.read({ try Self.nothingOnItsWay($0, companyId: companyId) }) else { return false }
        return try writer.write { db in
            guard let company = try Company.fetchOne(db, key: companyId), company.status == .running,
                  try Self.nothingOnItsWay(db, companyId: companyId), let found = try standstill(db, company: company, now: now) else { return false }
            let moves = try Self.moves(db, companyId: companyId)
            for step in [found.lost, found.hangsOn, found.waiters] {
                let wake = try step.filter { try (Self.standstillLevel(db, companyId: companyId, $0.agent.id) ?? -1) < moves }
                guard !wake.isEmpty else { continue }
                for (agent, line) in wake where try Agent.fetchOne(db, key: agent.id)?.state != .ready {
                    try Self.setStandstillLevel(db, companyId: companyId, agent.id, moves)
                    try Store.transition(db: db, agentId: agent.id, to: .ready, now: now)
                    guard let line else { continue }
                    try MessageRouter(store: self).sendDM(db: db, companyId: companyId, from: .system, to: agent.name, text: line, now: now,
                                                          parseMentions: false)
                }
                return true
            }
            try tellOwnerOfStandstill(db, company: company, found, now: now)
            return true
        }
    }

    /// Nil when it is none after all.
    private func standstill(_ db: Database, company: Company, now: Date) throws -> Standstill? {
        let all = try Agent.filter(Column("companyId") == company.id && Column("state") != AgentState.killed.rawValue).order(Column("name")).fetchAll(db)
        let live = all.filter { !$0.paused }
        guard !live.contains(where: { $0.state == .ready || $0.state == .running }) else { return nil }
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        func rests(_ a: Agent) -> String? { a.paused ? "paused" : a.state == .sleeping ? "asleep" : nil }
        var found = Standstill()

        for a in live where a.state == .blocked {
            found.involved.insert(a.id)
            if try Store.engineHolds(db: db, a.blocker, of: a) {
                let why: String
                if case .owner(let reason, _)? = a.blocker, !PathBytes.hasPrefix(reason, Watchdog.holdPrefix) {
                    why = PathBytes.hasPrefix(reason, Store.doctorHoldPrefix) ? "waits for the doctor (brahma doctor)" : "waits for a message from you after turns that failed"
                } else {
                    why = "is held since the watchdog stopped it (brahma wake \(company.slug) \(a.name) lets it go on)"
                }
                found.held.append(.init(who: a.id, what: "held", text: "@\(a.name) \(why)"))
                continue
            }
            var item: WorkItem?
            let mateId: String?
            switch a.blocker {
            case .usageLimit?, .turnBudget?, .retry?, nil: return nil
            case .owner(_, let askId)?:
                if let askId, try Ask.fetchOne(db, key: askId)?.status.isPending == true { return nil }
                found.waits.append(.init(who: a.id, what: "owner", text: "@\(a.name) waits for you"))
                continue
            case .agent(let id)?: mateId = id
            case .workItem(let id, _)?:
                guard let on = try WorkItem.fetchOne(db, key: id), on.status != .done else { return nil }   // `sweepEndedWaits`
                if let own = try ownItemBelow(db, itemId: id, agentId: a.id) {
                    found.waits.append(.init(who: a.id, what: on.key, text: "@\(a.name) waits for \(on.key), which waits on \(own.key), an item of its own"))
                    found.hangsOn.append((a, "\(on.key) waits on \(own.key), which is yours: go on with \(own.key), or name who or what it waits for."))
                    continue
                }
                item = on
                mateId = on.status == .inReview ? on.reviewerId : try Store.leaseHolderId(db: db, itemId: id) ?? on.ownerId
            }
            guard let mateId, mateId != a.id, let mate = byId[mateId] else {
                found.waits.append(.init(who: a.id, what: item?.key ?? "gone",
                                         text: "@\(a.name) waits for \(item.map { "\($0.key), which nobody has" } ?? "somebody who left")"))
                continue
            }
            found.involved.insert(mate.id)
            let line: String
            if let item {
                found.waits.append(.init(who: a.id, on: mate.id, what: item.key,
                                         text: "@\(a.name) waits for \(item.key) (@\(mate.name)\(rests(mate).map { ", \($0)" } ?? ""))"))
                line = "@\(mate.name), who \(item.status == .inReview ? "reviews" : "has") \(item.key), is \(rests(mate) ?? "")"
            } else {
                found.waits.append(.init(who: a.id, on: mate.id, what: "", text: "@\(a.name) waits for @\(mate.name)\(rests(mate).map { " (\($0))" } ?? "")"))
                line = "@\(mate.name) \(mate.paused ? "is paused" : "has nothing pending from you")"
            }
            if rests(mate) != nil { found.waiters.append((a, "\(line): go on, ask \(mate.paused ? "somebody else" : "again"), or name what is missing.")) }
        }

        // Items that nobody goes on with. (Whoever has one and waits is listed above.)
        for item in try WorkItem.filter(Column("companyId") == company.id && ![WorkItemStatus.done.rawValue, WorkItemStatus.backlog.rawValue].contains(Column("status")))
            .order(Column("number")).fetchAll(db) {
            let waitsOnOthers = try Int.fetchOne(db, sql: """
                SELECT 1 FROM workItemDependency d JOIN workItem dep ON dep.id = d.dependsOnId WHERE d.itemId = ? AND dep.status <> 'done'
                UNION ALL SELECT 1 FROM workItem WHERE parentId = ? AND status <> 'done' LIMIT 1
                """, arguments: [item.id, item.id]) != nil
            let holder = try Store.leaseHolderId(db: db, itemId: item.id)
            if try waitsOnOthers || (item.status == .ready && pathRefusal(db, item: item) != nil) { continue }
            let state = "\(item.key) is \(item.status.title)"
            guard let a = (holder ?? item.ownerId).flatMap({ byId[$0] }) else {
                found.items.append(.init(what: item.key, text: "\(state) and nobody has it"))
                continue
            }
            guard let rest = rests(a) else { continue }
            found.involved.insert(a.id)
            found.items.append(.init(who: a.id, what: item.key, text: "\(state), and @\(a.name), who has it, is \(rest)"))
            guard !a.paused, item.status == .ready || item.status == .inProgress else { continue }
            if holder != nil {
                found.hangsOn.append((a, "You hold \(item.key) and named nobody you wait for: go on with it, or say with set_blocked who or what is missing."))
            } else if try WorkLease.filter(Column("agentId") == a.id).fetchCount(db) == 0 {
                found.hangsOn.append((a, "\(state) and yours, and nobody else goes on with it: take it up, or give it to somebody."))
            }
        }
        // What they wait for is with the owner: that is no standstill.
        guard try Ask.filter(Column("companyId") == company.id && Column("status") == AskStatus.pendingOwner && Column("kind") != AskKind.engineAlert
                             && found.involved.contains(Column("requesterId"))).fetchCount(db) == 0 else { return nil }
        found.lost = try live.filter { try $0.state == .sleeping && Store.hasPendingWork(db: db, agentId: $0.id) }.map { ($0, nil) }
        return found
    }

    /// One alert for a standstill, and none for waits that the owner was told of within `Liveness.standstillAgain`, or that all hang on a
    /// deadlock that the owner was told of (`DeadlockRecord.ownerEscalated`).
    private func tellOwnerOfStandstill(_ db: Database, company: Company, _ found: Standstill, now: Date) throws {
        let all = found.held + found.items + found.waits
        var told = Set(try DeadlockRecord.filter(Column("companyId") == company.id && Column("resolvedAt") == nil && Column("ownerEscalated") == true)
            .fetchAll(db).flatMap(\.memberIds))
        func isNews(_ wait: Standstill.Wait) -> Bool {
            guard let who = wait.who else { return true }
            return !told.contains(who)
        }
        while let next = all.first(where: { wait in isNews(wait) && wait.on.map { told.contains($0) } == true })?.who { told.insert(next) }
        // The open alert says it already. One that the owner has settled does not.
        guard all.contains(where: isNews), try Ask.filter(Column("companyId") == company.id && Column("kind") == AskKind.engineAlert
            && Column("status") == AskStatus.pendingOwner && Column("subjectId") == Self.engineAlertKey(Self.standstillReason(company.id)))
            .fetchCount(db) == 0 else { return }
        let active = Int(try Store.activeNow(db: db, companyId: company.id))
        try db.execute(sql: "DELETE FROM agingNotice WHERE companyId = ? AND subject LIKE ? AND level <= ?",
                       arguments: [company.id, Self.standstillMark("told:%"), active - Int(Liveness.standstillAgain)])
        let same = "told:" + StableHash.fnv1a64(all.map { "\($0.who ?? "")>\($0.on ?? "")>\($0.what)" }.sorted().joined(separator: "|"))
        guard try Self.standstillLevel(db, companyId: company.id, same) == nil else { return }
        try Self.setStandstillLevel(db, companyId: company.id, same, active)
        try Self.setStandstillLevel(db, companyId: company.id, "owner", active)
        let more = all.count > 8 ? "; and \(all.count - 8) more" : ""
        let help = (found.hangsOn + found.waiters).first.map { " A direct message from you to @\($0.agent.name) gets it going again." } ?? ""
        try EngineAlerts.raise(
            store: self, db: db,
            text: "\(Store.flat(company.name, max: 100)) stands still: \(all.prefix(8).map(\.text).joined(separator: "; "))\(more).\(help)",
            now: now, reason: Self.standstillReason(company.id), scope: .company(company.id))
    }

    /// Work goes on: the owner's alert of the standstill closes.
    func endStandstill(companyId: String, now: Date = Store.now()) throws {
        guard try writer.read({ try Self.standstillLevel($0, companyId: companyId, "owner") }) != nil else { return }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM agingNotice WHERE companyId = ? AND subject = ?", arguments: [companyId, Self.standstillMark("owner")])
            try resolveEngineAlerts(db, reasons: [Self.standstillReason(companyId)], now: now)
        }
    }

    private static func setStandstillLevel(_ db: Database, companyId: String, _ whose: String, _ level: Int) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO agingNotice(companyId, subject, level) VALUES (?, ?, ?)",
                       arguments: [companyId, standstillMark(whose), level])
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
    /// Looks at each running company once per tick, from the agents the tick has read. A company that has stood still for
    /// `Liveness.standstillAfter` gets one step of `Store.breakStandstill`, then as long again. `open`: the companies in which an agent
    /// would get a turn now, or as soon as a running one ends; in another one a limit is what everybody waits for.
    func standstillTick(now: Date, companies: [Company], open: Set<String>, agents: [Agent]) {
        let byCompany = Dictionary(grouping: agents, by: \.companyId)
        for c in companies where c.status == .running {
            let active = store.activeNow(companyId: c.id)
            guard open.contains(c.id), mainBlocked[c.id] == nil else {
                standstillSince[c.id] = nil
                standstillStep[c.id] = active
                continue
            }
            // (An engine that starts takes the time from there: the alert of the one before it closes like any other.)
            let step = standstillStep[c.id] ?? active
            standstillStep[c.id] = step
            if active - step >= Liveness.standstillOver {
                standstillStep[c.id] = .infinity
                attempt { try store.endStandstill(companyId: c.id, now: now) }
            }
            let works = runningByCompany[c.id] != nil || mergeTasks[c.id] != nil || smokeTasks[c.id] != nil || releaseTasks[c.id] != nil
                || (byCompany[c.id] ?? []).contains { dispatching.contains($0.id) || !$0.paused && ($0.state == .ready || $0.state == .running) }
            guard !works else { standstillSince[c.id] = nil; continue }
            guard let since = standstillSince[c.id] else { standstillSince[c.id] = active; continue }
            guard active - since >= Liveness.standstillAfter else { continue }
            standstillSince[c.id] = active
            // Only a standstill keeps the alert open, not every quiet moment between two turns.
            attempt { if try store.breakStandstill(companyId: c.id, now: now) { standstillStep[c.id] = active } }
        }
    }
}
