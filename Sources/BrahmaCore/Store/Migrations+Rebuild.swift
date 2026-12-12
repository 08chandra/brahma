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
    /// the old table would cascade into its children, so it refuses; so it does outside a transaction, and for a name that is
    /// not exactly a table's. After the swap it checks that every view and trigger still compiles.
    static func rebuildTable(_ db: Database, _ table: String, createSQL: String, columns: [String]) throws {
        // 1. Denylist, inside a transaction (a failure half-way must roll back, never leave the table dropped), and foreign
        // keys off (GRDB's deferred migration checks them before it commits).
        guard !rebuildDenylist.contains(table) else { throw MigrationRefused("rebuild of \(table) is not allowed") }
        guard db.isInsideTransaction else {
            throw MigrationRefused("rebuild of \(table) must run inside a migration (no transaction is open)")
        }
        guard try Int.fetchOne(db, sql: "PRAGMA foreign_keys") == 0 else {
            throw MigrationRefused("rebuild of \(table) must run inside a migration (foreign keys are on)")
        }
        // The exact name: `DROP TABLE` matches names without case, `tbl_name = ?` below with it, so a wrong-case name would
        // drop the table and silently lose its indexes and triggers.
        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
                               arguments: [table]) == 1 else {
            throw MigrationRefused("rebuild of \(table): no table has exactly that name")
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

        // 10. Every view and every trigger still compiles: legacy rename mode never checked them, and one that names a column
        // the rebuild dropped would only fail when used. A view is prepared; a trigger is compiled by preparing (never
        // running) a statement that fires it, `WHERE 0`; and a no-op rename in modern mode re-resolves the whole schema.
        for view in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'view' ORDER BY rowid") {
            do { _ = try db.makeStatement(sql: "SELECT * FROM \(quote(view)) LIMIT 0") } catch {
                throw MigrationRefused("rebuild of \(table) broke view \(view): \(error)")
            }
        }
        // DB1-R14: no parsing of a trigger's event (a quoted name or a comment can hold any keyword): every table or view with
        // triggers gets all three statements prepared, so each of its triggers is compiled whatever its event. A view rejects
        // the statements it has no INSTEAD OF trigger for ("cannot modify … because it is a view"), which fires none.
        let targets = try Row.fetchAll(db, sql: """
            SELECT t.tbl_name AS name, group_concat(t.name, ', ') AS triggers, MAX(o.type = 'view') AS isView
            FROM sqlite_master t LEFT JOIN sqlite_master o ON o.name = t.tbl_name AND o.type IN ('table', 'view')
            WHERE t.type = 'trigger' GROUP BY t.tbl_name ORDER BY MIN(t.rowid)
            """)
        for target in targets {
            let on: String = target["name"], names: String = target["triggers"], isView: Bool = target["isView"] ?? false
            let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info(?)", arguments: [on])
            var fires = ["DELETE FROM \(quote(on)) WHERE 0", "INSERT INTO \(quote(on)) DEFAULT VALUES"]
            if !columns.isEmpty {
                fires.append("UPDATE \(quote(on)) SET " + columns.map { "\(quote($0)) = \(quote($0))" }.joined(separator: ", ") + " WHERE 0")
            }
            for fire in fires {
                do { _ = try db.makeStatement(sql: fire) } catch {
                    if isView, "\(error)".contains("because it is a view") { continue }
                    throw MigrationRefused("rebuild of \(table) broke a trigger on \(on) (\(names)): \(error)")
                }
            }
        }
        let probe = table + "_rebuild_probe"
        do {
            try db.execute(sql: "PRAGMA legacy_alter_table = OFF")
            try db.execute(sql: "CREATE TABLE \(quote(probe)) (x)")
            try db.execute(sql: "ALTER TABLE \(quote(probe)) RENAME TO \(quote(probe + "2"))")
            try db.execute(sql: "DROP TABLE \(quote(probe + "2"))")
        } catch {
            throw MigrationRefused("rebuild of \(table) broke the schema: \(error)")
        }
    }
}
