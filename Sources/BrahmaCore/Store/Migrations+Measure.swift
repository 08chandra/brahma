import GRDB

/// Plan X6a's migrations. A migration file: it calls only GRDB, the standard library and `MigrationRefused`
/// (`MigrationFreezeTests`); literal SQL only.
extension Migrations {
    /// Called last in `migrator()`, after `registerGateProof` (append-only, DB1-R16). Never edit one.
    static func registerPlanX6a(_ m: inout DatabaseMigrator) {
        m.registerMigration("vX6a-measure") { db in
            // Plan X6a Task 2: item links (`regressionOf`, `revertOf`; the target is a landed item of the same company) and
            // daily measure counters (owner-calendar day). `measureCounter.companyId` is '' for an owner-wide counter (reserve
            // breaches), so it has no foreign key: a trigger deletes a company's counters with it. `measureMeta` holds
            // owner-wide facts as text; `linksSince` (unix seconds) records when links began, the basis `measure` states for
            // windows that start earlier (Ruling X6a-R3, fix round 1). `mainAcceptance` (T5–T8 fix round 1, MUST 1): the full
            // commit id of each `main` the owner adopted or accepted (`kind` adopted|accepted, `actor` owner|engine), which the
            // landing audit matches exactly.
            try db.execute(sql: """
                CREATE TABLE workItemLink (
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    itemId TEXT NOT NULL REFERENCES workItem(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    targetId TEXT NOT NULL REFERENCES workItem(id) ON DELETE CASCADE,
                    createdBy TEXT NOT NULL,
                    createdAt DATETIME NOT NULL,
                    PRIMARY KEY (itemId, kind, targetId)
                );
                CREATE INDEX workItemLink_company_kind ON workItemLink(companyId, kind, createdAt);
                CREATE INDEX workItemLink_target ON workItemLink(targetId);
                CREATE TABLE measureCounter (
                    companyId TEXT NOT NULL,
                    name TEXT NOT NULL,
                    day TEXT NOT NULL,
                    value REAL NOT NULL DEFAULT 0,
                    PRIMARY KEY (companyId, name, day)
                );
                CREATE TRIGGER measureCounter_companyDeleted AFTER DELETE ON company BEGIN
                    DELETE FROM measureCounter WHERE companyId = OLD.id;
                END;
                CREATE TABLE measureMeta (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );
                INSERT INTO measureMeta (key, value) VALUES ('linksSince', strftime('%s', 'now'));
                CREATE TABLE mainAcceptance (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    "commit" TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    actor TEXT NOT NULL,
                    createdAt DATETIME NOT NULL
                );
                CREATE INDEX mainAcceptance_company ON mainAcceptance(companyId, actor);
                """)
        }
    }
}
