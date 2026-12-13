import Foundation

/// The issue import's periodic step (Plan X8 Task 7; spec §8.5.2). Every `interval`, for each company with a `github` issue
/// link whose target GitHub can have, one poll: `GitHubAPI.issues` with the link's label, `state=all` (Task 9: a closed issue
/// is never imported; an imported one closed on GitHub is a work notice to its owner agent, never an engine close or an item
/// state change) and the cursor as `since`; of what comes back, the `IssueImport.limits.perPoll` oldest-updated (the rest next poll); pull requests and
/// issues with no title are skipped; an issue with no item yet becomes one (`Store.importIssue`: EXTERNAL title and body,
/// bounded, the origin and the author's trust, tainted unless trusted); one already imported is re-checked
/// (`Store.recheckImportedIssue`: a changed title or body only ever narrows trust). The cursor moves to the last issue
/// processed, `(updated_at, number)` with a strict tie-breaker (Ruling 46), through the engine-only `Store.recordIssuePoll`
/// (Ruling 24: never the owner's target or label; fix round 1: only on the link that was polled).
///
/// Ruling 45: an imported item still trusted whose edit history cannot be read is judged by its content hash first (changed:
/// downgraded); unchanged, it alone is held — the issues after it are still processed, but the cursor never passes it — and
/// after `IssueImport.maxHistoryMisses` consecutive unreadable syncs it is downgraded (fail closed) with one owner alert.
///
/// Ruling 47: the cursor takes a number only for a second settled `settleSeconds` before GitHub's clock; the open seconds are
/// read again every poll (an edit landing in the cursor's own second is never missed), and so is the last second of a page
/// a conformer did not finish (`GitHubIssueList.complete`); when such a conformer leaves the cursor nowhere to go, the
/// company is held with one owner alert — no issue is ever skipped.
///
/// "Paused" (this tree has no channel pause): the owner's stop, a company not running, or no link — no GitHub call, no write;
/// it is checked before the call, after it, after every history read and before each issue's writes; a stop or a link the
/// owner changed or removed meanwhile ends the poll with nothing more written — not the cursor, not `lastPolled` (Ruling 47;
/// what was written is re-checked, idempotently, next poll). A GitHub error, or an import that could not be written, holds the
/// cursor where it was and backs the company off (`firstBackoff`, doubling to `maxBackoff`, in memory).
///
/// Not wired into `Orchestrator.schedule`: the tick needs a production `GitHubAPI`, and there is none on this tree (the
/// import is dormant; X4's channel core wires it after the PR step, per the inventory's `issueImport` row).
public actor IssueImportStep {
    /// Seconds between two polls of one company.
    public static let interval: TimeInterval = 300
    /// The first back-off after a failed poll; doubles per failure, up to `maxBackoff`.
    public static let firstBackoff: TimeInterval = 600
    public static let maxBackoff: TimeInterval = 3600

    let store: Store
    let github: any GitHubAPI
    private var due: [String: Date] = [:]
    private var backoff: [String: TimeInterval] = [:]
    private var ticking = false

    public init(store: Store, github: any GitHubAPI) {
        self.store = store
        self.github = github
    }

    enum Outcome { case ok, retry }

    /// One step: every linked company that is due and not paused.
    public func tick(now: Date) async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        let companies: [Company]
        do { companies = try store.companies() } catch {
            return note("the companies could not be read: \(error)")
        }
        var linked = Set<String>()
        for company in companies where (due[company.id] ?? .distantPast) <= now {
            let link: IssueLink?
            do { link = try store.issueLink(companyId: company.id, provider: .github) } catch {
                note("\(company.name): the issue link could not be read: \(error)")
                continue
            }
            guard let link else { continue }   // unlinked: nothing to poll, nothing to write
            linked.insert(company.id)
            guard !Self.paused(store, companyId: company.id) else { continue }
            guard let repo = link.githubRepo else {
                note("\(company.name): the issue link's target '\(Store.flat(link.target, max: 80))' is not a GitHub repository; not polled")
                record(company.id, .ok, now: now)
                continue
            }
            let outcome = await poll(company, link: link, repo: repo, now: now)
            record(company.id, outcome, now: now)
        }
        due = due.filter { linked.contains($0.key) }
        backoff = backoff.filter { linked.contains($0.key) }
    }

    /// The owner's stop or a company not running. A read that fails counts as paused.
    static func paused(_ store: Store, companyId: String) -> Bool {
        do {
            if try store.engineStopped() != nil { return true }
            guard let company = try store.company(id: companyId) else { return true }
            return company.status != .running
        } catch {
            FileHandle.standardError.write(Data("brahma issue import: company \(companyId): the stop could not be read (held): \(error)\n".utf8))
            return true
        }
    }

    private func record(_ companyId: String, _ outcome: Outcome, now: Date) {
        switch outcome {
        case .ok:
            backoff[companyId] = nil
            due[companyId] = now.addingTimeInterval(Self.interval)
        case .retry:
            let delay = backoff[companyId].map { min($0 * 2, Self.maxBackoff) } ?? Self.firstBackoff
            backoff[companyId] = delay
            due[companyId] = now.addingTimeInterval(delay)
        }
    }

    /// One poll of one company.
    private func poll(_ company: Company, link: IssueLink, repo: GitHubRepoRef, now: Date) async -> Outcome {
        // Fix round 1: a link stored without a label polls the default one (never every open issue); one GitHub's `labels=`
        // would read as a list (or that no link could have stored) is not polled.
        let label = link.label ?? IssueImport.defaultLabel
        guard IssueLinkSwitch.validLabel(label) == label else {
            note("\(company.name): the issue link's label is not one a link can have; not polled")
            return .ok
        }
        let after = Self.position(link.cursor)
        let list: GitHubIssueList
        // Task 9: open and closed alike, so a close on GitHub is seen (a closed issue is never imported; one already imported
        // is a notice to its owner agent — `Store.recordOriginIssueState`).
        do { list = try await github.issues(repo, label: label, state: "all", since: after?.since) } catch {
            note("\(company.name): the issues of \(repo.owner)/\(repo.name) could not be read: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        let trust: TrustList
        do { trust = TrustList(logins: try store.trustedLogins(companyId: company.id).map(\.login)) } catch {
            note("\(company.name): the trusted logins could not be read: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        // A stop, a pause or a relink that came while GitHub was read: nothing is written.
        guard case .yes = Self.stillPolling(store, link: link) else { return .ok }
        let issues = list.issues
        // Ruling 47, the settle horizon: an issue edited after this read can still carry an `updated_at` in the last moments
        // before it (same second, GitHub's index lag), so the cursor takes a number only for a second older than
        // `settleSeconds` before GitHub's own clock (the response `Date`; the engine's when none was read); from `openFrom` on,
        // every poll reads the issues again. A conformer that stopped early (`complete == false`) may have left out issues of
        // the last second it returned (GitHub orders one second's issues arbitrarily), so that second stays open too.
        // GitHub's `Date` is never trusted to be later than the engine's clock (a far-future one would settle every second).
        var openFrom = Self.cursorText(min(list.serverDate ?? now, now).addingTimeInterval(-Self.settleSeconds))
        if !list.complete, let last = issues.map({ Self.cursorText($0.updatedAt) }).max(), last < openFrom { openFrom = last }
        // Ruling 46: the cursor is the last issue processed, (updated_at, number), and only issues strictly after it count — so
        // any number of issues updated in one second are taken `perPoll` at a time, and none already judged is read again.
        let batch = (after.map { a in issues.filter { Self.isAfter($0, a) } } ?? issues)
            .sorted { (Self.cursorText($0.updatedAt), $0.number) < (Self.cursorText($1.updatedAt), $1.number) }
            .prefix(IssueImport.limits.perPoll)
        var cursor = link.cursor
        var held = false
        var outcome = Outcome.ok
        for issue in batch {
            // Fix round 1: a stop, a pause, or a link the owner changed or removed while GitHub was read (or while earlier issues
            // were written) — nothing more is written, not even the cursor when the link is not the one polled.
            switch Self.stillPolling(store, link: link) {
            case .yes: break
            case .paused: return .ok   // Ruling 47: nothing written, not even the cursor (re-processing is idempotent)
            case .relinked: return .ok
            }
            let seen = Self.cursorText(issue.updatedAt, number: issue.number)
            // Ruling 45: past an item held for an unreadable history the cursor stays put (later issues are still processed).
            func advance() { if !held { cursor = seen } }
            guard IssueImport.importable(issue) else {
                advance()   // a pull request or an untitled issue: skipped, never imported
                continue
            }
            let url = IssueImport.originURL(repo: repo, number: issue.number)
            let existing: WorkItem?
            do { existing = try store.itemByOrigin(companyId: company.id, originURL: url) } catch {
                note("\(company.name): issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be looked up: \(Store.flat("\(error)", max: 200))")
                outcome = .retry
                break
            }
            // Task 9: a closed issue never becomes an item.
            guard existing != nil || issue.state == "open" else {
                advance()
                continue
            }
            // Ruling X8-43: the edit history decides trust, so it is read only where trust is at stake — a new issue of a listed
            // author, or an imported item still trusted (whoever its author is now: fix round 1). Unreadable: a new issue imports
            // untrusted at once (fail closed); a trusted item is judged by Ruling 45 below.
            let readHistory = existing.map(\.originTrusted) ?? trust.isTrusted(githubLogin: issue.user.login)
            var edits: GitHubIssueEdits?
            var unreadable = false
            if readHistory {
                do { edits = try await github.issueEdits(repo, number: issue.number) } catch {
                    unreadable = true
                    note("\(company.name): the edit history of issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be read: \(Store.flat("\(error)", max: 200))")
                }
                // The history read awaited: re-check before writing.
                switch Self.stillPolling(store, link: link) {
                case .yes: break
                case .paused: return .ok
                case .relinked: return .ok
                }
            }
            do {
                // Task 9: closed on GitHub (by `Fixes #n` or by hand) — a notice to the item's owner agent, once; never an engine
                // close, never an item state change. Open again: a later close is told again.
                if let existing {
                    try store.recordOriginIssueState(itemId: existing.id, number: issue.number, closed: issue.state == "closed", now: now)
                }
                if let existing, existing.originTrusted, unreadable {
                    // Ruling 45: the content-hash rule first — a changed title or body drops trust whatever the history.
                    let hash = IssueImport.contentHash(title: issue.title, body: issue.body)
                    if hash != existing.originHash, let snapshot = IssueImport.snapshot(issue, repo: repo, trust: trust, edits: .unedited) {
                        try store.recheckImportedIssue(item: existing, snapshot: snapshot, now: now)
                    } else if case .held = try store.recordUnreadableIssueHistory(item: existing, now: now) {
                        held = true   // only this item waits: the cursor never passes it, the issues after it go on
                        continue
                    }
                } else {
                    guard let snapshot = IssueImport.snapshot(issue, repo: repo, trust: trust, edits: edits) else {
                        advance()
                        continue
                    }
                    if let existing {
                        try store.recheckImportedIssue(item: existing, snapshot: snapshot, historyRead: edits != nil, now: now)
                    } else {
                        try store.importIssue(companyId: company.id, snapshot: snapshot, now: now)
                    }
                }
            } catch {
                // The cursor stays at the last issue written: this one is read again next time.
                note("\(company.name): issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be imported: \(Store.flat("\(error)", max: 200))")
                outcome = .retry
                break
            }
            advance()
        }
        let settled = Self.settle(cursor, openFrom: openFrom, previous: link.cursor)
        // Ruling 47: a conformer that stopped early and a cursor that cannot move — every issue it returns is at or after the
        // second the cursor already holds open. Nothing is skipped (the cursor stays), but nothing new can be reached either:
        // the owner is told once, and the company backs off.
        if !list.complete, !held, outcome == .ok, settled == link.cursor {
            do { try store.raiseIssueImportStalled(companyId: company.id, repo: repo, at: Self.position(settled)?.since ?? openFrom, now: now) } catch {
                note("\(company.name): the stalled-import alert could not be raised: \(Store.flat("\(error)", max: 200))")
            }
            note("\(company.name): the issues of \(repo.owner)/\(repo.name) could not be read past \(openFrom) (one page only); held")
            return record(company, link: link, cursor: settled, now: now, .retry)
        }
        return record(company, link: link, cursor: settled, now: now, outcome)
    }

    /// Ruling 47: seconds before GitHub's clock after which an issue's second counts as settled (no later edit can still land
    /// in it as seen through the list).
    public static let settleSeconds: TimeInterval = 120

    /// The cursor to record: `cursor` itself when its second is settled (before `openFrom`), else `<openFrom>#0` — that second
    /// and every later one read again next poll. A previous cursor is kept only when it is itself `#0` at or after `openFrom`
    /// (an open second already re-read); a NUMBERED one in a second that is open now moves back to `<openFrom>#0` (fix round
    /// 3: a number in an open second could pass a same-second edit).
    static func settle(_ cursor: String?, openFrom: String, previous: String?) -> String? {
        guard let cursor, let at = position(cursor), at.since >= openFrom else { return cursor }
        let open = "\(openFrom)#0"
        guard let previous, let before = position(previous), before.number == 0, before.since > openFrom else { return open }
        return previous
    }

    /// Records the poll on the link that was polled (fix round 1: never on a link the owner changed meanwhile).
    private func record(_ company: Company, link: IssueLink, cursor: String?, now: Date, _ outcome: Outcome) -> Outcome {
        do {
            try store.recordIssuePoll(companyId: company.id, provider: .github, target: link.target, label: link.label, cursor: cursor,
                                      lastPolled: now, by: .system)
        } catch {
            note("\(company.name): the poll could not be recorded: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        return outcome
    }

    enum Still { case yes, paused, relinked }

    /// Whether the poll may write: not paused (`paused`), and the company's github link still the one polled (same target and
    /// label). A read that fails counts as relinked (nothing written).
    static func stillPolling(_ store: Store, link: IssueLink) -> Still {
        if paused(store, companyId: link.companyId) { return .paused }
        do {
            guard let now = try store.issueLink(companyId: link.companyId, provider: link.provider),
                  now.target == link.target, now.label == link.label else { return .relinked }
            return .yes
        } catch {
            FileHandle.standardError.write(Data("brahma issue import: company \(link.companyId): the issue link could not be read (held): \(error)\n".utf8))
            return .relinked
        }
    }

    /// `since` as GitHub takes it (ISO 8601, UTC, whole seconds): the same text form compares chronologically.
    static func cursorText(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// Ruling 46: the cursor — the last issue processed — as `<updated_at>#<number>`.
    static func cursorText(_ date: Date, number: Int) -> String { "\(cursorText(date))#\(number)" }

    /// The cursor read back: `since` (its time) and the number it stopped at. A cursor written before Ruling 46 (a time alone)
    /// stops at number 0, so every issue of that second is processed again (each a re-check; nothing is imported twice). One
    /// that cannot be read is no cursor (the poll starts over, the same way).
    static func position(_ cursor: String?) -> (since: String, number: Int)? {
        guard let cursor else { return nil }
        let parts = cursor.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), ISO8601DateFormatter().date(from: parts[0]) != nil else { return nil }
        guard parts.count == 2 else { return (parts[0], 0) }
        guard let number = Int(parts[1]), number >= 0 else { return nil }
        return (parts[0], number)
    }

    /// Strictly after the cursor in (updated_at, number) order.
    static func isAfter(_ issue: GitHubIssue, _ cursor: (since: String, number: Int)) -> Bool {
        let at = cursorText(issue.updatedAt)
        return at > cursor.since || (at == cursor.since && issue.number > cursor.number)
    }

    private nonisolated func note(_ text: String) {
        FileHandle.standardError.write(Data("brahma issue import: \(text)\n".utf8))
    }
}
