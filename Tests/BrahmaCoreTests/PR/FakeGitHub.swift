import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// An in-memory GitHub for PR mode's tests (Plan X8): repositories with visibility, a default branch and branch protection;
/// branches; pull requests whose `mergeable_state` follows the protection (`blocked`, `unstable`, `behind`, `clean`); check
/// runs (with their output); reviews pinned to a `commit_id`; comments; issues; commits with `verification.verified` and
/// `author.login`. Every call is logged (`requests`: `GET /repos/o/r`, ...), every `PUT /pulls/{n}/merge` body as sent
/// (`mergeBodies`). Conforms to `GitHubAPI`; later tasks add the issue calls.
final class FakeGitHub: GitHubAPI, @unchecked Sendable {
    struct Protection: Equatable { var requiredChecks: [String] = []; var requiredReviews = 0 }
    struct CheckRun: Equatable {
        var name: String
        var headSHA: String
        var conclusion: String?
        var status = "completed"
        /// `output.text`.
        var output = ""
    }
    struct Review: Equatable { var user: String; var state: String; var commitId: String; var body = ""; var association = "NONE"; var submittedAt: Date? = nil }
    struct Comment: Equatable { var user: String; var body: String }
    struct IssueRecord: Equatable {
        var number: Int
        var title: String
        var body: String
        var user: String
        var labels: [String]
        var state = "open"
        /// `updated_at`.
        var updatedAt = Date(timeIntervalSince1970: 0)
        /// `pull_request` present: the issues endpoint lists pull requests too.
        var isPullRequest = false
        /// `userContentEdits` (Ruling X8-43), oldest first; `editsPaged`: more than one page (never trusted); `editsUnreadable`:
        /// the history call fails.
        var edits: [GitHubIssueEdit] = []
        var editsPaged = false
        var editsUnreadable = false
        /// The timeline's `RenamedTitleEvent`s (Ruling X8-43b), read with the edits; `renamesUnreadable`: that half of the call fails.
        var renames: [GitHubIssueEdit] = []
        var renamesPaged = false
        var renamesUnreadable = false
        /// `html_url` as a (hostile) response gives it; nil: GitHub's own form for the repository and number.
        var htmlURL: String? = nil
    }
    struct Commit: Equatable { var sha: String; var authorLogin: String?; var verified: Bool; var committerLogin: String? = nil }
    struct PullRequest: Equatable {
        var number: Int
        var head: String
        var headSHA: String
        var base: String
        var baseSHA: String
        var state = "open"
        var merged = false
        var reviews: [Review] = []
        var comments: [Comment] = []
        var title = ""
        var body = ""
        var maintainerCanModify = false
        /// A `mergeable_state` GitHub reports whatever the protection says (`dirty`, `unknown`, ...).
        var mergeableOverride: String? = nil
        /// `merge_commit_sha` once merged.
        var mergeCommitSHA: String? = nil
        /// When the PR's base was changed (`base_ref_changed` timeline events).
        var baseChanges: [Date] = []
        /// Other timeline events (`event`, `created_at`).
        var timelineEvents: [GitHubTimelineEvent] = []
        /// `merged_at` once merged.
        var mergedAt: Date? = nil
        /// The commits GitHub associates with the PR (`GET /commits/{sha}/pulls` finds it by them, its head and its merge commit).
        var commits: [String] = []
        /// Ruling X8-47: the messages of the branch's own commits (agent-written), oldest first, as a merge lands them.
        var commitMessages: [String] = []
    }
    struct Repo {
        var visibility: String
        var defaultBranch = "main"
        var protection = Protection()
        var branches: [String: String] = [:]
        var pulls: [PullRequest] = []
        var checkRuns: [CheckRun] = []
        var issues: [IssueRecord] = []
        var commits: [String: Commit] = [:]
        var allowMergeCommit = true
        var allowSquashMerge = true
        var allowRebaseMerge = true
        /// Plan X8 Task 9: the comments on each issue (or PR) number, oldest first.
        var issueComments: [Int: [IssueCommentRecord]] = [:]
    }
    /// One comment on an issue (Task 9), as GitHub keeps it.
    /// `updatedAt` nil: new enough for any `since` the engine sends (the engine's own POSTs, a comment added at "now").
    struct IssueCommentRecord: Equatable { var id: Int; var user: String; var body: String; var updatedAt: Date? = nil }

