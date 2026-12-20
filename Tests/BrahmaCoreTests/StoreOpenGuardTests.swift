import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// DB-1 Task 3 (spec §4): every process refuses a database a newer build migrated, and the processes that open the database
/// without a pre-migration snapshot (`brahma mcp`, the hooks) refuse to migrate a database that holds data.
@Suite(.scratch) struct StoreOpenGuardTests {
    static let oldIdentifier = "vC-changes-quote"

    /// A file database migrated up to `oldIdentifier`, holding one company and one untainted agent.
    static func oldDatabase() throws -> String {
        let path = try tempDir().appending(path: "old.sqlite").path
        let queue = try DatabaseQueue(path: path)
        try Migrations.migrator().migrate(queue, upTo: oldIdentifier)
        let at = "2026-01-01 00:00:00.000"
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt)
                VALUES ('c1', 'c1', 'c1', 'g', '/tmp/x', 'running', 'balanced', 1, ?)
                """, arguments: [at])
            try db.execute(sql: """
                INSERT INTO agent (id, companyId, name, role, model, sessionId, sessionStarted, state, paused, createdAt)
                VALUES ('a1', 'c1', 'ada', 'engineer', 'sonnet', 's1', 0, 'sleeping', 0, ?)
                """, arguments: [at])
        }
        try queue.close()
        return path
    }

    static func applied(_ path: String) throws -> [String] {
        let queue = try DatabaseQueue(path: path)
        defer { try? queue.close() }
        return try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid") }
    }

    @Test func newerSchemaRefusedBeforeAnyWrite() throws {
        let path = try tempDir().appending(path: "brahma.sqlite").path
        try Store(path: path, migrations: .apply).close()
        let watcher = try DatabaseQueue(path: path)
        try watcher.write { db in try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('vZZ-future')") }
        func state() throws -> (Int, Int) {
            try watcher.read { db in
                (try Int.fetchOne(db, sql: "PRAGMA data_version") ?? -1,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grdb_migrations") ?? -1)
            }
        }
        let before = try state()
        #expect(throws: StoreError.newerSchema(unknown: ["vZZ-future"])) { try Store(path: path, migrations: .apply) }
        #expect(throws: StoreError.newerSchema(unknown: ["vZZ-future"])) {
            try Store(path: path, backupsDir: try tempDir().appending(path: "backups"), migrations: .apply)
        }
        let after = try state()
        #expect(before == after)
    }

    @Test func newerSchemaMessage() {
        #expect("\(StoreError.newerSchema(unknown: ["a", "b"]))" == "the database was written by a newer Brahma (it has migrations this build does not know: a, b); run the newer build, or go back to the last copy this build can open with 'brahma restore --latest' (what was done since is not in it)")
        #expect("\(StoreError.migrationPending(count: 3))" == "the database needs 3 migration(s) for this version of Brahma and this process does not migrate; the engine service updates it when it starts on this version: open this version of Brahma, or run brahma engine restart from it")
    }

    @Test func refuseIfPendingRefusesNonEmptyOldDatabase() throws {
        let path = try Self.oldDatabase()
        let applied = try Self.applied(path)
        let expected = Migrations.migrator().migrations.count - applied.count
        #expect(expected > 0)
        #expect(throws: StoreError.migrationPending(count: expected)) { try Store(path: path, migrations: .refuseIfPending) }
        #expect(try Self.applied(path) == applied)
        #expect(try Self.applied(path).last == Self.oldIdentifier)
    }

    /// DB1-R16 wave (6): the pending count is the registered migrations not applied, not those outside GRDB's applied prefix:
    /// a database missing one migration in the middle needs exactly one.
    @Test func pendingCountIgnoresAppliedMigrationsAfterAGap() throws {
        let path = try tempDir().appending(path: "gap.sqlite").path
        try Store(path: path, migrations: .apply).close()
        let all = Migrations.migrator().migrations
        #expect(all.count >= 3)
        let queue = try DatabaseQueue(path: path)
        try queue.write { db in try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: [all[all.count - 3]]) }
        try queue.close()
        #expect(throws: StoreError.migrationPending(count: 1)) { try Store(path: path, migrations: .refuseIfPending) }
    }

    @Test func refuseIfPendingAllowsEmptyDatabase() throws {
        let path = try tempDir().appending(path: "new.sqlite").path
        let store = try Store(path: path, migrations: .refuseIfPending)
        try store.close()
        #expect(try Self.applied(path) == Migrations.migrator().migrations)
    }

    /// DB1-R6: an agent's shell `brahma …` (BRAHMA_AGENT_ID set) never migrates under a running older engine.
    @Test func cliPolicyRefusesForAgentShell() throws {
        #expect(MigrationPolicy.forCLI(environment: [:], ancestors: [10, 1], runningTurnPids: []) == .apply)
        #expect(MigrationPolicy.forCLI(environment: ["BRAHMA_AGENT_ID": "a1"], ancestors: [10, 1], runningTurnPids: []) == .refuseIfPending)
        // DB1-R13: `env -u BRAHMA_AGENT_ID brahma …` from an agent's shell: no turn variable, but a running turn's leader is
        // an ancestor.
        #expect(MigrationPolicy.forCLI(environment: [:], ancestors: [30, 20, 10, 1], runningTurnPids: [20]) == .refuseIfPending)
        #expect(MigrationPolicy.forCLI(environment: [:], ancestors: [30, 1], runningTurnPids: [20]) == .apply)
        let path = try Self.oldDatabase()
        let applied = try Self.applied(path)
        #expect(throws: StoreError.self) {
            try Store(path: path, migrations: MigrationPolicy.forCLI(environment: [:], ancestors: [30, 20], runningTurnPids: [20]))
        }
        #expect(try Self.applied(path) == applied)
    }

    @Test func applyStillMigratesOldDatabase() throws {
        let path = try Self.oldDatabase()
        let store = try Store(path: path, backupsDir: try tempDir().appending(path: "backups"), migrations: .apply)
        #expect(try store.agent(id: "a1")?.name == "ada")
        try store.close()
        #expect(try Self.applied(path) == Migrations.migrator().migrations)
    }

    @Test func journalSizeLimitOnEveryConnection() throws {
        let path = try tempDir().appending(path: "brahma.sqlite").path
        let store = try Store(path: path, migrations: .apply)
        #expect(try store.pragma("journal_size_limit") == "67108864")
        let written = try store.writer.write { db in try Int.fetchOne(db, sql: "PRAGMA journal_size_limit") }
        #expect(written == 67_108_864)
    }

    @Test func preToolHookTreatsRefusalAsUnreadable() throws {
        let pending = try Self.oldDatabase()
        let notADatabase = try tempDir().appending(path: "garbage.sqlite")
        try Data("this is not a database, just some bytes that are long enough".utf8).write(to: notADatabase)
        let unreadable = PreToolHook.Context.tainted(flagFile: nil, database: notADatabase.path, agentId: "a1")
        #expect(unreadable)
        #expect(PreToolHook.Context.tainted(flagFile: nil, database: pending, agentId: "a1") == unreadable)
        // The hook never migrated the database.
        #expect(try Self.applied(pending).last == Self.oldIdentifier)
        // Once the app or CLI migrated it, the same agent reads as untainted: the refusal, not the row, made it fail closed.
        try Store(path: pending, backupsDir: try tempDir().appending(path: "backups"), migrations: .apply).close()
        #expect(!PreToolHook.Context.tainted(flagFile: nil, database: pending, agentId: "a1"))
    }
}
