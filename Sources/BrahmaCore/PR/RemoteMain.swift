import Foundation

/// The remote `main` coming back (Plan X8 Task 6, spec §8.5.1 step 7, §8.5.3, §9.4, owner decision 18): the merge queue's and
/// the landing machine's `RemoteMainFetching`.
///
/// `fetch` reads the repository's default branch fresh, fetches it (`GitFetch`: hardened, the token only by the fd-3 helper,
/// its own time and size caps, a quarantine kept only within them), then judges what came:
/// - `rewound`: the company's local `main` (the trusted tip) is not an ancestor of the fetched tip (Ruling 39: an ancestry
///   question git cannot answer throws). The company is marked `import: github (main rewritten at <tip> from <head>)`, the
///   owner is told once, and local `main` is held; `brahma company trust-import` resets it to that tip only while local `main`
///   is still exactly `<head>` (Ruling X8-42, `RepoImport.trust`). A later fetch the remote again contains local `main` in
///   replaces the hold by the plain mark, telling the owner about every untrusted commit that arrived under it.
/// - more than `maxCommits` new commits: nothing is judged or advanced; the owner is told once (per tip) and the fetch throws.
/// - otherwise each new commit, parents before children (`rev-list --topo-order --reverse`), is judged by
///   `TrustList.isTrusted(commit:…)`: GitHub's commit (`author.login`, `committer.login`, `verification.verified`), every PR
///   GitHub associates with it (only that PR's reviews and timeline; `matchesPRHead` from the engine's own repository against
///   the trusted tip and the PR's `base.sha`), this company's engine-landed heads, and its parents (already on the trusted
///   tip, or judged trusted earlier in this fetch). Anything GitHub could not tell is untrusted. A PR timeline event outside
///   the known list (Ruling X8-40) withholds trust, holds the fetch and tells the owner once naming it.
///   Any untrusted commit marks the company `import: github` (never touching `importedFrom`); then — and only then (Ruling 42:
///   every hold above leaves it where it was, so no turn's `git log --all` reaches unjudged content) — `refs/brahma/remote/main`
///   moves to the tip, compare-and-set, and local `main` fast-forwards to it either way, through the merge queue's own path
///   (`GitLock`, the main guard, the pending head, `fastForwardMain`, the recorded head) — the decision is the import's
///   (`RepoImport.stage`): untrusted content may sit on `main` while the company carries the mark that taints every turn until
///   the owner's `trust-import`.
/// Every git step runs on the engine's `Blocking`. Not wired into production (no `GitHubAPI` conformer on this tree): tests
/// wire it through `MergeQueue.wirePR(landing:remoteMain:)` and `PRLandingMachine`.
public actor RemoteMain: RemoteMainFetching {
    /// The most new commits one fetch judges (more: nothing is judged or advanced, the owner is told).
    public static let maxCommits = 500

    let store: Store
    let paths: BrahmaPaths
    let github: any GitHubAPI
    let repo: @Sendable (_ companyId: String) -> GitHubRepoRef?
    let token: @Sendable (_ companyId: String) throws -> TokenHandle
    let fetcher: GitFetch
    let blocking: Blocking
    let clock: @Sendable () -> Date
    /// Companies with a fetch in flight: a second one waits for no one, it throws (callers retry).
    private var busy: Set<String> = []

    public init(store: Store, paths: BrahmaPaths, github: any GitHubAPI, repo: @escaping @Sendable (String) -> GitHubRepoRef?,
                token: @escaping @Sendable (String) throws -> TokenHandle, clock: @escaping @Sendable () -> Date = Store.now) {
        self.init(store: store, paths: paths, github: github, repo: repo, token: token,
                  fetcher: GitFetch(tempRoot: paths.home.appending(path: "tmp", directoryHint: .isDirectory)), blocking: Blocking(), clock: clock)
    }

    init(store: Store, paths: BrahmaPaths, github: any GitHubAPI, repo: @escaping @Sendable (String) -> GitHubRepoRef?,
         token: @escaping @Sendable (String) throws -> TokenHandle, fetcher: GitFetch, blocking: Blocking,
         clock: @escaping @Sendable () -> Date = Store.now) {
        self.store = store; self.paths = paths; self.github = github; self.repo = repo; self.token = token
        self.fetcher = fetcher; self.blocking = blocking; self.clock = clock
    }

    /// Why a fetch did not come to a judged tip.
    public struct Held: Error, Equatable, CustomStringConvertible {
        public let reason: String
        public var description: String { reason }
    }

    // MARK: Fetch

    public func fetch(companyId: String) async throws -> FetchResult {
        guard busy.insert(companyId).inserted else { throw Held(reason: "a fetch of the remote main is already running") }
        defer { busy.remove(companyId) }
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        guard let repo = repo(companyId) else { throw Held(reason: PRLandingMachine.noRepoText) }
        let info = try await github.repo(repo)
        let git = store.gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: companyId)
        let gitDir = URL(fileURLWithPath: company.workspacePath, isDirectory: true).appending(path: ".git", directoryHint: .isDirectory)
        let (fetcher, token, store) = (self.fetcher, self.token, self.store)
        let request = GitFetchRequest(gitCommonDir: gitDir, url: repo.pushURL, branch: info.defaultBranch)

        // The trusted tip and the judged remote ref as they stand, then the fetch.
        let (known, before, outcome) = try await blocking.tryRun { () throws -> (String, String?, GitFetchOutcome) in
            guard let known = try git.head(of: GitWorkspace.mainRef), RemoteCommit.isSHA(known) else {
                throw Held(reason: "the company has no main to compare the remote main with")
            }
            let before = try git.head(of: GitFetch.remoteRef)
            if let before, !RemoteCommit.isSHA(before) { throw Held(reason: "\(GitFetch.remoteRef) names no commit") }
            return (known, before, try fetcher.run(request, token: try token(companyId)))
        }
        let tip: String
        switch outcome {
        case .fetched(let t): tip = t
        case .refused(let why), .failed(let why): throw Held(reason: "the remote main fetch: \(why)")
        case .overCap(let why):
            try alert(company, "remotemain-size:\(companyId)", "\(company.name): \(why). Brahma kept nothing of it and waits; look at "
                      + "what was pushed to \(repo.owner)/\(repo.name)'s \(info.defaultBranch).")
            throw Held(reason: why)
        case .repositoryFull(let why):
            try alert(company, "remotemain-full:\(companyId)", "\(company.name): \(why). Make room or reduce the repository; no PR "
                      + "landing completes until then.")
            throw Held(reason: why)
        }

        // Rewound, the commit cap, the new commits — all from the engine's own repository. Ruling 42: `refs/brahma/remote/main`
        // stays where it was through every hold below; it moves only once every new commit is judged and any mark is written.
        let (rewound, commits) = try await blocking.tryRun { () throws -> (Bool, [String]?) in
            let rewound = try !git.strictlyIsAncestor(known, of: tip)
            let count = try git.newCommitCount(from: known, to: tip)
            guard count <= Self.maxCommits else { return (rewound, nil) }
            return (rewound, try git.newCommits(from: known, to: tip, limit: Self.maxCommits))
        }
        // A rewritten main is marked whatever came with it (fix round 1: ahead of the commit cap).
        if rewound {
            try store.markRemoteMainImported(companyId: companyId, rewrittenAt: tip, from: known,
                                             why: "the remote main was rewritten (now \(tip.prefix(12)); \(known.prefix(12)) is not on it)", now: clock())
            try alert(company, "remotemain-rewound:\(companyId)@\(tip)", "\(company.name): \(repo.owner)/\(repo.name)'s "
                      + "\(info.defaultBranch) was rewritten (now \(tip.prefix(12))); its local main stays at \(known.prefix(12)). Look at "
                      + "it, then brahma company trust-import \(company.name) resets main to it.")
            return FetchResult(newTip: tip, commits: (commits ?? []).reversed(), rewound: true)
        }
        guard let commits else {
            let why = "more than \(Self.maxCommits) new commits arrived on \(repo.owner)/\(repo.name)'s \(info.defaultBranch) (now \(tip.prefix(12)))"
            try alert(company, "remotemain-commits:\(companyId)@\(tip)", "\(company.name): \(why). Brahma judged none of them and "
                      + "moved nothing; look at them on GitHub.")
            throw Held(reason: why)
        }

        // Brahma's own folders never reach `main`: nothing is judged or moved until the remote has taken them out.
        let names = try await blocking.tryRun { tip == known ? [] : try git.engineNames(trackedBy: tip) }
        guard names.isEmpty else {
            let place = "\(repo.owner)/\(repo.name)'s \(info.defaultBranch)"
            try alert(company, "remotemain-engine-names:\(companyId)", "\(company.name): \(place) (now \(tip.prefix(12))) "
                      + "\(GitWorkspace.engineNamesFault(names)). Run \(Store.takeOutCommand(company, tip)): it prints the line that pushes the mended "
                      + "commit for a pull request. The local main stays at \(known.prefix(12)) until then, and no PR landing goes on.")
            throw Held(reason: "\(place) has \(names.map { Store.flat($0, max: 40) }.joined(separator: " and ")) among its files, which is Brahma's own folder")
        }

        // Each new commit judged, parents first.
        let untrusted = try await judge(commits, company: company, repo: repo, defaultBranch: info.defaultBranch, known: known, git: git)
        // Ruling X8-42: the remote main again contains the local one, so a standing rewritten-main hold is over — the plain
        // import mark replaces it (the company stays marked until the owner's trust-import), and every untrusted commit that
        // arrives under it is told to the owner, once per commit.
        let heldRewritten = try store.rewrittenMainHold(companyId: companyId) != nil
        if let first = untrusted.first {
            try store.markRemoteMainImported(companyId: companyId, rewrittenAt: nil, rewriteOver: heldRewritten, why: "\(untrusted.count) commit"
                                             + "\(untrusted.count == 1 ? "" : "s") on the remote main not trusted by the owner's list "
                                             + "(first \(first.prefix(12)))", now: clock())
            if heldRewritten {
                for sha in untrusted {
                    try alert(company, "remotemain-untrusted-held:\(companyId)@\(sha)", "\(company.name): \(sha.prefix(12)) arrived on "
                              + "\(repo.owner)/\(repo.name)'s \(info.defaultBranch) while its rewritten-main hold stood, and the owner's list does "
                              + "not trust it. Look at it before brahma company trust-import \(company.name).")
                }
            }
        } else if heldRewritten {
            try store.markRemoteMainImported(companyId: companyId, rewrittenAt: nil, rewriteOver: true,
                                             why: "the remote main again contains the local main (\(known.prefix(12))); the hold on a rewritten main is over",
                                             now: clock())
        }
        // Judged and marked: the remote ref follows (compare-and-set on the value read before the fetch), then local main.
        if before != tip {
            guard try await blocking.tryRun({ try git.moveRemoteMainRef(to: tip, expecting: before) }) else {
                throw Held(reason: "\(GitFetch.remoteRef) moved while the remote main was judged; nothing was advanced")
            }
        }
        if tip != known { try await advanceMain(company: company, from: known, to: tip, git: git) }
        return FetchResult(newTip: tip, commits: commits.reversed(), rewound: false)
    }

    /// The untrusted commits of `commits` (parents first), judged one by one; trust withheld for anything GitHub could not tell.
    /// Throws `Held` (after one owner alert) for a PR timeline event outside the known list, and (fix round 1) for a trusted
    /// commit whose pull requests could not be read — the X8-40 check is never skipped for content that would advance.
    private func judge(_ commits: [String], company: Company, repo: GitHubRepoRef, defaultBranch: String, known: String,
                       git: GitWorkspace) async throws -> [String] {
        let list = TrustList(logins: try store.trustedLogins(companyId: company.id).map(\.login))
        let landings = try store.engineLandings(companyId: company.id)
        let newSet = Set(commits)
        var trusted: Set<String> = []
        var untrusted: [String] = []
        for sha in commits {
            let parents = try await blocking.tryRun { try git.commitParents(sha) }
            // A parent is trusted when it is on the trusted tip, or a commit of this fetch judged trusted already.
            var trustedParents: Set<String> = []
            for parent in parents {
                if trusted.contains(parent) { trustedParents.insert(parent); continue }
                if !newSet.contains(parent), try await blocking.tryRun({ try git.strictlyIsAncestor(parent, of: known) }) { trustedParents.insert(parent) }
            }
            // A check git could not finish is no proof (Ruling 39).
            let cleanMerge = parents.count == 2 ? await proven { try git.isCleanMerge(sha) } : false
            var base = RemoteCommit(sha: sha, authorLogin: nil, committerLogin: nil, signatureVerified: false, parents: parents,
                                    cleanMerge: cleanMerge)
            if case let gh?? = await readOrNil({ try await self.github.commit(repo, sha: sha) }), gh.sha == sha {
                base.authorLogin = gh.authorLogin; base.committerLogin = gh.committerLogin; base.signatureVerified = gh.verified
            }
            var ok = list.isTrusted(commit: base, approvals: [], engineLanded: [], defaultBranch: defaultBranch, trustedParents: trustedParents)
            // Every merged PR GitHub associates with the commit is read, whatever route trusts it: an unknown timeline event
            // holds the whole fetch (Ruling X8-40).
            let pulls: [GitHubPR]
            do { pulls = try await github.commitPulls(repo, sha: sha) } catch {
                guard !ok else { throw Held(reason: "the pull requests of \(sha.prefix(12)) could not be read: \(Store.flat("\(error)", max: 160))") }
                pulls = []   // untrusted already: nothing a PR could tell changes that, and the mark follows
            }
            for pr in pulls {
                guard pr.mergedAt != nil, pr.baseRef == defaultBranch, RemoteCommit.isSHA(pr.headSHA) else { continue }
                var candidate = base
                candidate.prNumber = pr.number; candidate.prHeadSHA = pr.headSHA; candidate.prMergedAt = pr.mergedAt
                candidate.prBaseRef = pr.baseRef; candidate.prBaseSHA = pr.baseSHA
                // Only this PR's timeline and reviews.
                let reading: TrustList.TimelineReading
                if let events = await readOrNil({ try await self.github.timeline(repo, number: pr.number) }) {
                    reading = TrustList.readTimeline(events)
                } else {
                    reading = .voided("the timeline could not be read")
                }
                if case .unknownEvent(let event) = reading {
                    let why = "PR #\(pr.number) of \(repo.owner)/\(repo.name) has a timeline event Brahma does not know (\(Store.flat(event, max: 60)))"
                    try alert(company, "remotemain-event:\(company.id)#\(pr.number):\(event)", "\(company.name): \(why); Brahma "
                              + "withholds the trust of \(sha.prefix(12)) and holds the remote main until it is known.")
                    throw Held(reason: why)
                }
                candidate.prBaseChanges = TrustList.baseChanges(reading)
                if ok { continue }
                let reviews = await readOrNil({ try await self.github.reviews(repo, number: pr.number) }) ?? []
                if let prBase = pr.baseSHA, RemoteCommit.isSHA(prBase) {
                    let done = trusted
                    candidate.matchesPRHead = await proven {
                        try git.prContentMatches(sha, head: pr.headSHA, base: known, prBase: prBase, otherParentTrusted: { done.contains($0) })
                    }
                }
                // Route (c), Ruling 42 (I2): this company's landing of exactly this PR number, and the commit it pushed is the head.
                let landed = Set(landings.filter { $0.prNumber == pr.number }.map(\.pushedSHA))
                if list.isTrusted(commit: candidate, approvals: reviews, engineLanded: landed, defaultBranch: defaultBranch,
                                  trustedParents: trustedParents) { ok = true }
            }
            if ok { trusted.insert(sha) } else { untrusted.append(sha) }
        }
        return untrusted
    }

    /// A content check on the engine's `Blocking`: true only when git answered yes; a throw is no proof.
    private func proven(_ check: @escaping @Sendable () throws -> Bool) async -> Bool {
        do { return try await blocking.tryRun(check) } catch { return false }
    }

    /// A GitHub read whose failure means "GitHub could not tell" (trust withheld): nil.
    private func readOrNil<T: Sendable>(_ body: @Sendable () async throws -> T) async -> T? {
        do { return try await body() } catch { return nil }
    }

    /// Local `main` follows the fetched tip through the merge queue's own path: under the company's git lock, the main guard
    /// first (a `main` moved outside Brahma is the guard's to report), the expected head recorded before `main` moves, the
    /// fast-forward with the root checkout following, then the recorded head. Anything else leaves `main` where it was.
    private func advanceMain(company: Company, from known: String, to tip: String, git: GitWorkspace) async throws {
        let (store, paths, now) = (self.store, self.paths, clock())
        try await blocking.tryRun {
            try GitLock.withLock(paths: paths, companyId: company.id) {
                try store.checkMain(company: company, git: git)
                guard try git.head(of: GitWorkspace.mainRef) == known else { return }
                try store.setPendingMainCommit(companyId: company.id, tip)
                let move: FastForwardResult
                do { move = try git.fastForwardMain(to: tip) } catch {
                    try store.clearPendingMainCommit(companyId: company.id, ifEqual: tip)
                    throw error
                }
                switch move {
                case .ok, .mainMovedRootBehind:
                    try store.recordMainCommit(companyId: company.id, commit: tip)
                    try store.clearPendingMainCommit(companyId: company.id, ifEqual: tip)
                case .blockedByLocalChanges:
                    try store.clearPendingMainCommit(companyId: company.id, ifEqual: tip)
                    try store.alertOwnerWhilePending(
                        companyId: company.id, reason: "remotemain-blocked:\(company.id)",
                        text: "\(company.name): the local main cannot follow the remote main to \(tip.prefix(12)), because files in the main checkout are "
                            + "in the way; it stays at \(known.prefix(12)). Run git status in \(Store.flat(company.workspacePath, max: 200)) and move "
                            + "them out, or commit them elsewhere. Brahma tries again at the next fetch.", now: now)
                case .notFastForward, .rootNotOnMain:
                    try store.clearPendingMainCommit(companyId: company.id, ifEqual: tip)
                }
            }
        }
    }

    private func alert(_ company: Company, _ reason: String, _ text: String) throws {
        try store.alertOwnerWhilePending(companyId: company.id, reason: reason, text: text, now: clock())
    }

    // MARK: The completion proof's questions (Plan X8 Task 5)

    /// `merge-base --is-ancestor` in the company's repository, on the engine's `Blocking`: false when either commit is not
    /// there (never a throw: the caller holds and alerts); git's failure on commits that are there throws (Ruling 39) — never
    /// "true" on a failure.
    public func isAncestor(_ ancestor: String, of descendant: String, companyId: String) async throws -> Bool {
        let git = try workspace(companyId)
        return try await blocking.tryRun {
            guard RemoteCommit.isSHA(ancestor), RemoteCommit.isSHA(descendant), try git.hasCommit(ancestor), try git.hasCommit(descendant) else {
                return false
            }
            return try git.strictlyIsAncestor(ancestor, of: descendant)
        }
    }

    /// The parents of `sha` in the company's repository (`rev-list --parents -n 1`), on the engine's `Blocking`; throws when it
    /// is not there.
    public func parents(of sha: String, companyId: String) async throws -> [String] {
        let git = try workspace(companyId)
        return try await blocking.tryRun { try git.commitParents(sha) }
    }

    private func workspace(_ companyId: String) throws -> GitWorkspace {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        return store.gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: companyId)
    }
}
