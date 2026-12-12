import GRDB

/// DB-1 Task 4 (spec §5.3): the one safe way for a migration to rebuild a table (SQLite cannot alter a column's type,
/// constraint or CHECK in place). A migration file: it calls only GRDB, the standard library and `MigrationRefused`.
extension Migrations {
    /// Tables a rebuild would corrupt: `taintOrder` (its row order is the taint order), and the content tables of
    /// external-content FTS indexes kept in step by triggers (`message`, `memoryDoc`, `memoryShadow`).
    static let rebuildDenylist: Set<String> = ["taintOrder", "message", "memoryDoc", "memoryShadow"]

    /// Rebuilds `table` from `createSQL`, which must create a table named `<table>_rebuild` (the helper renames it). Copies
    /// `columns` (plus the rowid, so external-content FTS and rowid orderings stay valid), then recreates every index and
    /// trigger the old table had, restores its `sqlite_sequence` row, and runs with `secure_delete = ON`. Refuses the
    /// tables in `rebuildDenylist`. Must run inside a migration (foreign keys deferred): with foreign keys on, dropping
    /// the old table would cascade into its children, so it refuses.
    static func rebuildTable(_ db: Database, _ table: String, createSQL: String, columns: [String]) throws {
        // 1. Denylist, and foreign keys must be off (GRDB's deferred migration checks them before it commits).
        guard !rebuildDenylist.contains(table) else { throw MigrationRefused("rebuild of \(table) is not allowed") }
        guard try Int.fetchOne(db, sql: "PRAGMA foreign_keys") == 0 else {
            throw MigrationRefused("rebuild of \(table) must run inside a migration (foreign keys are on)")
        }
        let rebuilt = table + "_rebuild"
        func quote(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

        // 2. The table's explicit indexes and triggers (an automatic index has no SQL: the new CREATE makes its own), in
        // creation order, and its AUTOINCREMENT counter.
        let saved = try Row.fetchAll(db, sql: """
            SELECT type, name, sql FROM sqlite_master
            WHERE tbl_name = ? AND type IN ('index', 'trigger') AND sql IS NOT NULL ORDER BY rowid
            """, arguments: [table])
        let savedTriggers = Set(saved.filter { ($0["type"] as String) == "trigger" }.map { $0["name"] as String })
        let hasSequenceTable = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name = 'sqlite_sequence'") ?? 0 > 0
        let sequence = hasSequenceTable
            ? try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = ?", arguments: [table]) : nil

        // 3. The dropped table's pages are zeroed, not left in the freelist (a purged value must not survive a rebuild).
        let secureDelete = try Int.fetchOne(db, sql: "PRAGMA secure_delete") ?? 0
        try db.execute(sql: "PRAGMA secure_delete = ON")
        defer {
            // 2 is FAST (Apple's default build), which only the keyword sets back; any other value is a boolean.
            let restore = secureDelete == 2 ? "FAST" : secureDelete == 0 ? "OFF" : "ON"
            try? db.execute(sql: "PRAGMA secure_delete = " + restore)
        }

        // 4. The new table.
        try db.execute(sql: createSQL)
        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
                               arguments: [rebuilt]) == 1 else {
            throw MigrationRefused("rebuild of \(table): createSQL must create \(rebuilt)")
        }

        // 5. The rows, with their rowids. The new table has no triggers yet, so none fires twice. A WITHOUT ROWID table has no
        // rowid to keep, and a rowid alias (INTEGER PRIMARY KEY) among `columns` already carries it.
        let info = try Row.fetchAll(db, sql: "SELECT name, type, pk FROM pragma_table_info(?)", arguments: [rebuilt])
        let pkColumns = info.filter { ($0["pk"] as Int) > 0 }
        let aliasInColumns = pkColumns.count == 1 && (pkColumns[0]["type"] as String).uppercased() == "INTEGER"
            && columns.contains(pkColumns[0]["name"] as String)
        func hasRowid(_ name: String) -> Bool { (try? db.execute(sql: "SELECT rowid FROM \(quote(name)) LIMIT 0")) != nil }
        let withoutRowid = !hasRowid(rebuilt) || !hasRowid(table)
        let keepRowid = !aliasInColumns && !withoutRowid
        let list = ((keepRowid ? ["rowid"] : []) + columns.map(quote)).joined(separator: ", ")
        try db.execute(sql: "INSERT INTO \(quote(rebuilt)) (\(list)) SELECT \(list) FROM \(quote(table))")

        // 6. Swap. Legacy rename mode leaves other tables' triggers and views, which name `table`, as they are (the modern
        // mode would try to rewrite them and fail on the dropped table).
        let legacyAlter = try Int.fetchOne(db, sql: "PRAGMA legacy_alter_table") ?? 0
        try db.execute(sql: "PRAGMA legacy_alter_table = ON")
        defer { try? db.execute(sql: "PRAGMA legacy_alter_table = " + (legacyAlter == 0 ? "OFF" : "ON")) }
        try db.execute(sql: "DROP TABLE \(quote(table))")
        try db.execute(sql: "ALTER TABLE \(quote(rebuilt)) RENAME TO \(quote(table))")

        // 7. Every saved index and trigger, verbatim: one that names a column the new table lacks fails the migration.
        for row in saved { try db.execute(sql: row["sql"] as String) }

        // 8. The AUTOINCREMENT counter: never lower than any id handed out before, deleted rows included.
        if let sequence {
            let current = try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = ?", arguments: [table])
            try db.execute(sql: "DELETE FROM sqlite_sequence WHERE name = ?", arguments: [table])
            try db.execute(sql: "INSERT INTO sqlite_sequence (name, seq) VALUES (?, ?)",
                           arguments: [table, max(sequence, current ?? 0)])
        }

        // 9. Same triggers, intact foreign keys.
        let triggers = Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = ?",
                                               arguments: [table]))
        guard triggers == savedTriggers else {
            throw MigrationRefused("rebuild of \(table) lost triggers: " + savedTriggers.subtracting(triggers).sorted().joined(separator: ", "))
        }
        guard try Row.fetchOne(db, sql: "PRAGMA foreign_key_check(\(quote(table)))") == nil else {
            throw MigrationRefused("rebuild of \(table) broke foreign keys")
        }
    }
}
