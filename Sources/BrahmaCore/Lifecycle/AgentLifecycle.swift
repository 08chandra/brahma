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

    /// Whether the owner's own DM ends the agent's wait: also one for a teammate or an item, but not the watchdog's, which took
    /// its work back and left it to its manager. Limits, budgets and retries have their own clocks.
    static func ownerDMEnds(db: Database, _ blocker: Blocker?, of agent: Agent) throws -> Bool {
        switch blocker {
        case .owner?, .workItem?: return true
        case .agent(let id)?: return try !watchdogHolds(db: db, agent, for: id)
        case .usageLimit?, .turnBudget?, .retry?, nil: return false
        }
    }

    /// The manager was told (`watchdogEscalate`), and the agent has had no turn of its own since (reviews aside).
    private static func watchdogHolds(db: Database, _ agent: Agent, for managerId: String) throws -> Bool {
        try Int.fetchOne(db, sql: """
            SELECT 1 FROM inboxItem JOIN message ON message.id = inboxItem.messageId
            WHERE inboxItem.agentId = ? AND message.senderId = 'system' AND instr(message.text, ?) = 1
            AND NOT EXISTS(SELECT 1 FROM turn WHERE turn.agentId = ? AND turn.kind NOT IN ('review', 'audit')
                           AND turn.startedAt > message.createdAt) LIMIT 1
            """, arguments: [managerId, Watchdog.alertStart(agent.name), agent.id]) != nil
    }

    /// Whether a decision on one of the agent's own asks ends its wait for the owner: not while an ask it named is open, and not
    /// a hold of the watchdog or the doctor.
    static func decisionEnds(db: Database, _ blocker: Blocker?) throws -> Bool {
        guard case .owner(let reason, let askId)? = blocker, !PathBytes.hasPrefix(reason, Watchdog.holdPrefix),
              !PathBytes.hasPrefix(reason, doctorHoldPrefix) else { return false }
        guard let askId, let named = try Ask.fetchOne(db, key: askId) else { return true }
        return !named.status.isPending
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

    /// Drops a blocker requested before this turn, unless another one has taken its place.
    func dropRequestedBlocker(_ stale: Blocker, agentId: String) throws {
        try writer.write { db in
            guard var agent = try Agent.fetchOne(db, key: agentId), agent.requestedBlocker == stale else { return }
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
