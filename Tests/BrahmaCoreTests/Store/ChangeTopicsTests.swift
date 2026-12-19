import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaEngineClient

/// Plan P Task 5 (POL-1; spec §5.5): change topics are trigger counters in the database, so a write made by any process moves
/// its topic, in the same transaction as the write.
@Suite(.scratch) struct ChangeTopicsTests {
    static func seqs(_ store: Store) throws -> [Topic: Int64] { try store.changeSeqs().seqs }

    /// The topics whose counter differs between `before` and `after`, with by how much.
    static func delta(_ before: [Topic: Int64], _ after: [Topic: Int64]) -> [Topic: Int64] {
        var out: [Topic: Int64] = [:]
        for topic in Topic.allCases where after[topic, default: 0] != before[topic, default: 0] {
            out[topic] = after[topic, default: 0] - before[topic, default: 0]
        }
        return out
    }

    /// Review Focus 3: every table is mapped to a topic or listed as unobserved with a reason; no table is both, and neither
    /// list names a table that does not exist (a stale entry hides a rename).
    @Test func everyTableMapped() throws {
        let store = try Store.inMemory()
        let tables = try store.writer.read { db in try ChangeTopics.observableTables(db) }
        #expect(tables.contains("workItem") && tables.contains("changeTopic") && !tables.contains("messageFts"))
        #expect(!tables.contains { $0.hasPrefix("messageFts_") || $0.hasPrefix("memoryFts_") || $0.hasPrefix("grdb_") })
        for table in tables {
            let lists = [ChangeTopics.map[table] != nil, ChangeTopics.cursorPolled[table] != nil,
                         ChangeTopics.unobserved[table] != nil]
            #expect(lists.contains(true), "table \(table) has no change topic: map it in ChangeTopics.map (and add its triggers in its migration, ChangeTopics.triggerSQL) or list it in ChangeTopics.unobserved with a reason")
            #expect(lists.filter { $0 }.count <= 1, "table \(table) is in more than one of map, cursorPolled and unobserved")
        }
        let known = Set(tables)
        for name in Set(ChangeTopics.map.keys).union(ChangeTopics.cursorPolled.keys).union(ChangeTopics.unobserved.keys) {
            #expect(known.contains(name), "ChangeTopics names \(name), which is not a table")
        }
        for (table, reason) in ChangeTopics.unobserved {
            #expect(reason.count >= 10, "unobserved table \(table) needs a reason")
        }
    }

