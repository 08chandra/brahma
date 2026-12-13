import Foundation

/// A GitHub repository named exactly by the push URL `https://github.com/<owner>/<name>.git` (the only shape PR mode accepts).
public struct GitHubRepoRef: Hashable, Codable, Sendable {
    public var owner: String
    public var name: String

    public init(owner: String, name: String) { self.owner = owner; self.name = name }

    /// `https://github.com/<owner>/<name>.git`.
    public var pushURL: String { "https://github.com/\(owner)/\(name).git" }

    /// The repository a push URL names, or nil unless it is exactly `https://github.com/<owner>/<name>.git`: no credentials, no
    /// port, no query or fragment, no other host, no path beyond the two parts. Owner: GitHub's login rule (letters, digits and
    /// single inner `-`, at most 39); name: letters, digits, `.`, `_`, `-`, at most 100, never `.` or `..`.
    public static func parse(pushURL url: String) -> GitHubRepoRef? {
        let prefix = "https://github.com/", suffix = ".git"
        guard url.utf8.count <= 200,
              let middle = PathBytes.dropping(url, prefix: prefix).flatMap({ PathBytes.dropping($0, suffix: suffix) }) else { return nil }
        let parts = PathBytes.components(middle, omittingEmpty: false)
        guard parts.count == 2 else { return nil }
        let owner = parts[0], name = parts[1]
        guard owner.range(of: "^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$", options: .regularExpression) != nil,
              name.range(of: "^[A-Za-z0-9._-]{1,100}$", options: .regularExpression) != nil, name != ".", name != "..",
              !name.lowercased().hasSuffix(".git") else { return nil }
        return GitHubRepoRef(owner: owner, name: name)
    }

    /// The repository `<owner>/<name>` names (what `brahma issues <co> link github` takes), under exactly `parse(pushURL:)`'s
    /// rules; nil for anything else (a URL, a path, a `.git` suffix, a third part).
    public static func parse(slug: String) -> GitHubRepoRef? {
        guard PathBytes.splitScheme(slug) == nil, !PathBytes.hasTrailingSlash(slug), !PathBytes.isAbsolute(slug), slug.utf8.count <= 150 else { return nil }
        return parse(pushURL: "https://github.com/\(slug).git")
    }
}

/// What the engine reads of a repository (`GET /repos/{owner}/{repo}`).
public struct RepoInfo: Equatable, Sendable {
    /// `public`, `private` or `internal`. Anything but `private` makes every push an owner ask (`GitHubRules.publicRepoPushAsks`).
    public var visibility: String
    public var defaultBranch: String
    public var allowMergeCommit: Bool
    public var allowSquashMerge: Bool
    public var allowRebaseMerge: Bool

    public init(visibility: String, defaultBranch: String, allowMergeCommit: Bool = true, allowSquashMerge: Bool = true,
                allowRebaseMerge: Bool = true) {
        self.visibility = visibility; self.defaultBranch = defaultBranch
        self.allowMergeCommit = allowMergeCommit; self.allowSquashMerge = allowSquashMerge; self.allowRebaseMerge = allowRebaseMerge
    }
}

/// A GitHub branch's head (`GET /repos/{owner}/{repo}/branches/{branch}`: `commit.sha`).
public struct GitHubBranch: Equatable, Sendable {
    public var sha: String
    public init(sha: String) { self.sha = sha }
}

/// One commit as GitHub reports it (`GET /repos/{o}/{r}/commits/{sha}`): who GitHub matched to its author and committer, and
/// whether it verified the signature. Never its parents (the engine reads those from its own repository).
public struct GitHubCommit: Equatable, Sendable {
    public var sha: String
    /// `author.login` (nil: no GitHub account matched the author header's email).
    public var authorLogin: String?
    /// `committer.login`.
    public var committerLogin: String?
    /// `commit.verification.verified`.
    public var verified: Bool

    public init(sha: String, authorLogin: String?, committerLogin: String?, verified: Bool) {
        self.sha = sha; self.authorLogin = authorLogin; self.committerLogin = committerLogin; self.verified = verified
    }
}

