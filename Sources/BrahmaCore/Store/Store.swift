import Foundation
import GRDB

/// `Store.createCompany` found a folder (not empty) where the new company's workspace would go: it is never adopted.
public struct WorkspaceFolderExists: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var description: String {
        "the workspace folder \(Store.flat(path, max: 300)) already exists and is not empty; Brahma will not adopt it as a company "
            + "workspace: move it away, pick another company name, or set BRAHMA_WORKSPACES to a folder of its own"
    }
}

public enum StoreError: Error, Equatable {
    case duplicateName
    case notFound
    /// Channel or agent name is reserved or not in the allowed alphabet.
    case invalidName
    /// The workspace could not be made a git repository. The message is shown as `git is required: <stderr>`.
    case gitRequired(String)
    /// A migration failed. The database was backed up first (`backup` names the snapshot) and is left as it was.
    case migrationFailed(backup: String, detail: String)
    /// Migrations were pending and the pre-migration snapshot could not be made, so nothing was migrated.
    case preMigrationBackupFailed(String)
    /// DB-1 (G1): the database has migrations this build does not know (a newer Brahma wrote it), sorted. Nothing was written.
    case newerSchema(unknown: [String])
    /// DB-1 (G1): a process that does not migrate (`MigrationPolicy.refuseIfPending`) found this many migrations pending on a
    /// database that holds data. Nothing was written.
    case migrationPending(count: Int)
}

/// Whether `Store.init` may migrate the database (DB-1, G1). The processes with no pre-migration snapshot (`brahma mcp`, the
/// hooks) pass `.refuseIfPending`: they migrate only a brand-new empty database, which has nothing to protect.
public enum MigrationPolicy: Sendable {
    case apply, refuseIfPending

    /// The CLI's policy: an owner's `brahma …` migrates (after its snapshot); any shell inside an agent turn never does, so it
    /// cannot migrate the database under a running older engine (DB1-R6). Inside a turn is the owner-shell guard's test
    /// (DB1-R13, `OwnerShellGuard.refusal`): a turn's variable set, or an ancestor that is a running turn's leader, so
    /// `env -u BRAHMA_AGENT_ID brahma …` from an agent's shell still refuses.
    public static func forCLI(environment: [String: String], ancestors: [Int32], runningTurnPids: Set<Int32>) -> MigrationPolicy {
        OwnerShellGuard.refusal(environment: environment, ancestors: ancestors, runningTurnPids: runningTurnPids) == nil
            ? .apply : .refuseIfPending
    }
}

extension StoreError: LocalizedError, CustomStringConvertible {
    public var description: String {
        switch self {
        case .duplicateName: "duplicate name"
        case .notFound: "not found"
        case .invalidName: "invalid name"
        case .gitRequired(let stderr): "git is required: \(stderr)"
        case .migrationFailed(let backup, let detail): "the database migration failed (\(detail)); your data was backed up first: \(backup)"
        case .preMigrationBackupFailed(let detail): "the database needs a migration and Brahma could not back it up first (\(detail)); nothing was changed"
        case .newerSchema(let unknown): "the database was written by a newer Brahma (it has migrations this build does not know: \(unknown.joined(separator: ", "))); run the newer build, or go back to the last copy this build can open with 'brahma restore --latest' (what was done since is not in it)"
        case .migrationPending(let count): "the database needs \(count) migration(s) for this version of Brahma and this process does not migrate; the engine service updates it when it starts on this version: open this version of Brahma, or run brahma engine restart from it"
        }
    }
    public var errorDescription: String? { description }
}

