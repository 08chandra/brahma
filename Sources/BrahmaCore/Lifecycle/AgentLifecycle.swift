import Foundation
import GRDB

public enum LifecycleError: Error, Equatable { case illegal(from: AgentState, to: AgentState) }

public enum AgentLifecycle {
    private static let legal: Set<[AgentState]> = [
        [.sleeping, .ready], [.sleeping, .blocked],
        [.ready, .running], [.ready, .blocked], [.ready, .sleeping],
        [.running, .sleeping], [.running, .ready], [.running, .blocked],
        [.blocked, .ready], [.blocked, .sleeping],
    ]

    public static func canTransition(from: AgentState, to: AgentState) -> Bool {
        if to == .killed { return from != .killed }
        return legal.contains([from, to])
    }
}

extension Store {
    /// Validates, then persists the new state and a `stateChanged` event in one transaction.
    /// `paused` and `requestedBlocker` are left untouched.
    @discardableResult
    public func transition(agentId: String, to: AgentState, blocker: Blocker? = nil, now: Date = Store.now()) throws -> Agent {
        try writer.write { db in try transitionAndRelease(db: db, agentId: agentId, to: to, blocker: blocker, now: now) }
    }

    /// `transition`, plus what leaving the company does to the org (`offboard`): asks and reviews re-routed, leases marked
    /// expired, items unassigned with an auto hand-off, reports reparented, an acting CEO named, observers told.
    func transitionAndRelease(db: Database, agentId: String, to: AgentState, blocker: Blocker? = nil, now: Date) throws -> Agent {
        // Teammates blocked on an agent that is killed are released by the transition; each is told why it is awake (an
        // engine DM through the normal path), or it would have nothing to act on.
        var waiters: [Agent] = []
        if to == .killed, let target = try Agent.fetchOne(db, key: agentId) {
            waiters = try Agent.filter(Column("companyId") == target.companyId && Column("state") == AgentState.blocked.rawValue)
                .fetchAll(db).filter { $0.id != agentId && $0.blocker == .agent(agentId) }
        }
        let agent = try Store.transition(db: db, agentId: agentId, to: to, blocker: blocker, now: now)
        if to == .killed {
            try offboard(db: db, agent: agent, now: now)
            for waiter in waiters {
                try MessageRouter(store: self).sendDM(
                    db: db, companyId: waiter.companyId, from: .system, to: waiter.name,
                    text: "@\(agent.name) was removed from the company while you were waiting on them. "
                        + "Re-plan: ask someone else or continue without them.", now: now)
            }
        }
        return agent
    }

    /// Same as `transition(agentId:to:blocker:now:)`, for callers already inside a write transaction.
    @discardableResult
    static func transition(db: Database, agentId: String, to: AgentState, blocker: Blocker? = nil, now: Date) throws -> Agent {
        guard var agent = try Agent.fetchOne(db, key: agentId) else { throw StoreError.notFound }
        let from = agent.state
        guard AgentLifecycle.canTransition(from: from, to: to) else { throw LifecycleError.illegal(from: from, to: to) }
        agent.state = to
        agent.blocker = to == .blocked ? blocker : nil
        agent.readySince = to == .ready ? now : nil
        try agent.update(db)
        try ActivityEvent(companyId: agent.companyId, agentId: agent.id, turnId: nil, kind: .stateChanged,
                          text: "\(from.rawValue) -> \(to.rawValue)", createdAt: now).insert(db)
        if to == .killed {
            try releaseWaiters(db: db, on: agent, now: now)
            // Its own grants (agent scope, once) go with it; role and company grants stay.
            try Store.revokeGrantsOfKilled(db: db, agent: agent, now: now)
        }
        return agent
    }

    /// Nobody may wait on a killed agent: teammates blocked on it become ready (sleeping if paused), and a
    /// pending `set_blocked` request naming it is dropped.
    private static func releaseWaiters(db: Database, on killed: Agent, now: Date) throws {
        for var other in try Agent.filter(Column("companyId") == killed.companyId).fetchAll(db) where other.id != killed.id {
            if other.requestedBlocker == .agent(killed.id) {
                other.requestedBlocker = nil
                try other.update(db, columns: ["requestedBlocker"])
            }
            if other.state == .blocked, other.blocker == .agent(killed.id) {
                try transition(db: db, agentId: other.id, to: other.paused ? .sleeping : .ready, now: now)
            }
        }
    }

    // MARK: What ends a wait

