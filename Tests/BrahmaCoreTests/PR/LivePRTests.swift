import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 Task 11, spec §10 row 8 (1) `LivePR/branchProtection`. Owner-run only, against the owner's own test repository —
/// never by the test scripts, never by an agent:
///
///     BRAHMA_LIVE=1 BRAHMA_LIVE_GITHUB_REPO=<owner>/<repo> BRAHMA_LIVE_GITHUB_TOKEN=<engine token> \
///     BRAHMA_LIVE_GITHUB_TEAMMATE_TOKEN=<teammate token> swift test --filter LivePRTests
///
/// The repository (see `docs/runtimes/pr-mode.md`, "Live acceptance"): private; `main` protected with one required status
/// check `check` (the workflow `brahma-live-check`, which fails while `live/RED` exists in the PR head) and one required
/// approving review; squash merges allowed. The engine token is the connecting account's fine-grained token (contents and pull
/// requests read and write, issues read and write, checks and metadata read). The teammate is a second account the owner
/// controls, a collaborator with write access that is allowed to bypass the pull-request rule on `main` (for the second leg's
/// direct push only). The test cleans up its own `brahma/` branches and issues; the merged change (`live/<run>.txt`) stays.
///
/// What it proves, end to end over the real API and git: an imported issue becomes an item; its verified commit is pushed only
/// to `brahma/…` and a PR opens (owner cards approved as the owner would); while the required check is red Brahma does not
/// merge; after the check passes and the teammate approves, `--engine-merge` produces the merge card and the approved merge
/// lands; the remote `main` is fetched and the company stays untainted (route (c): the merged head is the verified
/// `pushedSHA`). Second leg: the teammate pushes an unsigned commit straight to `main` → the company is marked `import: github`.
///
/// The merge queue's local verification is not re-run here (its tests cover it): the test hands the commit off as the queue
/// does (`handedToPR` with its base), and the landing machine, `PRStep`, `IssueImportStep` and `RemoteMain` run unchanged.
@Suite(.scratch, .serialized, .enabled(if: LiveGitHubWorld.enabled))
struct LivePRTests {
    @Test(.timeLimit(.minutes(30))) func branchProtection() async throws {
        let w = try await LiveGitHubWorld.make()
        try await w.running {
            try w.store.setLanding(.pr, engineMerge: true, companyId: w.company.id, owner: OwnerPrincipal.test)

            // An issue by the connecting (trusted) account becomes an item.
            let issue = try await w.api.createIssue(w.repo, title: "Live PR test \(w.run)", body: "Add live/\(w.run).txt.", labels: [w.label])
            w.issues.append(issue)
            let item = try await w.importedItem(issue)
            #expect(item.originTrusted && !item.carriesTaint, "the connecting account's issue is trusted")
            try w.own(item)

            // First push: the required check fails (live/RED is in the head). Brahma does not merge.
            let red = try w.commit(["live/\(w.run).txt": "\(w.run)\n", "live/RED": "red\n"])
            try await w.handOff(item, red)
            let opened = try await w.untilLanding(item, "the PR opens") { $0.state == .open && $0.prNumber != nil }
            let number = try #require(opened.prNumber)
            #expect(opened.branch.hasPrefix("brahma/"), "\(opened.branch)")
            #expect(try await w.api.branch(w.repo, name: opened.branch)?.sha == red, "only the verified commit is on the branch")
            let failed = try await w.untilLanding(item, "the required check fails") { $0.state == .checksFailed }
            #expect(failed.state != .mergeable && failed.state != .merging && failed.mergedSHA == nil)
            #expect(try await w.api.pull(w.repo, number: number)?.merged == false, "Brahma merged while the required check was red")

            // The resubmit (live/RED gone) goes to the same branch; the check passes; the teammate approves on the head.
            try w.reopen(item)
            let green = try w.commit(["live/\(w.run).txt": "\(w.run)\n"])
            try await w.handOff(item, green)
            _ = try await w.untilLanding(item, "the resubmit is on the PR") { $0.state == .open && $0.pushedSHA == green }
            #expect(try await w.api.pull(w.repo, number: number)?.headSHA == green)
            try await w.teammate.approve(w.repo, number: number, sha: green)
            _ = try await w.untilLanding(item, "GitHub says mergeable") { $0.state == .mergeable || $0.state == .merging || $0.state == .merged }

            // --engine-merge: the merge card first; approved, the merge lands.
            let merged = try await w.untilLanding(item, "the approved merge lands") { $0.state == .merged }
            #expect(w.approvedActions.contains(GitHubActionType.mergePR.name), "no merge card was approved: \(w.approvedActions)")
            #expect(try await w.api.pull(w.repo, number: number)?.merged == true)
            #expect(merged.mergedSHA != nil)

            // The remote main comes back; route (c) keeps the company untainted.
            await w.machine.complete(itemId: item.id)
            #expect(try w.store.workItem(id: item.id)?.status == .done)
            #expect(try w.store.importTaint(companyId: w.company.id) == nil, "the engine-landed merge tainted the company")
            #expect(try w.store.prFirstPushPassRate(companyId: w.company.id) == PRFirstPushPassRate(passed: 0, total: 1))

            // Second leg: an unsigned commit pushed straight to main by the teammate → import: github.
            try w.teammatePushesUnsignedToMain()
            _ = try await w.remoteMain.fetch(companyId: w.company.id)
            let mark = try w.store.importTaint(companyId: w.company.id)
            #expect(mark?.contains("import: github") == true, "\(String(describing: mark))")
        }
    }
}

