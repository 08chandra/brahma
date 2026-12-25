import Foundation
import GRDB

extension Store {
    /// Owner pause/wake. Flips only the `paused` column (MCP processes write other columns concurrently).
    /// Pausing a running agent just sets the flag: the orchestrator sleeps it at turn end. Pausing a ready or
    /// blocked agent also moves it to sleeping. Waking clears the flag and moves sleeping/blocked agents to ready.
    /// One that holds an item its last turn was stuck on is told to go on, or it would have nothing to act on and sleep again.
    /// A killed agent is left untouched. Returns the agent as written.
    @discardableResult
    public func setPaused(agentId: String, _ paused: Bool, now: Date = Store.now()) throws -> Agent {
        try writer.write { db in
            guard let current = try Agent.fetchOne(db, key: agentId) else { throw StoreError.notFound }
            guard current.state != .killed else { return current }
            _ = try Agent.filter(key: agentId).updateAll(db, Column("paused").set(to: paused))
            // The pause start in company-active time, for ask rerouting; cleared on wake.
            if paused != current.paused || !paused {
                let since: Double? = paused ? try Store.activeNow(db: db, companyId: current.companyId) : nil
                _ = try Agent.filter(key: agentId).updateAll(db, Column("pausedActive").set(to: since))
            }
            // Waking ends every wait, also one put aside for a review turn.
            if !paused, current.state != .running {
                _ = try Agent.filter(key: agentId).updateAll(db, Column("requestedBlocker").set(to: nil))
            }
            if paused {
                if current.state == .ready || current.state == .blocked {
                    return try Store.transition(db: db, agentId: agentId, to: .sleeping, now: now)
                }
            } else if current.state == .sleeping || current.state == .blocked {
                let woken = try Store.transition(db: db, agentId: agentId, to: .ready, now: now)
                if try !Store.hasPendingWork(db: db, agentId: agentId), let key = try String.fetchOne(db, sql: """
                    SELECT workItem.key FROM workLease JOIN workItem ON workItem.id = workLease.itemId
                    WHERE workLease.agentId = ? AND workItem.status = 'inProgress' ORDER BY workLease.acquiredAt DESC LIMIT 1
                    """, arguments: [agentId]) {
                    try MessageRouter(store: self).sendDM(
                        db: db, companyId: current.companyId, from: .system, to: current.name,
                        text: "The owner woke you. You hold \(key): go on with it, or say with set_blocked who or what is missing.", now: now)
                }
                return woken
            }
            return try Agent.fetchOne(db, key: agentId) ?? current
        }
    }

    public func lastTurn(agentId: String) throws -> Turn? {
        try writer.read { db in
            try Turn.filter(Column("agentId") == agentId).order(Column("startedAt").desc, Column.rowID.desc).fetchOne(db)
        }
    }

    /// Highest activity event id, 0 when there are none.
    public func maxEventId() throws -> Int64 {
        try writer.read { db in try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM activityEvent") ?? 0 }
    }
}
