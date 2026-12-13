import GRDB

/// DB-1's migrations (design 2026-11-27-db-redesign-design.md). A migration file: it calls only GRDB, the standard library and
/// `MigrationRefused` (`MigrationFreezeTests`).
extension Migrations {
    /// Called in `migrator()` after every lane that landed before DB-1; later lanes register after it, append-only (DB1-R16):
    /// Plan X8's `registerPlanX8`, then Plan X1's `registerPlanX1`, never before.
    static func registerPlanDB1(_ m: inout DatabaseMigrator) {
        m.registerMigration("vDB1-hot-indexes") { db in
            // DB-1 Task 5 (spec §3): the indexes the audit's measured hot queries lack. Index only (no row is written, moved or
            // deleted), and every column exists since `vC-show` or earlier. None indexes text, body, title or a name, so no
            // purged value can survive in one.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS activityEvent_turn ON activityEvent(turnId, id) WHERE turnId IS NOT NULL;
                CREATE INDEX IF NOT EXISTS turn_company_started ON turn(companyId, startedAt);
                CREATE INDEX IF NOT EXISTS workItem_company_number ON workItem(companyId, number);
                CREATE INDEX IF NOT EXISTS workItem_reviewer ON workItem(reviewerId, status) WHERE reviewerId IS NOT NULL;
                CREATE INDEX IF NOT EXISTS workItem_company_created ON workItem(companyId, createdAt, id);
                CREATE INDEX IF NOT EXISTS verificationRun_company_item ON verificationRun(companyId, itemId);
                CREATE INDEX IF NOT EXISTS verificationRun_company_created ON verificationRun(companyId, createdAt);
                CREATE INDEX IF NOT EXISTS workItemEvent_company_id ON workItemEvent(companyId, id);
                CREATE INDEX IF NOT EXISTS mergeRequest_item ON mergeRequest(itemId, status);
                CREATE INDEX IF NOT EXISTS ask_company_updated ON ask(companyId, updatedAt, id);
                CREATE INDEX IF NOT EXISTS ask_pending_owner ON ask(createdAt) WHERE status = 'pendingOwner' AND pushedAt IS NULL;
                CREATE INDEX IF NOT EXISTS ownerNotice_unpushed ON ownerNotice(id) WHERE pushedAt IS NULL;
                CREATE INDEX IF NOT EXISTS secretUse_open ON secretUse(itemId) WHERE endedAt IS NULL;
                CREATE INDEX IF NOT EXISTS channelMember_member ON channelMember(member);
                CREATE INDEX IF NOT EXISTS handoff_company_created ON handoff(companyId, createdAt, id);
                CREATE INDEX IF NOT EXISTS showRequest_open ON showRequest(target, status, createdAt);
                """)
        }
    }
}