    /// The engine's own holds, all of them: the doctor's, the watchdog's (for the manager it told, else for the owner) and the one
    /// after output that could not be read. An agent's own wait for the owner has the same shape, so they are told apart by their
    /// reasons; one that names an ask is the agent's.
    static func engineHolds(db: Database, _ blocker: Blocker?, of agent: Agent) throws -> Bool {
        switch blocker {
        case .owner(let reason, .none)?:
            return PathBytes.hasPrefix(reason, doctorHoldPrefix) || PathBytes.hasPrefix(reason, Watchdog.holdPrefix)
                || PathBytes.hasSuffix(reason, unreadableHoldSuffix)
        case .agent(let managerId)?:
            // The manager was told (`watchdogEscalate`), and no turn of the agent's own has ended since.
            return try Int.fetchOne(db, sql: """
                SELECT 1 FROM inboxItem JOIN message ON message.id = inboxItem.messageId
                WHERE inboxItem.agentId = ? AND message.senderId = 'system' AND instr(message.text, ?) = 1
                AND NOT EXISTS(SELECT 1 FROM turn WHERE turn.agentId = ? AND turn.kind IN ('work', 'plan', 'notice')
                               AND (turn.outcome = 'succeeded' OR turn.stopReason IN (?, ?)) AND turn.startedAt > message.createdAt) LIMIT 1
                """, arguments: [managerId, Watchdog.alertStart(agent.name), agent.id, TurnStop.turnCap, TurnStop.budgetCap]) != nil
        default: return false
        }
    }

    static let unreadableHoldSuffix = " turns in a row failed; the last one's output could not be read"

    /// Whether the owner's own DM ends the agent's wait: also one for a teammate or an item, but not the watchdog's for a manager.
    /// Limits, budgets and retries have their own clocks.
    static func ownerDMEnds(db: Database, _ blocker: Blocker?, of agent: Agent) throws -> Bool {
        switch blocker {
        case .owner?, .workItem?: return true
        case .agent?: return try !engineHolds(db: db, blocker, of: agent)
        case .usageLimit?, .turnBudget?, .retry?, nil: return false
        }
    }

    /// Whether a decision on one of the agent's own asks ends its wait for the owner: not while an ask it named is open, and not
    /// a hold of the engine's.
    static func decisionEnds(db: Database, _ blocker: Blocker?, of agent: Agent) throws -> Bool {
        guard case .owner(_, let askId)? = blocker, try !engineHolds(db: db, blocker, of: agent) else { return false }
        guard let askId, let named = try Ask.fetchOne(db, key: askId) else { return true }
        return !named.status.isPending
    }

    /// Whether what came while the agent was not blocked, and no turn has shown it, ends the wait it is about to go (back) to. An
    /// item or a named ask: the next tick looks at them (`sweepEndedWaits`).
    static func answered(db: Database, _ blocker: Blocker?, of agent: Agent) throws -> Bool {
        let senders = try unreadSenders(db: db, agentId: agent.id)
        switch blocker {
        case .agent(let id)? where senders.contains(id): return true
        case .owner? where senders.contains("owner"): return true
        case .owner?: if try decisionEnds(db: db, blocker, of: agent), try hasUnreadDecision(db: db, agentId: agent.id) { return true }
        default: break
        }
        return try hasUnreadOwnerDM(db: db, agentId: agent.id) && ownerDMEnds(db: db, blocker, of: agent)
    }