/// The GitHub REST surface the engine needs (Ruling 1). Later tasks add the pull request and issue calls. There is no production
/// conformer on this tree (no URLSession anywhere in the engine): PR mode is dormant and fails closed until a channel core
/// (Plan X4) supplies an authenticated one. Tests use `FakeGitHub`.
public protocol GitHubAPI: Sendable {
    func repo(_ repo: GitHubRepoRef) async throws -> RepoInfo
    /// Nil when the branch does not exist (404).
    func branch(_ repo: GitHubRepoRef, name: String) async throws -> GitHubBranch?
    /// The `open-pr` action: `POST /repos/{o}/{r}/pulls` with `request` as the body (`maintainer_can_modify` always false).
    /// Throws `GitHubAPIError.rejected` when GitHub refused it; any other error leaves the outcome unknown.
    func openPR(_ repo: GitHubRepoRef, _ request: OpenPullRequest) async throws -> GitHubPR
    /// `GET /repos/{o}/{r}/pulls?head=<head>&state=<state>`: `head` is `<owner>:<branch>`, `state` `open`, `closed` or `all`.
    /// How an unknown `open-pr` is reconciled.
    func pulls(_ repo: GitHubRepoRef, head: String, state: String) async throws -> [GitHubPR]
    /// `GET /repos/{o}/{r}/pulls/{number}`; nil when there is none (404). Carries `mergeable_state`.
    func pull(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubPR?
    /// `GET /repos/{o}/{r}/commits/{sha}/check-runs` (`filter=latest`), every page: the checks on a PR's head.
    func checkRuns(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubCheckRun]
    /// `GET /repos/{o}/{r}/pulls/{number}/reviews`, every page, oldest first.
    func reviews(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubReview]
    /// `GET /repos/{o}/{r}/issues/{number}/timeline`, every page to the end, oldest first (Ruling 38: a base change after an
    /// approval voids it for the remote `main`'s trust; `TrustList.baseChanges`). Ruling 39: a conformer that cannot read a
    /// page, or stops at a page cap, throws — it never returns part of the timeline.
    func timeline(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubTimelineEvent]
    /// `GET /repos/{o}/{r}/commits/{sha}` (Plan X8 Task 6); nil when GitHub has no such commit (404).
    func commit(_ repo: GitHubRepoRef, sha: String) async throws -> GitHubCommit?
    /// `GET /repos/{o}/{r}/commits/{sha}/pulls`, every page: the pull requests GitHub associates with the commit, with
    /// `merged_at`, `base.ref` and `base.sha`, `head.sha`. Association alone is never trust (Ruling X8-37).
    func commitPulls(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubPR]
    /// The `merge-pr` action (`--engine-merge` only, behind an owner card): `PUT /repos/{o}/{r}/pulls/{number}/merge` with exactly
    /// `request` as the body (`{ sha, merge_method }`). Throws `GitHubAPIError.rejected` when GitHub refused it — 409: the head
    /// is not `sha` (the branch moved); 405: not mergeable (protection, rules, checks, method); any other error leaves the
    /// outcome unknown: the engine reads the PR back (`pull`), never merges again blind. Never a protection or settings call.
    func mergePR(_ repo: GitHubRepoRef, number: Int, _ request: MergePullRequest) async throws -> GitHubMergeResult
    /// `GET /repos/{o}/{r}/issues?labels=<label>&state=<state>&since=<since>&sort=updated&direction=asc` (Plan X8 Task 7): the
    /// issues (pull requests included, `isPullRequest`) carrying `label` (nil: any) in `state`, updated at or after `since`
    /// (an ISO 8601 time, nil: all), oldest update first. It needs only the channel's `issues: read`.
    ///
    /// Contract (Ruling 47): a conformer reads EVERY page with `updated_at ≥ since` (following `Link: rel="next"`) and returns
    /// them with `complete = true`. GitHub orders issues of one second arbitrarily, so a conformer that stops early (one page, a
    /// page cap, a failed later page it chooses not to throw for) MUST say so with `complete = false`: the step then never
    /// passes the last second it was given with a number (that second is re-read whole) and, when it cannot move at all, holds
    /// and alerts the owner — no issue is skipped for good. `serverDate` is GitHub's response `Date` header when read (the
    /// step's settle horizon is measured on it; nil: the engine's clock).
    func issues(_ repo: GitHubRepoRef, label: String?, state: String, since: String?) async throws -> GitHubIssueList
    /// Rulings X8-43/43b: the issue's edit history — GraphQL `repository(owner:name:) { issue(number:) { userContentEdits(first: 100)
    /// { nodes { editor { login } editedAt } pageInfo { hasNextPage } } timelineItems(first: 100, itemTypes: [RENAMED_TITLE_EVENT])
    /// { nodes { ... on RenamedTitleEvent { actor { login } createdAt } } pageInfo { hasNextPage } } } }` — body edits and title
    /// renames together, oldest first, `complete` = neither has `hasNextPage`; throws when either cannot be read. The import
    /// trusts an issue only when every editor and renamer is a listed login; a history it cannot read, finish, or attribute is
    /// untrusted. Read for a new issue of a listed author and for every imported item still trusted. Needs `issues: read`.
    /// Ruling 47 (for X4): read the history no earlier than the issue itself (after the `issues` call that returned it) —
    /// GitHub's edit index can lag the body, and a history read before the body could miss the edit that produced it.
    func issueEdits(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubIssueEdits
    /// The `comment` action (Plan X8 Task 9, spec §8.5.2 "Sync back"): `POST /repos/{o}/{r}/issues/{issue}/comments` with exactly
    /// `{ "body": body }` — the engine's fixed text ending with its marker (`IssueComment`). Throws `GitHubAPIError.rejected`
    /// when GitHub refused it (4xx); any other error leaves the outcome unknown: the engine reads the issue's comments back
    /// (`comments`) for the marker, never posts blind. There is no call that edits, closes or locks an issue: an issue is closed
    /// by GitHub through a merged PR's `Fixes #n`, never by the engine.
    func comment(_ repo: GitHubRepoRef, issue: Int, body: String) async throws -> GitHubIssueComment
    /// `GET /repos/{o}/{r}/issues/{issue}/comments?since=<since>&per_page=100`, oldest first, page by page (following
    /// `Link: rel="next"`): how an unknown `comment` is reconciled (its marker). Task 9 follow-up (review minor 1), the read's
    /// bound — anyone who can comment can flood an issue, and this read runs before every POST:
    /// - `since` (an ISO 8601 time, nil: all): only comments GitHub last updated at or after it (GitHub's own `since` filter).
    ///   The engine passes its record's `createdAt` less `PRLandingMachine.commentReadSkew` (its comment cannot be older).
    /// - `found`: the conformer stops after the page holding the first comment `found` accepts and returns what it read up to
    ///   there (that comment included); no later page is read. With none accepted it reads every page from `since`.
    /// A conformer that cannot read a page it would read throws — it never returns part of the list as if it were all (a
    /// missing marker would post the comment twice).
    /// - `maxPages` (Ruling X8-49 (d)): a hard cap — a conformer that would read page `maxPages + 1` throws
    ///   `GitHubAPIError.tooManyPages` instead; the engine then holds the comment and tells the owner.
    func comments(_ repo: GitHubRepoRef, issue: Int, since: String?, maxPages: Int,
                  until found: @escaping @Sendable (GitHubIssueComment) -> Bool) async throws -> [GitHubIssueComment]
    /// `GET /user`: the login of the account the engine's own token authenticates as (Ruling X8-46). A marker in a comment is
    /// the engine's only when GitHub names this login as its author (anyone who can comment can copy a marker). Throws when it
    /// cannot be read; the engine then counts no marker as its own.
    func viewerLogin() async throws -> String
}
