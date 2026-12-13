import Foundation

/// The PR landings' periodic step (Plan X8 Task 4; spec §8.5.1 steps 3–4). Each `tick`, every open landing that is due (one
/// pass per landing every `interval`, longer after an error) gets one pass:
/// - `pushing`, `pushed`, `opening`: Task 3's `PRLandingMachine.advance` (push, then open the PR, reconciling first);
/// - `open`: the PR's status — `GET /pulls/{n}` (`mergeable_state`), the check runs on the pushed commit and the reviews. A
///   check on the head that concluded `failure`, `timed_out`, `cancelled` or `action_required` → `checksFailed`; else a
///   review requesting changes that may send the item back (Ruling 33, `bouncing`: made on the pushed commit, by a login on
///   the owner's trust list or by the repository's `OWNER`/`MEMBER`/`COLLABORATOR`) → `changesRequested`; both bring the item
///   back to its owner agent with GitHub's feedback (`PRFeedback`, `Store.returnPRFeedback`) while the landing stays open —
///   the agent's resubmit reaches `begin` again through the merge queue and the verified commit is pushed to the same branch
///   (never `--force`; the same commit reopens the landing). Else `mergeable_state == "clean"` → `mergeable`. "Required" is
///   GitHub's word, never read from branch protection (X8 reads none): `clean` means every required check and review is
///   satisfied. Otherwise the open landing records what it waits for (`isStatus`): a re-review by someone whose request for
///   changes is on an older commit, its base (`behind`), its conflicts (`dirty`), or — `blocked` with every check green — a
///   required review (GitHub gives no count without a protection read). An outsider's request for changes never sends the
///   item back (GitHub's protection still decides whether the PR can merge).
///   Not read: legacy commit statuses (`GET /commits/{ref}/status`). A repository whose required checks are statuses shows no
///   failing check runs; its `blocked` reads as waiting for a review — an X4 follow-up.
/// - `checksFailed`, `changesRequested`: watched for a close upstream (`closedUpstream`, the item given back) or a merge;
/// - `mergeable`, `merging` (Task 5): `PRLandingMachine.advance` — a human merges on GitHub, or with `--engine-merge` the
///   machine presses merge behind the owner's card; a merge that goes back to `open` (409, 405, GitHub no longer `clean`) is
///   read again at the normal interval, a merge refused for good is a hold for good;
/// - `merged` with its item not yet completed: `PRLandingMachine.complete` (the remote `main` fetch, then the item Done).
///
/// "Paused" holds everything — no GitHub call, no state change: the owner's stop, a paused company, or a merge hold that does
/// not lift itself (`Store.liftsItself`); it is checked before each landing and again right before feedback is written. A
/// GitHub error or any hold recorded by a pass backs the landing off (`firstBackoff`, doubling to `maxBackoff`; in memory, as
/// the merge queue's) with its state kept and `lastError` saying why; an owner card being waited on is polled at the normal
/// interval. A hold for good (`PRLanding.durableHold`, recorded by the code that knew — Ruling X8-36: a push or open GitHub
/// refused, the push credential refused, a PR Brahma did not open on the branch, the branch moved outside Brahma, a merge refused
/// for good) is retried only every `maxBackoff` and raises ONE owner alert per (item, commit)
/// (`Store.raisePRHoldAlert`, naming `brahma merge abandon-pr`); the alert resolves once the landing moves on. Every write is
/// a compare-and-set on what the pass read (`Store.casPRLanding`, `returnPRFeedback`, `closePRLandingUpstream`).
///
/// Not wired into `Orchestrator.schedule`: the tick needs a production `GitHubAPI`, and there is none on this tree (PR mode is
/// dormant; X4's channel core wires it, after the merge step).
public actor PRStep {
    /// Seconds between two passes over one landing.
    public static let interval: TimeInterval = 60
    /// The first back-off after a failed pass; it doubles per failure, up to `maxBackoff`.
    public static let firstBackoff: TimeInterval = 120
    public static let maxBackoff: TimeInterval = 1800
    /// `lastError` of an open landing that waits for a review (`brahma why`: "PR #n waiting for a required review").
    public static let waitingForReviewText = "waiting for a required review"
    static let reReviewPrefix = "waiting for re-review by "
    static let behindText = "behind its base — update needed"
    static let conflictsText = "has conflicts"
    static let headMovedSuffix = "the branch moved outside Brahma"

    /// How a pass went.
    enum Outcome { case ok, retry, durable(String) }

    let store: Store
    let machine: PRLandingMachine
    /// When each landing is next due, and its current back-off.
    private var due: [String: Date] = [:]
    private var backoff: [String: TimeInterval] = [:]
    /// When each company's status comments are next synced (Task 9).
    private var commentsDue: [String: Date] = [:]
    private var ticking = false

    public init(store: Store, machine: PRLandingMachine) {
        self.store = store; self.machine = machine
    }

    var github: any GitHubAPI { machine.github }

    /// One step: every due landing of every company not paused, oldest update first.
    public func tick(now: Date) async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        let companies: [Company]
        do { companies = try store.companies() } catch {
            return note("the companies could not be read: \(error)")
        }
        var open = Set<String>()
        for company in companies {
            let landings: [PRLanding]
            do { landings = try store.openPRLandings(companyId: company.id) + store.prLandingsAwaitingCompletion(companyId: company.id) } catch {
                note("\(company.name): the landings could not be read: \(error)")
                continue
            }
            open.formUnion(landings.map(\.itemId))
            for landing in landings where (due[landing.itemId] ?? .distantPast) <= now {
                // Re-read every time: a stop, a pause or a hold that came during this tick holds the rest of it.
                guard !paused(companyId: company.id) else { break }
                let outcome = await pass(landing, now: now)
                record(landing, outcome, now: now)
            }
            // Task 9: the status comments the company owes its origin issues (`picked-up` for an item that went In progress,
            // `pr-opened`), each a `comment` action through the one gate — fired here, never inside the store's transition.
            // At most once per `interval` per company (a PR's own comment also follows its pass in `advance`).
            if (commentsDue[company.id] ?? .distantPast) <= now, !paused(companyId: company.id) {
                commentsDue[company.id] = now.addingTimeInterval(Self.interval)
                await machine.syncComments(companyId: company.id)
            }
        }
        due = due.filter { open.contains($0.key) }
        backoff = backoff.filter { open.contains($0.key) }
    }

    /// The owner's stop, a paused company, or a merge hold that does not lift itself. A read that fails counts as paused.
    func paused(companyId: String) -> Bool { Self.paused(store, companyId: companyId) }

    /// `paused`, for the landing machine too (checked again right before it presses merge).
    static func paused(_ store: Store, companyId: String) -> Bool {
        do {
            if try store.engineStopped() != nil { return true }
            guard let company = try store.company(id: companyId) else { return true }
            return company.status != .running || (company.mergeHold != nil && !Store.liftsItself(company.mergeHold))
        } catch {
            FileHandle.standardError.write(Data("brahma PR step: company \(companyId): the stop and hold could not be read (held): \(error)\n".utf8))
            return true
        }
    }

    /// Schedules the landing's next pass, raises the hold alert of a hold for good — for the commit the pass held on, and only
    /// while the landing is still open there (`raisePRHoldAlert`) — and resolves it once the landing moved on.
    private func record(_ landing: PRLanding, _ outcome: Outcome, now: Date) {
        let itemId = landing.itemId
        let current: PRLanding?
        do { current = try store.prLanding(itemId: itemId) } catch {
            note("\(itemId): the landing could not be read: \(error)")
            current = nil
        }
        switch outcome {
        case .ok:
            backoff[itemId] = nil
            due[itemId] = now.addingTimeInterval(Self.interval)
        case .retry:
            let delay = backoff[itemId].map { min($0 * 2, Self.maxBackoff) } ?? Self.firstBackoff
            backoff[itemId] = delay
            due[itemId] = now.addingTimeInterval(delay)
            return   // a passing error says nothing about a hold for good
        case .durable(let why):
            backoff[itemId] = Self.maxBackoff
            due[itemId] = now.addingTimeInterval(Self.maxBackoff)
            guard current != nil else { return }
            do { try store.raisePRHoldAlert(itemId: itemId, sha: landing.pushedSHA, why: why, now: now) } catch {
                note("\(itemId): the hold alert could not be raised: \(error)")
            }
            return
        }
        // Not held for good any more (moved on, or another commit): its alerts resolve.
        guard current != nil else { return }
        do { try store.resolvePRHoldAlerts(itemId: itemId, now: now) } catch {
            note("\(itemId): the hold alert could not be resolved: \(error)")
        }
    }

    /// One pass over one landing.
    private func pass(_ landing: PRLanding, now: Date) async -> Outcome {
        switch landing.state {
        case .pushing, .pushed, .opening, .mergeable, .merging:
            await machine.advance(itemId: landing.itemId)
            let after: PRLanding?
            do { after = try store.prLanding(itemId: landing.itemId) } catch {
                note("\(landing.itemId): the landing could not be read: \(error)")
                return .retry
            }
            // The machine clears `lastError` on every step that moved; one it records is a refusal, a failure or a hold. A merge
            // that went back to `open` (409, 405, no longer `clean`) is read again at the normal interval: no hold.
            guard let after, after.state.isOpen, after.pushedSHA == landing.pushedSHA, let why = after.lastError else { return .ok }
            if after.state == .open, landing.state == .mergeable || landing.state == .merging { return .ok }
            if why.hasPrefix(PRLandingMachine.waitingText("")) { return .ok }
            return after.durableHold ? .durable(why) : .retry
        case .merged:
            await machine.complete(itemId: landing.itemId)
            let after: PRLanding?
            do { after = try store.prLanding(itemId: landing.itemId) } catch {
                note("\(landing.itemId): the landing could not be read: \(error)")
                return .retry
            }
            return after?.lastError == nil ? .ok : .retry
        case .open, .checksFailed, .changesRequested:
            return await statusStep(landing, now: now)
        default:
            return .ok
        }
    }

    // Ruling X8-36: a hold for good and whose words it carries are read from the landing (`durableHold`, `holdOrigin`), recorded
    // by the code that knew — the push's porcelain flag or helper asked again (`GitPushOutcome.rejected`/`.credentialRefused`),
    // `GitHubAPIError.rejected` on an open or a merge, the machine's own foreign-PR and merge holds, the head moved below —
    // never matched on the text.

    /// The statuses an open landing records in `lastError` while it waits on GitHub (not errors: polled at the normal interval).
    static func isStatus(_ why: String) -> Bool {
        why == waitingForReviewText || PathBytes.hasPrefix(why, reReviewPrefix) || why == behindText || why == conflictsText
    }

    // MARK: Status

    private func statusStep(_ landing: PRLanding, now: Date) async -> Outcome {
        guard let number = landing.prNumber else { return .ok }   // nothing on GitHub to read yet
        // An open landing records why it waits; one already brought back keeps its status line (the error is logged).
        func failed(_ why: String, origin: PRHoldOrigin = .engine) -> Outcome {
            guard landing.state == .open else {
                note("\(landing.itemId): \(why)")
                return .retry
            }
            return hold(landing, why, origin: origin)
        }
        guard let repo = machine.repo(landing.companyId) else { return failed(PRLandingMachine.noRepoText) }
        let pr: GitHubPR
        do {
            guard let read = try await github.pull(repo, number: number) else { return failed("PR #\(number) was not found on GitHub") }
            pr = read
        } catch {
            return failed("could not read PR #\(number) on GitHub: \(Store.flat("\(error)", max: 200))", origin: .remote)
        }
        if !pr.isOpen {
            if pr.merged {
                // Task 11: merged with its first push as the head — its required checks passed.
                if pr.headSHA == landing.pushedSHA { judgeFirstPush(landing, passed: true) }
                await machine.mergedOnGitHub(landing, pr: pr)   // a human merged it on GitHub (Task 5): proven, or held
                return .ok
            }
            do {
                try store.closePRLandingUpstream(itemId: landing.itemId, number: number, from: landing.state, sha: landing.pushedSHA, now: now)
            } catch {
                note("\(landing.itemId): the close of PR #\(number) could not be recorded: \(error)")
                return .retry
            }
            return .ok
        }
        // Already brought back: nothing more to read until the owner agent resubmits.
        guard landing.state == .open else { return touch(landing, now: now, lastError: landing.lastError) }
        guard pr.headSHA == landing.pushedSHA else {
            let why = "PR #\(number)'s head on GitHub is \(pr.headSHA.prefix(7)), not the pushed \(landing.pushedSHA.prefix(7)): " + Self.headMovedSuffix
            // Not recorded (the landing moved on while GitHub was read): no hold of this pass's; the next pass reads it anew.
            guard transition(landing, { $0.hold(why, durable: true, origin: .engine) }) else { return .ok }
            return .durable(why)
        }
        let checks: [GitHubCheckRun], reviews: [GitHubReview], trust: TrustList
        do {
            checks = try await github.checkRuns(repo, sha: landing.pushedSHA).filter { $0.headSHA == landing.pushedSHA }
            reviews = try await github.reviews(repo, number: number)
        } catch {
            return hold(landing, "could not read the checks and reviews of PR #\(number) on GitHub: \(Store.flat("\(error)", max: 200))",
                        origin: .remote)
        }
        do { trust = TrustList(logins: try store.trustedLogins(companyId: landing.companyId).map(\.login)) } catch {
            return hold(landing, "the trusted logins could not be read: \(Store.flat("\(error)", max: 200))")
        }
        let failing = checks.filter(\.isFailing)
        // Task 11 (`PRFirstPushPassRate`): the first push is judged once its outcome is known. X8 final wave: only on checks
        // that ran — GitHub's `clean` before any check registered (CI not started yet) proves nothing, so it is not judged.
        if !failing.isEmpty {
            judgeFirstPush(landing, passed: false)
        } else if !checks.isEmpty && checks.allSatisfy(\.isGreen) {
            judgeFirstPush(landing, passed: true)
        }
        let requested = Self.changesRequested(reviews)
        let bouncing = Self.bouncing(requested, head: landing.pushedSHA, trust: trust)
        if !failing.isEmpty || !bouncing.isEmpty {
            return bringBack(landing, number: number, pr: pr, failing: failing, requested: bouncing, reviews: reviews, trust: trust, now: now)
        }
        if pr.mergeableState == "clean" {
            transition(landing) { $0.state = .mergeable; $0.lastError = nil; $0.lastPolled = now }
            return .ok
        }
        // Waiting on GitHub: the first that applies.
        let stale = requested.filter { Self.mayBounce($0, trust: trust) && $0.commitId != landing.pushedSHA }
        let status: String?
        if !stale.isEmpty {
            status = Self.reReviewPrefix + stale.map { "@" + PRFeedback.shownName($0.user.login) }.joined(separator: ", ")
        } else if pr.mergeableState == "behind" {
            status = Self.behindText
        } else if pr.mergeableState == "dirty" {
            status = Self.conflictsText
        } else if pr.mergeableState == "blocked" && checks.allSatisfy(\.isGreen) {
            status = Self.waitingForReviewText
        } else {
            status = nil
        }
        return touch(landing, now: now, lastError: status)
    }

    /// The reviews that request changes now: per reviewer (logins compared as `TrustList` does), the latest decisive one
    /// (`APPROVED`, `CHANGES_REQUESTED`, `DISMISSED`), when it is `CHANGES_REQUESTED`. Oldest first.
    static func changesRequested(_ reviews: [GitHubReview]) -> [GitHubReview] {
        var latest: [String: GitHubReview] = [:]
        for review in reviews.sorted(by: { $0.id < $1.id }) where ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains(review.state) {
            latest[TrustList.normalize(review.user.login)] = review
        }
        return latest.values.filter { $0.state == "CHANGES_REQUESTED" }.sorted { $0.id < $1.id }
    }

    /// Ruling 33: a review may send the item back only when its author is on the owner's trust list or is the repository's
    /// `OWNER`, `MEMBER` or `COLLABORATOR` — on a public repository anyone can review.
    static func mayBounce(_ review: GitHubReview, trust: TrustList) -> Bool {
        trust.isTrusted(githubLogin: review.user.login) || GitHubReview.repositoryAssociations.contains(review.authorAssociation)
    }

    /// Ruling 33: of the requests for changes (`changesRequested`), those that send the item back now — made on the pushed
    /// commit (`head`) by an author who `mayBounce`. One on an older commit waits for a re-review instead.
    static func bouncing(_ requested: [GitHubReview], head: String, trust: TrustList) -> [GitHubReview] {
        requested.filter { $0.commitId == head && mayBounce($0, trust: trust) }
    }

    /// `checksFailed` (any failing check) or `changesRequested`: the feedback — the failing checks, the reviews sending it back
    /// and the comments on the pushed commit by authors who `mayBounce` — goes back with the item.
    private func bringBack(_ landing: PRLanding, number: Int, pr: GitHubPR, failing: [GitHubCheckRun], requested: [GitHubReview],
                           reviews: [GitHubReview], trust: TrustList, now: Date) -> Outcome {
        let state: PRLandingState = failing.isEmpty ? .changesRequested : .checksFailed
        let status: String
        if let first = failing.first {
            let kind = pr.mergeableState == "blocked" ? "required check" : "check"
            let more = failing.count > 1 ? " and \(failing.count - 1) more" : ""
            status = "\(kind) \"\(PRFeedback.shownName(first.name))\"\(more) failing (brought back as feedback)"
        } else {
            status = "changes requested by \(requested.map { "@" + PRFeedback.shownName($0.user.login) }.joined(separator: ", ")) (brought back as feedback)"
        }
        let detail = "PR #\(number) on GitHub: \(state == .checksFailed ? "a check failed" : "a reviewer requested changes"). "
            + "GitHub's feedback is in the item's PR feedback. Fix it and submit again: the new commit updates the same pull request."
        let comments = reviews.filter { review in
            requested.contains { $0.id == review.id }
                || (review.state == "COMMENTED" && review.commitId == landing.pushedSHA && !review.body.isEmpty && Self.mayBounce(review, trust: trust))
        }
        let written: Bool
        do {
            _ = try store.redact("")   // loads the redactor if it has not (fail closed: `make` refuses an unloaded one)
            let message = try PRFeedback.make(checks: failing, reviews: comments, trust: trust, redactor: store.redactor)
            // A stop, a pause or a hold that came while GitHub was read: nothing is written.
            guard !paused(companyId: landing.companyId) else { return .ok }
            written = try store.returnPRFeedback(itemId: landing.itemId, number: number, from: landing.state, sha: landing.pushedSHA, to: state,
                                                 status: status, detail: detail, feedback: message, now: now)
        } catch {
            return hold(landing, "PR #\(number): GitHub's feedback could not be brought back: \(Store.flat("\(error)", max: 200))")
        }
        guard !written else { return .ok }
        // Nothing written: the landing moved on meanwhile (the next pass reads it anew), or no merge request is handed to this PR.
        return hold(landing, "PR #\(number): no merge request is handed to this pull request for \(landing.pushedSHA.prefix(7)); "
                    + "GitHub's feedback was not brought back")
    }

    // MARK: Records

    /// Keeps the state, records why; backs off.
    /// Task 11: records the first push's outcome when `landing` still carries its first push unjudged (`Store.judgeFirstPush`
    /// is the compare-and-set); a failed write is logged and judged again on a later pass.
    private func judgeFirstPush(_ landing: PRLanding, passed: Bool) {
        guard landing.firstPushSHA == landing.pushedSHA, !landing.firstPushJudged else { return }
        do { try store.judgeFirstPush(itemId: landing.itemId, sha: landing.pushedSHA, passed: passed) } catch {
            note("\(landing.itemId): the first push's checks could not be recorded: \(error)")
        }
    }

    /// `origin` (X8 final wave): `.remote` when `why` carries GitHub's answer (a failed read's error text), shown "GitHub said:".
    private func hold(_ landing: PRLanding, _ why: String, origin: PRHoldOrigin = .engine) -> Outcome {
        transition(landing) { $0.hold(why, durable: false, origin: origin) }
        return .retry
    }

    /// A good read: `lastPolled`, and `lastError` as given (a good read clears an earlier read error).
    private func touch(_ landing: PRLanding, now: Date, lastError: String?) -> Outcome {
        transition(landing) { $0.lastPolled = now; $0.lastError = lastError }
        return .ok
    }

    /// Compare-and-set on the state and commit this pass read (`Store.casPRLanding`): a landing that moved on meanwhile is not
    /// written (the next pass reads it anew).
    @discardableResult
    private func transition(_ landing: PRLanding, _ change: (inout PRLanding) -> Void) -> Bool {
        do {
            return try store.casPRLanding(itemId: landing.itemId, from: [landing.state], sha: landing.pushedSHA, now: machine.clock(), change)
        } catch {
            note("\(landing.itemId): the landing could not be recorded: \(error)")
            return false
        }
    }

    private nonisolated func note(_ text: String) {
        FileHandle.standardError.write(Data("brahma PR step: \(text)\n".utf8))
    }
}
