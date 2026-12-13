import GRDB

/// Plan S's migrations (engine safety). A migration file: it calls only GRDB, the standard library and `MigrationRefused`
/// (`MigrationFreezeTests`); literal SQL only. Registered last in `migrator()`, after `registerPlanX6a` (append-only,
/// DB1-R16), in landing order. Never edit one.
extension Migrations {
    static func registerPlanS(_ m: inout DatabaseMigrator) {
        m.registerMigration("vS-canary-auto") { db in
            // Plan S Task S7c (addendum §5, B15): the canary key gains the macOS build, and each pass records the CLI build alone
            // (`cliKey`, what "tested" means for the hold on claude updates). Every old pass is dropped: the probe part of every
            // key changed (S7b), so none can ever match again, and the automatic run re-verifies. The owner's hold on claude
            // updates starts off.
            try db.execute(sql: """
                DROP TABLE "sandboxCanary";
                CREATE TABLE "sandboxCanary" (
                    "cliFingerprint" TEXT NOT NULL,
                    "settingsShape" TEXT NOT NULL,
                    "osVersion" TEXT NOT NULL,
                    "macOSBuild" TEXT NOT NULL,
                    "cliKey" TEXT NOT NULL,
                    "cliVersion" TEXT,
                    "passedAt" DATETIME NOT NULL,
                    "detail" TEXT,
                    PRIMARY KEY ("cliFingerprint", "settingsShape", "osVersion", "macOSBuild"));
                ALTER TABLE "ownerPrefs" ADD COLUMN "holdClaudeUpdates" BOOLEAN NOT NULL DEFAULT 0;
                """)
        }
        m.registerMigration("vS-engine-requests") { db in
            // Plan S Task S10a: a turn's MCP server asks the engine for helper work (worktree diffs and status, commits,
            // publishes, worktree removals): the op and its JSON arguments, their digest and the HMAC proof under the turn's
            // token; the engine's answer sealed under the same token in `result`, status `answered`.
            try db.execute(sql: """
                CREATE TABLE "engineRequest" (
                    "id" TEXT PRIMARY KEY NOT NULL,
                    "companyId" TEXT NOT NULL REFERENCES "company"("id") ON DELETE CASCADE,
                    "agentId" TEXT NOT NULL,
                    "turnId" TEXT NOT NULL,
                    "op" TEXT NOT NULL,
                    "args" TEXT NOT NULL,
                    "argsDigest" TEXT NOT NULL,
                    "proof" TEXT,
                    "status" TEXT NOT NULL,
                    "result" BLOB,
                    "message" TEXT,
                    "createdAt" DATETIME NOT NULL,
                    "takenAt" DATETIME,
                    "finishedAt" DATETIME)
                """)
            try db.execute(sql: "CREATE INDEX \"engineRequest_pending\" ON \"engineRequest\"(\"status\", \"createdAt\")")
        }
        m.registerMigration("vS-ask-filed-taint") { db in
            // Plan S S14 fix round 1 (S14-R13 item 5): the requester's taint when it filed the ask (`Ask.filedTaint`). Additive;
            // older asks have none. Literal SQL (S14 fix round 2 ruling).
            try db.execute(sql: "ALTER TABLE ask ADD COLUMN filedTaint TEXT")
        }
    }
}
