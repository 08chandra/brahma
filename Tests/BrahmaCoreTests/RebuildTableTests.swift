import Testing
import Foundation
import GRDB
@testable import BrahmaCore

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
}