    /// Who sent the waking messages that no turn has shown the agent.
    static func unreadSenders(db: Database, agentId: String) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT message.senderId FROM inboxItem JOIN message ON message.id = inboxItem.messageId
            WHERE inboxItem.agentId = ? AND inboxItem.deliveredTurnId IS NULL AND inboxItem.wakes = 1
            """, arguments: [agentId])
    }

    /// Whether the agent has a decision on one of its own asks (`tellRequester`: `A-<n> …` from @system) that no turn has shown it.
    static func hasUnreadDecision(db: Database, agentId: String) throws -> Bool {
        try Int.fetchOne(db, sql: """
            SELECT 1 FROM inboxItem JOIN message ON message.id = inboxItem.messageId
            JOIN ask ON ask.companyId = message.companyId AND ask.requesterId = inboxItem.agentId
            WHERE inboxItem.agentId = ? AND inboxItem.deliveredTurnId IS NULL AND message.senderId = 'system'
            AND ask.status NOT IN ('pendingInternal', 'pendingOwner') AND message.text LIKE 'A-' || ask.number || ' %' LIMIT 1
            """, arguments: [agentId]) != nil
    }

    /// Whether the agent has a DM of the owner's to it that no turn has shown it.
    static func hasUnreadOwnerDM(db: Database, agentId: String) throws -> Bool {
        try Int.fetchOne(db, sql: """
            SELECT 1 FROM inboxItem JOIN message ON message.id = inboxItem.messageId
            JOIN channel ON channel.id = message.channelId AND channel.kind = 'dm'
            JOIN channelMember ON channelMember.channelId = channel.id AND channelMember.member = inboxItem.agentId
            WHERE inboxItem.agentId = ? AND inboxItem.deliveredTurnId IS NULL AND inboxItem.wakes = 1 AND message.senderId = 'owner'
            LIMIT 1
            """, arguments: [agentId]) != nil
    }

    /// What ended a wait: its item is done, or what the agent is told (nil: an unread notice says it).
    private enum WaitEnd { case done(WorkItem), told(String?) }

    /// Blocked agents whose wait is over. The SQL finds who may be one of them, `waitEnd` decides.
    private func endedWaits(_ db: Database, now: Date) throws -> [(agent: Agent, end: WaitEnd)] {
        try Agent.fetchAll(db, sql: """
            SELECT agent.* FROM agent
            LEFT JOIN workItem ON workItem.id = json_extract(agent.blocker, '$.workItem.id')
            LEFT JOIN ask ON ask.id = json_extract(agent.blocker, '$.owner.askId')
            WHERE agent.state = 'blocked' AND (
                json_extract(agent.blocker, '$.owner.askId') IS NOT NULL
                    AND (ask.id IS NULL OR ask.status NOT IN ('pendingInternal', 'pendingOwner'))
                OR json_extract(agent.blocker, '$.workItem.id') IS NOT NULL AND (workItem.id IS NULL OR workItem.status = 'done')
                OR COALESCE(json_extract(agent.blocker, '$.workItem.id'), json_extract(agent.blocker, '$.agent._0')) IS NOT NULL
                    AND EXISTS(SELECT 1 FROM workNotice WHERE agentId = agent.id AND deliveredTurnId IS NULL))
            """).compactMap { agent in try waitEnd(db, agent, now: now).map { (agent, $0) } }
    }

    private func waitEnd(_ db: Database, _ agent: Agent, now: Date) throws -> WaitEnd? {
        guard let end = try newsThatEnds(db, agent, now: now) else { return nil }
        // (Asked last: it reads the manager's messages.)
        return try Store.engineHolds(db: db, agent.blocker, of: agent) ? nil : end
    }

    private func newsThatEnds(_ db: Database, _ agent: Agent, now: Date) throws -> WaitEnd? {
        switch agent.blocker {
        case .workItem(let id, let key)?:
            guard let item = try WorkItem.fetchOne(db, key: id) else { return .told("\(key) no longer exists; you no longer wait for it.") }
            if item.status == .done { return .done(item) }
        case .owner(_, let askId?)?:
            guard let ask = try Ask.fetchOne(db, key: askId) else { return .told("The ask you waited for no longer exists.") }
            return ask.status.isPending ? nil : .told("\(ask.ref) is \(ask.status.rawValue); you no longer wait for it.")
        case .agent(let id)?:
            // The verdict it may have waited for: an item of its own that this teammate reviewed is merged.
            if let key = try String.fetchOne(db, sql: """
                SELECT workItem.key \(Store.unreadNews) AND workItemEvent.kind = 'merged' AND workItem.status = 'done'
                AND workItem.ownerId = workNotice.agentId AND workItem.reviewerId = ? ORDER BY workNotice.id DESC LIMIT 1
                """, arguments: [agent.id, id]) {
                return .told("\(key) is merged; you no longer wait for its review.")
            }
        default: return nil
        }
        // Work of its own came to it, whoever it waits for, and nobody else goes on with that: an item came back, or the last item that
        // one waited on is done and it can be taken now.
        let active = try Store.activeNow(db: db, companyId: agent.companyId)
        let its = try WorkItem.fetchAll(db, sql: """
            SELECT DISTINCT workItem.* \(Store.unreadNews) AND workNotice.wakes = 1 AND (
                workItem.status = 'inProgress' AND workItemEvent.kind <> 'commented'
                    AND workNotice.agentId IN (workItem.ownerId, (SELECT agentId FROM workLease WHERE itemId = workItem.id))
                OR workItem.status = 'ready' AND workItemEvent.kind = 'dependencyDone' AND workItem.ownerId = workNotice.agentId)
            """, arguments: [agent.id])
        let goesOn = try its.contains {
            try $0.status == .inProgress || claimRefusal(db, item: $0, agentId: agent.id, active: active, now: now) == nil
        }
        return goesOn ? .told(nil) : nil
    }

    /// The notices no turn has shown an agent, with their events and items.
    private static let unreadNews = """
        FROM workNotice JOIN workItemEvent ON workItemEvent.id = workNotice.eventId JOIN workItem ON workItem.id = workItemEvent.itemId
        WHERE workNotice.agentId = ? AND workNotice.deliveredTurnId IS NULL
        """

    /// The tick's pass over them. What ends a wait wakes only who is blocked at that moment: an agent in a turn becomes blocked
    /// after it (its own `set_blocked`, or the blocker a review turn puts back, `wakeBlockedReviewer`), and a notice wakes nobody
    /// who is blocked. Each notice ends one wait: the next turn has read it.
    func sweepEndedWaits(now: Date = Store.now()) throws {
        guard try !writer.read({ try endedWaits($0, now: now) }).isEmpty else { return }
        try writer.write { db in
            var done = Set<String>()
            for (agent, end) in try endedWaits(db, now: now) {
                switch end {
                case .done(let item):
                    if done.insert(item.id).inserted { try wakeItemWaiters(db: db, item: item, now: now) }
                case .told(let text):
                    try Store.transition(db: db, agentId: agent.id, to: agent.paused ? .sleeping : .ready, now: now)
                    guard let text else { continue }
                    try MessageRouter(store: self).sendDM(db: db, companyId: agent.companyId, from: .system, to: agent.name, text: text, now: now)
                }
            }
        }
    }

    // MARK: Blockers put aside

    /// A hold of the engine's that was put aside (`requestedBlocker`), for a review that went away or by a turn that was cut short,
    /// holds again before a turn starts, unless it was answered meanwhile.
    func restoreEngineHolds(now: Date = Store.now()) throws {
        let aside = """
            SELECT * FROM agent WHERE state = 'ready' AND requestedBlocker IS NOT NULL AND id NOT IN
            (SELECT reviewerId FROM workItem WHERE reviewerId IS NOT NULL AND \(Store.pendingReviewWhere))
            """
        guard try writer.read({ try Agent.fetchOne($0, sql: aside) }) != nil else { return }
        try writer.write { db in
            for var agent in try Agent.fetchAll(db, sql: aside) {
                let hold = agent.requestedBlocker
                guard try Store.engineHolds(db: db, hold, of: agent) else { continue }
                agent.requestedBlocker = nil
                try agent.update(db, columns: ["requestedBlocker"])
                guard try !Store.answered(db: db, hold, of: agent) else { continue }
                try Store.transition(db: db, agentId: agent.id, to: .blocked, blocker: hold, now: now)
            }
        }
    }

    /// A blocker requested before this work turn (for a review that did not come, or left by a crash) is not the turn's to end in,
    /// unless it is a hold of the engine's.
    func dropOlderBlocker(_ older: Blocker, agentId: String) throws {
        try writer.write { db in
            guard var agent = try Agent.fetchOne(db, key: agentId), agent.requestedBlocker == older,
                  try !Store.engineHolds(db: db, older, of: agent) else { return }
            agent.requestedBlocker = nil
            try agent.update(db, columns: ["requestedBlocker"])
        }
    }

    public func startTurn(agentId: String, now: Date = Store.now()) throws -> Turn {
        try startTurn(agentId: agentId, now: now, fenceWait: PurgeFence.defaultWait)
    }

    /// `startTurn`, recorded under the company's `PurgeFence` held shared (C2b fix round 1), waiting up to `fenceWait` while
    /// an owner's purge holds it; `WorkError.conflict` past that.
    public func startTurn(agentId: String, now: Date, fenceWait: Duration) throws -> Turn {
        guard let home = dataHome ?? refHooks.fenceHome else { return try startTurnRecord(agentId: agentId, now: now) }
        guard let companyId = try writer.read({ db in
            try String.fetchOne(db, sql: "SELECT companyId FROM agent WHERE id = ?", arguments: [agentId])
        }) else { throw StoreError.notFound }
        guard let turn = try PurgeFence.withShared(home: home, companyId: companyId, wait: fenceWait, {
            try startTurnRecord(agentId: agentId, now: now)
        }) else { throw WorkError.conflict("the owner is purging content in this company; start the turn again in a moment") }
        return turn
    }

    private func startTurnRecord(agentId: String, now: Date) throws -> Turn {
        try writer.write { db in
            guard let agent = try Agent.fetchOne(db, key: agentId) else { throw StoreError.notFound }
            var turn = Turn(id: UUID().uuidString, agentId: agentId, companyId: agent.companyId, startedAt: now,
                            endedAt: nil, outcome: .inProgress, summary: nil, costUSD: nil)
            try turn.insert(db)
            turn.freshSessionReason = try Store.applyPendingSessionReset(db: db, agentId: agentId, turnId: turn.id)
            return turn
        }
    }

    /// Records the end of a turn that is still in progress. Returns false, changing nothing, if the turn was
    /// already finished (e.g. marked interrupted by crash recovery) so a late finish cannot clobber it.
    @discardableResult
    public func finishTurn(id: String, outcome: TurnOutcome, summary: String?, costUSD: Double?, now: Date = Store.now()) throws -> Bool {
        try writer.write { db in
            try Store.finishTurn(db: db, id: id, outcome: outcome, summary: try redact(summary), costUSD: costUSD, now: now)
        }
    }

    static func finishTurn(db: Database, id: String, outcome: TurnOutcome, summary: String?, costUSD: Double?, infra: Bool = false,
                           reportedStatus: String? = nil, sessionResetReason: String? = nil, now: Date) throws -> Bool {
        guard var turn = try Turn.fetchOne(db, key: id) else { throw StoreError.notFound }
        guard turn.outcome == .inProgress else { return false }
        turn.outcome = outcome; turn.summary = summary; turn.costUSD = costUSD; turn.infra = infra; turn.endedAt = now
        turn.reportedStatus = reportedStatus; turn.sessionResetReason = sessionResetReason
        try turn.update(db)
        try db.execute(sql: "DELETE FROM turnCredential WHERE turnId = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM turnQuotaUsage WHERE turnId = ?", arguments: [id])
        return true
    }

    public func turnCount(agentId: String, since: Date) throws -> Int {
        try writer.read { db in
            try Turn.filter(Column("agentId") == agentId && Column("startedAt") >= since && Column("infra") == false
                             && Column("sessionResetReason") == nil).fetchCount(db)
        }
    }

    public func oldestTurnStart(agentId: String, since: Date) throws -> Date? {
        try writer.read { db in
            try Turn.filter(Column("agentId") == agentId && Column("startedAt") >= since && Column("infra") == false
                             && Column("sessionResetReason") == nil)
                .order(Column("startedAt")).fetchOne(db)?.startedAt
        }
    }

    /// Crash recovery: in-progress turns become interrupted; agents recorded running return to ready.
    /// Returns the number of agents recovered.
    public func recoverInterruptedTurns(now: Date = Store.now()) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "UPDATE turn SET outcome = ?, endedAt = ? WHERE outcome = ?",
                           arguments: [TurnOutcome.interrupted.rawValue, now, TurnOutcome.inProgress.rawValue])
            try db.execute(sql: "DELETE FROM turnCredential WHERE turnId IN (SELECT id FROM turn WHERE outcome <> ?)",
                           arguments: [TurnOutcome.inProgress.rawValue])
            try db.execute(sql: "DELETE FROM turnQuotaUsage WHERE turnId IN (SELECT id FROM turn WHERE outcome <> ?)",
                           arguments: [TurnOutcome.inProgress.rawValue])
            let running = try Agent.filter(Column("state") == AgentState.running.rawValue).fetchAll(db)
            for var agent in running {
                agent.state = .ready; agent.blocker = nil; agent.readySince = now
                try agent.update(db)
                try ActivityEvent(companyId: agent.companyId, agentId: agent.id, turnId: nil, kind: .stateChanged,
                                  text: "running -> ready (recovered)", createdAt: now).insert(db)
            }
            return running.count
        }
    }

    public func appendEvent(_ e: ActivityEvent) throws {
        var event = e
        event.text = try redact(e.text)
        try writer.write { db in try event.insert(db) }
    }

    public func events(afterId: Int64, companyId: String? = nil, limit: Int = 500) throws -> [ActivityEvent] {
        try writer.read { db in
            var request = ActivityEvent.filter(Column("id") > afterId)
            if let companyId { request = request.filter(Column("companyId") == companyId) }
            return try request.order(Column("id")).limit(limit).fetchAll(db)
        }
    }
}