    enum Failure: Error, Equatable { case notFound(String), unavailable, lostResponse }

    /// How the next `POST /pulls` fails, if it does: `lostResponse` opens the PR and then loses the answer (an unknown
    /// outcome); `lostRequest` loses the call before GitHub saw it (also unknown); `rejected` is GitHub's own 4xx.
    enum OpenFailure: Equatable { case lostResponse, lostRequest, rejected(Int, String) }
    /// How the next `PUT /pulls/{n}/merge` fails, if it does (as `OpenFailure`: `lostResponse` merges, then loses the answer).
    typealias MergeFailure = OpenFailure

    private let lock = NSLock()
    private var repos: [GitHubRepoRef: Repo] = [:]
    private var log: [String] = []
    /// When set, every call fails (GitHub unreachable).
    private var down = false
    private var nextOpenFailure: OpenFailure?
    private var opens: [OpenPullRequest] = []
    private var nextMergeFailure: MergeFailure?
    private var merges: [String] = []
    /// Task 9: how the next `POST /issues/{n}/comments` fails, if it does (as `OpenFailure`: `lostResponse` posts, then loses
    /// the answer), and every comment body sent.
    private var nextCommentFailure: OpenFailure?
    private var commentPosts: [String] = []
    private var commentIds = 1000
    /// Task 9 follow-up (minor 1): `GET /issues/{n}/comments` answers this many per page, and every `since` it was sent.
    private var commentPageSize = 100
    private var commentSinces: [String?] = []
    func setCommentPageSize(_ size: Int) { lock.withLock { commentPageSize = size } }
    var commentReadSinces: [String?] { lock.withLock { commentSinces } }
    /// Ruling X8-46: the login the engine's token authenticates as (`GET /user`, and the author of every comment it posts); nil:
    /// `GET /user` fails.
    private var viewer: String? = "brahma-bot"
    /// The author GitHub names in the answer to a comment POST (nil: none named).
    private var postAuthorShown = true
    /// Called after each request is logged, outside the lock (tests read the landing's state at that moment).
    private var hook: (@Sendable (String) -> Void)?
    /// Ruling 47: a one-page issues conformer (at most this many, `complete` false when more matched), listing one second's
    /// issues highest number first (`issueOrderReversed`), and the response `Date` it reports.
    private var issuePageLimit: Int?
    private var issueOrderReversed = false
    private var issueServerDate: Date?
    func setIssuePaging(limit: Int?, reversed: Bool = false, serverDate: Date? = nil) {
        lock.withLock { issuePageLimit = limit; issueOrderReversed = reversed; issueServerDate = serverDate }
    }

    init(_ repo: GitHubRepoRef, visibility: String = "private", defaultBranch: String = "main", protection: Protection = Protection()) {
        repos[repo] = Repo(visibility: visibility, defaultBranch: defaultBranch, protection: protection)
    }

    var requests: [String] { lock.withLock { log } }
    /// Every `POST /pulls` body, as sent.
    var openRequests: [OpenPullRequest] { lock.withLock { opens } }

    /// Every `PUT /pulls/{n}/merge` body, as sent (JSON, sorted keys).
    var mergeBodies: [String] { lock.withLock { merges } }
    /// Ruling X8-47: every commit message the engine's merges put on a default branch (`mergePR`).
    private var defaultBranchMessages: [String] = []
    var landedCommitMessages: [String] { lock.withLock { defaultBranchMessages } }
    /// Issue `number`'s state (`open`, `closed`), nil when there is none.
    func issueState(_ repo: GitHubRepoRef, _ number: Int) -> String? {
        lock.withLock { repos[repo]?.issues.first { $0.number == number && !$0.isPullRequest }?.state }
    }

