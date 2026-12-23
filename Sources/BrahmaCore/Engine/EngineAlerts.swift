import Foundation
import GRDB

/// Messages the engine must put in front of the owner. Each also files one `engineAlert` ask per reason in each company it
/// reaches (a repeat for the same reason changes nothing); the ask answers itself with "resolved" when the hold ends
/// (`Store.clearHold`, or a hold of a higher precedence replacing it).
public enum EngineAlerts {
    /// The reason that keys the alert ask when the caller names none and there is no hold.
    static let generalReason = "doctor"

    /// A system DM to `owner`, an `ActivityEvent(.error)` and the `engineAlert` ask in each company `scope` names, inside the
    /// caller's transaction. `reason` defaults to the current engine hold's reason. `scope` is required (spec §6.7): `.company`
    /// reaches that company only, and an unknown id throws `WorkError.notFound` (nothing is written); `.allCompanies` reaches
    /// every company, for a named engine-wide reason. No `@handle` in `text` reaches anyone: it may hold a file's name, a git
    /// error or an outside service's words, and an agent that chose one must not wake or inform another with it.
    public static func raise(store: Store, db: Database, text: String, now: Date, reason: String? = nil,
                             scope: AlertScope) throws {
        let router = MessageRouter(store: store)
        let text = try store.redact(text)
        let key = try reason ?? EngineHold.fetchOne(db, key: 1)?.reason.rawValue ?? generalReason
        let companies: [Company]
        switch scope {
        case .company(let id):
            guard let company = try Company.fetchOne(db, key: id) else {
                throw WorkError.notFound("no company \(Store.flat(id, max: 80)) to alert")
            }
            companies = [company]
        case .allCompanies:
            companies = try Company.fetchAll(db)
        }
        for company in companies {
            try router.sendDM(db: db, companyId: company.id, from: .system, to: "owner", text: text, now: now, parseMentions: false)
            try ActivityEvent(companyId: company.id, agentId: nil, turnId: nil, kind: .error, text: text, createdAt: now).insert(db)
            try store.fileEngineAlert(db, company: company, reason: key, text: text, now: now)
        }
    }

    public static func raise(store: Store, text: String, now: Date, reason: String? = nil, scope: AlertScope) throws {
        try store.writer.write { db in try raise(store: store, db: db, text: text, now: now, reason: reason, scope: scope) }
    }

    /// The reason that keys the alert the model gateway raises when a provider record breaks the provider rules
    /// (`ProviderHost.validate`, Ruling X1-38): a key bound to another host, a base URL off the pinned-host rules.
    public static let providerRecordReason = "provider-record"

    /// The reason of one provider's record alert (Plan X1 Task 14, from Task 11): `provider-record:<provider>`, so each refused
    /// provider has its own ask subject.
    public static func providerRecordReason(_ provider: String) -> String { "\(providerRecordReason):\(provider)" }

    /// The reason of the alert that a provider fails one company's turns (`Orchestrator.noteProviderOutcome`).
    static func providerTurnsReason(companyId: String, provider: String) -> String { "provider-turns:\(companyId):\(provider)" }

    /// The reason that keys the alert of a quarantined gateway config dir (`GatewayConfigDir.prepare`, Plan X1 Ruling 63).
    public static let gatewayConfigReason = "gateway-config"

    /// The reason that keys the alert of a gateway shell prefix area that failed its per-turn check (`GatewayShellPrefix.verify`,
    /// Plan X1 Ruling X1-42): not the directory established at engine start, a link, another owner, another mode or spelling.
    public static let gatewayPrefixReason = "gateway-prefix"

    /// The reason that keys the alert about an engine file under `.brahma/` that was a link or not a regular file.
    public static let engineFileReason = "engine-file"

    /// The reason that keys the alert of a failed or pending sandbox check of the installed Claude Code (Task 3's canary raises
    /// it with this constant). The app's "Sandbox check failed or pending for claude <v>" banner shows while that ask is open.
    public static let sandboxCheckReason = "sandbox-check"

    /// The `subjectId` of the `engineAlert` ask filed for `reason` (what the app compares against).
    public static func askSubject(reason: String) -> String { Store.engineAlertKey(reason) }

    static func engineFileText(_ problem: UnsafeEngineFile) -> String {
        "The engine refused to write through \(Store.flat(problem.path, max: 400)): it \(problem.problem). Something in the "
            + "workspace (an agent, or another program) put it there; nothing outside the workspace was written. Check the file."
    }
}

extension Store {
    /// Raises the engine alert for a link or odd file found where the engine keeps its own files, in the caller's transaction.
    func alertEngineFile(db: Database, _ problem: UnsafeEngineFile, companyId: String, now: Date) throws {
        try EngineAlerts.raise(store: self, db: db, text: EngineAlerts.engineFileText(problem), now: now,
                               reason: EngineAlerts.engineFileReason, scope: .company(companyId))
    }

