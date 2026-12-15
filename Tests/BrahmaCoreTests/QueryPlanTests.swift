import Testing
import Foundation
import GRDB
import SQLite3
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// The SQL a Store call really runs (GRDB statement trace on the in-memory store's single connection), each statement with
/// its `EXPLAIN QUERY PLAN` details. Parameters stay unbound: the plan does not depend on their values.
enum QueryPlans {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var sql: [String] = []
        func append(_ s: String) { lock.withLock { sql.append(s) } }
    }

    static func capture(_ store: Store, _ body: () throws -> Void) throws -> [(sql: String, plan: [String])] {
        let box = Box()
        try store.writer.writeWithoutTransaction { db in
            db.trace(options: .statement) { event in
                if case .statement(let statement) = event { box.append(statement.sql) }
            }
        }
        do { try body() } catch {
            try store.writer.writeWithoutTransaction { db in db.trace(options: .statement, nil) }
            throw error
        }
        try store.writer.writeWithoutTransaction { db in db.trace(options: .statement, nil) }
        let statements = box.lock.withLock { box.sql }.filter {
            let head = $0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6).uppercased()
            return ["SELECT", "UPDATE", "DELETE", "INSERT", "WITH"].contains { head.hasPrefix($0) }
        }
        return try store.writer.read { db in
            try statements.map { sql in
                let explain = try db.makeStatement(sql: "EXPLAIN QUERY PLAN " + sql)
                let count = Int(sqlite3_bind_parameter_count(explain.sqliteStatement))
                explain.setUncheckedArguments(StatementArguments(Array(repeating: DatabaseValue.null, count: count)))
                return (sql, try Row.fetchAll(explain).map { $0["detail"] as String })
            }
        }
    }

    /// The plan details that read a whole table named (or aliased) one of `names` without an index.
    static func fullScans(_ captured: [(sql: String, plan: [String])], of names: Set<String>) -> [String] {
        captured.flatMap { entry in
            entry.plan.filter { detail in
                let words = detail.split(separator: " ").map(String.init)
                return words.count >= 2 && words[0] == "SCAN" && names.contains(words[1]) && !detail.contains("USING")
            }.map { "\($0)  ←  \(entry.sql.split(whereSeparator: \.isWhitespace).joined(separator: " "))" }
        }
    }
}

/// DB-1 Task 5 (spec §3): the measured hot queries use `vDB1-hot-indexes`, and planner statistics stay fresh.
@Suite(.scratch) struct QueryPlanTests {
    struct W {
        let store: Store, company: Company, agent: Agent, items: [WorkItem]
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        /// A small company: 1 agent, 3 items, 2 turns, 3 activity events.
        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            let agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
            self.agent = agent
            let (store, company, now) = (store, company, now)
            items = try (1...3).map { n in
                try store.createWorkItem(companyId: company.id, by: .owner,
                                         draft: WorkItemDraft(type: .task, title: "item \(n)", reviewerId: agent.id), now: now)
            }
            try store.writer.write { db in
                for (n, id) in ["t1", "t2"].enumerated() {
                    try db.execute(sql: """
                        INSERT INTO turn (id, agentId, companyId, startedAt, outcome, mode) VALUES (?, ?, ?, ?, 'inProgress', 'standard')
                        """, arguments: [id, agent.id, company.id, now.addingTimeInterval(Double(n))])
                }
                for n in 1...3 {
                    try db.execute(sql: """
                        INSERT INTO activityEvent (companyId, agentId, turnId, kind, text, createdAt) VALUES (?, ?, 't1', 'toolUse', ?, ?)
                        """, arguments: [company.id, agent.id, "e\(n)", now])
                }
            }
        }