public final class Store: Sendable {
    public let writer: any DatabaseWriter
    /// The industry packs this store knows. Every pack lookup goes through here.
    public let catalog: PackCatalog
    /// The directory holding the database (nil for an in-memory store): where the engine keeps its own locks.
    let dataHome: URL?
    /// The workspaces folder of the environment's paths, when this store is the environment's own database (its data home is
    /// `BRAHMA_HOME`): the engine's reset and clean of a company root require the root to be a folder of exactly it.
    var workspacesRoot: URL? {
        guard let dataHome else { return nil }
        let env = BrahmaPaths.fromEnvironment()
        return SourceTree.resolve(env.home.path) == SourceTree.resolve(dataHome.path) ? env.workspaces : nil
    }
    /// How long engine git waits for an item's lock before skipping the item (tests shorten it).
    let gitLockTimeout = GitLockTimeout()
    /// How long one git command at a company's root may run (tests shorten it).
    let gitTimeout = GitLockTimeout(GitWorkspace.defaultGitTimeout)
    /// An in-memory store's extension staging area (`extensionStaging`), set by its owner.
    let inMemoryExtensionStaging = ExtensionStagingRoot()
    /// The engine's own extension staging area: `<data home>/extensions/staging`, else `inMemoryExtensionStaging`.
    var extensionStaging: URL? {
        dataHome.map { BrahmaPaths.ExtensionDirs(root: $0.appending(path: "extensions", directoryHint: .isDirectory)).staging }
            ?? inMemoryExtensionStaging.url
    }
    let headsLookedAt = HeadsLookedAt()
    let mergeRefProbe = MergeRefProbe()
    let journalProbe = JournalProbe()
    /// The raw tokens of the credentials this engine issued, in memory only: what proves and seals gate requests (gate proof).
    let gateTokens = GateTokenRing()
    /// Tests only: the git runner the ref code uses and a failing company read at a turn's end (Plan C2a).
    let refHooks = RefHooks()
    /// How much output a plan-turn barrier git call may produce before the barrier fails closed (tests shrink it).
    let planBarrierOutputLimit = GitOutputLimit()
    /// Called inside the kill transaction of every agent (Plan 5-lite revokes grants, Plan 7 reassigns threads).
    let lifecycleObservers: [any AgentLifecycleObserver]
    /// Called inside the transaction that completes an item (`completeItem`). The outcome-facts observer is always first, the
    /// episode recorder (Plan ML) second, then Plan C's clearing of the item's tainted commits.
    let observers: [any WorkItemObserver]
    /// Secret values the engine knows, redacted from any agent- or tool-produced text before it is stored. Reloaded by
    /// `reloadRedactorIfNeeded(vault:)`; until its first complete load (when the database had secrets at open) every
    /// redacting write throws (`secretsHeld`, `SecretError.secretsNotLoaded`).
    public let redactor = Redactor()
    /// C4a fix round 4 (Ruling 57): what this process last blanked each company's memory shadow for (`MemoryShadow.sync`).
    let memoryShadowMemo = MemoryShadowMemo()
    /// DB-1: when the engine last refreshed the planner statistics (`optimizeIfDue`).
    let optimizeClock = OptimizeClock()
    /// Plan S Task S10: the helper this store's worktree diffs and status checks go through (`Store.helper`); the engine sets
    /// its own (`useHelper`), any other process has none (every such call is unavailable).
    let helperSlot = StoreHelperSlot()
    /// Plan S Task S10a: the engine route this store's helper work takes instead (a turn's `brahma mcp`), else none.
    let routeSlot = StoreRouteSlot()
    /// Plan S Task S10a: the raw tokens of the turn credentials this process issued (the engine), in memory only.
    let engineTokens = EngineTokenRing()

    /// How long a write waits for another connection's write lock (the engine, every agent's `brahma mcp`, the CLI and the app
    /// share one database) before it fails with "database is locked". SQLite's busy handler is not first-come-first-served:
    /// under heavy machine load one writer can lose many rounds in a row, and 5 s ran out (`concurrentWritersDoNotLock`, at a
    /// load average of ~88, where 400 writes took 62 s). WAL readers never wait on it.
    public static let busyTimeout: TimeInterval = 30