/// The live world both live suites share: a data home with one PR-mode company whose repository mirrors the test repository's
/// `main`, the engine's REST adapter (the connecting account) and the teammate's, the landing machine with a granting rules gate
/// (cards approved here as the owner would), `PRStep`, `IssueImportStep` and `RemoteMain`.
final class LiveGitHubWorld: @unchecked Sendable {
    static var environment: [String: String] { ProcessInfo.processInfo.environment }
    static var enabled: Bool {
        environment["BRAHMA_LIVE"] == "1" && environment["BRAHMA_LIVE_GITHUB_REPO"] != nil && environment["BRAHMA_LIVE_GITHUB_TOKEN"] != nil
            && environment["BRAHMA_LIVE_GITHUB_TEAMMATE_TOKEN"] != nil
    }

    let paths: BrahmaPaths
    let store: Store
    let company: Company
    let fx: GitFixture
    let repo: GitHubRepoRef
    let api: LiveGitHubREST
    let teammate: LiveGitHubREST
    let ownerLogin: String
    let teammateLogin: String
    let machine: PRLandingMachine
    let step: PRStep
    let imports: IssueImportStep
    let remoteMain: RemoteMain
    let eng: Agent
    let run = "run-\(UUID().uuidString.prefix(8).lowercased())"
    let label = "brahma-live"
    var base: String
    var issues: [Int] = []
    private(set) var approvedActions: [String] = []
    private let token: String
    private let teammateToken: String

    static func make() async throws -> LiveGitHubWorld {
        let env = environment
        let repo = try #require(GitHubRepoRef.parse(slug: env["BRAHMA_LIVE_GITHUB_REPO"] ?? ""), "BRAHMA_LIVE_GITHUB_REPO is <owner>/<repo>")
        let token = env["BRAHMA_LIVE_GITHUB_TOKEN"] ?? "", teammateToken = env["BRAHMA_LIVE_GITHUB_TEAMMATE_TOKEN"] ?? ""
        let api = LiveGitHubREST(token: token), teammate = LiveGitHubREST(token: teammateToken)
        let info = try await api.repo(repo)
        #expect(info.visibility == "private", "the live test repository must be private")
        return try await LiveGitHubWorld(repo: repo, token: token, teammateToken: teammateToken, api: api, teammate: teammate,
                                         ownerLogin: try await api.viewerLogin(), teammateLogin: try await teammate.viewerLogin())
    }

