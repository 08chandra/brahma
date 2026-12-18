import GRDB

/// Plan P's migrations (POL-1, spec 2026-11-21-polish-design.md §5.5). A migration file: it calls only GRDB, the standard
/// library and `MigrationRefused` (`MigrationFreezeTests`); literal SQL only. Registered last in `migrator()`, after
/// `registerPlanS` (append-only, DB1-R16). Never edit one.
extension Migrations {
    static func registerPlanP(_ m: inout DatabaseMigrator) {
        m.registerMigration("vP-change-topics") { db in
            // Change topics: one counter per topic, bumped by triggers in the same transaction as the write, so a write made by
            // any process (engine, CLI, an agent's `brahma mcp`, the app) moves its topic; the engine service pushes the
            // counters to subscribers (`ChangeFeed`). `changeEpoch` changes when the database is replaced (a restore), which
            // makes every reader reload everything. The (table, topic) list below is this migration's frozen copy of
            // `ChangeTopics.map` as it stood when it was written (`ChangeTopicsTests` pins the two to each other and to the
            // schema); a later table gets its triggers in its own migration. `activityEvent`, the hottest table, has no trigger:
            // its topic (`events`) is read from its AUTOINCREMENT sequence, which every insert already moves.
            try db.execute(sql: """
                CREATE TABLE changeTopic (topic TEXT PRIMARY KEY NOT NULL, seq INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE changeEpoch (id INTEGER PRIMARY KEY CHECK (id = 1), epoch TEXT NOT NULL);
                INSERT INTO changeEpoch (id, epoch) VALUES (1, lower(hex(randomblob(16))));
                INSERT INTO changeTopic (topic, seq) VALUES
                    ('companies', 0), ('agents', 0), ('turns', 0), ('messages', 0), ('work', 0), ('inbox', 0), ('preview', 0),
                    ('releases', 0), ('resources', 0), ('handbook', 0), ('memory', 0), ('usage', 0), ('engine', 0), ('events', 0);
                """)
            let frozen: [(String, String)] = [
                ("company", "companies"), ("accessPreset", "companies"), ("clientConfigReview", "companies"),
                ("companyExtension", "companies"), ("companyTaint", "companies"), ("extensionBinding", "companies"),
                ("extensionEvent", "companies"), ("extensionPackage", "companies"), ("githubCompanyLogin", "companies"),
                ("githubCredentialGeneration", "companies"), ("githubLogin", "companies"), ("issueLink", "companies"),
                ("modelRoute", "companies"), ("ownerSettingChange", "companies"), ("secret", "companies"),
                ("secretUse", "companies"), ("setupDismissal", "companies"), ("trustedLogin", "companies"),
                ("agent", "agents"), ("agentSession", "agents"), ("orgIssue", "agents"), ("orgVacancy", "agents"),
                ("labCommit", "agents"), ("labTaint", "agents"), ("taintedLabCommit", "agents"),
                ("turn", "turns"), ("turnCommit", "turns"), ("turnQuotaUsage", "turns"), ("turnTranscript", "turns"),
                ("taintHold", "turns"),
                ("message", "messages"), ("channel", "messages"), ("channelMember", "messages"), ("messageRef", "messages"),
                ("broadcastLog", "messages"), ("threadStat", "messages"), ("inboxItem", "messages"),
                ("ownerReadMark", "messages"),
                ("workItem", "work"), ("workItemDependency", "work"), ("workItemEvent", "work"), ("workItemLink", "work"),
                ("workLease", "work"), ("leaseClaim", "work"), ("workNotice", "work"), ("sprint", "work"),
                ("reviewAudit", "work"), ("diffComment", "work"), ("verificationRun", "work"), ("checkSnapshot", "work"),
                ("mergeRequest", "work"), ("mergeBatch", "work"), ("mergeRun", "work"), ("itemMerge", "work"),
                ("branchFreshness", "work"), ("deadlock", "work"), ("itemFact", "work"), ("handoff", "work"),
                ("taintedCommit", "work"), ("mainAcceptance", "work"), ("prLanding", "work"), ("issueComment", "work"),
                ("artifact", "work"),
                ("ask", "inbox"), ("grant", "inbox"), ("accessRefusal", "inbox"), ("ownerNotice", "inbox"),
                ("agingNotice", "inbox"), ("ownerDigest", "inbox"), ("modeRequest", "inbox"), ("prActionApproval", "inbox"),
                ("showRequest", "inbox"), ("showMiss", "inbox"), ("conciergeRun", "inbox"),
                ("previewSurface", "preview"), ("previewState", "preview"), ("previewDemo", "preview"),
                ("release", "releases"), ("hosting", "releases"), ("mainSmokeRun", "releases"),
                ("resource", "resources"), ("refSnapshot", "resources"), ("refRead", "resources"), ("fileVouch", "resources"),
                ("purgeLog", "resources"), ("replayExport", "resources"), ("shareLease", "resources"),
                ("shareLeaseItem", "resources"), ("restoreEpoch", "resources"),
                ("kbPage", "handbook"), ("kbRevision", "handbook"), ("kbLink", "handbook"), ("kbLease", "handbook"),
                ("memoryDoc", "memory"), ("memoryEntry", "memory"), ("memoryRead", "memory"),
                ("usageState", "usage"), ("gatewayCharge", "usage"), ("gatewayUnpriced", "usage"), ("priceRow", "usage"),
                ("providerCap", "usage"), ("dailyShareClosure", "usage"), ("ultraReservation", "usage"),
                ("measureCounter", "usage"), ("measureMeta", "usage"), ("nextRequestDay", "usage"), ("ownerSettings", "usage"),
                ("engineHold", "engine"), ("engineProbe", "engine"), ("engineStop", "engine"), ("timer", "engine"),
                ("sandboxCanary", "engine"), ("probeGate", "engine"), ("hookGate", "engine"), ("modelProbe", "engine"),
                ("modelProbeRequest", "engine"), ("machineTaint", "engine"), ("ownerPrefs", "engine"),
                ("ownerClient", "engine"), ("ownerClientSession", "engine"), ("ownerClientCall", "engine"),
                ("pushLog", "engine"), ("provider", "engine"), ("restoreEvent", "engine"), ("restoreMain", "engine"),
            ]
            for pair in frozen {
                let tableName = pair.0
                let topicName = pair.1
                try db.execute(sql: """
                    CREATE TRIGGER "ct_\(tableName)_i" AFTER INSERT ON "\(tableName)" BEGIN
                        UPDATE changeTopic SET seq = seq + 1 WHERE topic = '\(topicName)';
                    END;
                    CREATE TRIGGER "ct_\(tableName)_u" AFTER UPDATE ON "\(tableName)" BEGIN
                        UPDATE changeTopic SET seq = seq + 1 WHERE topic = '\(topicName)';
                    END;
                    CREATE TRIGGER "ct_\(tableName)_d" AFTER DELETE ON "\(tableName)" BEGIN
                        UPDATE changeTopic SET seq = seq + 1 WHERE topic = '\(topicName)';
                    END;
                    """)
            }
        }
    }
}
