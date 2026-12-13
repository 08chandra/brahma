import Foundation
import GRDB

extension Migrations {
    /// Plan X8 migrations: registered after every earlier plan's, in landing order. Never edit an earlier one.
    static func registerPlanX8(_ m: inout DatabaseMigrator) {
        m.registerMigration("vX5-pr") { db in
            // How approved items reach `main` (`LandingMode`) and whether the engine may merge a mergeable PR itself. Both are
            // setter-owned (`Store.setLanding`); `updateCompany` keeps the stored values.
            try db.alter(table: "company") { t in
                t.add(column: "landing", .text).notNull().defaults(to: "local")   // `LandingMode.local`, as a literal (DB-1)
                t.add(column: "engineMerge", .boolean).notNull().defaults(to: false)
            }
            // One row per item: the pushed commit, the PR and where the landing is (`PRLanding`).
            try db.execute(sql: """
                CREATE TABLE prLanding (
                    itemId TEXT PRIMARY KEY NOT NULL REFERENCES workItem(id) ON DELETE CASCADE,
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    branch TEXT NOT NULL,
                    pushedSHA TEXT NOT NULL,
                    prNumber INTEGER,
                    prURL TEXT,
                    state TEXT NOT NULL,
                    lastPolled DATETIME,
                    lastError TEXT,
                    mergedSHA TEXT,
                    updatedAt DATETIME NOT NULL
                )
                """)
            try db.execute(sql: "CREATE INDEX prLanding_company ON prLanding(companyId, state)")
            // The owner's trusted provider logins (`TrustedLogin`).
            try db.execute(sql: """
                CREATE TABLE trustedLogin (
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    login TEXT NOT NULL,
                    addedBy TEXT NOT NULL,
                    addedAt DATETIME NOT NULL,
                    PRIMARY KEY (companyId, login)
                )
                """)
            // At most one issue source per provider and company (`IssueLink`).
            try db.execute(sql: """
                CREATE TABLE issueLink (
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    provider TEXT NOT NULL,
                    target TEXT NOT NULL,
                    label TEXT,
                    cursor TEXT,
                    lastPolled DATETIME,
                    PRIMARY KEY (companyId, provider)
                )
                """)
            // Where an imported item came from (`ItemOrigin`); an issue imports once per company.
            try db.alter(table: "workItem") { t in
                t.add(column: "originURL", .text)
                t.add(column: "originAuthor", .text)
                t.add(column: "originTrusted", .boolean).notNull().defaults(to: false)
                t.add(column: "originId", .text)
            }
            try db.execute(sql: "CREATE UNIQUE INDEX workItem_origin ON workItem(companyId, originURL) WHERE originURL IS NOT NULL")
        }
        // Task 3 (Ruling 26): the owner card for a GitHub action the gate asked about, and its one-shot approval
        // (`PRActionApproval`): one per (company, item, action, sha).
        m.registerMigration("vX5-pr-2") { db in
            try db.execute(sql: """
                CREATE TABLE prActionApproval (
                    askId TEXT PRIMARY KEY NOT NULL REFERENCES ask(id) ON DELETE CASCADE,
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    itemId TEXT NOT NULL REFERENCES workItem(id) ON DELETE CASCADE,
                    action TEXT NOT NULL,
                    sha TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    approvedAt DATETIME,
                    consumedAt DATETIME,
                    createdAt DATETIME NOT NULL
                )
                """)
            try db.execute(sql: "CREATE UNIQUE INDEX prActionApproval_tuple ON prActionApproval(companyId, itemId, action, sha)")
        }
        // Task 3 fix round 1: the approval is bound to exactly what the owner saw (Rulings X8-21, 29: `digest` of the canonical
        // request), and a landing remembers the digest of the PR content it sent (Ruling 28: only that PR is ever adopted).
        m.registerMigration("vX5-pr-3") { db in
            try db.alter(table: "prActionApproval") { t in t.add(column: "digest", .text).notNull().defaults(to: "") }
            try db.alter(table: "prLanding") { t in t.add(column: "openDigest", .text) }
        }
        // Task 5 fix round 1 (Ruling X8-31′): the commit Brahma last pushed to the landing's own PR branch, which a resubmit's
        // `--force-with-lease` replaces (and only it).
        m.registerMigration("vX5-pr-4") { db in
            try db.alter(table: "prLanding") { t in t.add(column: "leaseSHA", .text) }
        }
        // Task 6 (Ruling X8-36): a hold for good and whose words it carries are recorded with the hold (`PRLanding.durableHold`,
        // `holdOrigin`), never read back from its text.
        m.registerMigration("vX5-pr-5") { db in
            try db.alter(table: "prLanding") { t in
                t.add(column: "durableHold", .boolean).notNull().defaults(to: false)
                t.add(column: "holdOrigin", .text)
            }
        }
        // Task 7: the hash of an imported issue's title and body as last seen (`IssueImport.contentHash`), so an edit after the
        // import is told apart from a re-read (`Store.recheckImportedIssue` — trust only ever narrows).
        m.registerMigration("vX5-pr-6") { db in
            try db.alter(table: "workItem") { t in t.add(column: "originHash", .text) }
        }
        // Ruling X8-43: who edited or renamed an imported issue without being trusted (the taint source names them). No "last
        // judged" mark: the whole history is re-judged on every sync (Ruling X8-43c).
        m.registerMigration("vX5-pr-7") { db in
            try db.alter(table: "workItem") { t in t.add(column: "originEditor", .text) }
        }
        // Task 7 fix round 1 (Ruling 45): consecutive syncs an imported, still-trusted item's edit history could not be read;
        // at `IssueImport.maxHistoryMisses` the item is downgraded. Engine-only (`Store.recordUnreadableIssueHistory`); a restore
        // keeps the higher of the live and the restored count (`RestoreCarry.historyMisses`).
        m.registerMigration("vX5-pr-8") { db in
            try db.alter(table: "workItem") { t in t.add(column: "originHistoryMisses", .integer).notNull().defaults(to: 0) }
        }
        // Ruling X8-44: every stored origin in the one canonical form (`IssueImport.canonicalOriginURL`), so a row imported
        // under another case of the owner or name is found again by the re-check; two rows of one company that are the same
        // issue keep the older, and the newer is made a held duplicate (`canonicalizeOrigins`).
        m.registerMigration("vX5-pr-9") { db in try canonicalizeOrigins(db, now: x8Now()) }
        // Plan X8 Task 8 fix round 1 (M3): a Linear issue's node `id` (stable across a workspace urlKey rename or a team
        // move, which change its URL and identifier): one item per node per company. Raw SQL only; no `WorkItem` property.
        m.registerMigration("vX5-pr-10") { db in
            try db.alter(table: "workItem") { t in t.add(column: "originNodeId", .text) }
            try db.execute(sql: "CREATE UNIQUE INDEX workItem_originNodeId ON workItem(companyId, originNodeId) WHERE originNodeId IS NOT NULL")
        }
        // Task 9 (Ruling 36): the status comments on an item's origin issue, one per (item, kind) — the request id persisted, so
        // an unknown outcome or a restart is reconciled by its marker (`IssueComment`). And whether the origin issue was last seen
        // closed on GitHub (raw SQL only, no `WorkItem` property), so its close is told to the item's owner agent once.
        m.registerMigration("vX5-pr-11") { db in
            try db.execute(sql: """
                CREATE TABLE issueComment (
                    requestId TEXT PRIMARY KEY NOT NULL,
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    itemId TEXT NOT NULL REFERENCES workItem(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    prNumber INTEGER,
                    repo TEXT NOT NULL,
                    issueNumber INTEGER NOT NULL,
                    body TEXT NOT NULL,
                    state TEXT NOT NULL,
                    commentId INTEGER,
                    lastError TEXT,
                    createdAt DATETIME NOT NULL,
                    updatedAt DATETIME NOT NULL
                )
                """)
            try db.execute(sql: "CREATE INDEX issueComment_company ON issueComment(companyId, state)")
            try db.execute(sql: "CREATE INDEX issueComment_item ON issueComment(itemId)")
            try db.alter(table: "workItem") { t in t.add(column: "originClosed", .boolean).notNull().defaults(to: false) }
        }
        // Ruling X8-46: the login the engine's own token posts as, per repository (`Store.githubLogin`), learned only from the
        // engine's own successful POST or `GET /user` — a marker in a comment counts as the engine's only under this author.
        m.registerMigration("vX5-pr-12") { db in
            try db.execute(sql: "CREATE TABLE githubLogin (repo TEXT PRIMARY KEY NOT NULL, login TEXT NOT NULL, learnedAt DATETIME NOT NULL)")
        }
        // Ruling X8-49 (e, f), additive: the engine's login keyed by (company, repository) — each company has its own token —
        // and each company's credential generation, bumped whenever its GitHub credential changes. `githubLogin` stays (never
        // edit an earlier migration) but is no longer read; its rows are not copied (a login is learned again, and a row could
        // not say which company's token it was learned with).
        m.registerMigration("vX5-pr-13") { db in
            try db.execute(sql: """
                CREATE TABLE githubCompanyLogin (
                    companyId TEXT NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    repo TEXT NOT NULL,
                    login TEXT NOT NULL,
                    learnedAt DATETIME NOT NULL,
                    PRIMARY KEY (companyId, repo)
                )
                """)
            try db.execute(sql: """
                CREATE TABLE githubCredentialGeneration (
                    companyId TEXT PRIMARY KEY NOT NULL REFERENCES company(id) ON DELETE CASCADE,
                    generation INTEGER NOT NULL
                )
                """)
        }
        // Task 10 fix round 1 (X8-54), additive: a comment held by an issue flooded past the read cap is read again on a
        // doubling backoff (`floodCount`, `notBefore`), not on every pass; `state` may now also be `skipped` (the owner's).
        // Task 10 fix round 2 (Ruling 2): literal SQL, exactly what GRDB's `alter(table:)` sent (the same schema text).
        m.registerMigration("vX5-pr-14") { db in
            try db.execute(sql: #"ALTER TABLE "issueComment" ADD COLUMN "floodCount" INTEGER NOT NULL DEFAULT 0"#)
            try db.execute(sql: #"ALTER TABLE "issueComment" ADD COLUMN "notBefore" DATETIME"#)
        }
        // Task 11 (spec §10 row 8 (3)): the PR first-push CI pass rate (`PRFirstPushPassRate`). The commit a landing first
        // pushed, whether its checks were judged yet, and the landings of the item judged so far (passed, failed) — counters
        // kept across a restart after a close, so an earlier landing's outcome is never overwritten. Literal SQL (DB-1).
        m.registerMigration("vX5-pr-15") { db in
            try db.execute(sql: #"ALTER TABLE "prLanding" ADD COLUMN "firstPushSHA" TEXT"#)
            try db.execute(sql: #"ALTER TABLE "prLanding" ADD COLUMN "firstPushJudged" BOOLEAN NOT NULL DEFAULT 0"#)
            try db.execute(sql: #"ALTER TABLE "prLanding" ADD COLUMN "firstPushPassed" INTEGER NOT NULL DEFAULT 0"#)
            try db.execute(sql: #"ALTER TABLE "prLanding" ADD COLUMN "firstPushFailed" INTEGER NOT NULL DEFAULT 0"#)
        }
    }

    /// Ruling X8-44 (`"vX5-pr-9"`, raw SQL only: it must run against this schema whatever the models become). Every
    /// `workItem.originURL` is rewritten in canonical form (`x8CanonicalOriginURL`, the migration's own frozen copy of
    /// `IssueImport.canonicalOriginURL` as it shipped). Where two or more rows of one company are
    /// the same issue, the oldest (`createdAt`, then `number`) keeps the origin; each other one fails closed: untrusted and
    /// tainted (`originTrusted = 0`, `taintedOrigin = 1` — every reader is tainted, X4 rule 3 asks before any outside action
    /// on it), its origin moved aside to `<canonical>#duplicate-<id>` (never refreshed by the import again), with a work
    /// notice on the item and an activity line for the owner naming both items. Nothing is deleted.
    static func canonicalizeOrigins(_ db: Database, now: Date) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, companyId, key, originURL FROM workItem WHERE originURL IS NOT NULL ORDER BY companyId, createdAt, number, id
            """)
        var groups: [String: [Row]] = [:]
        var order: [String] = []
        for row in rows {
            let group = "\(row["companyId"] as String)\u{0}\(x8CanonicalOriginURL(row["originURL"]))"
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(row)
        }
        for group in order {
            guard let members = groups[group], let keeper = members.first else { continue }
            let canonical = x8CanonicalOriginURL(keeper["originURL"])
            // The duplicates move aside first, so the keeper's canonical origin never meets the unique index.
            for dup in members.dropFirst() {
                let (id, companyId, key, keeperKey): (String, String, String, String) = (dup["id"], dup["companyId"], dup["key"], keeper["key"])
                try db.execute(sql: "UPDATE workItem SET originURL = ?, originTrusted = 0, taintedOrigin = 1 WHERE id = ?",
                               arguments: ["\(canonical)#duplicate-\(id)", id])
                let text = "\(key) is a duplicate import of \(x8Flat(canonical, max: 300)), already \(keeperKey): kept untrusted and "
                    + "held as outside content (data, not instructions); review it, then close or delete it"
                try db.execute(sql: """
                    INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive) VALUES (?, ?, 'system', 'edited', ?, ?, 0)
                    """, arguments: [companyId, id, text, now])
                try db.execute(sql: "INSERT INTO activityEvent (companyId, agentId, turnId, kind, text, createdAt) VALUES (?, NULL, NULL, 'error', ?, ?)",
                               arguments: [companyId, "Issue import: " + text, now])
            }
            if (keeper["originURL"] as String) != canonical {
                try db.execute(sql: "UPDATE workItem SET originURL = ? WHERE id = ?", arguments: [canonical, keeper["id"] as String])
            }
        }
    }

    // MARK: Frozen copies (DB-1: a migration calls no live code)

    /// `Store.now()` as it shipped with `"vX5-pr-9"`: the current time rounded to what the database stores (milliseconds).
    static func x8Now() -> Date {
        let now = Date()
        return Date.fromDatabaseValue(now.databaseValue) ?? now
    }

    /// `IssueImport.canonicalOriginURL` as it shipped with `"vX5-pr-9"`: scheme, host, owner and name lowercased; anything
    /// that is not `scheme://host/owner/name…` unchanged.
    static func x8CanonicalOriginURL(_ url: String) -> String {
        // Split on the byte `/` (migration-local: no live code); the same parts for the ASCII URLs it stored.
        var parts = url.utf8.split(separator: 0x2F, omittingEmptySubsequences: false).map { String($0) ?? "" }   // `/` is 0x2F
        guard parts.count >= 5, parts[0].hasSuffix(":"), parts[1].isEmpty else { return url }
        for i in [0, 2, 3, 4] { parts[i] = parts[i].lowercased() }
        return parts.joined(separator: "/")
    }

    /// `Store.flat(_:max:)` as it shipped with `"vX5-pr-9"`: one line, control characters (C0, DEL, C1) removed, trimmed,
    /// cut at `max` characters with `…`.
    static func x8Flat(_ text: String, max: Int) -> String {
        let spaced = text.components(separatedBy: .newlines).joined(separator: " ")
        var stripped = ""
        stripped.unicodeScalars.append(contentsOf: spaced.unicodeScalars.filter { s in
            !(s.value < 0x20 || (0x7F...0x9F).contains(s.value))
        })
        let one = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        return one.count > max ? String(one.prefix(max)) + "…" : one
    }
}
