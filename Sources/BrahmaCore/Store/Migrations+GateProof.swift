import GRDB

/// The gate proof's migration (security fix to Ruling 48). A migration file: it calls only GRDB, the standard library and
/// `MigrationRefused` (`MigrationFreezeTests`). Registered last in `migrator()`, after `registerPlanO` (append-only,
/// DB1-R16).
extension Migrations {
    static func registerGateProof(_ m: inout DatabaseMigrator) {
        m.registerMigration("vG-gate-proof") { db in
            // A gate request carries the HMAC of its id and arguments under its turn's token (the engine answers only a proven
            // request, once); the answer is sealed under the same token in `result`, the row's status `answered`.
            try db.execute(sql: "ALTER TABLE \"gateRequest\" ADD COLUMN \"proof\" TEXT")
        }
    }
}
