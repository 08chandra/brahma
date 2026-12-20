import Foundation
import GRDB

/// What a restore must not roll back (final review I3). A snapshot is older than the live database, and some of the live
/// database's state only ever moves toward "safer": the owner's stop, grant revocations and used-up uses, and every taint mark.
/// `Restore.restore` reads that state from the live database before the swap (`read`) and writes it into the staged snapshot
/// (`apply`) before the staged file is renamed into place, so there is no moment when the restored database lacks it.
///
/// Revocations are carried from the live database (not from a journal kept outside it): the live database is the one authority
/// on every way a grant ends (the owner's revoke, a path that changed, a use-up, a sprint end), the restore already opens it
/// for its pre-restore snapshot, and a side journal would be a second record every one of those paths has to keep in step.
/// When the live database cannot be read, nothing about it can be trusted, so the restore fails closed instead: every grant
/// is revoked (the owner approves again what is still wanted) and every session is treated as tainted.
///
/// The security-relevant company settings (`CompanySecurity`, S35: autonomy, profiles, read paths, domains, local listening,
/// auto-merge, the pause) and the owner-wide auto-merge keep the stricter of the live and the restored value. The owner's trust
/// list (`trustedLogin`, Ruling X8-20) is kept at its intersection with the live database and the issue links at the stricter
/// link: a restore can only ever narrow trust, never widen it. Every imported item the live database holds untrusted stays
/// untrusted (Ruling 46, `untrustedImports`), and each item's unreadable-history count keeps the higher value (Ruling 45).
///
/// Grants the live database no longer counts for any reason (expired on company-active time, sprint ended, used up) are
/// revoked in the restored one (fix-wave F1): both clocks roll back with the database, so carrying `revokedAt` alone is not
/// enough. Other settings the owner turned off are not carried (fix-wave F2): every one the restore turns back on is listed in
/// the stop note, the restore's warnings and an engine alert in every company, so the owner reviews them before resuming.
///
/// Whatever was read, the restored engine comes back stopped (the owner resumes it) and the machine-wide lab mark is set:
/// a lab commit made after the snapshot is never recorded clean, and the owner's machine-wide clear (which snapshots every
/// lab's commits as never-clean, S33) is the only way back.
struct RestoreCarry {
    struct GrantEnd { var id: String; var revokedAt: Date?; var revokedBy: String?; var usesLeft: Int? }
    struct LabMark { var agentId: String; var source: String; var markedAt: Date }
    struct CompanyMark { var companyId: String; var source: String?; var profile: String?; var markedAt: Date?; var clearedAt: Date? }
    struct MachineMark { var source: String?; var markedAt: Date?; var clearedAt: Date? }
    struct TaintedCommit { var agentId: String; var sha: String; var turnId: String?; var recordedAt: Date }
    struct AgentTaint { var id: String; var sources: String; var fresh: Bool }
    /// A row of Plan C's `taintedCommit` (P2 R4-4).
    struct ItemCommitTaint {
        var companyId: String, sha: String, itemId: String?, agentId: String?, turnId: String?, source: String, createdAt: Date
        var clearedBy: String?, clearedAt: Date?, carriedTo: String?
        /// The restore epoch that recorded it (P2 R5-1), or nil.
        var restoreEpoch: String? = nil
    }

    var grants: [GrantEnd] = []
    /// Grants not live in the live database at restore time for any reason `GrantResolver.isLive` knows (revoked, used up,
    /// expired on company-active time, sprint ended): fix-wave F1. Both clocks live in the database and roll back with it,
    /// so these are revoked in the restored one rather than carrying the clocks.
    var notLiveGrants: [String] = []
    /// What the owner can turn off, as the live database has it (fix-wave F2): compared with the restored database so the
    /// restore's stop note and alert name every setting it rolled back.
    var settings = Settings()
    var labMarks: [LabMark] = []
    var companyMarks: [CompanyMark] = []
    var machineMark: MachineMark?
    var neverCleanCommits: [(sha: String, recordedAt: Date)] = []
    var taintedCommits: [TaintedCommit] = []
    var taintedAgents: [AgentTaint] = []
    var taintedItems: [String] = []
    /// Plan X8 Task 7 fix round 1 (Ruling 46): every imported item the live database holds untrusted (`originURL IS NOT NULL AND
    /// originTrusted = 0`) and the editor its taint source names. An imported item's trust only ever narrows (an edit, Ruling
    /// X8-43's downgrade, a restore that narrowed it — Ruling 24), so a restore re-applies each: an older snapshot that still
    /// has the item trusted never re-widens it, whatever the trust list says now.
    var untrustedImports: [(id: String, editor: String?)] = []
    /// Ruling 45: each imported item's count of consecutive syncs whose edit history could not be read (`originHistoryMisses`,
    /// `"vX5-pr-8"`) where the live database has one. Kept at the higher of the two: a restore never moves it away from the
    /// fail-closed downgrade at `IssueImport.maxHistoryMisses`.
    var historyMisses: [(id: String, misses: Int)] = []
    /// Plan C's tainted commits (P2 R4-4): git is not rolled back, so a commit recorded tainted after the snapshot is still on
    /// its branch; without its row, refs to it (a commit ref, a key-less file at it, its item's diff) would read clean.
    var itemCommitTaints: [ItemCommitTaint] = []
    /// Ruling 22's restore epochs (P2 R5-1): an earlier restore over an unreadable database; an uncleared one must not be lost.
    var restoreEpochs: [BrahmaCore.RestoreEpoch] = []
    /// C4b fix round 1 (I-1): the engine's commit-author record (`turnCommit`). Git is not rolled back, so a commit whose turn
    /// was recorded after the snapshot is still there; without its row it would read unverified, and a later turn reaching it
    /// could become its first recorder.
    var commitAuthors: [CommitAuthor] = []
    /// Plan X1 Task 15 (Ruling 77): the live daily-share closures. A restore never reopens a closure that is closed live.
    var dailyShareClosures: [DailyShareClosure] = []

    /// Final wave B1 item 26 (final review m-1, Ruling 50): the live database's per-company ref counters (`refCounter`). A
    /// number handed out after the snapshot is cited in git, notes, transcripts and exported copies whatever became of its
    /// row; the restored counter is the greater of the two, so no number is ever handed out twice.
    var refCounters: [(companyId: String, kind: String, last: Int)] = []

    /// A row of C4b's `turnCommit`.
    struct CommitAuthor { var companyId: String, sha: String, itemId: String?, agentId: String, turnId: String?, createdAt: Date }

    /// Final wave B4 item 29 (DB audit §6): a purge made after the snapshot. The restored copy of the resource still holds its
    /// text and bytes record, so the tombstone is carried and the content purged again before the store opens (`carryPurges`).
    struct PurgedResource { var companyId: String; var id: String; var purgedAt: Date; var purgeReport: String? }
    /// A `purgeLog` row (a ref purge): carried so the purged ref stays recorded and its message refs stay `purged`.
    struct PurgeLogRow {
        var id: String, companyId: String, canonical: String, vaultPaths: String, gitRefs: String, backupsFlagged: String, createdAt: Date
    }
    /// A `taintHold` row (Ruling 23): a company held because a turn's taint could not be recorded stays held after a restore.
    struct TaintHoldRow { var turnId: String, companyId: String, agentId: String, payload: String, createdAt: Date }
    var purgedResources: [PurgedResource] = []
    /// The live database is the one of a restore that has not finished.
    var unfinished: UnfinishedRestore?
    var purgeLogs: [PurgeLogRow] = []
    var taintHolds: [TaintHoldRow] = []
    /// Agents marked for a full review of every change (`agent.fullReview`): the stricter value (true) wins.
    var fullReviewAgents: [String] = []
    /// Plan O (post-merge Ruling O-R1, spec §18): the live owner-client state, as raw rows (nil: the live database lacks the
    /// tables). The pairing rows replace the snapshot's: a revoked or unpaired client never comes back, and a client paired after
    /// the snapshot keeps the verifier of its key-store token. Sessions (their taint), calls and setting changes are carried
    /// forward; the "what next" counter keeps the higher count.
    var ownerClients: [Row]?
    var ownerClientSessions: [Row] = []
    var ownerClientCalls: [Row] = []
    var ownerSettingChanges: [Row] = []
    var nextRequestDays: [Row] = []

    /// What the live database says, or why it could not be read.
    enum Live {
        /// There was no live database: nothing newer than the snapshot exists.
        case none
        case read(RestoreCarry)
        case unreadable(String)
    }

