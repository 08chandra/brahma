import Foundation
import GRDB

/// One owner card for a GitHub action the gate asked about, and the one-shot approval it may become (Plan X8 Ruling 26), table
/// `prActionApproval` (`"vX5-pr-2"`). A row is written when the engine files the `prAction` card; the owner's approval
/// (`Store.ownerDecide`, decided by the owner) sets `approvedAt`; the landing machine consumes it once, when the approved action
/// reached GitHub (`consumedAt`). It is bound to exactly one (company, item, action, sha): a resubmitted item (a new sha) needs a
/// new card. An approval never overrides the gate's `refuse`. No agent tool reads or writes this table.
public struct PRActionApproval: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "prActionApproval"

    /// The `prAction` card.
    public var askId: String
    public var companyId: String
    public var itemId: String
    /// `GitHubActionType.name`: `push-branch`, `open-pr`, `merge-pr`.
    public var action: String
    /// The verified commit the action is for.
    public var sha: String
    /// Why the gate asked (shown on the card and in the landing's `lastError`).
    public var reason: String
    public var approvedAt: Date? = nil
    public var consumedAt: Date? = nil
    public var createdAt: Date
    /// `PRActionDigest.of` the request the card showed (`"vX5-pr-3"`, Rulings X8-21 and 29): the approval answers only a request
    /// with exactly this digest.
    public var digest: String = ""

    public init(askId: String, companyId: String, itemId: String, action: String, sha: String, reason: String, approvedAt: Date? = nil,
                consumedAt: Date? = nil, createdAt: Date, digest: String) {
        self.askId = askId; self.companyId = companyId; self.itemId = itemId; self.action = action; self.sha = sha
        self.reason = reason; self.approvedAt = approvedAt; self.consumedAt = consumedAt; self.createdAt = createdAt; self.digest = digest
    }

    /// Approved by the owner and not yet used.
    public var isUsable: Bool { approvedAt != nil && consumedAt == nil }
}

/// Where the card for one (item, action, sha) stands, as the landing machine reads it.
public enum PRActionCardState: Equatable, Sendable {
    /// No card: ask the gate (and file one if it asks).
    case none
    /// The owner has not decided yet.
    case waiting(reason: String)
    /// The owner approved the card whose request had `digest`: an attempt whose request has exactly that digest runs even
    /// though the gate asks (never when it refuses); any other is asked again on a fresh card.
    case approved(askId: String, digest: String)
    /// The owner declined: nothing runs for this sha.
    case declined(reason: String)
    /// `merge-pr` only (Task 5 fix round 1): the owner's approval was spent on a merge GitHub refused for good (403, 404, 422).
    /// The same request is not put in front of the owner again; a changed one (`digest` differs) gets a fresh card.
    case spent(askId: String, digest: String)
}

/// The digest an owner card binds its approval to (Rulings X8-21 and 29): the canonical request the owner saw — the action,
/// the item, the repository, the commit, the ref (the head for `open-pr`), the base, the PR title and body (digested), for a
/// push its diffstat and changed paths (digested), every fact the gate decides on (visibility, taint, external input, first
/// use, `.github/workflows/`) and the reason it asked; for `merge-pr` (Plan X8 Task 5) also the PR number, the head commit the
/// merge pins, the merge method and the base it merges into. Any change to any of it is a different request: a fresh card.
/// Rows filed under an earlier form of this digest never match.
public enum PRActionDigest {
    /// What a `merge-pr` card binds beyond the request: the PR, the head commit GitHub reported mergeable (sent as `sha`), the
    /// method and the base branch.
    public struct Merge: Equatable, Sendable {
        public var number: Int
        public var head: String
        public var method: MergeMethod
        public var base: String
        /// Ruling 47: the `commit_title`/`commit_message` sent (an item that carries taint), part of what the owner approves.
        public var commitTitle: String?
        public var commitMessage: String?