    /// The same in its own transaction; never throws (the alert is best effort, the caller reports its own error).
    func alertEngineFile(_ problem: UnsafeEngineFile, companyId: String, now: Date = Store.now()) {
        try? writer.write { db in try alertEngineFile(db: db, problem, companyId: companyId, now: now) }
    }
}

extension Store {
    /// `main` at `commit` tracks one of Brahma's own folders (an older engine landed it), so every change that keeps it is sent
    /// back: the owner reads what to do, one command (`takeOutOfMain`). One alert per such commit while it is open; the owner's take-out or
    /// adopt closes it. With landing by pull requests the local `main` only follows the remote's, so it is mended there, and the
    /// command, which moves nothing local then, names the commit.
    func tellMainTracksEngineNames(_ names: [String], commit: String, company: Company, now: Date) throws {
        let pr = company.landing == .pr
        try alertOwnerWhilePending(
            companyId: company.id, reason: Self.mainEngineNamesReason(company.id, commit),
            text: "\(Store.flat(company.name, max: 100)): main at \(commit.prefix(7)) \(GitWorkspace.engineNamesFault(names)). Until it is taken out, every other change is "
                + "sent back. Run \(Self.takeOutCommand(company, pr ? commit : nil)): "
                + (pr ? "it prints the line that pushes the mended commit for a pull request. Leave the local main as it is: it follows by itself at the next fetch."
                      : "it takes out that folder and nothing else, and leaves your own work in the main checkout as it is. Or give an agent a work item for it."),
            now: now)
    }

    /// The same for the queue, which goes on whatever becomes of it. Never throws.
    func alertMainTracksEngineNames(_ names: [String], commit: String, company: Company, now: Date) {
        bestEffort("telling the owner that main tracks an engine folder") { try tellMainTracksEngineNames(names, commit: commit, company: company, now: now) }
    }

