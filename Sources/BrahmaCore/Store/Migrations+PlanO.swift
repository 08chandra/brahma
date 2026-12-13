import GRDB

/// Plan O's migrations (spec 2026-12-12-planO-owner-outcomes-design.md §7). A migration file: it calls only GRDB, the standard
/// library and `MigrationRefused` (`MigrationFreezeTests`). Appended after the last migration at rebase time (DB1-R16:
/// append-only, never reordered): registered after `registerPlanDB1`.
extension Migrations {
    static func registerPlanO(_ m: inout DatabaseMigrator) {
        m.registerMigration("vO-outcomes") { db in
            // Plan O (spec §7, revised twice): the owner-setting log, the setup dismissal, owner MCP clients (their token verifier,
            // per-serve-process session taint, per-day counters and call log), replay exports, the "what next" day counter, and the
            // provenance columns of client proposals. Additive only; literal SQL (DB-1's freeze rule).
            try db.execute(sql: """
                CREATE TABLE ownerSettingChange (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    companyId TEXT REFERENCES company(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    fromValue TEXT,
                    toValue TEXT,
                    createdAt DATETIME NOT NULL
                );
                CREATE INDEX ownerSettingChange_company ON ownerSettingChange(companyId, createdAt);
                CREATE TABLE setupDismissal (
                    companyId TEXT PRIMARY KEY NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    dismissedAt DATETIME,
                    completedAt DATETIME
                );
                CREATE TABLE ownerClient (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL UNIQUE,
                    tokenHash TEXT NOT NULL,
                    createdAt DATETIME NOT NULL,
                    revokedAt DATETIME,
                    lastUsedAt DATETIME,
                    day TEXT,
                    itemsToday INTEGER NOT NULL DEFAULT 0,
                    commentsToday INTEGER NOT NULL DEFAULT 0,
                    asksToday INTEGER NOT NULL DEFAULT 0,
                    readsToday INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE ownerClientSession (
                    clientId TEXT NOT NULL REFERENCES ownerClient(id) ON DELETE CASCADE,
                    pid INTEGER NOT NULL,
                    startedAt DATETIME NOT NULL,
                    tainted BOOLEAN NOT NULL DEFAULT 0,
                    taintSource TEXT,
                    PRIMARY KEY (clientId, pid, startedAt)
                );
                CREATE TABLE ownerClientCall (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    clientId TEXT NOT NULL,
                    companyId TEXT,
                    tool TEXT NOT NULL,
                    outcome TEXT NOT NULL,
                    ref TEXT,
                    createdAt DATETIME NOT NULL
                );
                CREATE INDEX ownerClientCall_client ON ownerClientCall(clientId, createdAt);
                CREATE TABLE replayExport (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    subject TEXT NOT NULL,
                    counts TEXT NOT NULL,
                    sha256 TEXT NOT NULL,
                    createdAt DATETIME NOT NULL
                );
                CREATE TABLE nextRequestDay (
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    day TEXT NOT NULL,
                    count INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (companyId, day)
                );
                CREATE TABLE clientConfigReview (
                    companyId TEXT PRIMARY KEY NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    reviewedCommit TEXT NOT NULL,
                    reviewedAt DATETIME NOT NULL
                );
                ALTER TABLE workItem ADD COLUMN viaClientId TEXT;
                ALTER TABLE workItem ADD COLUMN clientConfirmedAt DATETIME;
                ALTER TABLE workItem ADD COLUMN clientUnauthenticated BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE workItem ADD COLUMN clientTaintSource TEXT;
                ALTER TABLE ask ADD COLUMN viaClientId TEXT;
                ALTER TABLE ask ADD COLUMN taintedOrigin BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE ask ADD COLUMN clientConfirmedAt DATETIME;
                ALTER TABLE ask ADD COLUMN clientUnauthenticated BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE ask ADD COLUMN clientTaintSource TEXT;
                ALTER TABLE workItemEvent ADD COLUMN viaClientId TEXT;
                ALTER TABLE workItemEvent ADD COLUMN clientConfirmedAt DATETIME;
                ALTER TABLE workItemEvent ADD COLUMN clientUnauthenticated BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE workItemEvent ADD COLUMN clientTaintSource TEXT;
                ALTER TABLE ownerSettings ADD COLUMN notificationActions BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE ownerSettings ADD COLUMN ownerClientOnWeakProfiles BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE previewSurface ADD COLUMN everRan BOOLEAN NOT NULL DEFAULT 0;
                """)
        }
    }
}
