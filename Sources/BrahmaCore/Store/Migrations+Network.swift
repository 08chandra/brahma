import GRDB

/// A migration file: it calls only GRDB, the standard library and `MigrationRefused` (`MigrationFreezeTests`); literal SQL only.
/// Registered last in `migrator()`, after `registerPlanP` (append-only, DB1-R16). Never edit one.
extension Migrations {
    static func registerNetwork(_ m: inout DatabaseMigrator) {
        m.registerMigration("vN-closed-network") { db in
            // The owner's `brahma network <company> close` and `open`; every company starts open, as it was.
            try db.execute(sql: "ALTER TABLE \"company\" ADD COLUMN \"networkClosed\" BOOLEAN NOT NULL DEFAULT 0")
        }
    }
}
