import Foundation
import GRDB

/// One status comment the engine says on an item's origin issue (Plan X8 Task 9, spec §8.5.2 "Sync back"; Ruling 36), table
/// `issueComment` (`"vX5-pr-11"`). A `comment` channel action: decided by the one gate (`PRActionGate`), an `ask` on the
/// owner's `prAction` card bound to exactly this comment (Rulings 26, X8-21/29). The text is the engine's alone — a fixed
/// sentence naming the item's key (or the PR's number) and the marker `<!-- brahma:<requestId> -->` — never agent text and never
/// the item's title (X8-22, Ruling 44). The request id is persisted per (item, kind): an unknown outcome, a restart or a record
/// a restore dropped is reconciled by reading the issue's comments for its marker, never by posting blind (§8.4.7).
public struct IssueComment: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "issueComment"

    /// What the comment says.
    public enum Kind: String, Codable, Sendable, DatabaseValueConvertible {
        /// The item went In progress: `Brahma picked this up as <KEY>`.
        case pickedUp = "picked-up"
        /// Its pull request opened: `Brahma opened PR #<n> for this issue`.
        case prOpened = "pr-opened"
    }

    /// Where the request stands (§8.4.7's outcomes).
    public enum State: String, Codable, Sendable, DatabaseValueConvertible {
        /// Not sent: waiting on the gate, the owner's card, or the next pass.
        case pending
        /// Recorded before the POST: an outcome not known yet (a lost answer, a crash) is read back by the marker.
        case sending
        /// On GitHub (`commentId`).
        case posted
        /// GitHub refused it for good (4xx): never sent again.
        case failed
        /// Task 10 fix round 1 (X8-54): the owner skipped it (`Store.skipIssueComment`): never sent, never read back again.
        case skipped
    }

    /// `<itemId>-picked-up` or `<itemId>-pr-<n>`: the request's idempotency key, and the marker's id.
    public var requestId: String
    public var companyId: String
    public var itemId: String
    public var kind: Kind
    /// `prOpened` only.
    public var prNumber: Int?
    /// The issue's repository, `<owner>/<name>` lowercased (the company's issue link when the request was made).
    public var repo: String
    public var issueNumber: Int
    /// Exactly what is posted (`IssueComment.body`).
    public var body: String
    public var state: State
    public var commentId: Int? = nil
    /// Why it waits, or what GitHub said.
    public var lastError: String? = nil
    public var createdAt: Date
    public var updatedAt: Date
    /// X8-54 (`"vX5-pr-14"`): how many passes in a row found the issue flooded past the read cap; 0 otherwise.
    public var floodCount: Int = 0
    /// X8-54: no pass reads the comment back before this time (the flood backoff); nil when due.
    public var notBefore: Date? = nil

    /// What a skipped comment records as why.
    public static let skippedText = "skipped by the owner: never sent"
    /// Task 10 fix round 2: what a skipped `sending` record says — its POST went out with no known answer.
    public static let skippedUnknownText = "skipped by the owner: outcome unknown — it may already be on GitHub"

    public init(requestId: String, companyId: String, itemId: String, kind: Kind, prNumber: Int?, repo: String, issueNumber: Int, body: String,
                state: State, commentId: Int? = nil, lastError: String? = nil, createdAt: Date, updatedAt: Date,
                floodCount: Int = 0, notBefore: Date? = nil) {
        self.requestId = requestId; self.companyId = companyId; self.itemId = itemId; self.kind = kind; self.prNumber = prNumber
        self.repo = repo; self.issueNumber = issueNumber; self.body = body; self.state = state; self.commentId = commentId
        self.lastError = lastError; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.floodCount = floodCount; self.notBefore = notBefore
    }

    /// The card's slot for this comment in `prActionApproval.sha` (one card per comment): `picked-up` or `pr-<n>`.
    public var slot: String { kind == .pickedUp ? kind.rawValue : "pr-\(prNumber ?? 0)" }

    /// The request id of (item, kind): engine data only (the item's id, the kind, the PR number).
    public static func requestId(itemId: String, kind: Kind, prNumber: Int?) -> String? {
        switch kind {
        case .pickedUp: return "\(itemId)-picked-up"
        case .prOpened:
            guard let prNumber, prNumber > 0 else { return nil }
            return "\(itemId)-pr-\(prNumber)"
        }
    }

    /// The marker every engine comment ends with.
    public static func marker(_ requestId: String) -> String { "<!-- brahma:\(requestId) -->" }

    /// The comment's whole text: the engine's sentence, a blank line, the marker. Nil — nothing is said — when the key or the
    /// request id is not of the engine's own shape (letters, digits and `-` only), so no other text can ever ride along.
    public static func body(kind: Kind, key: String, prNumber: Int?, requestId: String) -> String? {
        // `\A`…`\z`: the end is the end of the text, whatever regex options a later edit adds (with `anchorsMatchLines`, `$`
        // would also match before a line break).
        let safe = #"\A[A-Za-z0-9]+(-[A-Za-z0-9]+)*\z"#
        guard key.range(of: safe, options: .regularExpression) != nil, requestId.range(of: safe, options: .regularExpression) != nil else {
            return nil
        }
        let sentence: String
        switch kind {
        case .pickedUp: sentence = "Brahma picked this up as \(key)"
        case .prOpened:
            guard let prNumber, prNumber > 0 else { return nil }
            sentence = "Brahma opened PR #\(prNumber) for this issue"
        }
        return "\(sentence)\n\n\(marker(requestId))"
    }
}