    private init(repo: GitHubRepoRef, token: String, teammateToken: String, api: LiveGitHubREST, teammate: LiveGitHubREST,
                 ownerLogin: String, teammateLogin: String) async throws {
        self.repo = repo; self.token = token; self.teammateToken = teammateToken; self.api = api; self.teammate = teammate
        self.ownerLogin = ownerLogin; self.teammateLogin = teammateLogin
        let home = try tempDir()
        paths = BrahmaPaths(home: home.appending(path: "home"), workspaces: home.appending(path: "ws"))
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        store = try Store(path: paths.database.path, migrations: .apply)
        company = try store.createCompany(name: "Live", goal: "g", workspacesRoot: paths.workspaces)
        fx = GitFixture(existing: URL(fileURLWithPath: company.workspacePath, isDirectory: true))
        try fx.ws.ensureRepo()
        // The connect step: local main mirrors the remote main (plain git, the token only in this child's environment).
        try fx.git(["fetch", "-q", "--no-tags", repo.pushURL, "+refs/heads/main:refs/brahma/live/main"], env: Self.authEnvironment(token))
        try fx.git(["reset", "-q", "--hard", "refs/brahma/live/main"])
        try fx.git(["update-ref", "-d", "refs/brahma/live/main"])
        base = try fx.git(["rev-parse", "HEAD"])
        try store.recordMainCommit(companyId: company.id, commit: base)
        // The owner's choices: the vault holds the engine token; the trust list starts with the connecting account (decision 18);
        // the issue link with the live label.
        let vault = MemoryVault()
        try store.setSecret(companyId: company.id, name: LandingSwitch.tokenSecretName, value: token, isTest: false, vault: vault)
        _ = try store.reloadRedactorIfNeeded(vault: vault, logFailures: false, force: true)
        try store.addTrustedLogin(ownerLogin, companyId: company.id, owner: OwnerPrincipal.test)
        try store.setIssueLink(IssueLink(companyId: company.id, provider: .github, target: "\(repo.owner)/\(repo.name)", label: label),
                               owner: OwnerPrincipal.test)
        eng = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        let gate = RulesGate(granted: Set([GitHubActionType.pushBranch, .openPR, .comment, .mergePR].map(\.name)))
        let tokenValue = token
        remoteMain = RemoteMain(store: store, paths: paths, github: api, repo: { _ in repo }, token: { _ in
            guard let handle = TokenHandle(value: tokenValue) else { throw SecretError.notFound }
            return handle
        })
        let stage = PushBranchStage(store: store, github: api, gate: NoChannelGate(),
                                    push: GitPush(runner: LivePushRunner(), tempRoot: paths.home.appending(path: "tmp")), blobs: NoBlobPointers(),
                                    token: PushBranchStage.vaultToken(store: store, vault: vault),
                                    knownValues: { [store] in store.knownSecretValues(companyId: $0) })
        machine = PRLandingMachine(store: store, github: api, gate: gate, push: stage, repo: { _ in repo }, remoteMain: remoteMain)
        step = PRStep(store: store, machine: machine)
        imports = IssueImportStep(store: store, github: api)
    }

    /// The store's synchronous write and read (inside an async function the async overloads would be picked).
    static func write(_ store: Store, _ body: (Database) throws -> Void) throws { try store.writer.write(body) }
    static func read<T>(_ store: Store, _ body: (Database) throws -> T) throws -> T { try store.writer.read(body) }

    /// git's environment with a token as an extra header (never in argv, never in a URL).
    static func authEnvironment(_ token: String) -> [String: String] {
        let basic = Data("x-access-token:\(token)".utf8).base64EncodedString()
        return ["GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://github.com/.extraheader",
                "GIT_CONFIG_VALUE_0": "AUTHORIZATION: basic \(basic)"]
    }

    /// The issue as an item, after the import step's poll.
    func importedItem(_ number: Int) async throws -> WorkItem {
        let url = IssueImport.originURL(repo: repo, number: number)
        for _ in 0..<30 {
            await imports.tick(now: Date())
            if let item = try store.itemByOrigin(companyId: company.id, originURL: url) { return item }
            try await Task.sleep(for: .seconds(10))
        }
        throw FakeError(description: "issue #\(number) was not imported")
    }

    /// The item's owner agent is @eng-1 (what a pick-up would make it).
    func own(_ item: WorkItem) throws {
        try store.writer.write { db in try db.execute(sql: "UPDATE workItem SET ownerId = ? WHERE id = ?", arguments: [eng.id, item.id]) }
    }

    /// A commit on `base` with `files` (what the merge queue would have verified).
    func commit(_ files: [String: String]) throws -> String {
        try fx.git(["checkout", "-q", "--detach", base])
        for (p, t) in files { try fx.write(p, t) }
        try fx.git(["add", "-A"])
        try fx.git(["commit", "-q", "-m", "live: \(run)"])
        let sha = try fx.git(["rev-parse", "HEAD"])
        try fx.git(["checkout", "-q", "main"])
        return sha
    }