    /// The issue numbers GitHub's closing keywords name in one commit message, any case, as GitHub reads them (Ruling X8-49
    /// (g): the fake is never weaker than GitHub): `Fixes #3`, `closes: #4`, `fixes acme/app#5` (any repository: the fake closes
    /// that number here, stronger than GitHub), `Resolves https://github.com/acme/app/issues/6`, `fix GH-7`.
    static func closingReferences(_ message: String) -> [Int] {
        let regex = try! NSRegularExpression(pattern: #"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\s+"#
            + #"(?:#|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#|https?://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/|gh-)([0-9]+)"#)
        return regex.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap { match in
            Range(match.range(at: 1), in: message).flatMap { Int(message[$0]) }
        }
    }

    func failNextOpen(_ failure: OpenFailure?) { lock.withLock { nextOpenFailure = failure } }
    func failNextMerge(_ failure: MergeFailure?) { lock.withLock { nextMergeFailure = failure } }
    func failNextComment(_ failure: OpenFailure?) { lock.withLock { nextCommentFailure = failure } }
    /// Ruling X8-46: `GET /user` answers `login` (nil: it fails); `shownOnPost` false: a POST's answer names no author.
    func setViewer(_ login: String?, shownOnPost: Bool = true) { lock.withLock { viewer = login; postAuthorShown = shownOnPost } }
    /// Every `POST /issues/{n}/comments` body, as sent (Task 9).
    var commentBodies: [String] { lock.withLock { commentPosts } }
    /// The comments GitHub holds on issue `number`, oldest first.
    func comments(on repo: GitHubRepoRef, _ number: Int) -> [IssueCommentRecord] { lock.withLock { repos[repo]?.issueComments[number] ?? [] } }
    /// Someone else comments on the issue (a forged marker, a human).
    func addComment(_ repo: GitHubRepoRef, issue: Int, user: String, body: String, updatedAt: Date? = nil) {
        lock.withLock {
            commentIds += 1
            let id = commentIds
            if var r = repos[repo] {
                r.issueComments[issue, default: []].append(IssueCommentRecord(id: id, user: user, body: body, updatedAt: updatedAt))
                repos[repo] = r
            }
        }
    }

    /// The owner presses merge on GitHub: the PR is closed and merged, its base branch moves to the merge commit. As GitHub does
    /// for a PR into the default branch, every issue its description names with a `Fixes #n` line is closed (Task 9) — GitHub
    /// closes it, never the engine.
    func humanMerge(_ repo: GitHubRepoRef, number: Int, at: Date = Date()) {
        update(repo) { r in
            guard let i = r.pulls.firstIndex(where: { $0.number == number }) else { return }
            let sha = Self.mergeCommit(r.pulls[i])
            r.pulls[i].state = "closed"
            r.pulls[i].merged = true
            r.pulls[i].mergeCommitSHA = sha
            r.pulls[i].mergedAt = at
            r.branches[r.pulls[i].base] = sha
            guard r.pulls[i].base == r.defaultBranch else { return }
            let fixed = r.pulls[i].body.split(separator: "\n").compactMap { line -> Int? in
                line.hasPrefix("Fixes #") ? Int(line.dropFirst("Fixes #".count)) : nil
            }
            for n in fixed {
                guard let j = r.issues.firstIndex(where: { $0.number == n && !$0.isPullRequest }) else { continue }
                r.issues[j].state = "closed"
                r.issues[j].updatedAt = at
            }
        }
    }

    /// The merge commit GitHub would make for the PR: 40 hex digits, distinct from its head.
    static func mergeCommit(_ pr: PullRequest) -> String { String(pr.headSHA.reversed()) }
    func onRequest(_ hook: (@Sendable (String) -> Void)?) { lock.withLock { self.hook = hook } }

    /// Logs a request, then runs the hook outside the lock.
    private func logged<T>(_ line: String, _ body: () throws -> T) throws -> T {
        let (result, hook): (Result<T, Error>, (@Sendable (String) -> Void)?) = lock.withLock {
            log.append(line)
            return (Result { try body() }, self.hook)
        }
        hook?(line)
        return try result.get()
    }

    static func pr(_ repo: GitHubRepoRef, _ p: PullRequest, mergeableState: String? = nil) -> GitHubPR {
        GitHubPR(number: p.number, htmlURL: "https://github.com/\(repo.owner)/\(repo.name)/pull/\(p.number)", state: p.state, merged: p.merged,
                 headRef: p.head, headSHA: p.headSHA, baseRef: p.base, title: p.title, body: p.body, mergeableState: mergeableState,
                 mergeCommitSHA: p.mergeCommitSHA, baseSHA: p.baseSHA.isEmpty ? nil : p.baseSHA, mergedAt: p.mergedAt)
    }

    func update(_ repo: GitHubRepoRef, _ change: (inout Repo) -> Void) {
        lock.withLock { if var r = repos[repo] { change(&r); repos[repo] = r } }
    }

    func setDown(_ value: Bool) { lock.withLock { down = value } }

    func snapshot(_ repo: GitHubRepoRef) -> Repo? { lock.withLock { repos[repo] } }

    /// GitHub's `mergeable_state` for a PR under the repository's protection: `behind` when the base moved past the PR's base,
    /// `blocked` when a required check is not green at the head, approvals at the head are missing or a reviewer's latest
    /// decisive review requests changes, `unstable` when another check at the head did not pass, else `clean`.
    func mergeableState(_ repo: GitHubRepoRef, pr number: Int) -> String? {
        lock.withLock {
            guard let r = repos[repo], let pr = r.pulls.first(where: { $0.number == number }) else { return nil }
            return Self.mergeableState(r, pr)
        }
    }

    private static func mergeableState(_ r: Repo, _ pr: PullRequest) -> String {
        if let forced = pr.mergeableOverride { return forced }
        if let tip = r.branches[pr.base], tip != pr.baseSHA { return "behind" }
        let approvals = Set(pr.reviews.filter { $0.state == "APPROVED" && $0.commitId == pr.headSHA }.map(\.user)).count
        var latest: [String: String] = [:]
        for review in pr.reviews where ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains(review.state) { latest[review.user.lowercased()] = review.state }
        let runs = r.checkRuns.filter { $0.headSHA == pr.headSHA }
        let green = Set(runs.filter { $0.conclusion == "success" }.map(\.name))
        if approvals < r.protection.requiredReviews || latest.values.contains("CHANGES_REQUESTED")
            || !Set(r.protection.requiredChecks).isSubset(of: green) { return "blocked" }
        if runs.contains(where: { !["success", "neutral", "skipped"].contains($0.conclusion ?? "") }) { return "unstable" }
        return "clean"
    }

    // MARK: GitHubAPI

    func repo(_ repo: GitHubRepoRef) async throws -> RepoInfo {
        try logged("GET /repos/\(repo.owner)/\(repo.name)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return RepoInfo(visibility: r.visibility, defaultBranch: r.defaultBranch, allowMergeCommit: r.allowMergeCommit,
                            allowSquashMerge: r.allowSquashMerge, allowRebaseMerge: r.allowRebaseMerge)
        }
    }