        func capture(_ body: () throws -> Void) throws -> [(sql: String, plan: [String])] {
            try QueryPlans.capture(store, body)
        }
    }

    static func expectIndexed(_ captured: [(sql: String, plan: [String])], _ names: Set<String>,
                              sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!captured.isEmpty, "no statement was captured", sourceLocation: sourceLocation)
        for scan in QueryPlans.fullScans(captured, of: names) {
            Issue.record("full table scan: \(scan)", sourceLocation: sourceLocation)
        }
    }

    @Test func turnEventsUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.turnEvents(agentId: w.agent.id, turnId: "t1", kinds: [.toolUse], limit: 10) }
        Self.expectIndexed(captured, ["activityEvent"])
    }

    @Test func latestVerificationsUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.latestVerifications(companyId: w.company.id) }
        Self.expectIndexed(captured, ["verificationRun"])
        let details = captured.flatMap(\.plan)
        #expect(!details.contains { $0.hasPrefix("SCAN verificationRun USING INDEX verificationRun_item") }, "\(details)")
    }

    @Test func costByModeUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.costByMode(companyId: w.company.id, since: w.now.addingTimeInterval(-3600)) }
        Self.expectIndexed(captured, ["turn"])
    }

    @Test func pendingReviewCountsUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.pendingReviewCounts() }
        Self.expectIndexed(captured, ["workItem"])
    }

    @Test func workItemsAvoidsSort() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.workItems(companyId: w.company.id) }
        Self.expectIndexed(captured, ["workItem"])
        let details = captured.flatMap(\.plan)
        #expect(!details.contains { $0.contains("USE TEMP B-TREE FOR ORDER BY") }, "\(details)")
    }

    @Test func hasMergeWorkUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.hasMergeWork(companyId: w.company.id) }
        Self.expectIndexed(captured, ["mergeRequest", "m"])
    }

    @Test func duePushNoticesUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { _ = try w.store.duePushNotices() }
        Self.expectIndexed(captured, ["ownerNotice"])
    }

    @Test func sweepSecretUsesUsesIndex() throws {
        let w = try W()
        let captured = try w.capture { try w.store.sweepSecretUses(now: w.now) }
        Self.expectIndexed(captured, ["secretUse"])
    }

    @Test func credentialLookupUsesIndexes() throws {
        // Statistics need a realistic shape to mean anything (on two rows a scan is the right plan): many ended turns, and
        // credentials for ten (a busy engine's concurrent turns).
        let w = try W()
        try w.store.writer.writeWithoutTransaction { db in
            for n in 1...200 {
                try db.execute(sql: """
                    INSERT INTO turn (id, agentId, companyId, startedAt, outcome, mode) VALUES (?, ?, ?, ?, 'succeeded', 'standard')
                    """, arguments: ["old-\(n)", w.agent.id, w.company.id, w.now.addingTimeInterval(Double(-n))])
            }
            for id in ["t1", "t2"] + (1...8).map({ "old-\($0)" }) {
                try db.execute(sql: """
                    INSERT INTO turnCredential (turnId, companyId, agentId, tokenHash, createdAt) VALUES (?, ?, ?, ?, ?)
                    """, arguments: [id, w.company.id, w.agent.id, "hash-\(id)", w.now])
            }
        }
        try w.store.optimizeIfDue(now: w.now)
        let captured = try w.capture { _ = w.store.turnCredentialContext(token: "tok", companyId: w.company.id, agentId: w.agent.id) }
        Self.expectIndexed(captured, ["turnCredential", "turn", "c", "t"])
        // The better plan (spec §6, credential liveness): the token's hash first, then the turn by its key.
        let details = captured.flatMap(\.plan)
        #expect(details.contains { $0.hasPrefix("SEARCH c USING INDEX turnCredential_hash") }, "\(details)")
    }

    @Test func sprintTeamTurnsUsesIndex() throws {
        let w = try W()
        let sprint = Sprint(id: "s1", companyId: w.company.id, number: 1, team: nil, goal: "g", cadence: .sprint, status: .active,
                            createdAt: w.now, startedAt: w.now.addingTimeInterval(-3600))
        let captured = try w.capture { _ = try w.store.writer.read { db in try Store.sprintTeamTurns(db, sprint) } }
        Self.expectIndexed(captured, ["turn"])
    }

    /// DB1-R16: migrations are append-only in registration order, and later lanes register after vDB1 like any later
    /// migration. What must hold is that an install upgraded from a pre-DB-1 snapshot through every registered migration has
    /// exactly the schema a fresh database has (the committed golden), the sixteen hot indexes included: a later migration
    /// that drops and recreates a table and loses a DB-1 index fails here (and in the golden).
    @Test func preDB1UpgradeMatchesGoldenSchema() throws {
        let all = Migrations.migrator().migrations
        let db1 = try #require(all.firstIndex(of: "vDB1-hot-indexes"))
        let path = try tempDir().appending(path: "pre-db1.sqlite").path
        let queue = try DatabaseQueue(path: path)
        defer { try? queue.close() }
        try Migrations.migrator().migrate(queue, upTo: all[db1 - 1])
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt)
                VALUES ('c1', 'Old Co', 'old-co', 'g', '/tmp/x', 'running', 'balanced', 1, '2026-01-01 00:00:00.000')
                """)
        }
        try Migrations.migrator().migrate(queue)
        let upgraded = try queue.read { db in try SchemaDump.render(db, seededTables: SchemaGoldenTests.seededTables) }
        let golden = try String(contentsOf: SchemaGoldenTests.goldenURL, encoding: .utf8)
        if let difference = SchemaGoldenTests.firstDifference(golden, upgraded) {
            Issue.record("the upgraded schema differs from the golden (- golden, + upgraded) at \(difference)")
        }
        #expect(upgraded == golden)
        #expect(upgraded == (try SchemaGoldenTests.renderFresh()))
        let indexes = try queue.read { db in try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'") }
        #expect(Set(Self.hotIndexes).isSubset(of: indexes))
    }

    @Test func hotIndexesAreTheSixteen() throws {
        let store = try Store.inMemory()
        let names = try store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN (\(Self.hotIndexes.map { "'\($0)'" }.joined(separator: ",")))")
        }
        #expect(Set(names) == Set(Self.hotIndexes))
        #expect(Self.hotIndexes.count == 16)
    }

    static let hotIndexes = [
        "activityEvent_turn", "turn_company_started", "workItem_company_number", "workItem_reviewer", "workItem_company_created",
        "verificationRun_company_item", "verificationRun_company_created", "workItemEvent_company_id", "mergeRequest_item",
        "ask_company_updated", "ask_pending_owner", "ownerNotice_unpushed", "secretUse_open", "channelMember_member",
        "handoff_company_created", "showRequest_open",
    ]

    /// Review focus 3: an old snapshot restored by a DB-1 build is accepted and gains the indexes; its rows are untouched.
    @Test func preDB1SnapshotRestoresAndGainsIndexes() throws {
        let root = try tempDir()
        let snapshot = root.appending(path: "old.sqlite")
        let all = Migrations.migrator().migrations
        let lastPreDB1 = all[try #require(all.firstIndex(of: "vDB1-hot-indexes")) - 1]
        do {
            let queue = try DatabaseQueue(path: snapshot.path)
            try Migrations.migrator().migrate(queue, upTo: lastPreDB1)
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt)
                    VALUES ('c1', 'Old Co', 'old-co', 'g', '/tmp/x', 'running', 'balanced', 1, '2026-01-01 00:00:00.000')
                    """)
            }
            try queue.close()
        }
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        try BackupService(paths: paths).validate(snapshot: snapshot)
        // The migrate step `Restore.carryForward` runs on the staged copy.
        let queue = try DatabaseQueue(path: snapshot.path)
        defer { try? queue.close() }
        try Migrations.migrator().migrate(queue)
        let (indexes, name, applied) = try queue.read { db in
            (try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'"),
             try String.fetchOne(db, sql: "SELECT name FROM company WHERE id = 'c1'"),
             try Migrations.migrator().completedMigrations(db))
        }
        #expect(Set(Self.hotIndexes).isSubset(of: Set(indexes)))
        #expect(name == "Old Co")
        #expect(applied == all)
    }

    /// An existing install upgrading through `Store.init(backupsDir:)`: a verified pre-migration snapshot, then the indexes;
    /// every row as it was. Running the migration body again (as `IF NOT EXISTS`) changes nothing.
    @Test func existingDatabaseUpgradesWithSnapshotAndKeepsRows() throws {
        let root = try tempDir()
        // Plan S combine: the data home (the database's folder) and the workspaces are siblings; a workspace inside the data
        // home is refused once both are compared resolved (`/private/var` and `/var` are one place).
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appending(path: "brahma.sqlite").path
        let backups = root.appending(path: "backups")
        let all = Migrations.migrator().migrations
        do {
            let store = try Store(path: path, migrations: .apply)
            let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: root.appending(path: "ws"))
            _ = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
            try store.writer.writeWithoutTransaction { db in
                for name in Self.hotIndexes { try db.execute(sql: "DROP INDEX \(name)") }
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'vDB1-hot-indexes'")
            }
            try store.close()
        }
        func dump() throws -> String {
            let queue = try DatabaseQueue(path: path)
            defer { try? queue.close() }
            return try queue.read { db in
                try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations' ORDER BY name")
                    .map { table in
                        // A WITHOUT ROWID table (FTS shadow tables) is ordered by its key.
                        let rows = try (try? Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\" ORDER BY rowid"))
                            ?? Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\" ORDER BY 1")
                        return "\(table): " + rows.map(\.description).joined(separator: "; ")
                    }
                    .joined(separator: "\n")
            }
        }
        let before = try dump()
        let store = try Store(path: path, backupsDir: backups, migrations: .apply)
        #expect(try store.writer.read { db in try Migrations.migrator().completedMigrations(db) } == all)
        try store.close()
        #expect(try dump() == before)
        let snapshots = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        #expect(!snapshots.isEmpty)
        // DB1-R10: the snapshot predates the migration.
        let snapshotDBs = try Self.sqliteFiles(under: backups)
        #expect(!snapshotDBs.isEmpty, "\(snapshots)")
        for file in snapshotDBs {
            let snap = try DatabaseQueue(path: file.path, configuration: { var c = Configuration(); c.readonly = true; return c }())
            defer { try? snap.close() }
            let ids = try snap.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
            #expect(!ids.contains("vDB1-hot-indexes"), "\(file.lastPathComponent)")
            #expect(ids.contains(all[try #require(all.firstIndex(of: "vDB1-hot-indexes")) - 1]))
        }
        let queue = try DatabaseQueue(path: path)
        defer { try? queue.close() }
        let indexes = try queue.read { db in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'") }
        #expect(Set(Self.hotIndexes).isSubset(of: Set(indexes)))
    }

    /// The SQLite databases under `dir`, at any depth.
    static func sqliteFiles(under dir: URL) throws -> [URL] {
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return all.filter { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: 16)) == Data("SQLite format 3\0".utf8)
        }
    }

    /// DB1-R9: a plain `PRAGMA optimize` refreshes only the tables this connection queried; the first run of a process
    /// checks every table (`0x10002`). A seeded database gains statistics, and a table the engine never queried whose
    /// statistics went stale (25 times the rows) is analyzed again.
    @Test func firstOptimizeAnalyzesUnqueriedTables() throws {
        let path = try tempDir().appending(path: "brahma.sqlite").path
        do {
            let w = try Store(path: path, migrations: .apply)
            let company = try w.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            let agent = try w.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
            try w.writer.writeWithoutTransaction { db in
                for n in 1...200 {
                    try db.execute(sql: """
                        INSERT INTO turn (id, agentId, companyId, startedAt, outcome, mode) VALUES (?, ?, ?, ?, 'succeeded', 'standard')
                        """, arguments: ["t-\(n)", agent.id, company.id, Date(timeIntervalSince1970: Double(1_800_000_000 + n))])
                }
                try db.execute(sql: """
                    CREATE TABLE optProbe (x INTEGER, y INTEGER);
                    CREATE INDEX optProbe_x ON optProbe(x);
                    INSERT INTO optProbe VALUES (1, 1);
                    ANALYZE optProbe;
                    WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 5000) INSERT INTO optProbe SELECT n, n FROM c;
                    """)
            }
            try w.close()
        }
        let store = try Store(path: path, migrations: .apply)
        try store.optimizeIfDue(now: Date(timeIntervalSince1970: 1_800_000_000))
        let (tables, probe) = try store.writer.read { db in
            (try String.fetchAll(db, sql: "SELECT DISTINCT tbl FROM sqlite_stat1"),
             try String.fetchOne(db, sql: "SELECT stat FROM sqlite_stat1 WHERE idx = 'optProbe_x'"))
        }
        #expect(tables.contains("turn"), "\(tables)")
        #expect(probe?.hasPrefix("5001 ") == true, "\(String(describing: probe))")
        // DB1-R15: a later run checks every table too: another process makes optProbe stale again (25 times the rows).
        do {
            let other = try DatabaseQueue(path: path)
            try other.write { db in
                try db.execute(sql: """
                    WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 125000) INSERT INTO optProbe SELECT n, n FROM c
                    """)
            }
            try other.close()
        }
        try store.optimizeIfDue(now: Date(timeIntervalSince1970: 1_800_000_000 + Store.optimizeInterval))
        let later = try store.writer.read { db in try String.fetchOne(db, sql: "SELECT stat FROM sqlite_stat1 WHERE idx = 'optProbe_x'") }
        let rows = later?.split(separator: " ").first.flatMap { Int($0) } ?? 0
        #expect(rows > 100_000, "\(String(describing: later))")
    }

    @Test func optimizeRunsOnceThenEverySixHours() throws {
        let store = try Store.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try store.optimizeIfDue(now: t0)
        #expect(store.optimizeRuns == 1)
        try store.optimizeIfDue(now: t0.addingTimeInterval(3600))
        #expect(store.optimizeRuns == 1)
        try store.optimizeIfDue(now: t0.addingTimeInterval(Store.optimizeInterval))
        #expect(store.optimizeRuns == 2)
        #expect(Store.optimizeInterval == 21_600)
    }
}
