import Foundation
import GRDB
import BrahmaEngineClient

/// Change topics (Plan P Task 5, POL-1; spec §5.5): which topic each table's writes move, and the tables no topic observes,
/// each with its reason. `ChangeTopicsTests.everyTableMapped` fails on a table that is in neither, so a later lane's new table
/// cannot silently skip notifications: it gets a topic here and its triggers (`triggerSQL`) in its own migration, or an
/// `unobserved` reason. `vP-change-topics` created the triggers of every table mapped when it was written.
package enum ChangeTopics {
    /// Table → the topic its inserts, updates and deletes bump.
    package static let map: [String: Topic] = [
        // Companies and their configuration.
        "company": .companies, "accessPreset": .companies, "clientConfigReview": .companies, "companyExtension": .companies,
        "companyTaint": .companies, "extensionBinding": .companies, "extensionEvent": .companies,
        "extensionPackage": .companies, "githubCompanyLogin": .companies, "githubCredentialGeneration": .companies,
        "githubLogin": .companies, "issueLink": .companies, "modelRoute": .companies, "ownerSettingChange": .companies,
        "secret": .companies, "secretUse": .companies, "setupDismissal": .companies, "trustedLogin": .companies,
        // Agents and the org.
        "agent": .agents, "agentSession": .agents, "orgIssue": .agents, "orgVacancy": .agents, "labCommit": .agents,
        "labTaint": .agents, "taintedLabCommit": .agents,
        // Turns.
        "turn": .turns, "turnCommit": .turns, "turnQuotaUsage": .turns, "turnTranscript": .turns, "taintHold": .turns,
        // Messages and channels.
        "message": .messages, "channel": .messages, "channelMember": .messages, "messageRef": .messages,
        "broadcastLog": .messages, "threadStat": .messages, "inboxItem": .messages, "ownerReadMark": .messages,
        // Work: items, leases, sprints, reviews, verification, merges, landing.
        "workItem": .work, "workItemDependency": .work, "workItemEvent": .work, "workItemLink": .work, "workLease": .work,
        "leaseClaim": .work, "workNotice": .work, "sprint": .work, "reviewAudit": .work, "diffComment": .work,
        "verificationRun": .work, "checkSnapshot": .work, "mergeRequest": .work, "mergeBatch": .work, "mergeRun": .work,
        "itemMerge": .work, "branchFreshness": .work, "deadlock": .work, "itemFact": .work, "handoff": .work,
        "taintedCommit": .work, "mainAcceptance": .work, "prLanding": .work, "issueComment": .work, "artifact": .work,
        // The owner's Inbox: asks, grants, notices, digests, requests.
        "ask": .inbox, "grant": .inbox, "accessRefusal": .inbox, "ownerNotice": .inbox, "agingNotice": .inbox,
        "ownerDigest": .inbox, "modeRequest": .inbox, "prActionApproval": .inbox, "showRequest": .inbox, "showMiss": .inbox,
        "conciergeRun": .inbox,
        "previewSurface": .preview, "previewState": .preview, "previewDemo": .preview,
        "release": .releases, "hosting": .releases, "mainSmokeRun": .releases,
        "resource": .resources, "refSnapshot": .resources, "refRead": .resources, "fileVouch": .resources,
        "purgeLog": .resources, "replayExport": .resources, "shareLease": .resources, "shareLeaseItem": .resources,
        "restoreEpoch": .resources,
        "kbPage": .handbook, "kbRevision": .handbook, "kbLink": .handbook, "kbLease": .handbook,
        "memoryDoc": .memory, "memoryEntry": .memory, "memoryRead": .memory,
        // Usage, prices and owner-wide budget settings.
        "usageState": .usage, "gatewayCharge": .usage, "gatewayUnpriced": .usage, "priceRow": .usage, "providerCap": .usage,
        "dailyShareClosure": .usage, "ultraReservation": .usage, "measureMeta": .usage,
        "nextRequestDay": .usage, "ownerSettings": .usage,
        // The engine: stop, holds, probes, timers, owner-wide preferences and clients, restores.
        "engineHold": .engine, "engineProbe": .engine, "engineStop": .engine, "timer": .engine, "sandboxCanary": .engine,
        "probeGate": .engine, "hookGate": .engine, "modelProbe": .engine, "modelProbeRequest": .engine,
        "machineTaint": .engine, "ownerPrefs": .engine, "ownerClient": .engine, "ownerClientSession": .engine,
        "ownerClientCall": .engine, "pushLog": .engine, "provider": .engine, "restoreEvent": .engine, "restoreMain": .engine,
    ]

    /// Tables whose topic is read from their AUTOINCREMENT sequence (`sqlite_sequence`, which every insert already moves)
    /// instead of bumped by a trigger: "cursor-polled (bench)". `ChangeTopicsBenchTests` measured a trigger on
    /// `activityEvent` at 0.67 of the insert throughput without it (gate 0.80), so the activity feed's topic is its newest
    /// row id, the same cursor the app reads it by (`events(afterId:)`). Inserts move it; updates and deletes (retention) do
    /// not, and the cursor needs neither.
    package static let cursorPolled: [String: Topic] = [
        "activityEvent": .events,
    ]

    /// Tables no topic observes, each with its reason (`everyTableMapped`). A reader of one of these relies on its part's
    /// reload when another topic moves, and on the app's 60 s safety refresh.
    package static let unobserved: [String: String] = [
        "changeTopic": "the counters themselves",
        "changeEpoch": "the epoch itself; a restore rotates it and every reader reloads",
        "companyActivity": "accrued on every engine tick (CompanyClock.accrueActiveTime): as a topic it would move every second",
        "measureCounter": "accrued on every engine tick (MeasureRecorder.record: a running company's active and idle seconds): "
            + "as a topic usage would move every second; the measure views reload with the usage topic's other writes",
        "engineRequest": "the engine's queue of a turn's helper requests (brahma mcp to the engine); no screen shows it",
        "gateRequest": "the engine gate's request queue (brahma mcp to the engine); no screen shows it",
        "turnCredential": "a turn's credential rows, engine-internal",
        "refCounter": "the number allocator; the numbered rows carry their own topics",
        "taintOrder": "the taint publish queue; companyTaint, labTaint and machineTaint carry the visible state",
        "memoryCursor": "the memory ingest position, engine-internal",
        "memoryShadow": "the derived search shadow of memoryDoc (memory topic)",
        "memoryShadowPending": "the derived search shadow's work queue",
        "memoryShadowState": "the derived search shadow's state",
    ]

    /// The names of `table`'s three triggers (insert, update, delete).
    package static func triggerNames(table: String) -> [String] {
        ["ct_\(table)_i", "ct_\(table)_u", "ct_\(table)_d"]
    }

    /// The three statements that make `table`'s writes bump `topic`: what a later migration copies, as literal SQL, for a
    /// table it creates (a migration calls no live code, `MigrationFreezeTests`).
    package static func triggerSQL(table: String, topic: Topic) -> [String] {
        let names = triggerNames(table: table)
        return zip(names, ["INSERT", "UPDATE", "DELETE"]).map { name, event in
            """
            CREATE TRIGGER "\(name)" AFTER \(event) ON "\(table)" BEGIN
                UPDATE changeTopic SET seq = seq + 1 WHERE topic = '\(topic.rawValue)';
            END
            """
        }
    }

    /// The tables a topic could observe: every table in `sqlite_master` but SQLite's and GRDB's own, full-text virtual tables
    /// and their shadow tables (`<virtual>_data`, `_idx`, `_config`, `_docsize`, `_content`), sorted.
    package static func observableTables(_ db: Database) throws -> [String] {
        let virtual = try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND sql LIKE 'CREATE VIRTUAL TABLE%'
            """)
        let excluded = Set(virtual + virtual.flatMap { v in ["_data", "_idx", "_config", "_docsize", "_content"].map { v + $0 } })
        let tables = try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
                AND name NOT LIKE 'grdb\\_%' ESCAPE '\\' ORDER BY name
            """)
        return tables.filter { !excluded.contains($0) }
    }

    /// The epoch and every topic's counter, read inside the caller's transaction: the trigger counters (`changeTopic`) plus,
    /// for a cursor-polled table's topic, the table's AUTOINCREMENT sequence. A topic with no row (a database older than
    /// `vP-change-topics` cannot get here: the Store migrates first) reads as absent.
    package static func read(_ db: Database) throws -> ChangedEvent {
        let epoch = try String.fetchOne(db, sql: "SELECT epoch FROM changeEpoch WHERE id = 1") ?? ""
        var seqs: [Topic: Int64] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT topic, seq FROM changeTopic") {
            let name: String = row["topic"]
            if let topic = Topic(rawValue: name) { seqs[topic] = row["seq"] }
        }
        for (table, topic) in cursorPolled {
            let last = try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = ?", arguments: [table]) ?? 0
            seqs[topic, default: 0] += last
        }
        return ChangedEvent(epoch: epoch, seqs: seqs)
    }

    /// A new epoch: the database was replaced (a restore), so every reader reloads everything (`ChangedEvent.moved(since:)`).
    package static func rotateEpoch(_ db: Database) throws {
        try db.execute(sql: "UPDATE changeEpoch SET epoch = lower(hex(randomblob(16))) WHERE id = 1")
    }
}

