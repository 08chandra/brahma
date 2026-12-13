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
                guard let number = PathBytes.dropping(url, prefix: prefix).flatMap({ Int($0) }), number > 0 else { continue }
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
            // X8-54: a comment backing off a flooded issue waits for its time.
            owed = owed.filter(Column("notBefore") == nil || Column("notBefore") <= now)
            return try owed.order(Column("createdAt"), Column("requestId")).fetchAll(db)
        }
    }

    /// X8-54: the company's comments that wait with a reason (pending or sending, `lastError` set), oldest first: what
    /// `brahma issues <co> list` shows and the owner may skip.
    public func heldIssueComments(companyId: String) throws -> [IssueComment] {
        try writer.read { db in
            try IssueComment.filter(Column("companyId") == companyId && Column("lastError") != nil
                                    && [IssueComment.State.pending.rawValue, IssueComment.State.sending.rawValue].contains(Column("state")))
                .order(Column("createdAt"), Column("requestId")).fetchAll(db)
        }
    }

    /// Task 10 fix round 1 (X8-54): the owner skips a comment that waits (pending, or sending with its outcome unknown): it is
    /// never sent and never read back again, and the request is not made again (the record stays, `skipped`). Owner only: the
    /// minted principal, refused in an agent process before any lookup. `notFound` for another company's or a settled one.
    /// Task 10 fix round 2: in the same write the comment's owner card for its slot is void (a waiting one superseded, an
    /// approval not yet used forgotten) and its flood alert (`issue-comment-read-capped:<id>`) resolves; a `sending` record —
    /// its outcome unknown — says it may already be on GitHub (`skippedUnknownText`), never "never sent".
    @discardableResult
    public func skipIssueComment(companyId: String, requestId: String, owner: OwnerPrincipal, now: Date = Store.now()) throws -> IssueComment {
        try ProcessRole.refuseInAgentProcess()
        return try writer.write { db in
            guard var row = try IssueComment.fetchOne(db, key: requestId), row.companyId == companyId,
                  row.state == .pending || row.state == .sending else {
                throw WorkError.notFound("no comment \(requestId) waiting to be sent")
            }
            let unknown = row.state == .sending
            row.state = .skipped
            row.lastError = unknown ? IssueComment.skippedUnknownText : IssueComment.skippedText
            row.notBefore = nil
            row.updatedAt = now
            try row.update(db)
            if let card = try Self.prActionRow(db, companyId: companyId, itemId: row.itemId, action: .comment, sha: row.slot) {
                if var ask = try Ask.fetchOne(db, key: card.askId), ask.status.isPending {
                    try settle(db, ask: &ask, status: .superseded, decidedBy: "system", tellRequesterToo: false, now: now)
                }
                _ = try card.delete(db)
            }
            try resolveEngineAlerts(db, reasons: [Self.commentReadCappedReason(requestId)], now: now)
            let said = unknown ? "outcome unknown — it may already be on GitHub" : "never sent"
            try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .work,
                              text: "issue comment \(requestId) skipped by the owner (\(said))", createdAt: now).insert(db)
            return row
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

    /// Ruling X8-46: the login the company's token posts as on `repo` (`owner/name` lowercased), as learned; nil when unknown.
    /// Ruling X8-49 (f): keyed by (company, repository) — `githubCompanyLogin`, `"vX5-pr-13"` — since each company has its own
    /// token; the old repository-keyed `githubLogin` table is no longer read.
    func githubLogin(companyId: String, repo: String) throws -> String? {
        try writer.read { db in
            try String.fetchOne(db, sql: "SELECT login FROM githubCompanyLogin WHERE companyId = ? AND repo = ?", arguments: [companyId, repo])
        }
    }

    /// Ruling X8-49 (e): the company's credential generation — bumped by every forget (`forgetGitHubLogins`). A login learned
    /// over the network is recorded only if the generation read before the call is still current.
    func githubCredentialGeneration(companyId: String) throws -> Int {
        try writer.read { db in try Self.githubCredentialGeneration(db, companyId: companyId) }
    }

    static func githubCredentialGeneration(_ db: Database, companyId: String) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT generation FROM githubCredentialGeneration WHERE companyId = ?", arguments: [companyId]) ?? 0
    }

    /// Ruling X8-46: records the login GitHub named for the engine's own POST, or that `GET /user` answered — never a login read
    /// off anyone else's comment. The latest wins (a reconnect under another account). Ruling X8-49 (e): `generation` is the
    /// company's credential generation read before the call that learned it; if the credential changed since (the login was
    /// forgotten while the call was out), nothing is recorded and false is returned — the login may be the old token's. Nil
    /// (tests, a fixture): the current generation.
    @discardableResult
    func recordGitHubLogin(companyId: String, repo: String, login: String, generation: Int? = nil, now: Date) throws -> Bool {
        let login = login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { return false }
        return try writer.write { db in
            if let generation, try Self.githubCredentialGeneration(db, companyId: companyId) != generation { return false }
            try db.execute(sql: """
                INSERT INTO githubCompanyLogin (companyId, repo, login, learnedAt) VALUES (?, ?, ?, ?)
                ON CONFLICT(companyId, repo) DO UPDATE SET login = excluded.login, learnedAt = excluded.learnedAt
                """, arguments: [companyId, repo, login, now])
            return true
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

    /// Ruling X8-49 (d): one owner alert per comment record whose read-back hit `PRLandingMachine.commentPageCap` (an issue
    /// flooded with comments since the record): the comment is held until the owner acts (deletes the flood, posts the status
    /// themselves, or skips it). Task 10 fix round 1 (X8-54): once per comment for good — an alert the owner already answered
    /// or dismissed is not raised again while the comment backs off.
    static func commentReadCappedReason(_ requestId: String) -> String { "issue-comment-read-capped:\(requestId)" }

    func raiseCommentReadCapped(_ comment: IssueComment, repo: GitHubRepoRef, cap: Int, now: Date = Store.now()) throws {
        try writer.write { db in
            let reason = Self.commentReadCappedReason(comment.requestId)
            let raised = try Ask.filter(Column("companyId") == comment.companyId && Column("kind") == AskKind.engineAlert
                                        && Column("subjectId") == Store.engineAlertKey(reason)).fetchCount(db)
            guard raised == 0 else { return }
            let key = try WorkItem.fetchOne(db, key: comment.itemId)?.key ?? "an item"
            let slug = try Company.fetchOne(db, key: comment.companyId)?.slug ?? "<company>"
            let text = "Issue sync-back: \(repo.owner)/\(repo.name) issue #\(comment.issueNumber) has more than \(cap) pages of comments "
                + "since Brahma's status comment for \(key) was recorded, so Brahma cannot tell whether it already posted it. The "
                + "comment is held (never posted blind) and read again on a backoff of up to 6 hours until the issue's comments fit "
                + "again. To drop it: `brahma issues \(slug) skip-comment \(comment.requestId)`, or Skip on the item's inspector."
            try EngineAlerts.raise(store: self, db: db, text: text, now: now, reason: reason, scope: .company(comment.companyId))
        }
    }
}
