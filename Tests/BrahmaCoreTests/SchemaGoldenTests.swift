import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// DB-1 Task 1 (spec §5.1): a normalized dump of a fresh migrated database, rendered for the golden file.
enum SchemaDump {
    /// `# migrations` (applied identifiers in registration order), `# objects` (every `sqlite_master` row but SQLite's
    /// internals, sorted by type and name, SQL whitespace-collapsed) and `# rows` (the rows migrations insert into
    /// `seededTables`, columns sorted, rows by rowid).
    static func render(_ db: Database, seededTables: [String]) throws -> String {
        var lines: [String] = ["# migrations"]
        let applied = try Migrations.migrator().appliedIdentifiers(db)
        lines += Migrations.migrator().migrations.filter { applied.contains($0) }
        lines.append("# objects")
        let objects = try Row.fetchAll(db, sql: """
            SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name
            """)
        for row in objects {
            let sql: String? = row["sql"]
            let collapsed = (sql ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            lines.append("\(row["type"] as String) \(row["name"] as String) \(row["tbl_name"] as String) \(collapsed)")
        }
        lines.append("# rows")
        for table in seededTables {
            // In insertion order; a WITHOUT ROWID table (changeTopic) has no rowid, and its rows are in key order.
            let withoutRowid = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = ?", arguments: [table])?
                .uppercased().hasSuffix("WITHOUT ROWID") ?? false
            for row in try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY \(withoutRowid ? "1" : "rowid")") {
                let pairs = row.columnNames.sorted().map { "\($0)=\(row[$0] as DatabaseValue)" }
                lines.append("\(table): " + pairs.joined(separator: ", "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

@Suite(.scratch) struct SchemaGoldenTests {
    /// The tables whose migration-inserted rows the golden records. Lanes that seed rows in a migration extend it.
    static let seededTables = ["ownerPrefs", "provider", "changeTopic"]
    /// Resolved from the source tree (not `Bundle.module`), so a regeneration writes the committed file.
    static let goldenURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/schema/golden.txt")

    /// Printed with every golden mismatch.
    static let regenerateCommand = "BRAHMA_REGEN_GOLDEN=1 swift test --filter SchemaGoldenTests/freshSchemaMatchesGolden"

    static func renderFresh() throws -> String {
        let store = try Store.inMemory()
        return try store.writer.read { db in try SchemaDump.render(db, seededTables: seededTables) }
    }

    /// The first differing line, both sides, or nil when equal.
    static func firstDifference(_ a: String, _ b: String) -> String? {
        let left = a.components(separatedBy: "\n"), right = b.components(separatedBy: "\n")
        for i in 0..<max(left.count, right.count) {
            let l = i < left.count ? left[i] : "<end of file>", r = i < right.count ? right[i] : "<end of file>"
            if l != r { return "line \(i + 1):\n- \(l)\n+ \(r)" }
        }
        return nil
    }

    @Test func freshSchemaMatchesGolden() throws {
        let rendered = try Self.renderFresh()
        if ProcessInfo.processInfo.environment["BRAHMA_REGEN_GOLDEN"] == "1" {
            try FileManager.default.createDirectory(at: Self.goldenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try rendered.write(to: Self.goldenURL, atomically: true, encoding: .utf8)
            Issue.record("golden rewritten; review and commit it")
            return
        }
        let committed = try String(contentsOf: Self.goldenURL, encoding: .utf8)
        if let difference = Self.firstDifference(committed, rendered) {
            Issue.record("""
                schema differs from \(Self.goldenURL.path) (- golden, + fresh) at \(difference)
                If the change is intended, regenerate the golden and review its diff: \(Self.regenerateCommand)
                """)
        }
        #expect(rendered == committed)
    }

    @Test func renderIsDeterministic() throws {
        #expect(try Self.renderFresh() == Self.renderFresh())
    }

    @Test func renderSeesTriggerLoss() throws {
        let store = try Store.inMemory()
        let rendered = try store.writer.write { db in
            try db.execute(sql: "DROP TRIGGER workItem_taint_sticky")
            return try SchemaDump.render(db, seededTables: Self.seededTables)
        }
        let committed = try String(contentsOf: Self.goldenURL, encoding: .utf8)
        #expect(rendered != committed)
        let difference = try #require(Self.firstDifference(committed, rendered))
        #expect(difference.contains("workItem_taint_sticky"))
    }
}