    /// The merge queue's hand-off (`markHandedToPR`), the item In review, then `begin`.
    func handOff(_ item: WorkItem, _ sha: String) async throws {
        try Self.write(store) { db in
            let n = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM mergeRequest WHERE companyId = ?", arguments: [item.companyId]) ?? 0) + 1
            var request = MergeRequest(companyId: item.companyId, itemId: item.id, number: n, status: .handedToPR, headCommit: sha, enqueuedAt: Date())
            request.baseCommit = base
            request.candidateCommit = sha
            try request.insert(db)
            try db.execute(sql: "UPDATE workItem SET status = 'inReview', mergeState = 'verifying', verifiedCommit = ? WHERE id = ?",
                           arguments: [sha, item.id])
        }
        let fresh = try #require(try store.workItem(id: item.id))
        await machine.begin(item: fresh, verifiedSHA: sha)
    }

    /// The item went back to its owner agent with GitHub's feedback; it is resubmitted as the agent would.
    func reopen(_ item: WorkItem) throws {
        #expect(try store.workItem(id: item.id)?.status == .inProgress, "the failed check did not bring the item back")
    }

    /// Runs the machine, the PR step and the owner's approvals until `done` holds for the landing (≤ 20 minutes).
    @discardableResult
    func untilLanding(_ item: WorkItem, _ what: String, _ done: (PRLanding) -> Bool) async throws -> PRLanding {
        let deadline = Date().addingTimeInterval(20 * 60)
        var now = Date()
        while Date() < deadline {
            try approvePendingCards()
            await machine.advance(itemId: item.id)
            now = max(now.addingTimeInterval(PRStep.maxBackoff + 1), Date())
            await step.tick(now: now)
            if let landing = try store.prLanding(itemId: item.id), done(landing) { return landing }
            try await Task.sleep(for: .seconds(15))
        }
        throw FakeError(description: "timed out waiting: \(what); landing: \(String(describing: try store.prLanding(itemId: item.id)))")
    }

    /// The owner approves every pending `prAction` card (recording which actions).
    func approvePendingCards() throws {
        let pending = try store.writer.read { db in
            try Ask.filter(Column("kind") == AskKind.prAction && Column("status") == AskStatus.pendingOwner.rawValue).fetchAll(db)
        }
        for card in pending {
            let action = try store.writer.read { db in try String.fetchOne(db, sql: "SELECT action FROM prActionApproval WHERE askId = ?", arguments: [card.id]) }
            approvedActions.append(action ?? "?")
            _ = try store.ownerDecide(askId: card.id, approve: true, owner: OwnerPrincipal.test)
        }
    }

    /// The teammate's unsigned commit pushed straight to the remote `main` (plain git, the teammate's token as an extra header).
    func teammatePushesUnsignedToMain() throws {
        let clone = try tempDir().appending(path: "teammate", directoryHint: .isDirectory)
        let auth = Self.authEnvironment(teammateToken)
        try GitFixture.plainGit(["init", "-q", "--initial-branch=main", clone.path], in: try tempDir())
        try GitFixture.plainGit(["fetch", "-q", "--no-tags", repo.pushURL, "+refs/heads/main:refs/heads/main"], in: clone, env: auth)
        try GitFixture.plainGit(["checkout", "-q", "main"], in: clone)
        try "\(run) unsigned\n".write(to: clone.appending(path: "live-unsigned-\(run).txt"), atomically: true, encoding: .utf8)
        try GitFixture.plainGit(["add", "-A"], in: clone)
        try GitFixture.plainGit(["-c", "user.email=\(teammateLogin)@users.noreply.github.com", "commit", "-q", "-m", "live: unsigned \(run)"], in: clone)
        try GitFixture.plainGit(["push", "-q", repo.pushURL, "main:refs/heads/main"], in: clone, env: auth)
    }

    /// Runs `body`, then deletes the run's `brahma/` branches and closes its issues (best effort; reported, never fatal).
    func running(_ body: () async throws -> Void) async throws {
        do { try await body() } catch {
            await cleanUp()
            throw error
        }
        await cleanUp()
    }

    func cleanUp() async {
        let branches: [String]
        do {
            branches = try Self.read(store) { db in
                try String.fetchAll(db, sql: "SELECT branch FROM prLanding WHERE companyId = ?", arguments: [company.id])
            }
        } catch {
            print("live cleanup: the landings could not be read: \(error)")
            branches = []
        }
        for branch in branches where branch.hasPrefix("brahma/") {
            do { try await api.deleteBranch(repo, branch) } catch { print("live cleanup: branch \(branch): \(error)") }
        }
        for n in issues {
            do { try await api.closeIssue(repo, number: n) } catch { print("live cleanup: issue #\(n): \(error)") }
        }
    }
}
