import Foundation
import GRDB

/// The status comments on items' origin issues (Plan X8 Task 9, `IssueComment`), and the origin issue's state as the import
/// last saw it. The landing machine sends the comments (`PRLandingMachine.syncComments`, from the PR step's tick); these are its
/// records. No agent tool reaches any of it.
extension Store {
    /// `<owner>/<name>` lowercased: GitHub's names are case-insensitive (Ruling 47 / X8-44's canonical form).
    static func issueRepoSlug(_ repo: GitHubRepoRef) -> String { "\(repo.owner)/\(repo.name)".lowercased() }

    /// The comments owed for the company (or one item), oldest first, not yet on GitHub nor refused for good. First, in the same
    /// write, every request now due is recorded once (its request id fixed from then on):
    /// - `picked-up`: an item whose origin is an issue of `issueRepo` (the company's issue link) and that has gone In progress
    ///   (`everStarted`, set by every transition to In progress — the store's own mark, so the comment is never made inside it);
    /// - `pr-opened`: such an item whose landing records a pull request, when the PR is on that same repository (`prRepo`):
    ///   `#<n>` must name the PR on the issue's own repository.
    /// A record exists for a request at most once; a record already there is never rewritten.
    func dueIssueComments(companyId: String, issueRepo: GitHubRepoRef, prRepo: GitHubRepoRef?, itemId: String? = nil,
                          now: Date) throws -> [IssueComment] {
        try writer.write { db in
            let prefix = IssueImport.originPrefix(repo: issueRepo), slug = Self.issueRepoSlug(issueRepo)
            var items = WorkItem.filter(Column("companyId") == companyId && Column("originURL") != nil)
            if let itemId { items = items.filter(Column("id") == itemId) }
            for item in try items.order(Column("number")).fetchAll(db) {
                let url = IssueImport.canonicalOriginURL(item.originURL ?? "")
                guard url.hasPrefix(prefix), let number = Int(url.dropFirst(prefix.count)), number > 0 else { continue }
                var due: [(IssueComment.Kind, Int?)] = []
                if item.everStarted { due.append((.pickedUp, nil)) }
                if let prRepo, Self.issueRepoSlug(prRepo) == slug, let pr = try PRLanding.fetchOne(db, key: item.id)?.prNumber {
                    due.append((.prOpened, pr))
                }
                for (kind, pr) in due {
                    guard let requestId = IssueComment.requestId(itemId: item.id, kind: kind, prNumber: pr),
                          try IssueComment.fetchOne(db, key: requestId) == nil,
                          let body = IssueComment.body(kind: kind, key: item.key, prNumber: pr, requestId: requestId) else { continue }
                    try IssueComment(requestId: requestId, companyId: companyId, itemId: item.id, kind: kind, prNumber: pr, repo: slug,
                                     issueNumber: number, body: body, state: .pending, createdAt: now, updatedAt: now).insert(db)
                }
            }
            var owed = IssueComment.filter(Column("companyId") == companyId
                                           && [IssueComment.State.pending.rawValue, IssueComment.State.sending.rawValue].contains(Column("state")))
            if let itemId { owed = owed.filter(Column("itemId") == itemId) }
            return try owed.order(Column("createdAt"), Column("requestId")).fetchAll(db)
        }
    }

    /// The item's comment records (any state), oldest first.
    public func issueComments(itemId: String) throws -> [IssueComment] {
        try writer.read { db in try IssueComment.filter(Column("itemId") == itemId).order(Column("createdAt"), Column("requestId")).fetchAll(db) }
    }

    /// Compare-and-set: changes the record (`updatedAt` set) only while it is still in one of `states`. False — nothing written —
    /// when another pass moved it on (or it is gone).
    @discardableResult
    func casIssueComment(requestId: String, from states: Set<IssueComment.State>, now: Date, _ change: (inout IssueComment) -> Void) throws -> Bool {
        try writer.write { db in
            guard var row = try IssueComment.fetchOne(db, key: requestId), states.contains(row.state) else { return false }
            change(&row)
            row.updatedAt = now
            try row.update(db)
            return true
        }
    }

    /// Task 9 follow-up (review minor 1): the earliest time the engine's own comment for `comment` can have — the read-back
    /// reads only comments GitHub updated since (less `PRLandingMachine.commentReadSkew`). The record's `createdAt`, unless the
    /// record may be one a restore dropped and the engine made again: the item predates the latest restore and the record
    /// postdates it — then the item's `createdAt` (its comment may have been posted before the restore, never before the item).
    func issueCommentReadFloor(_ comment: IssueComment) throws -> Date {
        try writer.read { db in
            guard try db.tableExists("restoreEvent"),
                  let restored = try Date.fetchOne(db, sql: "SELECT MAX(restoredAt) FROM restoreEvent"), comment.createdAt >= restored,
                  let itemCreated = try Date.fetchOne(db, sql: "SELECT createdAt FROM workItem WHERE id = ?", arguments: [comment.itemId]),
                  itemCreated < restored else { return comment.createdAt }
            return itemCreated
        }
    }

    /// Ruling X8-46: the login the engine's token posts as on `repo` (`owner/name` lowercased), as learned; nil when unknown.
    func githubLogin(repo: String) throws -> String? {
        try writer.read { db in try String.fetchOne(db, sql: "SELECT login FROM githubLogin WHERE repo = ?", arguments: [repo]) }
    }

    /// Ruling X8-46: records the login GitHub named for the engine's own POST, or that `GET /user` answered — never a login read
    /// off anyone else's comment. The latest wins (a reconnect under another account).
    func recordGitHubLogin(repo: String, login: String, now: Date) throws {
        let login = login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { return }
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO githubLogin (repo, login, learnedAt) VALUES (?, ?, ?)
                ON CONFLICT(repo) DO UPDATE SET login = excluded.login, learnedAt = excluded.learnedAt
                """, arguments: [repo, login, now])
        }
    }

    /// Whether a comment of the company has reached GitHub (X4 rule 2: the first use of `comment` asks).
    func hasPostedIssueComment(companyId: String) throws -> Bool {
        try writer.read { db in
            try IssueComment.filter(Column("companyId") == companyId && Column("state") == IssueComment.State.posted.rawValue).fetchCount(db) > 0
        }
    }

    /// The import saw the item's origin issue `closed` on GitHub (or open). A close not seen before is told to the item's owner
    /// agent once, as a work notice in the engine's words (the issue's number and the item's key — never the issue's text); the
    /// item's state, text and trust are untouched and nothing is closed by the engine (spec §8.5.2: only GitHub closes an issue,
    /// through `Fixes #n`). A done item is not told (its PR's `Fixes #n` is how it closes). Seen open again: forgotten, so a later
    /// close is told again.
    func recordOriginIssueState(itemId: String, number: Int, closed: Bool, now: Date) throws {
        try writer.write { db in
            guard let item = try WorkItem.fetchOne(db, key: itemId),
                  let was = try Bool.fetchOne(db, sql: "SELECT originClosed FROM workItem WHERE id = ?", arguments: [itemId]), was != closed else { return }
            try db.execute(sql: "UPDATE workItem SET originClosed = ? WHERE id = ?", arguments: [closed, itemId])
            guard closed, item.status != .done, let owner = item.ownerId else { return }
            let text = "github issue #\(number) was closed on GitHub. \(item.key) is unchanged: Brahma never closes an issue or changes an "
                + "item because one was closed; check with the owner whether the work is still wanted"
            try recordItemEvent(db: db, item: item, actor: "system", kind: .edited, text: text, alsoNotify: [owner], onlyAlsoNotify: true,
                                taintedOverride: false, now: now)
        }
    }
}