    func branch(_ repo: GitHubRepoRef, name: String) async throws -> GitHubBranch? {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/branches/\(name)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return r.branches[name].map { GitHubBranch(sha: $0) }
        }
    }

    func openPR(_ repo: GitHubRepoRef, _ request: OpenPullRequest) async throws -> GitHubPR {
        try logged("POST /repos/\(repo.owner)/\(repo.name)/pulls") {
            opens.append(request)
            if down { throw Failure.unavailable }
            let failure = nextOpenFailure
            nextOpenFailure = nil
            if failure == .lostRequest { throw Failure.unavailable }
            if case .rejected(let status, let message) = failure { throw GitHubAPIError.rejected(status: status, message: message) }
            guard var r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            guard let headSHA = r.branches[request.head] else {
                throw GitHubAPIError.rejected(status: 422, message: "Validation Failed: head \(request.head) does not exist")
            }
            if r.pulls.contains(where: { $0.head == request.head && $0.state == "open" }) {
                throw GitHubAPIError.rejected(status: 422, message: "A pull request already exists for \(repo.owner):\(request.head).")
            }
            let number = (r.pulls.map(\.number) + r.issues.map(\.number)).max().map { $0 + 1 } ?? 1
            let pull = PullRequest(number: number, head: request.head, headSHA: headSHA, base: request.base,
                                   baseSHA: r.branches[request.base] ?? "", title: request.title, body: request.body,
                                   maintainerCanModify: request.maintainerCanModify)
            r.pulls.append(pull)
            repos[repo] = r
            if failure == .lostResponse { throw Failure.lostResponse }
            return Self.pr(repo, pull)
        }
    }

    func pulls(_ repo: GitHubRepoRef, head: String, state: String) async throws -> [GitHubPR] {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/pulls?head=\(head)&state=\(state)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            let parts = head.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == repo.owner else { return [] }
            return r.pulls.filter { $0.head == parts[1] && (state == "all" || $0.state == state) }.map { Self.pr(repo, $0) }
        }
    }

    func pull(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubPR? {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/pulls/\(number)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return r.pulls.first { $0.number == number }.map { Self.pr(repo, $0, mergeableState: $0.state == "open" ? Self.mergeableState(r, $0) : nil) }
        }
    }

    func checkRuns(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubCheckRun] {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/commits/\(sha)/check-runs") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return r.checkRuns.filter { $0.headSHA == sha }.map {
                GitHubCheckRun(name: $0.name, headSHA: $0.headSHA, status: $0.status, conclusion: $0.conclusion, title: "", summary: "", text: $0.output)
            }
        }
    }

    func reviews(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubReview] {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/pulls/\(number)/reviews") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            guard let pr = r.pulls.first(where: { $0.number == number }) else { throw Failure.notFound("/pulls/\(number)") }
            return pr.reviews.enumerated().map { i, review in
                GitHubReview(id: i + 1, user: GitHubUser(login: review.user), state: review.state, body: review.body, commitId: review.commitId,
                             authorAssociation: review.association, submittedAt: review.submittedAt)
            }
        }
    }

    func timeline(_ repo: GitHubRepoRef, number: Int) async throws -> [GitHubTimelineEvent] {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/issues/\(number)/timeline") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            guard let pr = r.pulls.first(where: { $0.number == number }) else { throw Failure.notFound("/issues/\(number)") }
            if timelineDown { throw Failure.unavailable }
            return pr.baseChanges.map { GitHubTimelineEvent(event: GitHubTimelineEvent.baseRefChanged, createdAt: $0) } + pr.timelineEvents
        }
    }

    /// When set, every timeline read fails (a page that could not be read).
    var timelineUnreadable: Bool {
        get { lock.withLock { timelineDown } }
        set { lock.withLock { timelineDown = newValue } }
    }
    private var timelineDown = false

    func commit(_ repo: GitHubRepoRef, sha: String) async throws -> GitHubCommit? {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/commits/\(sha)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return r.commits[sha].map { GitHubCommit(sha: $0.sha, authorLogin: $0.authorLogin, committerLogin: $0.committerLogin ?? $0.authorLogin,
                                                     verified: $0.verified) }
        }
    }

    func commitPulls(_ repo: GitHubRepoRef, sha: String) async throws -> [GitHubPR] {
        try logged("GET /repos/\(repo.owner)/\(repo.name)/commits/\(sha)/pulls") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            return r.pulls.filter { $0.headSHA == sha || $0.mergeCommitSHA == sha || $0.commits.contains(sha) }.map { Self.pr(repo, $0) }
        }
    }

    /// `GET /issues?labels=&state=&since=`: the repository's issues (pull requests included, flagged) with the label, in the
    /// state, updated at or after `since` (GitHub's `since` is inclusive), oldest update first. A `since` GitHub cannot parse
    /// is its 422.
    func issues(_ repo: GitHubRepoRef, label: String?, state: String, since: String?) async throws -> GitHubIssueList {
        var query = label.map { ["labels=\($0)"] } ?? []
        query.append("state=\(state)")
        if let since { query.append("since=\(since)") }
        return try logged("GET /repos/\(repo.owner)/\(repo.name)/issues?" + query.joined(separator: "&")) {
            if down { throw Failure.unavailable }
            guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            var floor: Date?
            if let since {
                guard let parsed = ISO8601DateFormatter().date(from: since) else {
                    throw GitHubAPIError.rejected(status: 422, message: "since is not a valid ISO 8601 timestamp")
                }
                floor = parsed
            }
            let all = r.issues.filter { issue in
                (label == nil || issue.labels.contains(label ?? "")) && (state == "all" || issue.state == state)
                    && (floor == nil || issue.updatedAt >= (floor ?? .distantPast))
            }.sorted {
                // GitHub orders one second's issues arbitrarily: `issueOrderReversed` lists them highest number first.
                issueOrderReversed ? ($0.updatedAt, -$0.number) < ($1.updatedAt, -$1.number) : ($0.updatedAt, $0.number) < ($1.updatedAt, $1.number)
            }
            // A one-page conformer (`issuePageLimit`): the first page only, and it says so.
            let page = issuePageLimit.map { Array(all.prefix($0)) } ?? all
            return GitHubIssueList(issues: page.map { issue in
                GitHubIssue(number: issue.number, title: issue.title, body: issue.body, user: GitHubUser(login: issue.user),
                            htmlURL: issue.htmlURL ?? "https://github.com/\(repo.owner)/\(repo.name)/\(issue.isPullRequest ? "pull" : "issues")/\(issue.number)",
                            isPullRequest: issue.isPullRequest, updatedAt: issue.updatedAt, state: issue.state, labels: issue.labels)
            }, complete: page.count == all.count, serverDate: issueServerDate)
        }
    }

    /// GraphQL `issue(number:) { userContentEdits { nodes { editor { login } editedAt } pageInfo { hasNextPage } } }` (Ruling
    /// X8-43): the issue's edits oldest first, `complete` unless paged; unreadable when the record says so or GitHub is down.
    func issueEdits(_ repo: GitHubRepoRef, number: Int) async throws -> GitHubIssueEdits {
        try logged("POST /graphql userContentEdits \(repo.owner)/\(repo.name)#\(number)") {
            if down { throw Failure.unavailable }
            guard let r = repos[repo], let issue = r.issues.first(where: { $0.number == number }) else {
                throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)/issues/\(number)")
            }
            if issue.editsUnreadable || issue.renamesUnreadable { throw Failure.unavailable }
            let renames = issue.renames.map { GitHubIssueEdit(editor: $0.editor, editedAt: $0.editedAt, kind: .title) }
            return GitHubIssueEdits(edits: (issue.edits + renames).sorted { $0.editedAt < $1.editedAt }, complete: !issue.editsPaged && !issue.renamesPaged)
        }
    }

    /// `POST /issues/{n}/comments` (Task 9): 404 for no such issue or PR, else the comment is added (`failNextComment`).
    func comment(_ repo: GitHubRepoRef, issue: Int, body: String) async throws -> GitHubIssueComment {
        try logged("POST /repos/\(repo.owner)/\(repo.name)/issues/\(issue)/comments") {
            commentPosts.append(body)
            if down { throw Failure.unavailable }
            let failure = nextCommentFailure
            nextCommentFailure = nil
            if failure == .lostRequest { throw Failure.unavailable }
            if case .rejected(let status, let message) = failure { throw GitHubAPIError.rejected(status: status, message: message) }
            guard var r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            guard r.issues.contains(where: { $0.number == issue }) || r.pulls.contains(where: { $0.number == issue }) else {
                throw GitHubAPIError.rejected(status: 404, message: "Not Found")
            }
            commentIds += 1
            let record = IssueCommentRecord(id: commentIds, user: viewer ?? "brahma-bot", body: body)
            r.issueComments[issue, default: []].append(record)
            repos[repo] = r
            if failure == .lostResponse { throw Failure.lostResponse }
            return GitHubIssueComment(id: record.id, body: record.body, userLogin: postAuthorShown ? record.user : nil)
        }
    }

    /// `GET /issues/{n}/comments?since=`, oldest first, page by page until the page holding a comment `found` accepts (Task 9
    /// follow-up). Page 1 is logged as `GET …/comments`, later ones as `GET …/comments page=<n>`.
    func comments(_ repo: GitHubRepoRef, issue: Int, since: String?, maxPages: Int,
                  until found: @escaping @Sendable (GitHubIssueComment) -> Bool) async throws -> [GitHubIssueComment] {
        let floor = since.flatMap { ISO8601DateFormatter().date(from: $0) }
        lock.withLock { commentSinces.append(since) }
        var read: [GitHubIssueComment] = [], page = 1
        while true {
            let path = "GET /repos/\(repo.owner)/\(repo.name)/issues/\(issue)/comments" + (page == 1 ? "" : " page=\(page)")
            let (batch, more): ([GitHubIssueComment], Bool) = try logged(path) {
                if down { throw Failure.unavailable }
                guard let r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
                let all = (r.issueComments[issue] ?? []).filter { floor == nil || ($0.updatedAt ?? .distantFuture) >= floor! }
                let slice = all.dropFirst((page - 1) * commentPageSize).prefix(commentPageSize)
                // A comment whose author GitHub does not name (a deleted account, "ghost" removed) has an empty `user` here.
                return (slice.map { GitHubIssueComment(id: $0.id, body: $0.body, userLogin: $0.user.isEmpty ? nil : $0.user) },
                        all.count > page * commentPageSize)
            }
            read += batch
            if !more || batch.contains(where: found) { return read }
            if page >= maxPages { throw GitHubAPIError.tooManyPages(cap: maxPages) }
            page += 1
        }
    }

    /// `GET /user` (Ruling X8-46).
    func viewerLogin() async throws -> String {
        try logged("GET /user") {
            if down { throw Failure.unavailable }
            guard let viewer else { throw Failure.notFound("/user") }
            return viewer
        }
    }

    /// `PUT /pulls/{n}/merge`, as GitHub answers it: 405 when the PR is not open, the method is not allowed or it is not
    /// mergeable (`blocked`, `behind`, `dirty`, ...); 409 when `sha` is not the head; else merged (the base branch moves to the
    /// merge commit).
    func mergePR(_ repo: GitHubRepoRef, number: Int, _ request: MergePullRequest) async throws -> GitHubMergeResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = String(decoding: try encoder.encode(request), as: UTF8.self)
        return try logged("PUT /repos/\(repo.owner)/\(repo.name)/pulls/\(number)/merge") {
            merges.append(body)
            if down { throw Failure.unavailable }
            let failure = nextMergeFailure
            nextMergeFailure = nil
            if failure == .lostRequest { throw Failure.unavailable }
            if case .rejected(let status, let message) = failure { throw GitHubAPIError.rejected(status: status, message: message) }
            guard var r = repos[repo] else { throw Failure.notFound("/repos/\(repo.owner)/\(repo.name)") }
            guard let i = r.pulls.firstIndex(where: { $0.number == number }) else { throw GitHubAPIError.rejected(status: 404, message: "Not Found") }
            let pr = r.pulls[i]
            let allowed = switch request.mergeMethod {
            case .merge: r.allowMergeCommit
            case .squash: r.allowSquashMerge
            case .rebase: r.allowRebaseMerge
            }
            guard pr.state == "open", allowed else { throw GitHubAPIError.rejected(status: 405, message: "Pull Request is not mergeable") }
            guard request.sha == pr.headSHA else {
                throw GitHubAPIError.rejected(status: 409, message: "Head branch was modified. Review and try the merge again.")
            }
            guard ["clean", "unstable", "has_hooks"].contains(Self.mergeableState(r, pr)) else {
                throw GitHubAPIError.rejected(status: 405, message: "Pull Request is not mergeable")
            }
            let sha = Self.mergeCommit(pr)
            r.pulls[i].state = "closed"
            r.pulls[i].merged = true
            r.pulls[i].mergeCommitSHA = sha
            r.branches[pr.base] = sha
            if pr.base == r.defaultBranch {
                // Ruling X8-47, as GitHub does: every commit message that reaches the default branch closes the issues its closing
                // keywords name. A merge commit lands the branch's commits and its own message (GitHub's default: the PR's title);
                // a rebase lands the branch's commits; a squash lands one commit, its title and message (default: every commit
                // message of the branch).
                let landed: [String] = switch request.mergeMethod {
                case .merge: pr.commitMessages + [(request.commitTitle ?? "Merge pull request #\(number)") + "\n\n" + (request.commitMessage ?? pr.title)]
                case .rebase: pr.commitMessages
                case .squash: [(request.commitTitle ?? "\(pr.title) (#\(number))") + "\n\n"
                               + (request.commitMessage ?? pr.commitMessages.map { "* \($0)" }.joined(separator: "\n"))]
                }
                defaultBranchMessages += landed
                for n in landed.flatMap(Self.closingReferences) {
                    guard let j = r.issues.firstIndex(where: { $0.number == n && !$0.isPullRequest }) else { continue }
                    r.issues[j].state = "closed"
                }
            }
            repos[repo] = r
            if failure == .lostResponse { throw Failure.lostResponse }
            return GitHubMergeResult(sha: sha, merged: true, message: "Pull Request successfully merged")
        }
    }
}