    public init(path: String, catalog: PackCatalog = .builtin, lifecycleObservers: [any AgentLifecycleObserver] = [],
                observers: [any WorkItemObserver] = [], backupsDir: URL? = nil, migrations: MigrationPolicy,
                busyTimeout: TimeInterval = Store.busyTimeout) throws {
        self.catalog = catalog
        self.lifecycleObservers = lifecycleObservers
        self.observers = [OutcomeFactsObserver(catalog: catalog), EpisodeObserver(catalog: catalog), TaintedCommitObserver()] + observers
        dataHome = URL(fileURLWithPath: path).deletingLastPathComponent()
        var config = Configuration()
        config.busyMode = .timeout(busyTimeout)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA busy_timeout = \(Int(busyTimeout * 1000))")
            // DB-1: a checkpoint that resets the log truncates it back to 64 MiB (it does not cap the log during a spike).
            try db.execute(sql: "PRAGMA journal_size_limit = 67108864")
        }
        let pool = try DatabasePool(path: path, configuration: config)
        writer = pool
        let migrator = Migrations.migrator()
        // DB-1 (G1), before anything is written: a database a newer build migrated is refused in every process (this build
        // would write rows its schema does not describe), and a process that does not migrate refuses pending migrations on a
        // database that holds data. A brand-new database is never refused.
        // The applied set, not GRDB's `completedMigrations` (the registered prefix that is applied): with a gap, the prefix
        // would count every migration after it as pending, applied or not (DB1-R16 wave).
        let completed = try pool.read { db -> Set<String> in
            let applied = try migrator.appliedIdentifiers(db)
            if try migrator.hasBeenSuperseded(db) {
                throw StoreError.newerSchema(unknown: applied.subtracting(Set(migrator.migrations)).sorted())
            }
            return applied
        }
        let pending = migrator.migrations.filter { !completed.contains($0) }.count
        if migrations == .refuseIfPending, !completed.isEmpty, pending > 0 { throw StoreError.migrationPending(count: pending) }
        // Pending migrations on a database that already holds data: snapshot it first (verified), so a failed or regretted
        // migration can be undone with `brahma restore`. A brand-new database has nothing to protect.
        var backup: URL?
        if let backupsDir {
            if !completed.isEmpty, pending > 0 {
                let service = BackupService(database: URL(fileURLWithPath: path), backupsDir: backupsDir, writer: pool)
                do { backup = try service.snapshot(reason: .preMigration) } catch {
                    throw StoreError.preMigrationBackupFailed("\(error)")
                }
            }
        }
        do {
            try migrator.migrate(pool)
        } catch {
            if let backup { throw StoreError.migrationFailed(backup: backup.path, detail: "\(error)") }
            throw error
        }
        try initializeRedactor()
    }

    /// Closes the database connections. Every later use of this store fails; open a new `Store` instead (the app does this
    /// around a restore).
    public func close() throws {
        if let pool = writer as? DatabasePool { try pool.close() } else if let queue = writer as? DatabaseQueue { try queue.close() }
    }

    private init(queue: DatabaseQueue, catalog: PackCatalog, lifecycleObservers: [any AgentLifecycleObserver],
                 observers: [any WorkItemObserver]) throws {
        self.catalog = catalog
        self.lifecycleObservers = lifecycleObservers
        self.observers = [OutcomeFactsObserver(catalog: catalog), EpisodeObserver(catalog: catalog), TaintedCommitObserver()] + observers
        dataHome = nil
        writer = queue
        try Migrations.migrator().migrate(writer)
        try initializeRedactor()
    }

    public static func inMemory(catalog: PackCatalog = .builtin, lifecycleObservers: [any AgentLifecycleObserver] = [],
                                observers: [any WorkItemObserver] = []) throws -> Store {
        try Store(queue: DatabaseQueue(), catalog: catalog, lifecycleObservers: lifecycleObservers, observers: observers)
    }

    /// Test helper: current value of a PRAGMA as text.
    func pragma(_ name: String) throws -> String {
        try writer.read { db in
            guard let row = try Row.fetchOne(db, sql: "PRAGMA \(name)") else { return "" }
            let value: DatabaseValue = row[0]
            switch value.storage {
            case .string(let s): return s
            case .int64(let i): return String(i)
            case .double(let d): return String(d)
            default: return ""
            }
        }
    }

    /// The git workspace of a company, with its per-item lock files (`<home>/run/locks/<companyId>`) and the engine's merge
    /// checkout (`<home>/run/merge/<companyId>`) under the data home, never in the workspace, where an agent could hold a
    /// lock forever or tamper with the checkout a merge runs in.
    func gitWorkspace(root: URL, companyId: String) -> GitWorkspace {
        func engineDir(_ name: String, fallback: String) -> URL {
            (dataHome?.appending(path: "run/\(name)", directoryHint: .isDirectory)
                ?? FileManager.default.temporaryDirectory.appending(path: fallback, directoryHint: .isDirectory))
                .appending(path: companyId, directoryHint: .isDirectory)
        }
        // Merge-check exports go under the data home (`<home>/run/exports/<runId>`); an in-memory store uses a per-company
        // stand-in under the temporary directory.
        let exportHome = dataHome ?? FileManager.default.temporaryDirectory
            .appending(path: "brahma-exports/\(companyId)", directoryHint: .isDirectory)
        var git = GitWorkspace(root: root, lockDirectory: engineDir("locks", fallback: "brahma-locks"),
                               mergeDirectory: engineDir("merge", fallback: "brahma-merge"), exportHome: exportHome)
        git.lockTimeout = gitLockTimeout.seconds
        git.gitTimeout = gitTimeout.seconds
        git.workspacesRoot = workspacesRoot
        git.followProbe = { [probe = mergeRefProbe] in
            probe.call("follow")
            if probe.fails("follow") { throw GitError.failed(command: "read-tree", status: -1, stderr: "the root checkout could not follow main") }
        }
        git.planBarrierOutputLimit = planBarrierOutputLimit.bytes
        git.hasLease = { [self] key in try lease(companyId: companyId, key: key) != nil }
        git.onWorktreeTamper = { [self] key, detail in
            let name = (try? company(id: companyId))?.name ?? companyId
            try? EngineAlerts.raise(
                store: self, text: "The worktree of \(key) in \(name) was repointed (\(detail)). Brahma refused to commit, merge or reset "
                + "there and put it back from its own records. An agent probably rewrote it; look at what \(key) is doing.",
                now: Store.now(), reason: "worktree:\(companyId):\(key)", scope: .company(companyId))
        }
        git.onUnsafeEngineFile = { [self] problem in alertEngineFile(problem, companyId: companyId) }
        git.onEngineFolderFiles = { [self] in tellOfEngineFolderFiles($0, paths: $1, commit: $2, companyId: companyId) }
        // Plan S Task S10: a checkout's status is the helper's.
        // The engine's own checks (merge queue, plans, the show view): the owner's (Ruling S10-R3's fallback applies).
        git.dirtyCheck = { [self] subject, head in try worktreeIsDirtyBlocking(companyId: companyId, subject: subject, head: head, caller: .owner) }
        // Plan S Task S10b: a checkout's commit is staged by the helper.
        git.commitStager = { [self] subject, tip, message, roots, caps in
            try worktreeCommitBlocking(companyId: companyId, subject: subject, tip: tip, message: message, roots: roots, caps: caps)
        }
        git.onUnsafeRepository = { [self] detail in
            let name = (try? company(id: companyId))?.name ?? companyId
            let reason = "gitconfig:\(companyId)"
            let text = "The git repository of \(name) has settings Brahma does not run git with: \(detail). Brahma runs no git there "
                + "(no claims, commits, checks or reviews) until that is removed, for example with `git config --unset` or "
                + "`git config --remove-section`. An agent may have written it; look at who did."
            // One alert while it stays open: every refused call reports again, and each raise would DM the owner.
            try? writer.write { db in
                let open = try Ask.filter(Column("companyId") == companyId && Column("kind") == AskKind.engineAlert
                                          && Column("status") == AskStatus.pendingOwner.rawValue
                                          && Column("subjectId") == Store.engineAlertKey(reason)).fetchCount(db)
                guard open == 0 else { return }
                try EngineAlerts.raise(store: self, db: db, text: text, now: Store.now(), reason: reason, scope: .company(companyId))
            }
        }
        return git
    }

    // MARK: Companies

    /// Dates are stored with millisecond precision, so round at creation to keep records Equatable after reload.
    public static func now() -> Date {
        let now = Date()
        return Date.fromDatabaseValue(now.databaseValue) ?? now
    }

    static func slug(for name: String) -> String {
        var out = ""
        var pendingDash = false
        for ch in name.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber {
                if pendingDash, !out.isEmpty { out.append("-") }
                pendingDash = false
                out.append(ch)
            } else {
                pendingDash = true
            }
        }
        return out
    }

    /// `importing`: a repository `RepoImport.stage` fetched and inspected (Plan L Task 14). It is renamed into place as the
    /// workspace (the staging area is on the same volume), `ensureRepo` adopts its `main`, the company records where it came
    /// from, and the import taint mark (`import: <host>`) is set in the same transaction, so no turn of the company ever runs
    /// without it. A workspace folder already at the company's path refuses the import (nothing is merged into one).
    /// S14 fix round 1, ruling R2: the company's name and goal reach every agent's role prompt (flattened there); they are
    /// capped where they are stored.
    public static let maxCompanyName = 200
    public static let maxCompanyGoal = 4000

    static func checkCompanyText(name: String, goal: String) throws {
        guard name.count <= maxCompanyName else { throw WorkError.invalid("the company name is at most \(maxCompanyName) characters") }
        guard goal.count <= maxCompanyGoal else { throw WorkError.invalid("the company goal is at most \(maxCompanyGoal) characters") }
    }

    public func createCompany(name: String, goal: String, workspacesRoot: URL, packId: String = "software",
                              packVersion: Int? = nil, importing staged: RepoImport.Staged? = nil) throws -> Company {
        // Plan S step 0: a workspaces folder that is (in, or holds) a source tree Brahma does not manage is refused, not created.
        // Plan S combine (should-fix 9): judged first, before anything else and before the root is made, on its owner-canonical
        // spelling (`BrahmaPaths.ownerCanonical`: a link on the way resolved, a missing tail kept) as well as as given.
        let planned = BrahmaPaths.ownerCanonical(workspacesRoot)
        try SourceTreeGuard.validateWorkspacesRoot(planned)
        try SourceTreeGuard.validateWorkspacesRoot(workspacesRoot)
        guard let pack = catalog.pack(packId) else { throw OrgError.unknownPack }
        try Store.checkCompanyText(name: name, goal: goal)
        let base = Store.slug(for: name).isEmpty ? "company" : Store.slug(for: name)
        let createdAt = Store.now()
        // Ruling S15-R6: the owner's workspaces root, made and then canonical (realpath), so a root behind the owner's own link
        // is stored as the real place; the slug is appended after and the leaf is never resolved.
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)
        let root = try Store.canonicalWorkspacesRoot(workspacesRoot)
        // The root as made: a link swapped in since the check above is judged again before anything goes into it.
        if !PathBytes.equal(root.path, planned.path) { try SourceTreeGuard.validateWorkspacesRoot(root) }
        return try writer.write { db in
            var slug = base
            var n = 2
            while try Company.filter(Column("slug") == slug).fetchCount(db) > 0 {
                slug = "\(base)-\(n)"
                n += 1
            }
            let dir = root.appending(path: slug, directoryHint: .isDirectory)
            try Store.checkWorkspacePlacement(dir.path, others: try String.fetchAll(db, sql: "SELECT workspacePath FROM company"),
                                              dataHome: dataHome)
            var company = Company(
                id: UUID().uuidString, name: name, slug: slug, goal: goal, workspacePath: dir.path,
                status: .running, usageMode: .balanced, priorityWeight: 1, createdAt: createdAt,
                packId: packId, packVersion: packVersion ?? pack.version)
            company.cadence = CadenceKind(rawValue: pack.defaultCadence) ?? .sprint
            // Plan X1 Ruling 72 (replacing 7′'s default): a new company starts on the subscription ("personal mode"): no provider key
            // of its own can exist yet. `brahma secret set` nudges the switch once one is stored.
            company.billingMode = .subscription
            if let staged {
                company.importedFrom = staged.source.importedFrom
                company.importedCommit = staged.head
            }
            try company.insert(db)
            // Directory is created only after the row is in; a failure here rolls the insert back.
            var st = stat()
            let existed = lstat(dir.path, &st) == 0
            if let staged {
                guard !existed else {
                    throw RepoImportError(message: "the workspace folder \(dir.path) already exists; move it away or pick another name")
                }
                try FileManager.default.moveItem(at: staged.directory, to: dir)
            } else {
                // Fix round 1 (Plan S step 0): a folder already there with something in it is never adopted as a workspace
                // (it may be a checkout the owner keeps beside the companies; the engine would reset and clean it). The one
                // exception is a repository Brahma made itself (`SourceTree.isBrahmaManaged`: its exclude lists `.brahma/`),
                // the workspace of a company whose row is gone (a fresh database over the same folder), which is taken back.
                // Either way it must be a real folder (re-review minor 5: a link at `<ws>/<slug>` is refused).
                if existed, SandboxPath.kind(dir.path) != .directory { throw WorkspaceFolderExists(path: dir.path) }
                if existed, !SourceTree.isBrahmaManaged(dir.path) {
                    let entries: [String]
                    do { entries = try SandboxPath.entries(dir.path) } catch { entries = [".unreadable"] }
                    if !entries.isEmpty { throw WorkspaceFolderExists(path: dir.path) }
                }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            do {
                // The engine's git output for this init goes under the data home (A-I1b), never the shared per-user temp dir.
                let git = GitWorkspace(root: dir, exportHome: dataHome)
                try git.ensureRepo()
                // The head the engine expects `main` to have (the engine's one automatic record, Plan 4a B6); a symbolic `main` is
                // never the engine's and is not recorded: the main guard alerts the owner, who adopts a plain branch.
                if let head = try git.head(of: GitWorkspace.mainRef), try !git.mainIsSymbolic() {
                    try db.execute(sql: "UPDATE company SET mainCommit = ? WHERE id = ?", arguments: [head, company.id])
                    company.mainCommit = head
                }
            } catch {
                // Plan S final minors (4): under the canonical root `dir` was built from, so a root behind the owner's link
                // is cleaned up too (the root as given would name another path: refused, the folder left behind).
                if !existed { RepoImport.remove(dir, under: root) }
                let detail: String
                if case GitError.failed(_, _, let stderr) = error { detail = stderr } else { detail = "\(error)" }
                throw StoreError.gitRequired(detail)
            }
            do {
                if let staged {
                try Store.markImported(db, companyId: company.id, source: staged.source.taintSource,
                                       profile: company.permissionProfile.rawValue, now: createdAt)
            }
                try Store.insertChannel(db, companyId: company.id, name: "general", kind: .channel, members: ["owner"], now: createdAt)
                // Plan ML: the pack's handbook sections, from the first moment the company exists.
                try ensureHandbookSkeleton(db: db, companyId: company.id, now: createdAt)
            } catch {
                // The insert rolls back; an adopted import does not stay behind as a workspace no company owns.
                if staged != nil { RepoImport.remove(dir, under: root) }
                throw error
            }
            return company
        }
    }

    public func companies() throws -> [Company] {
        try writer.read { db in try Company.order(Column("createdAt"), Column.rowID).fetchAll(db) }
    }

    public func company(id: String) throws -> Company? {
        try writer.read { db in try Company.fetchOne(db, key: id) }
    }

    /// Whole-row update of the owner-editable fields. `mainCommit`, `pendingMainCommit` and `autoMergeCount` belong to the
    /// engine and are never overwritten from a copy; `autoMergeSmall` changes only through `setAutoMergeSmall` (which takes
    /// back pending auto-approvals) and `autonomy` only through `setAutonomy` (the owner principal): final wave B3, item 28 —
    /// a copy's values for either are dropped, so this path can't bypass their guards. Owner only (interim agent-process refusal
    /// until Plan S threads the principal).
    public func updateCompany(_ c: Company) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            var kept = c
            let row = try Row.fetchOne(db, sql: """
                SELECT mainCommit, pendingMainCommit, autoMergeCount, autoMergeSmall, name, goal FROM company WHERE id = ?
                """, arguments: [c.id])
            // A name or goal this update changes is capped (an older over-cap value it leaves alone stays).
            if (row?["name"] as String?) != c.name || (row?["goal"] as String?) != c.goal { try Store.checkCompanyText(name: c.name, goal: c.goal) }
            kept.mainCommit = row?["mainCommit"]
            kept.pendingMainCommit = row?["pendingMainCommit"]
            kept.autoMergeCount = row?["autoMergeCount"] ?? 0
            kept.autoMergeSmall = row?["autoMergeSmall"] ?? false
            // The sandbox settings change only through `updateSandbox` (validated); a copy never overwrites them.
            if let stored = try Company.fetchOne(db, key: c.id) {
                // Item 28: the autonomy preset is `setAutonomy`'s alone (the owner principal).
                kept.autonomy = stored.autonomy
                kept.permissionProfile = stored.permissionProfile
                kept.roleProfiles = stored.roleProfiles
                kept.allowedDomains = stored.allowedDomains
                kept.webDomains = stored.webDomains
                kept.allowLocalBinding = stored.allowLocalBinding
                kept.networkClosed = stored.networkClosed
                kept.toolchainReadPaths = stored.toolchainReadPaths
                kept.ultraShare = stored.ultraShare
                // The smoke check and the red-main bug change only through `setSmokeCheck` and the engine's smoke runs.
                kept.smokeCheck = stored.smokeCheck
                kept.smokeCheckSetById = stored.smokeCheckSetById
                kept.redBugItemId = stored.redBugItemId
                // The merge queue's settings change only through their own setters and the engine's merge writes (Plan 4a).
                kept.mainCheck = stored.mainCheck
                kept.mainCheckSetById = stored.mainCheckSetById
                kept.mergeBatchSize = stored.mergeBatchSize
                kept.mergeStrategy = stored.mergeStrategy
                kept.mergeHold = stored.mergeHold
                // Set once at creation (Task 14).
                kept.importedFrom = stored.importedFrom
                kept.importedCommit = stored.importedCommit
                // Billing changes only through its owner-only setters (Plan X1).
                kept.billingMode = stored.billingMode
                kept.unattendedSubscription = stored.unattendedSubscription
                kept.unattendedSubscriptionAt = stored.unattendedSubscriptionAt
                // The landing mode changes only through `setLanding` (Plan X8).
                kept.landing = stored.landing
                kept.engineMerge = stored.engineMerge
            }
            try kept.update(db)
        }
    }

    // MARK: Agents

    public func hire(companyId: String, name: String, role: String, model: String,
                     managerId: String? = nil, team: String? = nil) throws -> Agent {
        try ProcessRole.refuseInAgentProcess()  // final wave B3 (item 28): an owner's hire, never from an agent process
        try retirePreexistingLab(companyId: companyId, handle: name)
        do {
            return try writer.write { db in
                try Store.hire(db: db, companyId: companyId, name: name, role: role, model: model,
                               managerId: managerId, team: team, now: Store.now())
            }
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
            throw StoreError.duplicateName
        }
    }

    /// Task 10b (round 2c): a hire never adopts a per-agent place that is already there. Without a sandbox (Workspace, Full)
    /// any agent can create another handle's places before that handle is hired. Each one found (`.brahma/labs/<h>`,
    /// `.brahma/home/<h>`, `.brahma/notes/agents/<h>.md`, `.brahma/bin/shell-<h>.sh`) is moved, unread and without following a
    /// link, into `.brahma/trash/<h>/<stamp>-<id>-<kind>`; one owner alert lists what was moved; the lab, home and notes file
    /// are created fresh and empty (the shell prefix is written at the agent's first sandboxed turn). Only for a valid handle
    /// no agent of the company holds yet: an existing agent's places are never touched. A place that cannot be moved aside
    /// refuses the hire. Blocking (file moves); call it outside a write transaction.
    func retirePreexistingLab(companyId: String, handle raw: String, now: Date = Store.now()) throws {
        let handle = raw.lowercased()
        guard handle.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil,
              let company = try company(id: companyId), try agent(companyId: companyId, name: handle) == nil else { return }
        let ws = URL(fileURLWithPath: company.workspacePath, isDirectory: true).resolvedForSandbox
        let places: [(kind: String, relative: String)] = [
            ("lab", ".brahma/labs/\(handle)"), ("home", ".brahma/home/\(handle)"),
            ("notes", ".brahma/notes/agents/\(handle).md"), ("bin", ".brahma/bin/shell-\(handle).sh"),
        ]
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "")
        let batch = String(UUID().uuidString.prefix(8))
        var moved: [String] = []
        var failed: String?
        for place in places {
            let url = ws.appending(path: place.relative)
            guard SandboxPath.kind(url.path) != .missing else { continue }
            let name = "\(stamp)-\(batch)-\(place.kind)"
            if case .removed? = try? EngineFiles.moveNoFollow(url, under: ws, toDirectory: ".brahma/trash/\(handle)", name: name) {
                moved.append("\(place.relative) → .brahma/trash/\(handle)/\(name)")
            } else {
                failed = place.relative
                break
            }
        }
        if !moved.isEmpty || failed != nil {
            let what = moved.isEmpty ? "" : " Brahma moved, unread: " + moved.joined(separator: "; ") + "."
            let refusal = failed.map { " \($0) could not be moved aside, so @\(handle) was not hired." } ?? " The new agent gets fresh, empty places."
            try? EngineAlerts.raise(store: self, text: "Before @\(handle) was hired in \(company.name), something had already created its "
                                    + "places.\(what)\(refusal) Check what put them there: on the Workspace and Full profiles any agent can "
                                    + "write another's places.", now: now, reason: "pre-hire-places:\(company.id):\(handle):\(batch)",
                                    scope: .company(company.id))
        }
        if let failed { throw WorkError.conflict("\(failed) already exists and could not be moved aside; nothing was hired") }
        guard !moved.isEmpty else { return }
        _ = try EngineFiles.directory(workspace: ws, ".brahma/labs/\(handle)", mode: 0o700)
        _ = try EngineFiles.directory(workspace: ws, ".brahma/home/\(handle)", mode: 0o700)
        if case .missing = try EngineFiles.entry(workspace: ws, dir: ".brahma/notes/agents", name: "\(handle).md") {
            _ = try EngineFiles.create(Data(), workspace: ws, dir: ".brahma/notes/agents", name: "\(handle).md", mode: 0o600)
        }
    }

    /// Ruling C7a-1: the handles of the engine's own speakers (the owner, Brahma, its concierge), which no agent may take.
    public static let reservedSpeakerHandles: Set<String> = ["concierge", "brahma", "owner"]

    /// Whether `name` reads as a reserved speaker handle in any spelling: NFKC with case, width and accents folded, Cyrillic and
    /// Greek lookalikes as Latin (`OwnerImpersonation.confusables`), `-`, `_`, `.`, spaces and format characters dropped, then
    /// both it and the reserved handles reduced to one confusables skeleton (fix round 1, M-5): `1`, `l`, `|`, `!` and `i` are
    /// one letter; so are `0`/`o`, `3`/`e`, `4`/`@`/`a`, `5`/`$`/`s`, `7`/`t`, `6`/`8`/`b`, `9`/`g`, `rn`/`m` and `vv`/`w`.
    /// `concierge-helper` is not reserved; `сoncierge` (Cyrillic с) and `conc1erge` are.
    public static func isReservedHandle(_ name: String) -> Bool {
        let folded = name.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var latin = ""
        for scalar in folded.unicodeScalars {
            let mapped = OwnerImpersonation.confusables[scalar] ?? scalar
            for ch in String(mapped).lowercased() {
                if ch == "-" || ch == "_" || ch == "." || ch.isWhitespace || ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .format }) {
                    continue
                }
                latin.append(ch)
            }
        }
        let shape = handleSkeleton(latin)
        return reservedSpeakerHandles.contains { handleSkeleton($0) == shape }
    }

    /// One shape per group of characters that read alike in a handle (see `isReservedHandle`).
    static func handleSkeleton(_ s: String) -> String {
        let one: [Character: Character] = ["1": "i", "l": "i", "|": "i", "!": "i", "0": "o", "3": "e", "4": "a", "@": "a", "5": "s", "$": "s",
                                           "7": "t", "6": "b", "8": "b", "9": "g"]
        let mapped = String(s.map { one[$0] ?? $0 })
        return mapped.replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
    }

    /// `reserved` lets `applyOrg` and `fillVacancy` hire into a handle an open vacancy holds; everyone else is refused.
    static func hire(db: Database, companyId: String, name: String, role: String, model: String, managerId: String?,
                     team: String?, now: Date, honoringVacancy: Bool = false) throws -> Agent {
        let handle = name.lowercased()
        guard handle != "owner", handle != "system", handle != "here", handle != "team",
              handle.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil,
              // `try-` names the owner's extension trials (10b, S29), never a team member.
              !ExtensionTry.isReservedHandle(name),
              // Ruling C7a-1: the engine's own speakers, in any spelling.
              !isReservedHandle(name)
        else { throw StoreError.invalidName }
        if !honoringVacancy,
           try OrgVacancy.filter(Column("companyId") == companyId && Column("handle") == handle && Column("filledAt") == nil)
            .fetchCount(db) > 0 {
            throw StoreError.duplicateName
        }
        let agent = Agent(
            id: UUID().uuidString, companyId: companyId, name: handle, role: role, model: model,
            sessionId: UUID().uuidString, sessionStarted: false, state: .sleeping,
            blocker: nil, requestedBlocker: nil, paused: false, readySince: nil, createdAt: now,
            managerId: managerId, team: team)
        try agent.insert(db)
        if let general = try Channel.filter(Column("companyId") == companyId && Column("name") == "general").fetchOne(db) {
            try ChannelMember(channelId: general.id, member: agent.id).insert(db, onConflict: .ignore)
        }
        return agent
    }

    public func agent(id: String) throws -> Agent? {
        try writer.read { db in try Agent.fetchOne(db, key: id) }
    }

    public func agent(companyId: String, name: String) throws -> Agent? {
        try writer.read { db in
            try Agent.filter(Column("companyId") == companyId && Column("name") == name.lowercased()).fetchOne(db)
        }
    }

    public func agents(companyId: String? = nil, states: Set<AgentState>? = nil) throws -> [Agent] {
        try writer.read { db in
            var request = Agent.order(Column("createdAt"), Column.rowID)
            if let companyId { request = request.filter(Column("companyId") == companyId) }
            if let states { request = request.filter(states.map(\.rawValue).contains(Column("state"))) }
            return try request.fetchAll(db)
        }
    }

    /// Whole-row upsert, for tests only: production code must write single columns or go through `transition`,
    /// because MCP server processes update agent rows concurrently.
    func save(_ agent: Agent) throws {
        try writer.write { db in try agent.save(db) }
    }
}