        public init(number: Int, head: String, method: MergeMethod, base: String, commitTitle: String? = nil, commitMessage: String? = nil) {
            self.number = number; self.head = head; self.method = method; self.base = base
            self.commitTitle = commitTitle; self.commitMessage = commitMessage
        }
    }

    /// What a `comment` card binds beyond the request (Plan X8 Task 9, X8-21 extended): the issue it goes on and the exact body
    /// (digested); the repository is the request's `repoURL`, the card's slot (`IssueComment.slot`) its `sha`.
    public struct Comment: Equatable, Sendable {
        public var issue: Int
        public var body: String

        public init(issue: Int, body: String) { self.issue = issue; self.body = body }
    }

    struct Canonical: Encodable {
        var action: String
        var itemId: String
        var companyId: String
        var repo: String
        var change: String
        var sha: String
        var ref: String
        var base: String
        var content: String
        var repoVisibility: String
        var taintedSession: Bool
        var itemTainted: Bool
        var externalInput: Bool
        var firstUse: Bool
        var touchesWorkflows: String
        var reason: String
        /// `merge-pr` only (absent from the JSON otherwise, so the push and open-pr digests are unchanged).
        var number: Int?
        var head: String?
        var method: String?
        /// Ruling 47: `merge-pr`'s commit title and message when sent (absent otherwise, so other digests are unchanged).
        var commitTitle: String?
        var commitMessage: String?
        /// A push that replaces the commit Brahma last pushed (`--force-with-lease`, Ruling X8-31′); absent otherwise.
        var lease: String?
        /// `comment` only (Task 9): the issue number and the SHA-256 of the exact body (absent otherwise).
        var issue: Int?
        var bodyDigest: String?
    }

    /// For `push-branch` the repository, commit, ref and change come from the request's payload; for `open-pr`, from `repoURL`,
    /// `sha` and `open`; for `merge-pr`, from `repoURL`, `sha` and `merge`; for `comment`, from `repoURL`, `sha` (the comment's
    /// slot) and `comment`.
    public static func of(_ r: PRActionRequest, reason: String, sha: String, repoURL: String, open: OpenPullRequest?,
                          merge: Merge? = nil, comment: Comment? = nil) -> String {
        let ref = open.map { PRBranch.ref($0.head) } ?? r.payload.map(\.ref) ?? "-"
        let change = r.payload.map { p in
            PRBody.hex(SHA256.hash(Data((Store.flat(p.diffstat, max: 500) + "\u{0}" + p.paths.joined(separator: "\u{0}")).utf8)))
        } ?? "-"
        let canonical = Canonical(action: r.type.name, itemId: r.itemId, companyId: r.companyId, repo: r.payload.map(\.url) ?? repoURL,
                                  change: change, sha: r.payload.map(\.sha) ?? sha, ref: ref,
                                  base: open.map(\.base) ?? merge.map(\.base) ?? "-",
                                  content: open.map { PRBody.contentDigest(title: $0.title, body: $0.body) } ?? "-",
                                  repoVisibility: r.repoVisibility, taintedSession: r.taintedSession, itemTainted: r.itemTainted,
                                  externalInput: r.externalInput, firstUse: r.firstUse,
                                  touchesWorkflows: r.payload.map { $0.touchesWorkflows ? "yes" : "no" } ?? "-", reason: reason,
                                  number: merge?.number, head: merge?.head, method: merge?.method.rawValue,
                                  commitTitle: merge?.commitTitle, commitMessage: merge?.commitMessage,
                                  lease: r.payload?.lease, issue: comment?.issue,
                                  bodyDigest: comment.map { PRBody.hex(SHA256.hash(Data($0.body.utf8))) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return PRBody.hex(SHA256.hash(try encoder.encode(canonical))) } catch {
            // A plain struct of strings and booleans always encodes; if it ever did not, no approval could match it.
            return "unencodable:\(UUID().uuidString)"
        }
    }
}