    /// Files in Brahma's own folders that `main` at `commit` tracked, and that `main` goes on (or back) without. Those removed are
    /// an event in the activity; for those that stay, one alert per such `main` and set of paths while it is open. Hooks come
    /// first (`GitWorkspace.whatRunsFirst`), twenty paths at most. Never throws.
    func tellOfEngineFolderFiles(_ what: GitWorkspace.EngineFolderFiles, paths: [String], commit: String, companyId: String, now: Date = Store.now()) {
        bestEffort("telling what became of files in the engine's folder") {
            let name = Store.flat(try company(id: companyId)?.name ?? companyId, max: 100), at = commit.prefix(7)
            let shown = paths.prefix(20).map { Store.quoted($0, max: 200) }.joined(separator: ", ") + (paths.count > 20 ? " and \(paths.count - 20) more" : "")
            let text: String
            switch what {
            case .removed:
                try writer.write { db in
                    try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .merge,
                                      text: "main at \(at) had files in Brahma's own folder; removed, unchanged as they were: \(shown)", createdAt: now).insert(db)
                }
                return
            case .changed:
                text = "\(name): main at \(at) had files in Brahma's own folder. These are no longer what main had, so Brahma did not "
                    + "remove them: \(shown). Do not run any of them. Look at each and delete it."
            case .replaced:
                text = "\(name): main was at \(at), a commit that is not Brahma's, with files in Brahma's own folder. main goes on without them, and "
                    + "Brahma removes none of them, because some may be its own: \(shown). Do not run any of them. Look at each, and "
                    + "delete what neither you nor Brahma put there."
            case .restored:
                text = "\(name): main was moved to \(at) outside Brahma, and that commit has files in Brahma's own folder. Brahma puts main "
                    + "back and removes none of them, because some may be its own: \(shown). Do not run any of them. Look at each, and "
                    + "delete what neither you nor Brahma put there."
            }
            try alertOwnerWhilePending(companyId: companyId, reason: "engine-folder:\(companyId)@\(commit):\(StableHash.fnv1a64(paths.joined(separator: "\n")))",
                                       text: text, now: now)
        }
    }

    /// `CompanyHooks.install` failed. Where git may still look at the folder an older engine used, what is planted there still runs
    /// as the owner, who is told, once while that alert is open. Never throws. Blocking (engine git).
    func tellIfOlderHooksRun(git: GitWorkspace, layout: SandboxLayout, company: Company, error: any Error, now: Date) {
        bestEffort("telling the owner that git still looks at the older hooks folder") {
            let older = layout.workspace.appending(path: CompanyHooks.olderFolder).path
            var named: String?   // one that cannot be read may be the older folder
            bestEffort("reading core.hooksPath") { named = try git.hooksPath() }
            guard SandboxPath.kind(older) != .missing, named != layout.hooksDir.path, named != CompanyHooks.noHooks else { return }
            try alertOwnerWhilePending(companyId: company.id, reason: "hooks-folder:\(company.id)", text: """
                \(Store.flat(company.name, max: 100)): Brahma could not move git's hooks to their new folder (\(Store.flat("\(error)", max: 300))). \
                Until it can, git may still run what is in \(Store.quoted(older, max: 400)) as you. Look there, and delete what is not Brahma's. Brahma tries \
                again each time it starts.
                """, now: now)
        }
    }

    /// What a sweep found in the way of git in a company's repository and could not take away (`stuck`; none: an open alert answers
    /// itself with "resolved"): a log line at each sweep, and one owner alert while that alert is open. Never throws.
    func noteGitLeftovers(_ stuck: [UnsafeEngineFile], company: Company, now: Date) {
        bestEffort("telling the owner what holds git in a company's repository") {
            let reason = "git-leftovers:\(company.id)"
            guard !stuck.isEmpty else { return try writer.write { db in try resolveEngineAlerts(db, reasons: [reason], now: now) } }
            var seen: Set<String> = []
            let each = stuck.map { Store.flat("\($0)", max: 300) }.filter { seen.insert($0).inserted }
            let shown = each.prefix(5).joined(separator: "; ") + (each.count > 5 ? "; and \(each.count - 5) more" : "")
            FileHandle.standardError.write(Data("brahma: \(Store.flat(company.name, max: 100)): left in the way of git: \(shown)\n".utf8))
            try alertOwnerWhilePending(companyId: company.id, reason: reason, text: """
                \(Store.flat(company.name, max: 100)): something in the way of git in this company's repository could not be taken away: \(shown). \
                Until it is gone, git may refuse to change branches there, for you and for Brahma, and unsaved work of an item can wait in its worktree. \
                See that no git command is running there, then delete a file that ends in .lock, or make the folder writable for you again. \
                Brahma tries again every minute, and this alert closes by itself.
                """, now: now)
        }
    }

    /// The reason that keys a company's alert about git checkouts the engine could not set up.
    static func worktreeSetupAlertReason(_ companyId: String) -> String { "worktree-setup:\(companyId)" }

    /// A git checkout the engine needed could not be made (an item's worktree for a claim, a dispatch, a lease turn or a review;
    /// a submission's check checkout). That is the engine's fault, never the work's: the caller defers or retries the work
    /// (a check is recorded inconclusive), and here it is made loud: a log line and one owner alert per company while that alert
    /// stays open. Failures that file their own alert add none: git refused to run in the repository (its config), or `main`
    /// changed outside Brahma. Nor does a git that was stopped at its bound (`GitTimedOut`): the log line alone, and the work is
    /// tried again. Returns whether an alert was raised; never throws.
    @discardableResult
    func noteWorktreeSetupFailure(companyId: String, what: String, error: any Error, now: Date = Store.now()) -> Bool {
        FileHandle.standardError.write(Data("brahma: could not set up \(what): \(error)\n".utf8))
        if let git = error as? GitError, git.isRepositoryRefusal { return false }
        if GitError.isRepositoryRefusal(text: "\(error)") { return false }
        if let work = error as? WorkError, work.message == Store.mainChangedMessage { return false }
        if error is GitTimedOut { return false }
        let reason = Store.worktreeSetupAlertReason(companyId)
        let raised = try? writer.write { db -> Bool in
            guard let company = try Company.fetchOne(db, key: companyId) else { return false }
            let open = try Ask.filter(Column("companyId") == companyId && Column("kind") == AskKind.engineAlert
                                      && Column("status") == AskStatus.pendingOwner.rawValue
                                      && Column("subjectId") == Store.engineAlertKey(reason)).fetchCount(db)
            guard open == 0 else { return false }
            let text = "Brahma could not set up a git checkout in \(company.name) (\(what)): \(Store.flat("\(error)", max: 400)). "
                + "This is Brahma's own fault, not the work's: nothing was counted against it and Brahma tries again. If it keeps "
                + "happening, run `git worktree list` in \(Store.flat(company.workspacePath, max: 200)) and look at .git/worktrees. "
                + "If this message names a worktree of your own whose folder you deleted, run `git worktree remove <that folder>` in the "
                + "workspace; if you had locked it, run `git worktree unlock <that folder>` first."
            try EngineAlerts.raise(store: self, db: db, text: text, now: now, reason: reason, scope: .company(companyId))
            return true
        }
        return raised ?? false
    }

    /// A git checkout was just made: the company's open worktree-setup alert (if any) answers itself with "resolved". A later
    /// failure raises it again. Never throws.
    func noteWorktreeSetupSuccess(companyId: String, now: Date = Store.now()) {
        try? writer.write { db in
            try resolveEngineAlerts(db, reasons: [Store.worktreeSetupAlertReason(companyId)], now: now)
        }
    }
}