    /// The live database's forward-only state. Tables an older schema lacks hold nothing to carry.
    static func read(_ db: Database) throws -> RestoreCarry {
        var c = RestoreCarry()
        func has(_ table: String) throws -> Bool { try db.tableExists(table) }
        if try has("grant") {
            c.grants = try Row.fetchAll(db, sql: """
                SELECT id, revokedAt, revokedBy, usesLeft FROM "grant" WHERE revokedAt IS NOT NULL OR usesLeft IS NOT NULL
                """).map { GrantEnd(id: $0["id"], revokedAt: $0["revokedAt"], revokedBy: $0["revokedBy"], usesLeft: $0["usesLeft"]) }
        }
        if try has("grant") {
            var active: [String: Double] = [:], sprints: [String: Set<String>] = [:]
            for g in try Grant.fetchAll(db) where g.revokedAt == nil {
                if active[g.companyId] == nil { active[g.companyId] = try Store.activeNow(db: db, companyId: g.companyId) }
                if sprints[g.companyId] == nil { sprints[g.companyId] = try Store.activeSprintIds(db, companyId: g.companyId) }
                let live = GrantResolver.isLive(g, activeNow: active[g.companyId] ?? 0, sprintActive: { sprints[g.companyId]?.contains($0) ?? false })
                if !live { c.notLiveGrants.append(g.id) }
            }
        }
        c.settings = try Settings.read(db)
        c.unfinished = try Store.engineStopped(db)?.unfinishedRestore
        if try has("labTaint") {
            c.labMarks = try Row.fetchAll(db, sql: "SELECT agentId, source, markedAt FROM labTaint")
                .map { LabMark(agentId: $0["agentId"], source: $0["source"], markedAt: $0["markedAt"]) }
        }
        if try has("companyTaint") {
            c.companyMarks = try Row.fetchAll(db, sql: "SELECT companyId, source, profile, markedAt, clearedAt FROM companyTaint")
                .map { CompanyMark(companyId: $0["companyId"], source: $0["source"], profile: $0["profile"], markedAt: $0["markedAt"],
                                   clearedAt: $0["clearedAt"]) }
        }
        if try has("machineTaint") {
            c.machineMark = try Row.fetchOne(db, sql: "SELECT source, markedAt, clearedAt FROM machineTaint WHERE id = 1")
                .map { MachineMark(source: $0["source"], markedAt: $0["markedAt"], clearedAt: $0["clearedAt"]) }
        }
        if try has("taintedLabCommit") {
            c.neverCleanCommits = try Row.fetchAll(db, sql: "SELECT sha, recordedAt FROM taintedLabCommit").map { ($0["sha"], $0["recordedAt"]) }
        }
        if try has("labCommit") {
            c.taintedCommits = try Row.fetchAll(db, sql: "SELECT agentId, sha, turnId, recordedAt FROM labCommit WHERE tainted = 1")
                .map { TaintedCommit(agentId: $0["agentId"], sha: $0["sha"], turnId: $0["turnId"], recordedAt: $0["recordedAt"]) }
        }
        let agentColumns = Set(try db.columns(in: "agent").map(\.name))
        if agentColumns.isSuperset(of: ["sessionTainted", "freshSessionRequested", "taintSources"]) {
            c.taintedAgents = try Row.fetchAll(db, sql: """
                SELECT id, taintSources, freshSessionRequested FROM agent WHERE sessionTainted = 1 OR freshSessionRequested = 1
                """).map { AgentTaint(id: $0["id"], sources: $0["taintSources"], fresh: $0["freshSessionRequested"]) }
        }
        if try db.columns(in: "workItem").contains(where: { $0.name == "taintedOrigin" }) {
            c.taintedItems = try String.fetchAll(db, sql: "SELECT id FROM workItem WHERE taintedOrigin = 1")
        }
        let itemColumns = Set(try db.columns(in: "workItem").map(\.name))
        if itemColumns.isSuperset(of: ["originURL", "originTrusted"]) {
            let editor = itemColumns.contains("originEditor") ? "originEditor" : "NULL"
            c.untrustedImports = try Row.fetchAll(db, sql: """
                SELECT id, \(editor) AS originEditor FROM workItem WHERE originURL IS NOT NULL AND originTrusted = 0
                """).map { (id: $0["id"], editor: $0["originEditor"]) }
        }
        if itemColumns.contains("originHistoryMisses") {
            c.historyMisses = try Row.fetchAll(db, sql: "SELECT id, originHistoryMisses FROM workItem WHERE originHistoryMisses > 0")
                .map { (id: $0["id"], misses: $0["originHistoryMisses"]) }
        }
        if try has("taintedCommit") {
            let epoch = try db.columns(in: "taintedCommit").contains { $0.name == "restoreEpoch" } ? "restoreEpoch" : "NULL"
            c.itemCommitTaints = try Row.fetchAll(db, sql: """
                SELECT companyId, sha, itemId, agentId, turnId, source, createdAt, clearedBy, clearedAt, carriedTo,
                  \(epoch) AS restoreEpoch FROM taintedCommit
                """).map {
                    ItemCommitTaint(companyId: $0["companyId"], sha: $0["sha"], itemId: $0["itemId"], agentId: $0["agentId"],
                                    turnId: $0["turnId"], source: $0["source"], createdAt: $0["createdAt"], clearedBy: $0["clearedBy"],
                                    clearedAt: $0["clearedAt"], carriedTo: $0["carriedTo"], restoreEpoch: $0["restoreEpoch"])
                }
        }
        if try has("restoreEpoch") {
            c.restoreEpochs = try BrahmaCore.RestoreEpoch.fetchAll(db, sql: "SELECT * FROM restoreEpoch")
        }
        if try has("refCounter") {
            c.refCounters = try Row.fetchAll(db, sql: "SELECT companyId, kind, last FROM refCounter").map { ($0["companyId"], $0["kind"], $0["last"]) }
        }
        if try has("turnCommit") {
            c.commitAuthors = try Row.fetchAll(db, sql: "SELECT companyId, sha, itemId, agentId, turnId, createdAt FROM turnCommit").map {
                CommitAuthor(companyId: $0["companyId"], sha: $0["sha"], itemId: $0["itemId"], agentId: $0["agentId"], turnId: $0["turnId"],
                             createdAt: $0["createdAt"])
            }
        }
        if try has("dailyShareClosure") {
            c.dailyShareClosures = try DailyShareClosure.fetchAll(db)
        }
        // Final wave B4 item 29: purge tombstones, taint holds and full-review marks.
        if try has("resource"), try db.columns(in: "resource").contains(where: { $0.name == "purgedAt" }) {
            c.purgedResources = try Row.fetchAll(db, sql: "SELECT companyId, id, purgedAt, purgeReport FROM resource WHERE purgedAt IS NOT NULL").map {
                PurgedResource(companyId: $0["companyId"], id: $0["id"], purgedAt: $0["purgedAt"], purgeReport: $0["purgeReport"])
            }
        }
        if try has("purgeLog") {
            c.purgeLogs = try Row.fetchAll(db, sql: "SELECT id, companyId, canonical, vaultPaths, gitRefs, backupsFlagged, createdAt FROM purgeLog").map {
                PurgeLogRow(id: $0["id"], companyId: $0["companyId"], canonical: $0["canonical"], vaultPaths: $0["vaultPaths"], gitRefs: $0["gitRefs"],
                            backupsFlagged: $0["backupsFlagged"], createdAt: $0["createdAt"])
            }
        }
        if try has("taintHold") {
            c.taintHolds = try Row.fetchAll(db, sql: "SELECT turnId, companyId, agentId, payload, createdAt FROM taintHold").map {
                TaintHoldRow(turnId: $0["turnId"], companyId: $0["companyId"], agentId: $0["agentId"], payload: $0["payload"], createdAt: $0["createdAt"])
            }
        }
        if agentColumns.contains("fullReview") {
            c.fullReviewAgents = try String.fetchAll(db, sql: "SELECT id FROM agent WHERE fullReview = 1")
        }
        if try has("ownerClient") {
            c.ownerClients = try Row.fetchAll(db, sql: "SELECT * FROM ownerClient")
            c.ownerClientSessions = try Row.fetchAll(db, sql: "SELECT * FROM ownerClientSession")
            c.ownerClientCalls = try Row.fetchAll(db, sql: "SELECT * FROM ownerClientCall")
            c.ownerSettingChanges = try Row.fetchAll(db, sql: "SELECT * FROM ownerSettingChange")
            c.nextRequestDays = try Row.fetchAll(db, sql: "SELECT * FROM nextRequestDay")
        }
        return c
    }

    /// Writes into the staged (migrated) snapshot: the stop, the live database's grant ends and taint marks (or, when it could
    /// not be read, every grant revoked and every session and open item marked), and the machine-wide lab mark. Returns the
    /// notes the owner should see.
    /// Controller Ruling FW-29b follow-up (a): the files of a purge the carry redid, removed from the data home after the restore
    /// (`removePurgedFiles`): the company's vault copies (`Vault` paths: resources, snapshots, flattened copies) and its workspace
    /// mirror files (`Store.resourceMirrorDir`).
    struct PurgedFiles: Equatable {
        var companyId: String
        var workspacePath: String
        var vaultPaths: [String] = []
        var mirrorNames: [String] = []
    }

    static func apply(_ live: Live, to db: Database, snapshot: String, now: Date, gitTempRoot: URL? = nil) throws -> [String] {
        try apply(live, to: db, snapshot: snapshot, now: now, gitTempRoot: gitTempRoot, redact: nil).notes
    }

