import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O1: `vO-outcomes` is additive. A database migrated to the migration before it, holding a row in every table
/// it touches, migrates; every existing column of every row reads back unchanged; the new columns hold their defaults.
@Suite(.scratch) struct MigrationVOTests {
    static let touched = ["company", "agent", "workItem", "ask", "workItemEvent", "ownerSettings", "previewSurface"]

    /// The migration registered just before `vO-outcomes`.
    static func previous() throws -> String {
        let names = Migrations.migrator().migrations
        let i = try #require(names.firstIndex(of: "vO-outcomes"))
        return names[i - 1]
    }

    /// One row in `table`, every NOT NULL column without a default filled by its declared type.
    static func insertFiller(_ db: Database, _ table: String, n: Int) throws {
        var names: [String] = [], values: [DatabaseValueConvertible?] = []
        for col in try Row.fetchAll(db, sql: "PRAGMA table_info(\"\(table)\")") {
            let name: String = col["name"], type: String = (col["type"] as String?)?.uppercased() ?? ""
            let notNull: Bool = col["notnull"], hasDefault = !(col["dflt_value"] as DatabaseValue).isNull
            let pk: Int = col["pk"]
            guard notNull || pk > 0, !hasDefault || pk > 0 else { continue }
            names.append(name)
            if name == "id" && type.contains("INT") { values.append(n) }
            else if type.contains("INT") || type.contains("BOOL") { values.append(n % 2) }
            else if type.contains("DOUBLE") || type.contains("REAL") { values.append(Double(n) + 0.5) }
            else if type.contains("DATE") { values.append("2026-01-0\(n) 10:00:00.000") }
            else { values.append(name == "id" ? "id-\(n)" : "\(table).\(name).\(n)") }
        }
        let marks = names.map { _ in "?" }.joined(separator: ", ")
        try db.execute(sql: "INSERT INTO \"\(table)\" (\(names.map { "\"\($0)\"" }.joined(separator: ", "))) VALUES (\(marks))",
                       arguments: StatementArguments(values))
    }

    static func snapshot(_ db: Database, _ table: String) throws -> [[String: DatabaseValue]] {
        try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\" ORDER BY rowid").map { row in
            Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, row[$0] as DatabaseValue) })
        }
    }

    @Test func migrationIsAdditive() throws {
        let dir = try tempDir()
        var config = Configuration()
        config.foreignKeysEnabled = false
        let queue = try DatabaseQueue(path: dir.appending(path: "old.sqlite").path, configuration: config)
        try Migrations.migrator().migrate(queue, upTo: try Self.previous())
        try queue.write { db in
            try db.execute(sql: "DELETE FROM ownerSettings")
            for table in Self.touched {
                try Self.insertFiller(db, table, n: 1)
                if table != "ownerSettings" { try Self.insertFiller(db, table, n: 2) }   // a single row (CHECK id = 1)
            }
        }
        let before = try queue.read { db in try Dictionary(uniqueKeysWithValues: Self.touched.map { ($0, try Self.snapshot(db, $0)) }) }
        try Migrations.migrator().migrate(queue)
        try queue.read { db in
            for table in Self.touched {
                let after = try Self.snapshot(db, table)
                let old = try #require(before[table])
                #expect(after.count == old.count, "\(table)")
                for (a, b) in zip(old, after) {
                    for (column, value) in a { #expect(b[column] == value, "\(table).\(column) changed") }
                }
            }
            for table in ["workItem", "ask", "workItemEvent"] {
                #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE viaClientId IS NULL AND clientConfirmedAt IS NULL AND clientUnauthenticated = 0") == 2)
            }
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ask WHERE taintedOrigin = 0") == 2)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerSettings WHERE notificationActions = 0 AND ownerClientOnWeakProfiles = 0") == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM previewSurface WHERE everRan = 0") == 2)
            for table in ["ownerSettingChange", "setupDismissal", "ownerClient", "ownerClientSession", "ownerClientCall", "replayExport",
                          "nextRequestDay", "clientConfigReview"] {
                #expect(try db.tableExists(table), "\(table)")
            }
        }
    }

    /// DB1-R16: append-only. `vO-outcomes` comes after every migration that existed when it was written (`vC-short-secret` on the base Plan O was cut
    /// from, `vDB1-hot-indexes` after the merge of DB-1, and the last X8 and X1 ones after theirs); nothing Plan O wrote is registered before it.
    @Test func appendedAfterExistingMigrations() throws {
        let names = Migrations.migrator().migrations
        let o = try #require(names.firstIndex(of: "vO-outcomes"))
        let base = try #require(names.firstIndex(of: "vC-short-secret"))
        #expect(o > base)
        // Fix round 1 (DB1-R16 on the merge of DB-1): after DB-1's last migration too.
        let db1 = try #require(names.firstIndex(of: "vDB1-hot-indexes"))
        #expect(o > db1)
        // The merge of X8 and X1 (DB1-R16): after every Plan X8 (`vX5-pr*`) and Plan X1 (`vX1-*`) migration, the last X1 one
        // just before it.
        let x = names.indices.filter { names[$0].hasPrefix("vX5-pr") || names[$0].hasPrefix("vX1-") }
        #expect(!x.isEmpty && x.allSatisfy { $0 < o })
        #expect(names[o - 1] == "vX1-doctor")
        #expect(names.filter { $0.hasPrefix("vO-") } == ["vO-outcomes"])
    }

    /// DB-1's freeze rule, checked here until `MigrationFreezeTests` is on this branch: the migration body is literal SQL
    /// through `db.execute(sql:)` only.
    @Test func migrationIsLiteralSQL() throws {
        let source = try String(contentsOf: planORepoRoot().appending(path: "Sources/BrahmaCore/Store/Migrations+PlanO.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "m.registerMigration(\"vO-outcomes\")"))
        let rest = source[start.upperBound...]
        let end = rest.range(of: "\n        }\n")?.lowerBound ?? rest.endIndex
        let body = planOCommentBlanked(String(rest[..<end]))
        let code = body.replacingOccurrences(of: #"\"\"\"[\s\S]*?\"\"\""#, with: "SQL", options: .regularExpression)
        let calls = code.components(separatedBy: "try db.execute(sql:").count - 1
        #expect(calls == 1)
        // Nothing but the one execute call and its literal.
        let stripped = code.replacingOccurrences(of: "try db.execute(sql: SQL)", with: "")
            .replacingOccurrences(of: "{ db in", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(stripped.isEmpty, "the vO-outcomes body holds code beyond literal SQL: \(stripped)")
    }
}