    /// Every mapped table has exactly its three triggers, bumping its own topic, and no other `ct_` trigger exists: a later
    /// migration that rebuilds a mapped table (drop and re-create) and forgets them fails here.
    @Test func everyMappedTableHasTriggers() throws {
        let store = try Store.inMemory()
        let triggers = try store.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT name, tbl_name, sql FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'ct\\_%' ESCAPE '\\'")
        }
        var byName: [String: (table: String, sql: String)] = [:]
        for row in triggers { byName[row["name"]] = (row["tbl_name"], row["sql"]) }
        let expected = Set(ChangeTopics.map.keys.flatMap { ChangeTopics.triggerNames(table: $0) })
        #expect(Set(byName.keys) == expected,
                "missing: \(expected.subtracting(byName.keys).sorted()); extra: \(Set(byName.keys).subtracting(expected).sorted())")
        for (table, topic) in ChangeTopics.map {
            for name in ChangeTopics.triggerNames(table: table) {
                guard let trigger = byName[name] else { continue }
                #expect(trigger.table == table)
                #expect(trigger.sql.contains("WHERE topic = '\(topic.rawValue)'"), "\(name) bumps another topic: \(trigger.sql)")
            }
        }
    }

    /// `triggerSQL`, which later migrations copy, is what `vP-change-topics` created (whitespace aside).
    @Test func triggerSQLMatchesTheMigrations() throws {
        let store = try Store.inMemory()
        func collapsed(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        for (table, topic) in [("workItem", Topic.work), ("message", .messages), ("ownerPrefs", .engine)] {
            let stored = try store.writer.read { db in
                try ChangeTopics.triggerNames(table: table).map { name in
                    try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = ?", arguments: [name]) ?? ""
                }
            }
            #expect(stored.map(collapsed) == ChangeTopics.triggerSQL(table: table, topic: topic).map(collapsed))
        }
    }

    @Test func freshDatabaseIsSeeded() throws {
        let read = try Store.inMemory().changeSeqs()
        #expect(read.seqs == Dictionary(uniqueKeysWithValues: Topic.allCases.map { ($0, Int64(0)) }))
        #expect(read.epoch.count == 32 && read.epoch.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(read.epoch)")
        // Each database gets its own epoch.
        #expect(try Store.inMemory().changeSeqs().epoch != read.epoch)
    }

    /// One row written bumps its table's topic by exactly one per statement row, and no other topic.
    @Test func insertUpdateDeleteBumpOnce() throws {
        let store = try Store.inMemory()
        let now = Date()
        let cases: [(topic: Topic, insert: String, update: String, delete: String, arguments: StatementArguments)] = [
            (.engine, "INSERT INTO engineStop (id, since, \"by\") VALUES (1, ?, 'owner')",
             "UPDATE engineStop SET note = 'n' WHERE id = 1", "DELETE FROM engineStop WHERE id = 1", [now]),
            (.usage, "INSERT INTO gatewayUnpriced (provider, model, at) VALUES ('p', 'm', ?)",
             "UPDATE gatewayUnpriced SET model = 'm2'", "DELETE FROM gatewayUnpriced", [now]),
            (.agents, "INSERT INTO taintedLabCommit (sha, recordedAt) VALUES ('abc', ?)",
             "UPDATE taintedLabCommit SET sha = 'def'", "DELETE FROM taintedLabCommit", [now]),
        ]
        for c in cases {
            var before = try Self.seqs(store)
            try store.writer.write { db in try db.execute(sql: c.insert, arguments: c.arguments) }
            var after = try Self.seqs(store)
            #expect(Self.delta(before, after) == [c.topic: 1], "insert into \(c.insert)")
            before = after
            try store.writer.write { db in try db.execute(sql: c.update) }
            after = try Self.seqs(store)
            #expect(Self.delta(before, after) == [c.topic: 1], "\(c.update)")
            before = after
            try store.writer.write { db in try db.execute(sql: c.delete) }
            after = try Self.seqs(store)
            #expect(Self.delta(before, after) == [c.topic: 1], "\(c.delete)")
        }
        // A cursor-polled table: an insert moves its topic through its sequence, by its new row's id; nothing else moves.
        let beforeEvent = try Self.seqs(store)
        try store.writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA foreign_keys = OFF") }
        try store.writer.write { db in
            try db.execute(sql: "INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES ('c', 'note', 't', ?)", arguments: [now])
        }
        let afterEvent = try Self.seqs(store)
        #expect(Self.delta(beforeEvent, afterEvent).keys.sorted { $0.rawValue < $1.rawValue } == [.events])
        #expect(afterEvent[.events, default: 0] > beforeEvent[.events, default: 0])
        // An update that matches no row fires nothing.
        let before = try Self.seqs(store)
        try store.writer.write { db in try db.execute(sql: "UPDATE engineStop SET note = 'x' WHERE id = 1") }
        #expect(Self.delta(before, try Self.seqs(store)).isEmpty)
    }

    @Test func rollbackDoesNotBump() throws {
        let store = try Store.inMemory()
        let before = try store.changeSeqs()
        struct Abandon: Error {}
        #expect(throws: Abandon.self) {
            try store.writer.write { db in
                try db.execute(sql: "INSERT INTO gatewayUnpriced (provider, model, at) VALUES ('p', 'm', ?)", arguments: [Date()])
                throw Abandon()
            }
        }
        #expect(try store.changeSeqs() == before)
    }

    /// Review Focus 2: a second `Store` on the same file (standing in for another process: the CLI, an agent's `brahma mcp`)
    /// writes through the real API, and the first store and a `ChangeWatch` both see the topic move.
    @Test func crossProcessWriteBumpsTopic() throws {
        let env = try BackupEnv()
        let other = try Store(path: env.paths.database.path, migrations: .refuseIfPending)
        let watch = try env.store.openChangeWatch()
        defer { try? watch.close() }
        let version = try watch.dataVersion()
        #expect(try watch.dataVersion() == version, "nothing committed: the version stands")
        let before = try env.store.changeSeqs()
        let company = try other.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: env.paths.workspaces)
        try MessageRouter(store: other).post(companyId: company.id, channel: "general", from: .owner, text: "hello")
        let after = try env.store.changeSeqs()
        #expect(after.epoch == before.epoch)
        #expect(after.moved(since: before).isSuperset(of: [.companies, .messages]), "\(Self.delta(before.seqs, after.seqs))")
        #expect(try watch.dataVersion() != version, "another connection committed")
        #expect(try watch.read() == after)
    }

    /// A write through the store's own pool moves the watch's version too (the watch is a connection of its own).
    @Test func watchSeesItsOwnStoresWrites() throws {
        let env = try BackupEnv()
        let watch = try env.store.openChangeWatch()
        defer { try? watch.close() }
        let version = try watch.dataVersion()
        try env.store.writer.write { db in
            try db.execute(sql: "INSERT INTO gatewayUnpriced (provider, model, at) VALUES ('p', 'm', ?)", arguments: [Date()])
        }
        #expect(try watch.dataVersion() != version)
        #expect(try watch.read().seqs[.usage] == 1)
        #expect(throws: ChangeWatch.NoFile.self) { try Store.inMemory().openChangeWatch() }
    }

    /// Review Focus 2: a restore replaces the database, whose counters may go back; the epoch changes so every reader
    /// reloads everything (the snapshot was taken after `vP-change-topics`, so it carries the live epoch until rotated).
    @Test func restoreChangesEpoch() throws {
        let env = try BackupEnv()
        _ = try env.company("Acme")
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        _ = try env.company("Later")
        let live = try env.store.changeSeqs()
        try env.store.close()
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let reopened = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        let restored = try reopened.changeSeqs()
        #expect(restored.epoch != live.epoch)
        #expect(restored.epochChanged(since: live) && restored.moved(since: live) == Set(Topic.allCases))
    }

    /// The new epoch is in the file renamed into place (`carryForward`), not only in the restore's record (step 6): a restore
    /// whose recording fails has still replaced the database, and every reader must still reload.
    @Test func restoreWhoseRecordingFailsStillChangesEpoch() throws {
        let env = try BackupEnv()
        _ = try env.company("Acme")
        // Step 6's insert fails in the restored database: the snapshot carries a trigger that refuses it.
        try env.store.writer.write { db in
            try Migrations.createRestoreTables(db)
            try db.execute(sql: """
                CREATE TRIGGER testRefuseRestoreRecord BEFORE INSERT ON restoreEvent
                BEGIN SELECT RAISE(ABORT, 'test: the restore record fails'); END
                """)
        }
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        let live = try env.store.changeSeqs()
        try env.store.close()
        #expect(throws: (any Error).self) { _ = try service.restore(try service.planRestore(snapshot: snapshot)) }
        let queue = try DatabaseQueue(path: env.paths.database.path)
        defer { try? queue.close() }
        let restored = try queue.read { db in
            (try String.fetchOne(db, sql: "SELECT epoch FROM changeEpoch WHERE id = 1"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM restoreEvent") ?? 0)
        }
        #expect(restored.1 == 0, "the recording did fail")
        #expect(restored.0 != nil && restored.0 != live.epoch)
    }

    @Test func changedEventWireShape() throws {
        let event = ChangedEvent(epoch: "e1", seqs: [.work: 3, .inbox: 1])
        let data = try JSONEncoder().encode(event)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["epoch"] as? String == "e1")
        #expect((object["seqs"] as? [String: Int]) == ["work": 3, "inbox": 1])
        #expect(try JSONDecoder().decode(ChangedEvent.self, from: data) == event)
        // A newer service's topic is dropped, not an error.
        let newer = Data(#"{"epoch":"e1","seqs":{"work":3,"inbox":1,"someday":9}}"#.utf8)
        #expect(try JSONDecoder().decode(ChangedEvent.self, from: newer) == event)
        // What moved.
        let next = ChangedEvent(epoch: "e1", seqs: [.work: 4, .inbox: 1])
        #expect(next.moved(since: event) == [.work] && !next.epochChanged(since: event))
        #expect(next.moved(since: nil) == Set(Topic.allCases) && next.epochChanged(since: nil))
    }
}