    /// `apply`, returning the files the redone purges leave to remove (`removePurgedFiles`) as well. `redact`: a redactor built from
    /// the data home's secrets (`BackupService.purgeRedactor`), so a purged name's redacted spelling is scrubbed too; nil scrubs the
    /// raw spelling only and says so.
    /// `unfinished`: the stop and the alerts say that the restore has not finished; `telling` is what turns them into a finished
    /// restore's, in its last step. Nil: they are a finished restore's at once.
    static func apply(_ live: Live, to db: Database, snapshot: String, now: Date, gitTempRoot: URL?,
                      redact: ((String) throws -> String)?, redactorSkipped: [String] = [], unfinished: UnfinishedRestore? = nil)
        throws -> (notes: [String], files: [PurgedFiles], telling: RestoreTelling) {
        var files: [PurgedFiles] = []
        var notes: [String] = []
        // What the restore rolled back of what the owner had turned off (F2), read before anything is written.
        var rolledBack: [String]
        switch live {
        case .none: rolledBack = []
        case .read(let c):
            rolledBack = Settings.rolledBack(live: c.settings, restored: try Settings.read(db))
        case .unreadable:
            rolledBack = ["the previous database could not be read, so what this restore rolled back is unknown: review every "
                + "company's agents, profiles, network and access settings, extensions, auto-merge and secrets"]
        }
        // Ruling X1-38: whatever the live database said, built-in providers keep the bindings Brahma ships.
        rolledBack += try reconcileBuiltinProviders(db)
        rolledBack = rolledBack.map(UnfinishedRestore.flat)
        if case .read(let c) = live, let before = c.unfinished {
            // What a restore that has not finished rolled back no longer shows in its database. Compared the other way round, the
            // two say what this snapshot has as the owner had it.
            let undone = Settings.rolledBack(live: try Settings.read(db), restored: c.settings).map(UnfinishedRestore.flat)
            rolledBack += before.stillRolledBack(besides: rolledBack, undone: Set(undone),
                                                 sameSnapshot: unfinished?.snapshot == before.snapshot && unfinished?.time == before.time)
        }
        // The owner's stop, whatever the snapshot or the live database said: nothing runs until `brahma resume`.
        let telling = try RestoreTelling(snapshot: snapshot, rolledBack: rolledBack, unfinished: unfinished)
        try db.execute(sql: #"INSERT OR REPLACE INTO engineStop (id, since, "by", note) VALUES (1, ?, ?, ?)"#,
                       arguments: [now, telling.first.by, telling.first.note])
        notes += rolledBack.map { "after the restore: \($0)" }
        try raiseRestoreAlert(db, text: telling.first.alert, now: now)
        notes += try cancelApprovedReleases(db, now: now)
        notes += try cancelRequestedRollbacks(db, now: now)

        switch live {
        case .none:
            break
        case .read(let c):
            try carry(c, into: db, now: now)
            try keepStricterSettings(c.settings, into: db, now: now)
            notes += try carryPurges(c.purgedResources, c.purgeLogs, into: db, now: now, redact: redact, redactorSkipped: redactorSkipped, files: &files)
        case .unreadable(let why):
            try db.execute(sql: #"UPDATE "grant" SET revokedAt = ?, revokedBy = 'restore' WHERE revokedAt IS NULL"#, arguments: [now])
            try db.execute(sql: """
                UPDATE agent SET sessionTainted = 1, freshSessionRequested = 1,
                  taintSources = CASE WHEN taintSources = '' THEN 'restore: the previous database could not be read' ELSE taintSources END
                """)
            try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE status <> 'done'")
            // Ruling X8-20: the trust list cannot be checked against the live database, so nothing imported is trusted.
            if try db.tableExists("trustedLogin") {
                try db.execute(sql: "DELETE FROM trustedLogin")
                try db.execute(sql: "UPDATE workItem SET originTrusted = 0 WHERE originTrusted = 1")
            }
            // Plan X8: no live landing state to keep, so no snapshot landing is resumed (none is active again by a restore).
            if try db.tableExists("prLanding") { try db.execute(sql: "DELETE FROM prLanding") }
            // Plan X8 Ruling 26: no owner approval of a GitHub action can be checked against the live database: none is kept.
            if try db.tableExists("prActionApproval") { try db.execute(sql: "DELETE FROM prActionApproval") }
            // Plan X8 Task 9: no live comment record to keep; a comment owed again reads the issue for its marker before posting.
            if try db.tableExists("issueComment") { try db.execute(sql: "DELETE FROM issueComment") }
            // Ruling O-R1: no pairing can be checked against the live database: every owner client is revoked (the owner pairs
            // again) and every client session counts as tainted.
            if try db.tableExists("ownerClient") {
                try db.execute(sql: "UPDATE ownerClient SET revokedAt = ? WHERE revokedAt IS NULL", arguments: [now])
                try db.execute(sql: """
                    UPDATE ownerClientSession SET tainted = 1, taintSource = COALESCE(taintSource, 'restore: the previous database could not be read')
                    """)
            }
            // Ruling X8-46: no engine login is known any more; the next read-back learns it again (`GET /user`).
            if try db.tableExists("githubLogin") { try db.execute(sql: "DELETE FROM githubLogin") }
            // Ruling X8-49 (e, f): nor any company's; every credential generation moves on, so nothing learned before counts.
            try forgetEveryGitHubLogin(db, live: nil)
            try markEveryOpenItemsCommits(db, now: now)
            try recordRestoreEpochs(db, now: now, gitTempRoot: gitTempRoot)
            notes.append("the current database could not be read (\(Store.flat(why, max: 160))): every grant was revoked and every "
                + "agent's session and open item marked as having read outside content; every commit this database can't place "
                + "(off main as the snapshot recorded it) reads as outside content until you vouch for it")
        }

        // Ruling 47: every item that carries taint after the carry (S18's mark, an untrusted import however it got there —
        // a live downgrade re-applied, a trust list narrowed, an unreadable live database) has its memory doc marked tainted
        // now, before the engine resumes: `search_memory` and `recall` show no text of it untainted until the re-ingest.
        try markTaintedItemDocs(db)

        // FW-B1 fix round 1 (2): whatever the live database said (or when it couldn't be read, and nothing was carried), every
        // ref counter is raised to the highest number its kind ever used in the restored database, rows and mentions alike
        // (`vC-ref-counter-seed`'s logic): a number the snapshot still names is never handed out again.
        if try db.tableExists("refCounter") { try Migrations.seedRefCounters(db) }

        // The machine-wide lab mark, kept with an earlier source if one stands; the owner's last clear time is kept too.
        let source = Store.flat("restored from \(snapshot): lab commits made after the snapshot are not trusted", max: 200)
        try db.execute(sql: """
            INSERT INTO machineTaint (id, source, markedAt) VALUES (1, ?, ?)
            ON CONFLICT(id) DO UPDATE SET source = COALESCE(machineTaint.source, excluded.source),
              markedAt = COALESCE(machineTaint.markedAt, excluded.markedAt)
            """, arguments: [source, now])
        return (notes, files, telling)
    }

    /// Controller Ruling FW-29b follow-up (a): removes the vault copies and mirror files of every purge the carry redid, through the
    /// live purge's own routines (`Vault.remove`, `EngineFiles.remove`: by descriptor, a missing file no error), after the data
    /// home's files were put back and before the owner can resume. A file that would not go is named for the owner.
    static func removePurgedFiles(_ files: [PurgedFiles], paths: BrahmaPaths) -> [String] {
        var problems: [String] = []
        var removed = 0
        let content = ContentVault(paths: paths)
        for f in files {
            let vault = Vault(paths: paths, companyId: f.companyId, content: content)
            for path in f.vaultPaths {
                do { try vault.remove(path); removed += 1 } catch { problems.append("\(Store.flat(path, max: 120)) (\(Store.flat("\(error)", max: 120)))") }
            }
            let workspace = URL(fileURLWithPath: f.workspacePath, isDirectory: true)
            for name in f.mirrorNames {
                do { try EngineFiles.remove(workspace: workspace, dir: Store.resourceMirrorDir, name: name); removed += 1 } catch {
                    problems.append("mirror \(Store.flat(name, max: 120)) (\(Store.flat("\(error)", max: 120)))")
                }
            }
        }
        guard removed > 0 || !problems.isEmpty else { return [] }
        // Fix round 1 (I-2): the note states what the removal did, after it ran.
        var notes: [String] = []
        if removed > 0 { notes.append("the vault copies and mirror files of the redone purges were removed (\(removed) file(s), present or already gone)") }
        if !problems.isEmpty { notes.append("after the restore, purged content could not remove its files: " + problems.joined(separator: "; ") + " — purge it again") }
        return notes
    }

    /// Ruling 47 (+ fix round 3: also the episodes and memory entries naming it, `itemId`): the item memory docs (`memoryDoc`,
    /// source `item`) of every item that `carriesTaint` in the restored database
    /// (the same predicate in SQL: `taintedOrigin`, or `originURL IS NOT NULL AND originTrusted = 0`) are marked tainted, with
    /// the reason the ingest gives such an item. Only ever marks; the next ingest writes the same.
    static func markTaintedItemDocs(_ db: Database) throws {
        let columns = Set(try db.columns(in: "workItem").map(\.name))
        guard columns.contains("taintedOrigin") else { return }
        let imported = columns.isSuperset(of: ["originURL", "originTrusted"]) ? " OR (originURL IS NOT NULL AND originTrusted = 0)" : ""
        // Fix round 3: the item doc and every doc and memory entry naming the item (its completion episodes).
        try Store.markItemMemoryTainted(db, itemIds: "SELECT id FROM workItem WHERE taintedOrigin = 1\(imported)", arguments: [])
    }

    /// Final-review m7: what a release approved in the snapshot but never started records after the restore.
    static let restoredRelease = "restored from backup; propose again"

    /// Final-review m7: a release the snapshot holds `approved` (the owner's approval, not yet started) is never carried out
    /// by the restored engine: the owner may have rolled it back, or approved something else, since. Each is `cancelled`
    /// (`"restored from backup; propose again"`, with an activity line), whatever the live database said. Returns the notes.
    static func cancelApprovedReleases(_ db: Database, now: Date) throws -> [String] {
        guard try db.tableExists("release") else { return [] }
        var notes: [String] = []
        let approved = try Release.filter(Column("status") == ReleaseStatus.approved.rawValue)
            .order(Column("companyId"), Column("number")).fetchAll(db)
        for var r in approved {
            r.status = .cancelled
            r.finishedAt = now
            r.failedReason = restoredRelease
            try r.update(db)
            try ActivityEvent(companyId: r.companyId, agentId: nil, turnId: nil, kind: .release,
                              text: "\(r.ref) (release \(r.version)) was cancelled: \(restoredRelease)", createdAt: now).insert(db)
            let name = try Company.fetchOne(db, key: r.companyId)?.name ?? r.companyId
            notes.append("\(name): \(r.ref) (release \(r.version)) was approved in the snapshot and is cancelled; propose it again")
        }
        return notes
    }

    /// Final-fix2 R1 (the m7 residual): what a rollback requested in the snapshot but never started records after the restore.
    static let restoredRollback = "restored from backup; request it again"

    /// Final-fix2 R1: a rollback the snapshot holds `requested` (the owner's request, not yet started) is never carried out by
    /// the restored engine, exactly like an approved release that never started (`cancelApprovedReleases`): since the
    /// snapshot the rollback may have run and later releases gone live, so running it again could take down what is live now.
    /// Each is cleared (`rollbackStatus` and `rollbackRequestedAt` nil; the release keeps its status, so the owner can request
    /// it again), with an activity line, whatever the live database said. A `running` rollback is not touched: engine start
    /// records it `interrupted` and never runs it again. Returns the notes.
    static func cancelRequestedRollbacks(_ db: Database, now: Date) throws -> [String] {
        guard try db.tableExists("release") else { return [] }
        var notes: [String] = []
        let requested = try Release.filter(Column("rollbackStatus") == RollbackStatus.requested.rawValue)
            .order(Column("companyId"), Column("number")).fetchAll(db)
        for var r in requested {
            r.rollbackStatus = nil
            r.rollbackRequestedAt = nil
            try r.update(db)
            try ActivityEvent(companyId: r.companyId, agentId: nil, turnId: nil, kind: .release,
                              text: "the rollback of \(r.ref) (release \(r.version)) was cancelled: \(restoredRollback)", createdAt: now).insert(db)
            let name = try Company.fetchOne(db, key: r.companyId)?.name ?? r.companyId
            notes.append("\(name): the rollback of \(r.ref) (release \(r.version)) was requested in the snapshot and is cancelled; "
                + "request it again")
        }
        return notes
    }

    /// The restore's owner alert in every company of the restored database (an engine alert in the Inbox and an activity line):
    /// it is stopped, and what it rolled back.
    static let restoreAlertReason = "restore"

    static func raiseRestoreAlert(_ db: Database, snapshot: String, summary: String, now: Date) throws {
        try raiseRestoreAlert(db, text: RestoreTelling.finished(snapshot: snapshot, summary: summary).alert, now: now)
    }

    static func raiseRestoreAlert(_ db: Database, text: String, now: Date) throws {
        for company in try Company.fetchAll(db) {
            try ActivityEvent(companyId: company.id, agentId: nil, turnId: nil, kind: .error, text: Store.flat(text, max: 4000),
                              createdAt: now).insert(db)
            // An earlier restore's alert still open in the snapshot says this one instead.
            _ = try Ask.filter(Column("companyId") == company.id && Column("kind") == AskKind.engineAlert
                               && Column("status") == AskStatus.pendingOwner.rawValue
                               && Column("subjectId") == Store.engineAlertKey(restoreAlertReason))
                .updateAll(db, Column("title").set(to: Store.flat(text, max: Store.maxAskTitle)),
                           Column("summary").set(to: Store.stripControls(text, keepNewlines: true)), Column("updatedAt").set(to: now))
            try Store.fileEngineAlert(db, company: company, reason: restoreAlertReason, text: text, now: now)
        }
    }

    /// Ruling X1-38: a restore may only narrow host bindings, so the built-in providers are reconciled to `Provider.builtins`
    /// — a snapshot that rebound one (base URL, host, key name, adapter, LAN, or held it as an added row) takes the shipped
    /// values back — and a row marked built-in that Brahma does not ship is removed with the routes and caps naming it. A
    /// built-in absent from the snapshot is not added. Returns one line per change. Nothing without a `provider` table.
    static func reconcileBuiltinProviders(_ db: Database) throws -> [String] {
        guard try db.tableExists("provider") else { return [] }
        let shipped = Dictionary(uniqueKeysWithValues: Provider.builtins.map { ($0.id, $0) })
        var lines: [String] = []
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, adapter, baseURL, host, keySecret, lan, builtin FROM provider WHERE builtin = 1 OR id IN (\(
                shipped.keys.map { _ in "?" }.joined(separator: ", "))) ORDER BY id
            """, arguments: StatementArguments(shipped.keys.sorted()))
        for row in rows {
            let id: String = row["id"]
            let had = Settings.ProviderEndpoint(baseURL: row["baseURL"], host: row["host"], keySecret: row["keySecret"],
                                                adapter: row["adapter"], lan: row["lan"])
            guard let b = shipped[id] else {
                try db.execute(sql: "DELETE FROM modelRoute WHERE provider = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM providerCap WHERE provider = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM provider WHERE id = ?", arguments: [id])
                lines.append("provider \(id), marked built-in in the snapshot but not one Brahma ships, removed with the routes and caps naming it")
                continue
            }
            let want = Settings.ProviderEndpoint(baseURL: b.baseURL.absoluteString, host: b.host, keySecret: b.keySecret,
                                                 adapter: b.adapter, lan: false)
            let builtin: Bool = row["builtin"]
            guard had != want || !builtin else { continue }
            try db.execute(sql: "UPDATE provider SET baseURL = ?, host = ?, keySecret = ?, adapter = ?, lan = 0, builtin = 1 WHERE id = ?",
                           arguments: [want.baseURL, want.host, want.keySecret, want.adapter, id])
            lines.append("built-in provider \(id) kept at \(want.shown) (the snapshot had \(had.shown)\(builtin ? "" : " as an added provider"))")
        }
        return lines
    }

    /// S35: every security-relevant company setting (`CompanySecurity.fields`) and the owner-wide auto-merge and provider-policy
    /// (`subscriptionAllowed`) switches keep the stricter of the live and the restored value; owner-added providers follow the
    /// live set (`Settings.providerChanges`, Ruling 35). Rows (agents, extensions, presets, secrets) are reported only.
    ///
    /// Where auto-merge is kept off (owner-wide, or a company's), the snapshot's auto-approvals that have not landed are taken
    /// back exactly as switching it off live does (`Store.revokeAutoApprovals`), so none lands on a switch the owner turned off.
    ///
    /// Ruling X8-20: the trust list (`trustedLogin`) is kept at the intersection with the live database: a login the owner removed
    /// after the snapshot is deleted from the staged snapshot, and every item imported under it (`originAuthor`, same company)
    /// reads untrusted again. An issue link keeps the stricter of the two (`Settings.stricterIssueLink`). Implementer rule: any
    /// later trust or allowlist table follows the same rule — a restore can only ever narrow trust, never widen it.
    static func keepStricterSettings(_ live: Settings, into db: Database, now: Date) throws {
        try keepNarrowerTrust(live, into: db)
        var revokeScopes: [String] = []
        for restored in try Company.fetchAll(db) {
            guard let current = live.companies[restored.id] else { continue }
            let (merged, lines) = CompanySecurity.stricter(live: current, restored: restored)
            if !lines.isEmpty { try merged.update(db) }
            if restored.autoMergeSmall, !merged.autoMergeSmall { revokeScopes.append(restored.id) }
        }
        var keptOffOwnerWide = false
        if live.ownerAutoMerge == false, try db.tableExists("ownerSettings") {
            try Store.ensureOwnerSettings(db)
            keptOffOwnerWide = try Store.ownerAutoMerge(db: db)   // the snapshot had it on
            try db.execute(sql: "UPDATE ownerSettings SET autoMerge = 0 WHERE id = 1")
        }
        // Plan O: an opt-in that is off live stays off.
        if try db.tableExists("ownerSettings") {
            let columns = Set(try db.columns(in: "ownerSettings").map(\.name))
            for column in Settings.ownerOptInColumns where columns.contains(column) && live.ownerOptIns[column] == false {
                try Store.ensureOwnerSettings(db)
                try db.execute(sql: "UPDATE ownerSettings SET \(column) = 0 WHERE id = 1")
            }
        }
        // Plan X1 (Ruling 7b): subscription turns the owner switched off stay off.
        if live.ownerSubscriptionAllowed == false, try db.tableExists("ownerSettings") {
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET subscriptionAllowed = 0 WHERE id = 1")
        }
        // X1-46 (T17 fix round 1): a snapshot taken while an engine ran recorded that engine's gateway; no engine runs during a
        // restore (it holds the lock), so the record is cleared and the doctor never reports a gateway that is not there.
        if try db.tableExists("ownerSettings"), try db.columns(in: "ownerSettings").contains(where: { $0.name == "gatewayPort" }) {
            try db.execute(sql: "UPDATE ownerSettings SET gatewayPort = NULL, gatewayProblem = NULL WHERE id = 1")
        }
        // Plan X1 (Ruling 35): owner-added providers follow the live set (built-ins are untouched).
        for change in Settings.providerChanges(live: live, restored: try Settings.read(db)) {
            switch change {
            case .removed(let id):
                try db.execute(sql: "DELETE FROM modelRoute WHERE provider = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM providerCap WHERE provider = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM provider WHERE id = ? AND builtin = 0", arguments: [id])
            case .changed(let id, let endpoint, _):
                try db.execute(sql: "UPDATE provider SET baseURL = ?, host = ?, keySecret = ?, adapter = ?, lan = ? WHERE id = ? AND builtin = 0",
                               arguments: [endpoint.baseURL, endpoint.host, endpoint.keySecret, endpoint.adapter, endpoint.lan, id])
            }
        }
        // S36: the narrower auto-merge folder list.
        if try db.tableExists("ownerSettings") {
            let restored = try Settings.read(db).ownerAutoMergePaths
            let paths = Settings.narrowerAutoMergePaths(live: live.ownerAutoMergePaths, restored: restored)
            if paths != restored {
                try Store.ensureOwnerSettings(db)
                let json = paths.map { String(decoding: (try? JSONEncoder().encode($0)) ?? Data("[]".utf8), as: UTF8.self) }
                try db.execute(sql: "UPDATE ownerSettings SET autoMergePaths = ? WHERE id = 1", arguments: [json])
            }
        }
        func revoke(_ companyId: String?) throws {
            try Store.revokeAutoApprovals(db: db, companyId: companyId, now: now) { item, text in
                var event = WorkItemEvent(id: nil, companyId: item.companyId, itemId: item.id, actorId: "system", kind: .edited,
                                          text: text + " (kept off by a restore)", createdAt: now,
                                          createdActive: try Store.activeNow(db: db, companyId: item.companyId))
                try event.insert(db)
            }
        }
        if keptOffOwnerWide { try revoke(nil) } else { for id in revokeScopes { try revoke(id) } }
    }

    /// Ruling X8-20: deletes every trusted login the live database no longer lists (and marks that login's imported items
    /// untrusted), and keeps each issue link at the stricter of the live and the restored one.
    static func keepNarrowerTrust(_ live: Settings, into db: Database) throws {
        try keepLivePRLandings(live, into: db)
        try keepNarrowerPRActionApprovals(live, into: db)
        try keepLiveIssueComments(live, into: db)
        // Ruling X8-46: the engine's GitHub login per repository is the live database's (never one only the snapshot knew).
        if try db.tableExists("githubLogin") { try db.execute(sql: "DELETE FROM githubLogin") }
        // Ruling X8-49 (e, f): per company, the live database's logins (never one only the snapshot knew), for companies the
        // restored database has; every generation moves past both databases' (a learning call out during the restore is void).
        try forgetEveryGitHubLogin(db, live: live)
        if try db.tableExists("githubCompanyLogin") {
            for (key, row) in live.githubLogins.sorted(by: { $0.key < $1.key }) {
                let (companyId, repo) = Settings.split(key)
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM company WHERE id = ?)", arguments: [companyId]) == true else { continue }
                try db.execute(sql: "INSERT INTO githubCompanyLogin (companyId, repo, login, learnedAt) VALUES (?, ?, ?, ?)",
                               arguments: [companyId, repo, row.login, row.learnedAt])
            }
        }
        if try db.tableExists("trustedLogin") {
            // Ruling 25: logins compare case-insensitively (keys are in `TrustList.normalize` form; rows and authors are
            // matched in that form, whatever case they were stored in).
            for key in Set(try Settings.readTrustedLogins(db)).subtracting(live.trustedLogins).sorted() {
                let (companyId, login) = Settings.split(key)
                for row in try Store.trustedLoginRows(db, companyId: companyId, login: login) { try row.delete(db) }
                let authors = try String.fetchAll(db, sql: """
                    SELECT DISTINCT originAuthor FROM workItem WHERE companyId = ? AND originTrusted = 1 AND originAuthor IS NOT NULL
                    """, arguments: [companyId]).filter { TrustList.normalize($0) == login }
                for author in authors {
                    try db.execute(sql: "UPDATE workItem SET originTrusted = 0 WHERE companyId = ? AND originAuthor = ? AND originTrusted = 1",
                                   arguments: [companyId, author])
                }
            }
        }
        if try db.tableExists("issueLink") {
            for (key, restored) in try Settings.readIssueLinks(db) {
                let kept = Settings.stricterIssueLink(live: live.issueLinks[key], restored: restored)
                guard kept != restored else { continue }
                let (companyId, provider) = Settings.split(key)
                if let kept {
                    // The cursor belonged to the snapshot's target and filter: the next poll starts over (items dedupe by origin).
                    try db.execute(sql: "UPDATE issueLink SET target = ?, label = ?, cursor = NULL, lastPolled = NULL WHERE companyId = ? AND provider = ?",
                                   arguments: [kept.target, kept.label, companyId, provider])
                } else {
                    try db.execute(sql: "DELETE FROM issueLink WHERE companyId = ? AND provider = ?", arguments: [companyId, provider])
                }
            }
        }
    }

    /// Plan X8 (Ruling 22's rule for `prLanding`): live state wins, snapshot-only rows are dropped. A landing the owner
    /// abandoned (or GitHub closed) after the snapshot stays so; one the snapshot alone has is not resumed; a landing that
    /// started after the snapshot is kept when the snapshot has its item, so the engine keeps watching the PR it opened.
    static func keepLivePRLandings(_ live: Settings, into db: Database) throws {
        guard try db.tableExists("prLanding") else { return }
        for restored in try PRLanding.fetchAll(db) {
            if let current = live.prLandings[restored.itemId] {
                if current != restored { try current.save(db) }
            } else {
                try restored.delete(db)
            }
        }
        for (itemId, current) in live.prLandings.sorted(by: { $0.key < $1.key }) where try PRLanding.fetchOne(db, key: itemId) == nil {
            let itemHere = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM workItem WHERE id = ? AND companyId = ?)",
                                             arguments: [itemId, current.companyId]) == true
            if itemHere { try current.insert(db) }
        }
    }

    /// Plan X8 Task 9 (Ruling 36, `issueComment`): live wins, snapshot-only records are dropped; a record made after the snapshot
    /// is kept when the snapshot has its item. A comment owed again (its record gone) is made with the same request id and reads
    /// the issue for its marker before any POST, so a restore never posts a comment twice.
    /// Ruling X8-49 (e, f): empties `githubCompanyLogin` and sets every company's credential generation past the restored
    /// database's and the live one's (`live` nil: the live database could not be read), so a login being learned while the
    /// restore ran is never recorded.
    static func forgetEveryGitHubLogin(_ db: Database, live: Settings?) throws {
        guard try db.tableExists("githubCompanyLogin"), try db.tableExists("githubCredentialGeneration") else { return }
        try db.execute(sql: "DELETE FROM githubCompanyLogin")
        var restored: [String: Int] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT companyId, generation FROM githubCredentialGeneration") {
            restored[row["companyId"] as String] = row["generation"] as Int
        }
        for companyId in try String.fetchAll(db, sql: "SELECT id FROM company ORDER BY id") {
            let next = max(restored[companyId] ?? 0, live?.githubGenerations[companyId] ?? 0) + 1
            try db.execute(sql: """
                INSERT INTO githubCredentialGeneration (companyId, generation) VALUES (?, ?)
                ON CONFLICT(companyId) DO UPDATE SET generation = excluded.generation
                """, arguments: [companyId, next])
        }
    }

    static func keepLiveIssueComments(_ live: Settings, into db: Database) throws {
        guard try db.tableExists("issueComment") else { return }
        for restored in try IssueComment.fetchAll(db) {
            if let current = live.issueComments[restored.requestId] {
                if current != restored { try current.update(db) }
            } else {
                _ = try restored.delete(db)
            }
        }
        for (requestId, current) in live.issueComments.sorted(by: { $0.key < $1.key }) where try IssueComment.fetchOne(db, key: requestId) == nil {
            let itemHere = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM workItem WHERE id = ? AND companyId = ?)",
                                             arguments: [current.itemId, current.companyId]) == true
            if itemHere { try current.insert(db) }
        }
    }

    /// Plan X8 Ruling 26 (`prActionApproval`): live wins and snapshot-only rows are dropped, and an approval is never widened —
    /// a row stays approved only if both databases have it approved, and it is used up if either used it. A card filed after
    /// the snapshot is not carried (its ask is not in the snapshot either): the engine asks again.
    static func keepNarrowerPRActionApprovals(_ live: Settings, into db: Database) throws {
        guard try db.tableExists("prActionApproval") else { return }
        for restored in try PRActionApproval.fetchAll(db) {
            guard let current = live.prActionApprovals[restored.askId] else {
                _ = try restored.delete(db)
                continue
            }
            var kept = current
            kept.approvedAt = restored.approvedAt == nil ? nil : current.approvedAt
            kept.consumedAt = current.consumedAt ?? restored.consumedAt
            if kept != restored { try kept.save(db) }
        }
    }

    private static func carry(_ c: RestoreCarry, into db: Database, now: Date) throws {
        // Revocations first (their own time and author), then every other grant the live database no longer counts (F1).
        for g in c.grants {
            if let revokedAt = g.revokedAt {
                try db.execute(sql: #"UPDATE "grant" SET revokedAt = ?, revokedBy = ? WHERE id = ? AND revokedAt IS NULL"#,
                               arguments: [revokedAt, g.revokedBy ?? "restore", g.id])
            }
            if let uses = g.usesLeft {
                try db.execute(sql: #"UPDATE "grant" SET usesLeft = ? WHERE id = ? AND (usesLeft IS NULL OR usesLeft > ?)"#,
                               arguments: [uses, g.id, uses])
            }
        }
        for id in c.notLiveGrants {
            try db.execute(sql: #"UPDATE "grant" SET revokedAt = ?, revokedBy = 'restore' WHERE id = ? AND revokedAt IS NULL"#,
                           arguments: [now, id])
        }
        for m in c.labMarks {
            try db.execute(sql: """
                INSERT OR IGNORE INTO labTaint (agentId, source, markedAt) SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM agent WHERE id = ?)
                """, arguments: [m.agentId, m.source, m.markedAt, m.agentId])
        }
        for m in c.companyMarks where try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM company WHERE id = ?", arguments: [m.companyId]) ?? 0 > 0 {
            // A mark either database holds stands; a Full mark wins; the later clear is kept (it is the stricter one, S33).
            try db.execute(sql: """
                INSERT INTO companyTaint (companyId, source, profile, markedAt, clearedAt) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(companyId) DO UPDATE SET
                  source = COALESCE(companyTaint.source, excluded.source),
                  markedAt = COALESCE(companyTaint.markedAt, excluded.markedAt),
                  profile = CASE WHEN excluded.profile = 'full' OR companyTaint.profile IS NULL THEN COALESCE(excluded.profile, companyTaint.profile)
                                 ELSE companyTaint.profile END,
                  clearedAt = CASE WHEN companyTaint.clearedAt IS NULL OR excluded.clearedAt > companyTaint.clearedAt
                                   THEN COALESCE(excluded.clearedAt, companyTaint.clearedAt) ELSE companyTaint.clearedAt END
                """, arguments: [m.companyId, m.source, m.profile, m.markedAt, m.clearedAt])
        }
        if let m = c.machineMark {
            try db.execute(sql: """
                INSERT INTO machineTaint (id, source, markedAt, clearedAt) VALUES (1, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET source = COALESCE(machineTaint.source, excluded.source),
                  markedAt = COALESCE(machineTaint.markedAt, excluded.markedAt),
                  clearedAt = CASE WHEN machineTaint.clearedAt IS NULL OR excluded.clearedAt > machineTaint.clearedAt
                                   THEN COALESCE(excluded.clearedAt, machineTaint.clearedAt) ELSE machineTaint.clearedAt END
                """, arguments: [m.source, m.markedAt, m.clearedAt])
        }
        for commit in c.neverCleanCommits {
            try db.execute(sql: "INSERT OR IGNORE INTO taintedLabCommit (sha, recordedAt) VALUES (?, ?)", arguments: [commit.sha, commit.recordedAt])
        }
        for t in c.taintedCommits {
            try db.execute(sql: """
                INSERT INTO labCommit (agentId, sha, turnId, tainted, recordedAt) SELECT ?, ?, ?, 1, ?
                WHERE EXISTS (SELECT 1 FROM agent WHERE id = ?)
                ON CONFLICT(agentId, sha) DO UPDATE SET tainted = 1
                """, arguments: [t.agentId, t.sha, t.turnId, t.recordedAt, t.agentId])
            // A commit tainted in one lab is never clean in another either (it may have been copied there).
            try db.execute(sql: "INSERT OR IGNORE INTO taintedLabCommit (sha, recordedAt) VALUES (?, ?)", arguments: [t.sha, t.recordedAt])
        }
        for a in c.taintedAgents {
            try db.execute(sql: """
                UPDATE agent SET sessionTainted = 1, freshSessionRequested = freshSessionRequested OR ?,
                  taintSources = CASE WHEN taintSources = '' THEN ? ELSE taintSources END
                WHERE id = ?
                """, arguments: [a.fresh, a.sources.isEmpty ? "restore: tainted before the restore" : a.sources, a.id])
        }
        for id in c.taintedItems {
            try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", arguments: [id])
        }
        // Ruling 46: every live downgrade is re-applied (the live editor kept when it names one); never the reverse.
        for u in c.untrustedImports {
            try db.execute(sql: "UPDATE workItem SET originTrusted = 0, originEditor = COALESCE(?, originEditor) WHERE id = ?",
                           arguments: [u.editor, u.id])
        }
        // Ruling 45: the unreadable-history count keeps the higher value.
        for m in c.historyMisses {
            try db.execute(sql: "UPDATE workItem SET originHistoryMisses = MAX(originHistoryMisses, ?) WHERE id = ?", arguments: [m.misses, m.id])
        }
        try carryRestoreEpochs(c.restoreEpochs, into: db)
        try carryItemCommitTaints(c.itemCommitTaints, into: db)
        try carryCommitAuthors(c.commitAuthors, into: db)
        try carryRefCounters(c.refCounters, into: db)
        try carryTaintHolds(c.taintHolds, into: db)
        try carryFullReview(c.fullReviewAgents, into: db)
        try carryDailyShareClosures(c.dailyShareClosures, into: db)
        try carryOwnerClients(c, into: db)
    }

    /// Ruling O-R1 (spec §18): Plan O's tables after a restore. `ownerClient` and `ownerClientSession` are the live rows (the
    /// pairing state is never rolled back: revoked stays revoked, unpaired stays gone, a newer pairing keeps its verifier);
    /// `ownerClientCall` and `ownerSettingChange` gain every live row (logs only grow); `nextRequestDay` keeps the higher count.
    /// `clientConfigReview` stays the snapshot's: an older acknowledgement only makes `doctor` warn again.
    static func carryOwnerClients(_ c: RestoreCarry, into db: Database) throws {
        guard let clients = c.ownerClients, try db.tableExists("ownerClient") else { return }
        func insert(_ row: Row, into table: String, verb: String) throws {
            let columns = Set(try db.columns(in: table).map(\.name))
            let names = row.columnNames.filter(columns.contains)
            let sql = "\(verb) INTO \(table) (\(names.map { "\"\($0)\"" }.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))"
            try db.execute(sql: sql, arguments: StatementArguments(names.map { row[$0] as DatabaseValue }))
        }
        func companyHere(_ row: Row) throws -> Bool {
            guard let id = row["companyId"] as String? else { return true }
            return try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM company WHERE id = ?)", arguments: [id]) == true
        }
        try db.execute(sql: "DELETE FROM ownerClientSession")
        try db.execute(sql: "DELETE FROM ownerClient")
        for row in clients { try insert(row, into: "ownerClient", verb: "INSERT") }
        for row in c.ownerClientSessions { try insert(row, into: "ownerClientSession", verb: "INSERT OR IGNORE") }
        for row in c.ownerClientCalls { try insert(row, into: "ownerClientCall", verb: "INSERT OR IGNORE") }
        for row in c.ownerSettingChanges where try companyHere(row) { try insert(row, into: "ownerSettingChange", verb: "INSERT OR IGNORE") }
        for row in c.nextRequestDays where try companyHere(row) {
            try db.execute(sql: """
                INSERT INTO nextRequestDay (companyId, day, count) VALUES (?, ?, ?)
                ON CONFLICT(companyId, day) DO UPDATE SET count = MAX(count, excluded.count)
                """, arguments: [row["companyId"] as String, row["day"] as String, row["count"] as Int])
        }
    }

    /// Final wave B4 item 29 (Ruling 23): every hold the live database records is recorded in the restored one too (a hold the
    /// snapshot has stays: the stricter state wins). The restored engine comes back stopped and re-reads the rows when it resumes;
    /// the per-company alert is the restore's own alert here (`raiseRestoreAlert`), not a second one.
    static func carryTaintHolds(_ rows: [TaintHoldRow], into db: Database) throws {
        guard !rows.isEmpty, try db.tableExists("taintHold") else { return }
        for h in rows {
            try db.execute(sql: """
                INSERT OR IGNORE INTO taintHold (turnId, companyId, agentId, payload, createdAt) SELECT ?, ?, ?, ?, ?
                WHERE EXISTS (SELECT 1 FROM company WHERE id = ?)
                """, arguments: [h.turnId, h.companyId, h.agentId, h.payload, h.createdAt, h.companyId])
        }
    }

    /// Final wave B4 item 29: an agent marked for a full review of every change in the live database is marked in the restored
    /// one too (a mark the snapshot has stays).
    static func carryFullReview(_ agentIds: [String], into db: Database) throws {
        guard !agentIds.isEmpty, try db.columns(in: "agent").contains(where: { $0.name == "fullReview" }) else { return }
        for id in agentIds { try db.execute(sql: "UPDATE agent SET fullReview = 1 WHERE id = ?", arguments: [id]) }
    }

    /// Final wave B4 item 29 (DB audit §6, "restoring a pre-purge snapshot resurrects purged text"), controller Ruling FW-29b: what
    /// the live database purged after the snapshot is purged again in the restored database before it opens, by the REAL purge
    /// routines (`Store.rePurgeResource`, `Store.rePurgeRef`: row tombstones, shown names scrubbed from the snapshot's own values,
    /// folder recounts, doc tombstones, snapshot and cache `purgedAt`, vouches withdrawn), under `secure_delete`, the memory indexes
    /// optimized once. Every `purgeLog` row is carried with its message refs set `purged`; one whose purge cannot be run again is
    /// named in the owner's note and never counted. The vault bytes and mirror files are the live data home's (a restore with files
    /// is noted for the owner). Returns the owner's notes.
    static func carryPurges(_ resources: [PurgedResource], _ logs: [PurgeLogRow], into db: Database, now: Date,
                            redact: ((String) throws -> String)?, redactorSkipped: [String] = [], files: inout [PurgedFiles]) throws -> [String] {
        guard !resources.isEmpty || !logs.isEmpty else { return [] }
        try db.execute(sql: "PRAGMA secure_delete = ON")
        var rePurged = 0, redone = 0
        var failed: [String] = []
        var workspaces: [String: String] = [:]
        func filesOf(_ companyId: String) throws -> Int? {
            if workspaces[companyId] == nil {
                guard let path = try String.fetchOne(db, sql: "SELECT workspacePath FROM company WHERE id = ?", arguments: [companyId]) else { return nil }
                workspaces[companyId] = path
                files.append(PurgedFiles(companyId: companyId, workspacePath: path))
            }
            return files.firstIndex { $0.companyId == companyId }
        }
        let scrub: (String) throws -> String = redact ?? { $0 }
        if try db.tableExists("resource"), try db.columns(in: "resource").contains(where: { $0.name == "purgedAt" }) {
            for r in resources {
                guard let row = try Resource.fetchOne(db, sql: "SELECT * FROM resource WHERE companyId = ? AND id = ?", arguments: [r.companyId, r.id]),
                      row.purgedAt == nil else { continue }
                // The bytes the restored row names, read before the row is blanked (follow-up (a)).
                if let i = try filesOf(r.companyId) {
                    if let path = row.vaultPath { files[i].vaultPaths.append(path) }
                    if row.mirrorPath != nil, let ext = row.ext { files[i].mirrorNames.append("\(row.ref).\(ext)") }
                }
                try Store.rePurgeResource(db: db, row, purgedAt: r.purgedAt, reportText: r.purgeReport, now: now, redact: scrub)
                rePurged += 1
            }
        }
        if try db.tableExists("purgeLog") {
            for l in logs {
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM company WHERE id = ?)", arguments: [l.companyId]) == true else { continue }
                try db.execute(sql: """
                    INSERT OR IGNORE INTO purgeLog (id, companyId, canonical, vaultPaths, gitRefs, backupsFlagged, createdAt) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [l.id, l.companyId, l.canonical, l.vaultPaths, l.gitRefs, l.backupsFlagged, l.createdAt])
                if try db.tableExists("messageRef") {
                    try db.execute(sql: "UPDATE messageRef SET state = 'purged' WHERE companyId = ? AND canonical = ?", arguments: [l.companyId, l.canonical])
                }
                switch try Store.rePurgeRef(db: db, companyId: l.companyId, canonical: l.canonical, now: now, redact: scrub) {
                case .redone(let vaultPaths):
                    redone += 1
                    // The files the live purge removed (its log), and the ones the restored rows name (follow-up (a)).
                    let logged = (try? JSONDecoder().decode([String].self, from: Data(l.vaultPaths.utf8))) ?? []
                    if let i = try filesOf(l.companyId) { for p in Set(logged + vaultPaths).sorted() where !files[i].vaultPaths.contains(p) { files[i].vaultPaths.append(p) } }
                case .cannot(let why): failed.append("\(Store.flat(l.canonical, max: 120)) (\(why))")
                }
            }
        }
        if (rePurged > 0 || redone > 0), try db.tableExists("memoryFts") { try Store.optimizeMemoryFts(db: db) }
        var notes: [String] = []
        if rePurged > 0 || redone > 0 {
            // (What became of their files is said by `removePurgedFiles`, after it ran: fix round 1, I-2.)
            notes.append("\(rePurged) resource(s) and \(redone) ref purge(s) made after the snapshot were purged again in the restored database")
        }
        if !failed.isEmpty {
            notes.append("\(failed.count) purge(s) made after the snapshot could not be run again in the restored database and are NOT purged there: "
                + failed.joined(separator: "; ") + " — purge them again")
        }
        if redact == nil, rePurged > 0 || redone > 0 {
            notes.append("no secrets vault was at hand for the restore, so purged names were scrubbed in their raw spelling only: a redacted spelling "
                + "of a purged name may remain in engine-built lines (restore from the CLI or the app to scrub it)")
        }
        // Fix round 1 (I-4): the secrets the restore's redactor could not load are named — a spelling redacted with them is not scrubbed.
        if !redactorSkipped.isEmpty, rePurged > 0 || redone > 0 {
            notes.append("the restore's redactor could not load \(redactorSkipped.count) secret(s): " + redactorSkipped.joined(separator: ", ")
                + " — a purged name's spelling redacted with them was not scrubbed (load the secrets and purge again)")
        }
        return notes
    }

    /// Final wave B1 item 26: each live counter comes back as the greater of the live and the restored value (a counter only
    /// moves forward; a restore never lowers one), for a company the snapshot has.
    static func carryRefCounters(_ rows: [(companyId: String, kind: String, last: Int)], into db: Database) throws {
        guard !rows.isEmpty, try db.tableExists("refCounter") else { return }
        for r in rows {
            try db.execute(sql: """
                INSERT INTO refCounter (companyId, kind, last) SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM company WHERE id = ?)
                ON CONFLICT(companyId, kind) DO UPDATE SET last = MAX(last, excluded.last)
                """, arguments: [r.companyId, r.kind, r.last, r.companyId])
        }
    }

    /// Plan X1 Task 15 (Ruling 77): the stricter closure wins — a live closure comes back unless the snapshot holds one for the
    /// same company that reopens later (when its company is in the snapshot).
    static func carryDailyShareClosures(_ rows: [DailyShareClosure], into db: Database) throws {
        guard !rows.isEmpty, try db.tableExists("dailyShareClosure") else { return }
        for r in rows {
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM company WHERE id = ?", arguments: [r.companyId]) ?? 0 > 0 else { continue }
            if let held = try DailyShareClosure.fetchOne(db, key: r.companyId), held.reopensAt >= r.reopensAt { continue }
            try r.save(db)
        }
    }

    /// C4b fix round 1 (I-1): the live database's commit-author rows come back (when their company is in the snapshot). The
    /// first record of a sha wins, as at recording: a row the snapshot already has stays as it is there (`INSERT OR IGNORE`).
    /// A row naming an agent the snapshot lacks is kept too: it attributes to nobody visible, but still holds the sha against
    /// a later turn.
    static func carryCommitAuthors(_ rows: [CommitAuthor], into db: Database) throws {
        guard !rows.isEmpty, try db.tableExists("turnCommit") else { return }
        for r in rows {
            try db.execute(sql: """
                INSERT OR IGNORE INTO turnCommit (companyId, sha, itemId, agentId, turnId, createdAt)
                SELECT ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM company WHERE id = ?)
                """, arguments: [r.companyId, r.sha, r.itemId, r.agentId, r.turnId, r.createdAt, r.companyId])
        }
    }

    /// P2 R5-1: the live database's restore epochs come back like its tainted commits (`carryItemCommitTaints`): one only it
    /// has is inserted as it is there (when its company is in the snapshot); one uncleared in either database stays uncleared.
    /// A clearing carried in has no `taintOrder` sequence here, so it counts as uncleared at every publish (fail closed).
    static func carryRestoreEpochs(_ epochs: [BrahmaCore.RestoreEpoch], into db: Database) throws {
        guard !epochs.isEmpty, try db.tableExists("restoreEpoch") else { return }
        for e in epochs {
            try db.execute(sql: """
                INSERT INTO restoreEpoch (id, companyId, mainCommit, listed, source, createdAt, clearedBy, clearedAt)
                SELECT ?, ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM company WHERE id = ?)
                ON CONFLICT(id) DO UPDATE SET
                  clearedBy = CASE WHEN excluded.clearedBy IS NULL THEN NULL ELSE restoreEpoch.clearedBy END,
                  clearedAt = CASE WHEN excluded.clearedBy IS NULL THEN NULL ELSE restoreEpoch.clearedAt END
                """, arguments: [e.id, e.companyId, e.mainCommit, e.listed, e.source, e.createdAt, e.clearedBy, e.clearedAt, e.companyId])
        }
    }

    /// P2 R4-4: the live database's tainted commits come back, so a restore never loses one (git is not rolled back). A row
    /// only the live database has is inserted as it is there (when its company is in the snapshot); a row uncleared in either
    /// database stays uncleared (an uncleared live row undoes the snapshot's clearing of it); everything else of a row the
    /// snapshot has stays as the snapshot has it. Ruling 19's sequences are not carried: the two databases' sequences are not
    /// comparable, so a clearing carried in has none in the restored database and counts as uncleared at every publish
    /// (fail closed). A merged row keeps a restore epoch only when both rows carry one (P2 breaker B-4): a row a turn (or a
    /// marker, or a rebase carry) wrote in either database is never epoch-only, so the owner's restore vouch
    /// (`vouchRestoredCommits`, which clears only epoch rows) can't clear it.
    static func carryItemCommitTaints(_ rows: [ItemCommitTaint], into db: Database) throws {
        guard !rows.isEmpty, try db.tableExists("taintedCommit") else { return }
        for r in rows {
            try db.execute(sql: """
                INSERT INTO taintedCommit (companyId, sha, itemId, agentId, turnId, source, createdAt, clearedBy, clearedAt, carriedTo,
                  restoreEpoch)
                SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM company WHERE id = ?)
                ON CONFLICT(companyId, sha) DO UPDATE SET
                  clearedBy = CASE WHEN excluded.clearedBy IS NULL THEN NULL ELSE taintedCommit.clearedBy END,
                  clearedAt = CASE WHEN excluded.clearedBy IS NULL THEN NULL ELSE taintedCommit.clearedAt END,
                  restoreEpoch = CASE WHEN taintedCommit.restoreEpoch IS NULL OR excluded.restoreEpoch IS NULL THEN NULL
                                      ELSE taintedCommit.restoreEpoch END
                """, arguments: [r.companyId, r.sha, r.itemId, r.agentId, r.turnId, r.source, r.createdAt, r.clearedBy, r.clearedAt,
                                 r.carriedTo, r.restoreEpoch, r.companyId])
        }
    }

    /// The source of the fail-closed markers when the live database's tainted commits can't be carried (P2 R4-4).
    static let unreadableCommitTaintSource = "restore: the previous database could not be read"

    /// P2 R4-4, when the live database can't be read: its tainted commits are unknown, so every open item of the restored
    /// database gets an `unrecorded-…` marker, as a turn-end record that failed does: none of the item's commits is provably
    /// clean, so its diff, its files and a commit ref to anything on its branch read tainted until it is merged through review
    /// or the owner vouches for it.
    static func markEveryOpenItemsCommits(_ db: Database, now: Date) throws {
        guard try db.tableExists("taintedCommit") else { return }
        for row in try Row.fetchAll(db, sql: "SELECT id, companyId FROM workItem WHERE status <> 'done'") {
            let (itemId, companyId): (String, String) = (row["id"], row["companyId"])
            try db.execute(sql: """
                INSERT OR IGNORE INTO taintedCommit (companyId, sha, itemId, agentId, turnId, source, createdAt)
                VALUES (?, ?, ?, NULL, NULL, ?, ?)
                """, arguments: [companyId, BrahmaCore.TaintedCommit.unrecordedPrefix + UUID().uuidString, itemId,
                                 unreadableCommitTaintSource, now])
        }
    }
}