/// A settable timeout shared by a store's git workspaces.
final class GitOutputLimit: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 32 * 1024 * 1024
    var bytes: Int { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

/// Tests only: called by the merge queue with each ref's name right before its stop check (`MergeQueue`), so a test can
/// raise the owner's stop at exactly that seam.
final class MergeRefProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var body: (@Sendable (String) -> Void)?
    func set(_ new: (@Sendable (String) -> Void)?) { lock.withLock { body = new } }
    func call(_ ref: String) { lock.withLock { body }?(ref) }
    private var failing: Set<String> = []
    /// Tests only: the named step reports a failure the next time it asks (`fails`), as if git could not run there.
    func failOn(_ steps: Set<String>) { lock.withLock { failing = steps } }
    func fails(_ step: String) -> Bool { lock.withLock { failing.contains(step) } }
}

/// Plan S final minors (6): the engine's extension staging area a declined ask's staged folder may be removed from:
/// `<data home>/extensions/staging`, or for an in-memory store (no data home) the one its owner names (tests: their world's
/// paths); nil, nothing is removed. Never taken from the path being removed.
final class ExtensionStagingRoot: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?
    var url: URL? { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

final class GitLockTimeout: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ seconds: TimeInterval = 10) { value = seconds }
    var seconds: TimeInterval { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

/// The C `close(2)`, for code inside `Store` where `Store.close()` (the database) shadows it.
func closeDescriptor(_ fd: Int32) { _ = close(fd) }
