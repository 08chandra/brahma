import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// DB-1 Task 4 (spec §5.3): `Migrations.rebuildTable` keeps a table's triggers, indexes, rowids and AUTOINCREMENT counter.
/// Each test rebuilds inside a throwaway migration, `test-rebuild`, registered after the real ones, so foreign keys are
/// deferred exactly as in production.
@Suite(.scratch) struct RebuildTableTests {
    struct W {
        let store: Store, company: Company, agent: Agent
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        }

        func item(_ title: String = "Do it") throws -> WorkItem {
            try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: title), now: now)
        }

        /// The table's current CREATE statement, renamed to `<table>_rebuild`, and its columns.
        func createSQL(_ table: String) throws -> (sql: String, columns: [String]) {
            try store.writer.read { db in
                let sql = try #require(try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                                                           arguments: [table]))
                let renamed = try #require(sql.range(of: "\"\(table)\"") ?? sql.range(of: table))
                let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info(?)", arguments: [table])
                return (sql.replacingCharacters(in: renamed, with: "\"\(table)_rebuild\""), columns)
            }
        }

        func rebuild(_ table: String) throws {
            let (sql, columns) = try createSQL(table)
            try migrate { db in try Migrations.rebuildTable(db, table, createSQL: sql, columns: columns) }
        }

        func migrate(_ body: @escaping @Sendable (Database) throws -> Void) throws {
            var migrator = Migrations.migrator()
            migrator.registerMigration("test-rebuild") { db in try body(db) }
            try migrator.migrate(store.writer)
        }

        func render() throws -> String {
            try store.writer.read { db in try SchemaDump.render(db, seededTables: SchemaGoldenTests.seededTables) }
        }

        func objectLines(_ table: String) throws -> [String] {
            try render().components(separatedBy: "\n").filter { $0.split(separator: " ").dropFirst(2).first.map(String.init) == table }
        }
    }

    @Test func rebuildKeepsTriggers() throws {
        let w = try W()
        let item = try w.item()
        try w.store.writer.write { db in try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", arguments: [item.id]) }
        let before = try w.objectLines("workItem")
        #expect(before.contains { $0.hasPrefix("trigger workItem_taint_sticky ") })
        try w.rebuild("workItem")
        #expect(try w.objectLines("workItem") == before)
        try w.store.writer.write { db in try db.execute(sql: "UPDATE workItem SET taintedOrigin = 0 WHERE id = ?", arguments: [item.id]) }
        let origin = try w.store.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT taintedOrigin FROM workItem WHERE id = ?", arguments: [item.id])
        }
        #expect(origin == 1)
        #expect(try w.store.workItem(id: item.id)?.title == "Do it")
    }

    @Test func rebuildDoesNotRefireTriggers() throws {
        let w = try W()
        try w.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO artifact (id, companyId, number, title, kind, storedPath, entryFile, sourcePath, publishedById, bytes, createdAt)
                VALUES ('art1', ?, 1, 't', 'file', 'p', 'e', 's', ?, 1, '2026-01-01 00:00:00.000')
                """, arguments: [w.company.id, w.agent.id])
        }
        func orders() throws -> Int { try w.store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taintOrder") ?? -1 } }
        let before = try orders()
        #expect(before > 0)
        try w.rebuild("artifact")
        #expect(try orders() == before)
        #expect(try w.objectLines("artifact").contains { $0.hasPrefix("trigger taintOrder_publish ") })
    }

    @Test func rebuildKeepsSequence() throws {
        let w = try W()
        func claim() throws -> Int64 {
            try w.store.writer.write { db in
                try db.execute(sql: """
                    INSERT INTO leaseClaim (companyId, agentId, itemId, createdAt) VALUES (?, ?, 'i', '2026-01-01 00:00:00.000')
                    """, arguments: [w.company.id, w.agent.id])
                return db.lastInsertedRowID
            }
        }
        #expect(try [claim(), claim(), claim()] == [1, 2, 3])
        try w.store.writer.write { db in try db.execute(sql: "DELETE FROM leaseClaim WHERE id = 3") }
        try w.rebuild("leaseClaim")
        #expect(try claim() == 4)
    }

    @Test func rebuildKeepsRowids() throws {
        let w = try W()
        try w.store.writer.write { db in
            for (n, id) in ["t-b", "t-a", "t-c"].enumerated() {
                try db.execute(sql: """
                    INSERT INTO turn (id, agentId, companyId, startedAt, outcome, rowid) VALUES (?, ?, ?, '2026-01-01 00:00:00.000', 'succeeded', ?)
                    """, arguments: [id, w.agent.id, w.company.id, 10 * (n + 1)])
            }
            try db.execute(sql: "DELETE FROM turn WHERE id = 't-a'")
        }
        func rows() throws -> [[String]] {
            try w.store.writer.read { db in
                try Row.fetchAll(db, sql: "SELECT rowid, id FROM turn ORDER BY rowid").map { ["\($0[0] as Int64)", $0[1] as String] }
            }
        }
        let before = try rows()
        #expect(before == [["10", "t-b"], ["30", "t-c"]])
        try w.rebuild("turn")
        #expect(try rows() == before)
    }

    @Test func rebuildRefusesDenylisted() throws {
        let w = try W()
        #expect(Migrations.rebuildDenylist == ["taintOrder", "message", "memoryDoc", "memoryShadow"])
        let (sql, columns) = try w.createSQL("taintOrder")
        do {
            try w.migrate { db in try Migrations.rebuildTable(db, "taintOrder", createSQL: sql, columns: columns) }
            Issue.record("rebuild of taintOrder was not refused")
        } catch let error as MigrationRefused {
            #expect(error.description == "rebuild of taintOrder is not allowed")
        }
        let applied = try w.store.writer.read { db in try Migrations.migrator().appliedIdentifiers(db) }
        #expect(applied.count == Migrations.migrator().migrations.count)
    }

    @Test func rebuildRefusesOutsideMigration() throws {
        let w = try W()
        let (sql, columns) = try w.createSQL("turn")
        try w.store.writer.write { db in
            #expect(throws: MigrationRefused.self) { try Migrations.rebuildTable(db, "turn", createSQL: sql, columns: columns) }
        }
    }

    @Test func rebuildRestoresSecureDelete() throws {
        let w = try W()
        let (sql, columns) = try w.createSQL("turn")
        try w.migrate { db in
            let before = try Int.fetchOne(db, sql: "PRAGMA secure_delete")
            let legacy = try Int.fetchOne(db, sql: "PRAGMA legacy_alter_table")
            try Migrations.rebuildTable(db, "turn", createSQL: sql, columns: columns)
            #expect(try Int.fetchOne(db, sql: "PRAGMA secure_delete") == before)
            #expect(try Int.fetchOne(db, sql: "PRAGMA legacy_alter_table") == legacy)
        }
    }

    @Test func rebuildKeepsChildRowsAndForeignKeys() throws {
        // A parent rebuilt under deferred foreign keys keeps its children (no ON DELETE CASCADE fires on the drop).
        let w = try W()
        let item = try w.item()
        func children() throws -> Int {
            try w.store.writer.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM workItemEvent WHERE itemId = ?", arguments: [item.id]) ?? -1
            }
        }
        let before = try children()
        #expect(before > 0)
        try w.rebuild("workItem")
        #expect(try children() == before)
        let check = try w.store.writer.read { db in try Row.fetchAll(db, sql: "PRAGMA foreign_key_check") }
        #expect(check.isEmpty)
    }

    // MARK: Fix round 1 (DB1-R7, R8, F4, F5)

    /// The migrations applied, by identifier.
    static func applied(_ w: W) throws -> [String] {
        try w.store.writer.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid") }
    }

    /// A scratch table `rt` (an index, a trigger, an AUTOINCREMENT key, a column `gone`) and a log table `rtLog`.
    static func scratch(_ w: W, extra: String = "") throws {
        try w.store.writer.writeWithoutTransaction { db in
            try db.execute(sql: """
                CREATE TABLE rt (id INTEGER PRIMARY KEY AUTOINCREMENT, a TEXT NOT NULL, gone TEXT);
                CREATE INDEX rt_a ON rt(a);
                CREATE TABLE rtLog (id INTEGER PRIMARY KEY, a TEXT);
                CREATE TRIGGER rt_log AFTER INSERT ON rt BEGIN INSERT INTO rtLog (a) VALUES (NEW.a); END;
                INSERT INTO rt (a, gone) VALUES ('x', 'g1'), ('y', 'g2');
                """ + extra)
        }
    }

    static let rtWithoutGone = "CREATE TABLE rt_rebuild (id INTEGER PRIMARY KEY AUTOINCREMENT, a TEXT NOT NULL)"

    /// DB1-R7: `DROP TABLE` matches names without case, `sqlite_master.tbl_name = ?` with it: a wrong-case name is refused
    /// before anything changes, never a rebuild that silently loses the indexes and triggers.
    @Test func rebuildRefusesWrongCaseName() throws {
        let w = try W()
        _ = try w.item()
        let before = try w.objectLines("workItem")
        let (sql, columns) = try w.createSQL("workItem")
        let upper = sql.replacingOccurrences(of: "workItem_rebuild", with: "WorkItem_rebuild")
        do {
            try w.migrate { db in try Migrations.rebuildTable(db, "WorkItem", createSQL: upper, columns: columns) }
            Issue.record("a wrong-case table name was not refused")
        } catch let error as MigrationRefused {
            #expect(error.description.contains("WorkItem"), "\(error)")
        }
        #expect(try w.objectLines("workItem") == before)
        #expect(try Self.applied(w).last != "test-rebuild")
    }

    /// DB1-R8: outside a transaction (foreign keys off by hand) a rebuild is refused: a failure half-way would leave the
    /// table dropped.
    @Test func rebuildRefusesOutsideTransaction() throws {
        let w = try W()
        let (sql, columns) = try w.createSQL("turn")
        try w.store.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            defer { try? db.execute(sql: "PRAGMA foreign_keys = ON") }
            #expect(!db.isInsideTransaction)
            #expect(throws: MigrationRefused.self) { try Migrations.rebuildTable(db, "turn", createSQL: sql, columns: columns) }
            #expect(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE name LIKE 'turn_rebuild'").isEmpty)
        }
    }

    /// F4: a view that names a column the rebuild dropped is caught after the swap (legacy rename mode never checks it).
    @Test func rebuildRefusesBrokenView() throws {
        let w = try W()
        try Self.scratch(w, extra: "CREATE VIEW rtView AS SELECT id, gone FROM rt;")
        do {
            try w.migrate { db in try Migrations.rebuildTable(db, "rt", createSQL: Self.rtWithoutGone, columns: ["id", "a"]) }
            Issue.record("a view broken by the rebuild was not refused")
        } catch let error as MigrationRefused {
            #expect(error.description.contains("rtView"), "\(error)")
        }
        // Rolled back: the old table, its column and rows.
        let gone = try w.store.writer.read { db in try String.fetchAll(db, sql: "SELECT gone FROM rt ORDER BY id") }
        #expect(gone == ["g1", "g2"])
    }

    /// F4/F5: another table's trigger that names the rebuilt table keeps working; one that names a dropped column is refused.
    @Test func rebuildChecksCrossTableTriggers() throws {
        let w = try W()
        try Self.scratch(w, extra: """
            CREATE TABLE rtOther (id INTEGER PRIMARY KEY, a TEXT);
            CREATE TRIGGER rtOther_copy AFTER INSERT ON rtOther BEGIN INSERT INTO rt (a) VALUES (NEW.a); END;
            """)
        try w.rebuild("rt")
        try w.store.writer.writeWithoutTransaction { db in try db.execute(sql: "INSERT INTO rtOther (a) VALUES ('z')") }
        let rows = try w.store.writer.read { db in try String.fetchAll(db, sql: "SELECT a FROM rt ORDER BY id") }
        #expect(rows == ["x", "y", "z"])

        let v = try W()
        try Self.scratch(v, extra: """
            CREATE TABLE rtOther (id INTEGER PRIMARY KEY, a TEXT);
            CREATE TRIGGER rtOther_gone AFTER INSERT ON rtOther BEGIN UPDATE rt SET gone = NEW.a; END;
            """)
        do {
            try v.migrate { db in try Migrations.rebuildTable(db, "rt", createSQL: Self.rtWithoutGone, columns: ["id", "a"]) }
            Issue.record("a cross-table trigger broken by the rebuild was not refused")
        } catch let error as MigrationRefused {
            #expect(error.description.contains("rtOther_gone"), "\(error)")
        }
    }

    /// DB1-R14: a trigger's event is never parsed: a quoted name holding another event's keyword and a comment before the
    /// event still get the trigger compiled (all three statements are prepared per table with triggers).
    @Test func rebuildChecksTriggersWhateverTheirNameOrComments() throws {
        let w = try W()
        try Self.scratch(w, extra: """
            CREATE TABLE rtOther (id INTEGER PRIMARY KEY, a TEXT);
            CREATE TRIGGER "b-delete-x" /* insert delete */ AFTER UPDATE OF a ON rtOther BEGIN UPDATE rt SET gone = NEW.a; END;
            """)
        do {
            try w.migrate { db in try Migrations.rebuildTable(db, "rt", createSQL: Self.rtWithoutGone, columns: ["id", "a"]) }
            Issue.record("a trigger broken by the rebuild was not refused")
        } catch let error as MigrationRefused {
            #expect(error.description.contains("b-delete-x"), "\(error)")
        }
        // A view with only an INSTEAD OF INSERT trigger that still compiles passes.
        let v = try W()
        try Self.scratch(v, extra: """
            CREATE VIEW rtV AS SELECT id, a FROM rt;
            CREATE TRIGGER "rtV-update" INSTEAD OF INSERT ON rtV BEGIN INSERT INTO rt (a) VALUES (NEW.a); END;
            """)
        try v.rebuild("rt")
    }

    /// F5: a failure after the swap (a saved index names a dropped column) restores `legacy_alter_table` and
    /// `secure_delete`, and the migration rolls back whole: schema, rows, sequence.
    @Test func rebuildFailureRestoresPragmasAndRollsBack() throws {
        let w = try W()
        try Self.scratch(w, extra: "CREATE INDEX rt_gone ON rt(gone);")
        let before = try w.objectLines("rt")
        let (secure, legacy) = try w.store.writer.writeWithoutTransaction { db in
            (try Int.fetchOne(db, sql: "PRAGMA secure_delete"), try Int.fetchOne(db, sql: "PRAGMA legacy_alter_table"))
        }
        #expect(throws: (any Error).self) {
            try w.migrate { db in try Migrations.rebuildTable(db, "rt", createSQL: Self.rtWithoutGone, columns: ["id", "a"]) }
        }
        let after = try w.store.writer.writeWithoutTransaction { db in
            (try Int.fetchOne(db, sql: "PRAGMA secure_delete"), try Int.fetchOne(db, sql: "PRAGMA legacy_alter_table"),
             try String.fetchAll(db, sql: "SELECT gone FROM rt ORDER BY id"),
             try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE name = 'rt_rebuild'"),
             try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = 'rt'"))
        }
        #expect(after.0 == secure)
        #expect(after.1 == legacy)
        #expect(after.2 == ["g1", "g2"])
        #expect(after.3.isEmpty)
        #expect(after.4 == 2)
        #expect(try w.objectLines("rt") == before)
        #expect(try Self.applied(w).last != "test-rebuild")
    }

    /// F5: a WITHOUT ROWID table keeps its rows and indexes (no rowid to copy).
    @Test func rebuildWithoutRowid() throws {
        let w = try W()
        try w.store.writer.writeWithoutTransaction { db in
            try db.execute(sql: """
                CREATE TABLE "wr" (k TEXT PRIMARY KEY, v INTEGER NOT NULL) WITHOUT ROWID;
                CREATE INDEX wr_v ON wr(v);
                INSERT INTO wr VALUES ('b', 2), ('a', 1), ('c', 3);
                """)
        }
        let before = try w.objectLines("wr")
        try w.rebuild("wr")
        #expect(try w.objectLines("wr") == before)
        let rows = try w.store.writer.read { db in try Row.fetchAll(db, sql: "SELECT k, v FROM wr ORDER BY k").map { "\($0[0] as String)\($0[1] as Int)" } }
        #expect(rows == ["a1", "b2", "c3"])
        let wr = try w.store.writer.read { db in try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = 'wr'") }
        #expect(wr?.contains("WITHOUT ROWID") == true)
    }
}