extension RestoreCarry {
    /// Ruling 22 (P2 R5-1), when the live database can't be read: its tainted commits are unknown, and git is not rolled back,
    /// so a commit made after the snapshot (on the branch of an item the snapshot doesn't have, or of one it has as done) has
    /// no row here and would read clean. Each company of the restored database gets a restore epoch:
    /// - every commit not in the history of `main` as the snapshot recorded it (`company.mainCommit`; none recorded: every
    ///   commit) reads tainted (`RefTaint`), and every file or diff whose range from that `main` holds one, listed or not
    ///   (Rulings 24 and 25: a dangling or reflog-only commit the listing can't see may be made reachable later);
    /// - its repository is listed now, to attribute what it holds: every commit any ref or worktree `HEAD` holds that is not
    ///   in that `main`'s history is recorded as a tainted commit naming the epoch (an existing row is kept as it is), of the
    ///   item whose `item/<KEY>` branch holds it when this database has that item, else of no item; the epoch is `listed`.
    ///   When that listing fails (no repository, git fails, past git's output cap, no data-home temp folder), nothing is
    ///   recorded and the epoch is not `listed`; either way the rule above applies, so the listing never makes a commit clean.
    /// Either way it stands until the owner vouches (`Store.vouchRestoredCommits`). Never throws for git; a database error
    /// throws (the restore then changes nothing).
    static func recordRestoreEpochs(_ db: Database, now: Date, gitTempRoot: URL?) throws {
        guard try db.tableExists("restoreEpoch"), try db.tableExists("taintedCommit") else { return }
        let source = unreadableCommitTaintSource
        for company in try Row.fetchAll(db, sql: "SELECT id, workspacePath, mainCommit FROM company") {
            let (companyId, workspace, main): (String, String, String?) = (company["id"], company["workspacePath"], company["mainCommit"])
            let epoch = UUID().uuidString
            var listing: [(sha: String, itemId: String?)]?
            if let gitTempRoot {
                do {
                    let git = SafeGit(workspace: URL(fileURLWithPath: workspace, isDirectory: true), runner: LiveGitRunner(tempRoot: gitTempRoot))
                    var keys: [String: String] = [:]
                    for row in try Row.fetchAll(db, sql: "SELECT id, key FROM workItem WHERE companyId = ?", arguments: [companyId]) {
                        keys[row["key"]] = row["id"]
                    }
                    var found: [(sha: String, itemId: String?)] = []
                    for (branch, head) in try git.branchHeads(prefix: "item/").sorted(by: { $0.key < $1.key }) {
                        // By bytes: `item/\u{301}K` is not item K's branch (a Character `dropFirst(5)` gave `K`).
                        guard let key = PathBytes.dropping(branch, prefix: "item/"), let itemId = keys[key] else { continue }
                        found += try git.commits(from: head, excluding: main).map { ($0, itemId) }
                    }
                    found += try git.commits(from: nil, excluding: main).map { ($0, nil) }
                    listing = found
                } catch {
                    listing = nil
                }
            }
            for c in listing ?? [] {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO taintedCommit (companyId, sha, itemId, agentId, turnId, source, createdAt, restoreEpoch)
                    VALUES (?, ?, ?, NULL, NULL, ?, ?, ?)
                    """, arguments: [companyId, c.sha, c.itemId, source, now, epoch])
            }
            try BrahmaCore.RestoreEpoch(id: epoch, companyId: companyId, mainCommit: main, listed: listing != nil, source: source,
                                        createdAt: now, clearedBy: nil, clearedAt: nil).insert(db)
        }
    }

    /// The settings the owner turns off to make Brahma safer (fix-wave F2), read from one database. Tables an older schema
    /// lacks read as empty.
    struct Settings {
        var companies: [String: Company] = [:]
        var agents: [String: (name: String, companyId: String, killed: Bool)] = [:]
        /// `companyId|extension id` → enabled.
        var extensions: [String: Bool] = [:]
        /// `companyId|preset id` of every enabled access preset.
        var presets: Set<String> = []
        /// `companyId|secret name`.
        var secrets: Set<String> = []
        var ownerAutoMerge: Bool?
        /// `ownerSettings.autoMergePaths` (S36): nil is the pack's list (else the default).
        var ownerAutoMergePaths: [String]?
        /// Plan O: the owner's opt-ins (`notificationActions`, `ownerClientOnWeakProfiles`); off is stricter.
        var ownerOptIns: [String: Bool] = [:]
        static let ownerOptInColumns = ["notificationActions", "ownerClientOnWeakProfiles"]
        /// `ownerSettings.subscriptionAllowed` (Plan X1, Ruling 7b): the provider-policy switch for subscription turns.
        var ownerSubscriptionAllowed: Bool?
        /// The owner-added (non-built-in) providers by id (Plan X1, Ruling 35); nil when the database has no `provider` table.
        /// Their hosts are the gateway's upstream allowlist, so a restore follows the live set.
        var providers: [String: ProviderEndpoint]?

        struct ProviderEndpoint: Equatable {
            var baseURL: String
            var host: String
            var keySecret: String?
            var adapter: String
            var lan: Bool

            /// How a restore line shows it.
            var shown: String { "\(baseURL) (host \(host), key \(keySecret ?? "none"), adapter \(adapter)\(lan ? ", LAN" : ""))" }
        }

        /// Ruling X8-20: `companyId|login` of every trusted login.
        var trustedLogins: Set<String> = []
        /// Ruling X8-20: `companyId|provider` → the issue link's target and label filter.
        var issueLinks: [String: IssueLinkSetting] = [:]
        /// Plan X8: item id → its PR landing (`keepLivePRLandings`: live state wins).
        var prLandings: [String: PRLanding] = [:]
        /// Plan X8 Ruling 26: ask id → the owner card's one-shot approval (`keepNarrowerPRActionApprovals`).
        var prActionApprovals: [String: PRActionApproval] = [:]
        /// Plan X8 Task 9: request id → the status comment's record (`keepLiveIssueComments`: live wins).
        var issueComments: [String: IssueComment] = [:]
        /// Ruling X8-46 / X8-49 (f): `<companyId>|<repo>` → the engine's GitHub login there, as learned (live wins).
        var githubLogins: [String: (login: String, learnedAt: Date)] = [:]
        /// Ruling X8-49 (e): company → its credential generation.
        var githubGenerations: [String: Int] = [:]

        /// What a restore compares of an issue link (`IssueLink` without its poll state).
        struct IssueLinkSetting: Equatable {
            var target: String
            var label: String?
        }

        /// Ruling X8-20: the stricter issue link. No link is stricter than a link, so a link the owner cleared live stays cleared
        /// and a link only the snapshot had is not re-added. Both set: the live target wins (the snapshot's target is not what
        /// the owner points the import at now), and a label filter is stricter than none: the live label, else the snapshot's.
        static func stricterIssueLink(live: IssueLinkSetting?, restored: IssueLinkSetting?) -> IssueLinkSetting? {
            guard let live, let restored else { return nil }
            return IssueLinkSetting(target: live.target, label: live.label ?? restored.label)
        }

        static func split(_ key: String) -> (String, String) {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            return (parts.first ?? key, parts.count > 1 ? parts[1] : "")
        }

        /// `companyId|login`, the login in `TrustList.normalize` form (Ruling 25).
        static func readTrustedLogins(_ db: Database) throws -> [String] {
            try Row.fetchAll(db, sql: "SELECT companyId, login FROM trustedLogin").map {
                "\($0["companyId"] as String)|\(TrustList.normalize($0["login"] as String))"
            }
        }

        static func readIssueLinks(_ db: Database) throws -> [String: IssueLinkSetting] {
            var out: [String: IssueLinkSetting] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT companyId, provider, target, label FROM issueLink") {
                out["\(row["companyId"] as String)|\(row["provider"] as String)"] = IssueLinkSetting(target: row["target"], label: row["label"])
            }
            return out
        }

        /// Every `ownerSettings` column, classified for restores (S36; `OwnerSettingsSecurityTests` fails on a new column in
        /// neither list). Security-relevant ones keep the stricter value (`keepStricterSettings`).
        static let ownerSecurityColumns: [String: String] = [
            "autoMerge": "off is stricter: kept off when it is off live",
            "autoMergePaths": "the narrower folder list: both set, their intersection; one set, the live list",
            "notificationActions": "Plan O: off is stricter: kept off when it is off live",
            "ownerClientOnWeakProfiles": "Plan O: off is stricter: kept off when it is off live",
            "subscriptionAllowed": "off is stricter: subscription turns kept off when they are off live",
        ]
        static let ownerNotSecurityColumns: [String: String] = [
            "id": "the one row", "timeZone": "calendar display", "planTier": "spend pacing", "weeklyShare": "spend pacing",
            "pctPerDollar": "usage calibration", "pctPerDollar5h": "usage calibration", "calibUtil": "usage calibration",
            "calibResetsAt": "usage calibration", "calibCost": "usage calibration", "calibration": "usage calibration",
            "hotPaths": "merge serialization against conflicts; risk tags use the built-in list, not this one",
            "pacingPreset": "spend pacing", "dayStartUtil": "spend pacing (the daily share's baseline)",
            "dayStartDate": "spend pacing (the daily share's baseline)",
            "ownerAwaySince": "the engine's presence reading, taken again every tick",
            "modelProbeBlocked": "the engine's reading of why model probes wait, taken again while they wait",
            "gatewayPort": "the running engine's gateway, recorded at its start; cleared by a restore (X1-46)",
            "gatewayProblem": "the running engine's gateway, recorded at its start; cleared by a restore (X1-46)",
        ]
        // Plan X1 Task 17 (T17 fix round 1, classified): the table `gatewayUnpriced` (the gateway's unpriced-model refusals) and
        // the column `turn.initModel` (the model a gateway turn's `claude` reported at init) are not security-relevant: they feed
        // only the doctor's 7-day `model-prices` warning, so they roll back with the snapshot and nothing is carried.

        /// Plan X1 (Ruling 35): what a restore changes so the owner-added providers follow the live set — a restored one absent
        /// live is removed (with the routes and caps naming it); one whose endpoint, key name or adapter differs takes the live
        /// values, and its LAN flag is the stricter of the two (off unless both are on; Ruling 60). A provider only live is not
        /// added back. Nothing when either database has no `provider` table.
        enum ProviderChange: Equatable {
            case removed(String)
            case changed(String, live: ProviderEndpoint, restored: ProviderEndpoint)

            var line: String {
                switch self {
                case .removed(let id):
                    return "provider \(id), removed after the snapshot, stays removed with the routes and caps naming it"
                case .changed(let id, let live, let restored):
                    return "provider \(id) kept at \(live.shown) (the snapshot had \(restored.shown))"
                }
            }
        }

        static func providerChanges(live: Settings, restored: Settings) -> [ProviderChange] {
            guard let liveProviders = live.providers, let restoredProviders = restored.providers else { return [] }
            return restoredProviders.sorted { $0.key < $1.key }.compactMap { id, then in
                guard var now = liveProviders[id] else { return .removed(id) }
                now.lan = now.lan && then.lan
                return now == then ? nil : .changed(id, live: now, restored: then)
            }
        }

        /// S36: the narrower auto-merge folder list. Both set: their intersection (in the live order); one set: the live list.
        static func narrowerAutoMergePaths(live: [String]?, restored: [String]?) -> [String]? {
            guard let live, let restored else { return live }
            let allowed = Set(restored)
            return live.filter { allowed.contains($0) }
        }

        static func read(_ db: Database) throws -> Settings {
            var s = Settings()
            for c in try Company.fetchAll(db) { s.companies[c.id] = c }
            for row in try Row.fetchAll(db, sql: "SELECT id, name, companyId, state FROM agent") {
                s.agents[row["id"]] = (row["name"], row["companyId"], (row["state"] as String) == AgentState.killed.rawValue)
            }
            if try db.tableExists("companyExtension") {
                for row in try Row.fetchAll(db, sql: "SELECT companyId, id, enabled FROM companyExtension") {
                    s.extensions["\(row["companyId"] as String)|\(row["id"] as String)"] = row["enabled"]
                }
            }
            if try db.tableExists("accessPreset") {
                s.presets = Set(try Row.fetchAll(db, sql: "SELECT companyId, presetId FROM accessPreset WHERE enabled = 1")
                    .map { "\($0["companyId"] as String)|\($0["presetId"] as String)" })
            }
            if try db.tableExists("secret") {
                s.secrets = Set(try Row.fetchAll(db, sql: "SELECT companyId, name FROM secret").map { "\($0["companyId"] as String)|\($0["name"] as String)" })
            }
            if try db.tableExists("trustedLogin") { s.trustedLogins = Set(try readTrustedLogins(db)) }
            if try db.tableExists("issueLink") { s.issueLinks = try readIssueLinks(db) }
            if try db.tableExists("prLanding") {
                s.prLandings = Dictionary(try PRLanding.fetchAll(db).map { ($0.itemId, $0) }, uniquingKeysWith: { a, _ in a })
            }
            if try db.tableExists("prActionApproval") {
                s.prActionApprovals = Dictionary(try PRActionApproval.fetchAll(db).map { ($0.askId, $0) }, uniquingKeysWith: { a, _ in a })
            }
            if try db.tableExists("issueComment") {
                s.issueComments = Dictionary(try IssueComment.fetchAll(db).map { ($0.requestId, $0) }, uniquingKeysWith: { a, _ in a })
            }
            if try db.tableExists("githubCompanyLogin") {
                for row in try Row.fetchAll(db, sql: "SELECT companyId, repo, login, learnedAt FROM githubCompanyLogin") {
                    s.githubLogins["\(row["companyId"] as String)|\(row["repo"] as String)"] = (row["login"] as String, row["learnedAt"] as Date)
                }
            }
            if try db.tableExists("githubCredentialGeneration") {
                for row in try Row.fetchAll(db, sql: "SELECT companyId, generation FROM githubCredentialGeneration") {
                    s.githubGenerations[row["companyId"] as String] = row["generation"] as Int
                }
            }
            if try db.tableExists("ownerSettings"), try db.columns(in: "ownerSettings").contains(where: { $0.name == "autoMerge" }) {
                s.ownerAutoMerge = try Bool.fetchOne(db, sql: "SELECT autoMerge FROM ownerSettings WHERE id = 1")
                s.ownerAutoMergePaths = try String.fetchOne(db, sql: "SELECT autoMergePaths FROM ownerSettings WHERE id = 1")
                    .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
            }
            if try db.tableExists("ownerSettings") {
                let columns = Set(try db.columns(in: "ownerSettings").map(\.name))
                for column in ownerOptInColumns where columns.contains(column) {
                    s.ownerOptIns[column] = try Bool.fetchOne(db, sql: "SELECT \(column) FROM ownerSettings WHERE id = 1")
                }
            }
            if try db.tableExists("ownerSettings"), try db.columns(in: "ownerSettings").contains(where: { $0.name == "subscriptionAllowed" }) {
                s.ownerSubscriptionAllowed = try Bool.fetchOne(db, sql: "SELECT subscriptionAllowed FROM ownerSettings WHERE id = 1")
            }
            if try db.tableExists("provider") {
                var providers: [String: ProviderEndpoint] = [:]
                // The built-in ids are never in the live-follow set: `reconcileBuiltinProviders` holds them to the shipped rows.
                let shipped = Set(Provider.builtins.map(\.id))
                for row in try Row.fetchAll(db, sql: "SELECT id, baseURL, host, keySecret, adapter, lan FROM provider WHERE builtin = 0")
                    where !shipped.contains(row["id"]) {
                    providers[row["id"]] = ProviderEndpoint(baseURL: row["baseURL"], host: row["host"], keySecret: row["keySecret"],
                                                            adapter: row["adapter"], lan: row["lan"])
                }
                s.providers = providers
            }
            return s
        }

        /// Every setting the owner had turned off (or narrowed, or removed) in `live` that `restored` has on again, in words:
        /// the company settings and the owner-wide auto-merge the restore keeps at the stricter value (S35), and the rows it
        /// reports only (agents and companies, extensions, access presets, secrets).
        static func rolledBack(live: Settings, restored: Settings) -> [String] {
            var out: [String] = []
            func companyName(_ id: String) -> String { restored.companies[id]?.name ?? live.companies[id]?.name ?? id }
            for (id, c) in restored.companies.sorted(by: { $0.value.name < $1.value.name }) {
                guard let now = live.companies[id] else { out.append("company \(c.name), removed after the snapshot, is back"); continue }
                // S35: every security-relevant company setting keeps the stricter value (`CompanySecurity`); reported here.
                out += CompanySecurity.stricter(live: now, restored: c).1.map { "\(c.name): \($0)" }
            }
            for (id, a) in restored.agents.sorted(by: { $0.value.name < $1.value.name }) where !a.killed {
                if live.agents[id]?.killed ?? true {
                    out.append("@\(a.name) (\(companyName(a.companyId))), removed after the snapshot, is back")
                }
            }
            for (key, enabled) in restored.extensions.sorted(by: { $0.key < $1.key }) where enabled {
                let (company, ext) = split(key)
                switch live.extensions[key] {
                case false?: out.append("\(companyName(company)): extension \(ext) enabled again")
                case nil: out.append("\(companyName(company)): extension \(ext), removed after the snapshot, is back")
                default: break
                }
            }
            for key in restored.presets.subtracting(live.presets).sorted() {
                let (company, preset) = split(key)
                out.append("\(companyName(company)): access preset \(preset) on again")
            }
            for key in restored.secrets.subtracting(live.secrets).sorted() {
                let (company, name) = split(key)
                out.append("\(companyName(company)): secret \(name), removed after the snapshot, is listed again (its value is not)")
            }
            // Ruling X8-20: trust is kept at the intersection; the stricter issue link wins.
            for key in restored.trustedLogins.subtracting(live.trustedLogins).sorted() {
                let (company, login) = split(key)
                out.append("\(companyName(company)): trusted login \(login), removed after the snapshot, stays removed")
            }
            func showLink(_ l: IssueLinkSetting) -> String { l.label.map { "\(l.target) label \($0)" } ?? "\(l.target), no label" }
            for (key, link) in restored.issueLinks.sorted(by: { $0.key < $1.key }) {
                let (company, provider) = split(key)
                let kept = stricterIssueLink(live: live.issueLinks[key], restored: link)
                guard kept != link else { continue }
                out.append(kept.map { "\(companyName(company)): \(provider) issue link kept at \(showLink($0)) (the snapshot had \(showLink(link)))" }
                           ?? "\(companyName(company)): \(provider) issue link \(link.target), cleared after the snapshot, stays cleared")
            }
            // Plan X8: a PR landing keeps its live state; one only the snapshot has is dropped.
            for (itemId, landing) in restored.prLandings.sorted(by: { $0.key < $1.key }) {
                guard let now = live.prLandings[itemId] else {
                    out.append("\(companyName(landing.companyId)): the PR landing of \(landing.branch), gone after the snapshot, is not resumed")
                    continue
                }
                if now.state != landing.state {
                    out.append("\(companyName(landing.companyId)): the PR landing of \(now.branch) stays \(now.state.rawValue) (the snapshot had \(landing.state.rawValue))")
                }
            }
            // Plan X8 Ruling 26: an approval the snapshot holds unused stands only if the live database still holds it unused.
            for (askId, approval) in restored.prActionApprovals.sorted(by: { $0.key < $1.key }) where approval.isUsable {
                let now = live.prActionApprovals[askId]
                guard now?.isUsable != true else { continue }
                let why = now == nil ? "gone after the snapshot" : (now?.consumedAt != nil ? "used after the snapshot" : "withdrawn after the snapshot")
                out.append("\(companyName(approval.companyId)): your approval of \(approval.action) at \(approval.sha.prefix(7)), \(why), is not carried over")
            }
            if restored.ownerAutoMerge != false, live.ownerAutoMerge == false { out.append("owner-wide auto-merge kept off (the snapshot had it on)") }
            if restored.ownerSubscriptionAllowed != false, live.ownerSubscriptionAllowed == false {
                out.append("owner-wide subscription turns kept off by provider policy (the snapshot had them on)")
            }
            out += providerChanges(live: live, restored: restored).map(\.line)
            let paths = narrowerAutoMergePaths(live: live.ownerAutoMergePaths, restored: restored.ownerAutoMergePaths)
            if paths != restored.ownerAutoMergePaths {
                func show(_ p: [String]?) -> String { p.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "the pack's list" }
                out.append("owner-wide auto-merge folders kept at \(show(paths)) (the snapshot had \(show(restored.ownerAutoMergePaths)))")
            }
            return out
        }
    }
}
