import Foundation

/// The issue import's periodic step (Plan X8 Task 7; spec §8.5.2). Every `interval`, for each company with a `github` issue
/// link whose target GitHub can have, one poll: `GitHubAPI.issues` with the link's label, `state=open` and the cursor as
/// `since`; of what comes back, the `IssueImport.limits.perPoll` oldest-updated (the rest next poll); pull requests and
/// issues with no title are skipped; an issue with no item yet becomes one (`Store.importIssue`: EXTERNAL title and body,
/// bounded, the origin and the author's trust, tainted unless trusted); one already imported is re-checked
/// (`Store.recheckImportedIssue`: a changed title or body only ever narrows trust). The cursor moves to the last
/// `updated_at` processed, through the engine-only `Store.recordIssuePoll` (Ruling 24: never the owner's target or label).
///
/// "Paused" (this tree has no channel pause): the owner's stop, a company not running, or no link — no GitHub call, no write;
/// it is checked before the call and again before anything is written. A GitHub error, or an import that could not be
/// written, holds the cursor where it was and backs the company off (`firstBackoff`, doubling to `maxBackoff`, in memory).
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
        let issues: [GitHubIssue]
        do { issues = try await github.issues(repo, label: link.label, state: "open", since: link.cursor) } catch {
            note("\(company.name): the issues of \(repo.owner)/\(repo.name) could not be read: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        let trust: TrustList
        do { trust = TrustList(logins: try store.trustedLogins(companyId: company.id).map(\.login)) } catch {
            note("\(company.name): the trusted logins could not be read: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        // A stop or a pause that came while GitHub was read: nothing is written.
        guard !Self.paused(store, companyId: company.id) else { return .ok }
        let batch = issues.sorted { ($0.updatedAt, $0.number) < ($1.updatedAt, $1.number) }.prefix(IssueImport.limits.perPoll)
        var cursor = link.cursor
        var outcome = Outcome.ok
        for issue in batch {
            let seen = Self.cursorText(issue.updatedAt)
            guard IssueImport.importable(issue) else {
                cursor = Self.later(cursor, seen)   // a pull request or an untitled issue: skipped, never imported
                continue
            }
            let existing: WorkItem?
            do { existing = try store.itemByOrigin(companyId: company.id, originURL: issue.htmlURL) } catch {
                note("\(company.name): issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be looked up: \(Store.flat("\(error)", max: 200))")
                outcome = .retry
                break
            }
            // Ruling X8-43: the edit history decides trust, so it is read only where trust is at stake — a listed author's
            // issue that is new, or already imported and still trusted. Unreadable: a new issue imports untrusted (fail
            // closed); a trusted item is left as it is and the poll stops here (the cursor holds, the issue is read again).
            var edits: GitHubIssueEdits?
            let stillTrusted: Bool
            if let existing { stillTrusted = existing.originTrusted } else { stillTrusted = true }
            if trust.isTrusted(login: issue.user.login), stillTrusted {
                do { edits = try await github.issueEdits(repo, number: issue.number) } catch {
                    note("\(company.name): the edit history of issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be read: \(Store.flat("\(error)", max: 200))")
                    if existing != nil { outcome = .retry; break }
                }
            }
            guard let snapshot = IssueImport.snapshot(issue, trust: trust, edits: edits) else {
                cursor = Self.later(cursor, seen)
                continue
            }
            do {
                if let existing {
                    try store.recheckImportedIssue(item: existing, snapshot: snapshot, now: now)
                } else {
                    try store.importIssue(companyId: company.id, snapshot: snapshot, now: now)
                }
            } catch {
                // The cursor stays at the last issue written: this one is read again next time.
                note("\(company.name): issue #\(issue.number) of \(repo.owner)/\(repo.name) could not be imported: \(Store.flat("\(error)", max: 200))")
                outcome = .retry
                break
            }
            cursor = Self.later(cursor, seen)
        }
        do { try store.recordIssuePoll(companyId: company.id, provider: .github, cursor: cursor, lastPolled: now, by: .system) } catch {
            note("\(company.name): the poll could not be recorded: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        return outcome
    }

    /// `since` as GitHub takes it (ISO 8601, UTC, whole seconds): the same text form compares chronologically.
    static func cursorText(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// The cursor never moves back.
    static func later(_ current: String?, _ seen: String) -> String {
        guard let current, current > seen else { return seen }
        return current
    }

    private nonisolated func note(_ text: String) {
        FileHandle.standardError.write(Data("brahma issue import: \(text)\n".utf8))
    }
}