extension Store {
    /// The change counters now (the app's fallback poll, POL-3; the service's feed reads them through `ChangeWatch`).
    package func changeSeqs() throws -> ChangedEvent {
        try writer.read { db in try ChangeTopics.read(db) }
    }

    /// A read-only connection of its own on this store's database file, for `PRAGMA data_version` (`ChangeWatch`). Throws for
    /// an in-memory store, which no other connection can see.
    package func openChangeWatch() throws -> ChangeWatch {
        guard let pool = writer as? DatabasePool else { throw ChangeWatch.NoFile() }
        return try ChangeWatch(path: pool.path)
    }
}

/// One read-only connection to the database file, kept open (Plan P Task 6, POL-2). `PRAGMA data_version` is per connection:
/// it moves when any *other* connection commits, and this one never writes, so it moves on every commit by anyone. A pool's
/// reads move between connections, so its value could not be compared from one read to the next; this connection's can.
/// `close()` releases the file (a restore's openers check must find nothing open: the service closes it with its Store).
package final class ChangeWatch: @unchecked Sendable {
    package struct NoFile: Error, CustomStringConvertible {
        package var description: String { "an in-memory database has no file to watch" }
    }

    private let queue: DatabaseQueue

    package init(path: String) throws {
        var config = Configuration()
        config.readonly = true
        // WAL readers never wait on writers; this only bounds a rare recovery wait.
        config.busyMode = .timeout(1)
        queue = try DatabaseQueue(path: path, configuration: config)
    }

    /// `PRAGMA data_version`: equal from one call to the next exactly when no other connection committed in between.
    package func dataVersion() throws -> Int64 {
        try queue.read { db in try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0 }
    }

    package func read() throws -> ChangedEvent {
        try queue.read { db in try ChangeTopics.read(db) }
    }

    /// Closes the connection. GRDB refuses while a statement of it is still alive (none outlives a read here); the
    /// connection then closes when the last reference goes.
    package func close() throws {
        try queue.close()
    }
}
