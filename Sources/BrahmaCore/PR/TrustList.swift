import Foundation

/// The owner's trusted provider logins of one company (`trustedLogin`, Task 1), as the engine asks about them (Ruling 10; spec
/// §9.4): a PR review or an issue by a listed login is owner-trusted text, anything else EXTERNAL. Logins compare
/// case-insensitively (Ruling 25: GitHub logins are case-insensitive, so `Alice` and `alice` are one account); `Store` stores
/// new rows normalized (`normalize`) and compares older ones the same way. Task 6 adds the seed login and `isTrusted(commit:)`
/// (owner decision 18, spec §8.5.3: which commits arriving on the remote `main` are trusted).
public struct TrustList: Equatable, Sendable {
    private let logins: Set<String>

    public init(logins: [String]) {
        self.logins = Set(logins.filter(Self.isASCII).map(Self.normalize).filter { !$0.isEmpty })
    }

    /// Whether `login` is on the list. An empty login never is, nor one with a non-ASCII character (fix round 1: Unicode case
    /// folding maps look-alikes such as U+212A KELVIN SIGN onto ASCII letters; GitHub logins are ASCII).
    public func isTrusted(login: String) -> Bool {
        let key = Self.normalize(login)
        return !key.isEmpty && Self.isASCII(login) && !Self.isReserved(key) && logins.contains(key)
    }

    /// Task 8 fix round 1 (M4): the GitHub trust routes (issue authors and editors, review authors, commit authors) ask
    /// this, never `isTrusted(login:)` directly: the login must have GitHub's login form (`isValidLogin`) as well as be listed,
    /// so an email the owner listed for Linear can never satisfy a GitHub route, whatever a response puts in `login`.
    public func isTrusted(githubLogin login: String) -> Bool {
        Self.isASCII(login) && Self.isValidLogin(Self.normalize(login)) && isTrusted(login: login)
    }

    /// GitHub's own committer for edits and merges made on github.com: it signs for whoever is signed in, so it is never a
    /// person the owner can trust (Ruling 38: never listed, never trusted, refused when the owner adds it).
    public static let webFlowLogin = "web-flow"

    /// A login the list never holds (compared normalized).
    public static func isReserved(_ login: String) -> Bool { normalize(login) == webFlowLogin }

    /// The list a company starts with (decision 18): only the GitHub account that connected the channel (`GET /user`.login at
    /// connect — Plan X4's connect flow calls this; on this tree nothing does, and the owner seeds it with `brahma issues <co>
    /// trust <login>`). Empty for a login GitHub could not have: empty, with a space or control character, or non-ASCII.
    public static func seed(login: String, companyId: String, now: Date = Store.now()) -> [TrustedLogin] {
        let key = normalize(login)
        guard isASCII(login), isValidLogin(key), !isReserved(key) else { return [] }
        return [TrustedLogin(companyId: companyId, login: key, addedBy: Sender.owner.id, addedAt: now)]
    }

    /// Whether a commit that arrived on the remote `main` is trusted (owner decision 18, spec §8.5.3). Exactly one of:
    /// - (a) GitHub verified its signature (`verification.verified`) for the committer, and the committer is the author, a
    ///   listed login. Ruling X8-37 (1): GitHub's own `web-flow` committer signs for whoever is signed in on github.com, and the
    ///   author is theirs to type — never authorship; such a commit is trusted only through (b) or (c);
    /// - (b) a PR containing it was merged into `defaultBranch`, a listed login's latest decisive review of that PR is an
    ///   `APPROVED` with `commit_id` equal to the PR's merged head, submitted after every retarget of the PR's base
    ///   (`prBaseChanges`, Ruling 38: unknown → no approval counts), and the engine proved the commit's content is the PR's own
    ///   (`matchesPRHead`, Rulings X8-37 (2), X8-38: the PR association alone never is);
    /// - (c) as (b), but the PR's merged head is one of `engineLanded` (the commits this company's engine pushed and saw merged);
    /// - (d) it is a merge commit (more than one parent) whose parents are all in `trustedParents` and whose tree is exactly the
    ///   automatic merge of them (`cleanMerge`: no change of its own hidden in the merge).
    /// The git author header (an email anyone can type) and an `authorLogin` without a verified signature are never trust.
    public func isTrusted(commit c: RemoteCommit, approvals: [GitHubReview], engineLanded: Set<String>, defaultBranch: String,
                          trustedParents: Set<String>) -> Bool {
        // (a)
        if c.signatureVerified, let author = c.authorLogin, isTrusted(githubLogin: author), let committer = c.committerLogin,
           Self.normalize(committer) == Self.normalize(author) {
            return true
        }
        // (b) and (c): merged into the default branch, at a known head, the content proven to be the head's.
        if c.prNumber != nil, c.prMergedAt != nil, c.prBaseRef == defaultBranch, !defaultBranch.isEmpty, let head = c.prHeadSHA,
           RemoteCommit.isSHA(head), let prBase = c.prBaseSHA, RemoteCommit.isSHA(prBase), c.matchesPRHead {
            if engineLanded.contains(head) { return true }
            if let changes = c.prBaseChanges,
               Self.currentApprovals(approvals).contains(where: { review in
                   review.commitId == head && isTrusted(githubLogin: review.user.login) && Self.isAfter(review, every: changes)
               }) { return true }
        }
        // (d)
        return c.parents.count > 1 && c.cleanMerge && c.parents.allSatisfy(trustedParents.contains)
    }

    /// Ruling X8-40: a timeline event whose type starts with one of these moves or rewrites a PR's base (`base_ref_changed`,
    /// `base_ref_force_pushed`, `base_ref_deleted`, GitHub's `automatic_base_change_succeeded|failed`, and any later one): no
    /// exhaustive list, every such event voids the approvals made before it.
    public static let baseChangePrefixes = ["base_ref_", "automatic_base_change_"]

    /// Ruling X8-40: the timeline events known to leave a PR's approval proof alone. Anything else, not a base change, is
    /// unknown: the commit's trust is withheld and the fetch held with one owner alert naming it — never silently ignored.
    /// `head_ref_force_pushed`, `head_ref_deleted` and `head_ref_restored` are here deliberately: an approval counts only with
    /// `commit_id` equal to the merged head (route (b)), so a head rewritten after an approval no longer matches it, and one
    /// pushed back to the approved commit carries exactly the content that was approved. `review_dismissed` is here because
    /// the reviews API reports the dismissed review as `DISMISSED`, which `currentApprovals` already reads.
    public static let benignTimelineEvents: Set<String> = [
        "added_to_merge_queue", "added_to_project", "assigned", "auto_merge_disabled", "auto_merge_enabled", "auto_rebase_enabled",
        "auto_squash_enabled", "closed", "comment_deleted", "commented", "commit-commented", "committed", "connected",
        "convert_to_draft", "converted_note_to_issue", "cross-referenced", "demilestoned", "deployed", "deployment_environment_changed",
        "disconnected", "head_ref_deleted", "head_ref_force_pushed", "head_ref_restored", "labeled", "line-commented", "locked",
        "marked_as_duplicate", "mentioned", "merged", "milestoned", "moved_columns_in_project", "pinned", "ready_for_review",
        "referenced", "removed_from_merge_queue", "removed_from_project", "renamed", "reopened", "review_dismissed",
        "review_request_removed", "review_requested", "reviewed", "subscribed", "transferred", "unassigned", "unlabeled", "unlocked",
        "unmarked_as_duplicate", "unpinned", "unsubscribed", "user_blocked",
    ]

    /// Whether an event type moves or rewrites a PR's base.
    public static func isBaseChange(_ event: String) -> Bool { baseChangePrefixes.contains(where: event.hasPrefix) }

    /// What a PR's whole timeline says about its approvals (Rulings 38, 39, X8-40). A timeline that could not be read to its
    /// end is the caller's `.voided` (`GitHubAPI.timeline` throws, never returns part).
    public enum TimelineReading: Equatable, Sendable {
        /// Only known events: the times the base changed, oldest first (an approval counts only after all of them).
        case baseChanges([Date])
        /// A base change with no time: no approval counts.
        case voided(String)
        /// An event type outside `benignTimelineEvents` that is no base change: trust withheld, the fetch held, the owner told.
        case unknownEvent(String)
    }

    public static func readTimeline(_ events: [GitHubTimelineEvent]) -> TimelineReading {
        var dates: [Date] = []
        var voided: String?
        for event in events {
            if isBaseChange(event.event) {
                guard let at = event.createdAt else { voided = voided ?? "\(event.event) has no time"; continue }
                dates.append(at)
            } else if !benignTimelineEvents.contains(event.event) {
                return .unknownEvent(event.event)
            }
        }
        if let voided { return .voided(voided) }
        return .baseChanges(dates.sorted())
    }

    /// `prBaseChanges` from a reading: nil (no approval counts) unless it is `.baseChanges`.
    public static func baseChanges(_ reading: TimelineReading) -> [Date]? {
        if case .baseChanges(let dates) = reading { return dates }
        return nil
    }

    /// Ruling 38: an approval made before the PR's base was changed approved the PR against another base (whose history the
    /// merged range now holds): it counts only when submitted strictly after every change. One with no time counts only when
    /// there was no change.
    static func isAfter(_ review: GitHubReview, every changes: [Date]) -> Bool {
        guard !changes.isEmpty else { return true }
        guard let at = review.submittedAt else { return false }
        return changes.allSatisfy { $0 < at }
    }

    /// Per reviewer (logins compared as `normalize` does), the latest decisive review (`APPROVED`, `CHANGES_REQUESTED`,
    /// `DISMISSED`, by review id) when it is `APPROVED`: an approval taken back by a later review no longer counts.
    static func currentApprovals(_ reviews: [GitHubReview]) -> [GitHubReview] {
        var latest: [String: GitHubReview] = [:]
        for review in reviews.sorted(by: { $0.id < $1.id }) where ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains(review.state) {
            latest[normalize(review.user.login)] = review
        }
        return latest.values.filter { $0.state == "APPROVED" }
    }

    /// Every scalar is ASCII.
    public static func isASCII(_ login: String) -> Bool { login.unicodeScalars.allSatisfy(\.isASCII) }

    /// GitHub's login syntax, on the `normalize`d form: 1 to 39 ASCII letters, digits and hyphens — no space, dot, underscore or
    /// control character. `seed` refuses anything else, and `Store.addTrustedLogin` anything that is neither this nor
    /// `isValidEmail` (Task 8's second predicate, `isListable`) (fix round 1; check `isASCII` on the typed form first: a
    /// non-ASCII scalar can fold onto an ASCII letter).
    public static func isValidLogin(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 39
            && key.unicodeScalars.allSatisfy { ($0.value >= 0x61 && $0.value <= 0x7A) || ($0.value >= 0x30 && $0.value <= 0x39) || $0.value == 0x2D }
    }

    /// Plan X8 Task 8: an email address as a tracker that reports authors by address (Linear) gives it, on the `normalize`d
    /// form — `[a-z0-9._%+-]+@[a-z0-9.-]+` whose domain is two or more dot-separated labels, none empty or starting or ending
    /// with `-` — ASCII only, at most 254 characters. A second predicate beside `isValidLogin` (which
    /// stays GitHub's syntax for `seed`): an email can never be a GitHub login (no `@` there), so listing one widens nothing
    /// GitHub trusts.
    public static func isValidEmail(_ key: String) -> Bool {
        let parts = key.split(separator: "@", omittingEmptySubsequences: false)
        guard key.count <= 254, parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        func any(_ s: Substring, _ extra: Set<UInt32>) -> Bool {
            s.unicodeScalars.allSatisfy { ($0.value >= 0x61 && $0.value <= 0x7A) || ($0.value >= 0x30 && $0.value <= 0x39) || extra.contains($0.value) }
        }
        // Fix round 1 (M5): the domain is dot-separated labels, none empty, none starting or ending with `-`.
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.first != "-" && $0.last != "-" }) else { return false }
        return any(parts[0], [0x2E, 0x5F, 0x25, 0x2B, 0x2D]) && any(parts[1], [0x2E, 0x2D])
    }

    /// What the owner may list (`Store.addTrustedLogin`, `brahma issues <co> trust`): a GitHub login or an email address, on the
    /// `normalize`d form (check `isASCII` on the typed form first).
    public static func isListable(_ key: String) -> Bool { isValidLogin(key) || isValidEmail(key) }

    /// The form logins are stored and compared in: trimmed and lowercased.
    public static func normalize(_ login: String) -> String {
        login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// One commit that arrived on the remote `main`, as `TrustList.isTrusted(commit:…)` judges it: what GitHub says about it
/// (`GET /repos/{o}/{r}/commits/{sha}`: `author.login`, `committer.login`, `commit.verification.verified`), one pull request it
/// is in (`GET /repos/{o}/{r}/commits/{sha}/pulls`; nil fields for none), and what the engine's own repository says (its parents,
/// and whether a merge commit's tree is the automatic merge of them).
public struct RemoteCommit: Equatable, Sendable {
    public var sha: String
    /// `author.login`: the GitHub account GitHub matched to the author header's email. Never trust by itself.
    public var authorLogin: String?
    /// `committer.login`: the account a verified signature is verified for (`web-flow` for a commit made on github.com, which
    /// is never authorship: Ruling X8-37).
    public var committerLogin: String?
    /// GitHub's `verification.verified`.
    public var signatureVerified: Bool
    public var prNumber: Int?
    /// The PR's `head.sha` as merged.
    public var prHeadSHA: String?
    /// The PR's `merged_at` (nil: not merged).
    public var prMergedAt: Date?
    /// The PR's `base.ref`.
    public var prBaseRef: String?
    /// The PR's `base.sha` (Ruling 39: the range `prContentMatches` admits is bounded by it too; nil → no PR route).
    public var prBaseSHA: String?
    /// When the PR's base was changed (`base_ref_changed` timeline events), oldest first; nil when the timeline could not be
    /// read — then no approval counts for route (b) (Ruling 38).
    public var prBaseChanges: [Date]?
    /// From the engine's repository after the fetch (`rev-list --parents`), never from GitHub.
    public var parents: [String]
    /// A merge commit whose tree equals `git merge-tree --write-tree` of its two parents (computed in the engine's repository).
    public var cleanMerge: Bool
    /// Rulings X8-37 (2), X8-38 and 38: the engine proved, in its own repository, that this commit's content is the PR's own
    /// (`GitWorkspace.prContentMatches`): in the PR's range (the head or its ancestor, not on the trusted base), a squash whose
    /// tree is the clean merge of its parent and the head, or the clean merge of a trusted first parent and the head. False
    /// when it could not tell.
    public var matchesPRHead: Bool

    public init(sha: String, authorLogin: String?, committerLogin: String?, signatureVerified: Bool, prNumber: Int? = nil,
                prHeadSHA: String? = nil, prMergedAt: Date? = nil, prBaseRef: String? = nil, prBaseSHA: String? = nil, prBaseChanges: [Date]? = nil, parents: [String], cleanMerge: Bool = false,
                matchesPRHead: Bool = false) {
        self.sha = sha; self.authorLogin = authorLogin; self.committerLogin = committerLogin; self.signatureVerified = signatureVerified
        self.prNumber = prNumber; self.prHeadSHA = prHeadSHA; self.prMergedAt = prMergedAt; self.prBaseRef = prBaseRef
        self.prBaseChanges = prBaseChanges; self.prBaseSHA = prBaseSHA
        self.parents = parents; self.cleanMerge = cleanMerge; self.matchesPRHead = matchesPRHead
    }

    /// 40 lowercase hex (or 64, a SHA-256 repository).
    public static func isSHA(_ s: String) -> Bool { s.range(of: "^[0-9a-f]{40}([0-9a-f]{24})?$", options: .regularExpression) != nil }
}

// MARK: - The owner's edit of the list: one validation and one set of messages for the CLI and the app (Plan X8 Task 10)

extension TrustList {
    /// Why `brahma issues <co> trust <login>…` (and the app's ISSUES panel) refuses `logins`, checked for every login before any
    /// is written (`trust a web-flow b` adds nothing); nil when every one may be listed. The login is quoted as typed, cut at 60
    /// characters: the caller sanitizes the line for its surface.
    public static func trustRefusal(_ logins: [String]) -> String? {
        guard !logins.isEmpty else { return "name at least one login to trust" }
        for login in logins {
            let key = normalize(login)
            guard isASCII(login), isListable(key) else {
                return "\(String(login.prefix(60))) is not a GitHub login (1 to 39 ASCII letters, digits and hyphens) "
                    + "or an email address (ASCII name@domain); nothing was trusted"
            }
            guard !isReserved(key) else { return "\(webFlowLogin) is GitHub's own committer, never a login to trust; nothing was trusted" }
        }
        return nil
    }

    /// Why `untrust <login>…` refuses `logins` against the company's `listed` rows: every login must be listed before any is
    /// removed; nil when all are.
    public static func untrustRefusal(_ logins: [String], listed: [TrustedLogin]) -> String? {
        guard !logins.isEmpty else { return "name at least one login to untrust" }
        let keys = Set(listed.map { normalize($0.login) })
        if let missing = logins.first(where: { !keys.contains(normalize($0)) }) {
            return "no trusted login '\(String(missing.prefix(60)))'; nothing was changed"
        }
        return nil
    }

    /// `N trusted login(s)`.
    public static func countText(_ logins: [TrustedLogin]) -> String { "\(logins.count) trusted login\(logins.count == 1 ? "" : "s")" }

    /// What a successful `trust` says: `<company>: trusted a, b; now N trusted logins`.
    public static func trustedText(company: String, logins: [String], now: [TrustedLogin]) -> String {
        "\(company): trusted \(logins.map { normalize($0) }.joined(separator: ", ")); now \(countText(now))"
    }

    /// What a successful `untrust` says.
    public static func untrustedText(company: String, logins: [String], now: [TrustedLogin]) -> String {
        "\(company): no longer trusts \(logins.map { normalize($0) }.joined(separator: ", ")); now \(countText(now))"
    }

    /// Fix round 1 (M6): an email is listed for Linear, whose issues the import still keeps as outside content.
    public static let emailNote = "note: email addresses are Linear creators; Linear imports stay outside content in v1 whatever the list says"

    /// Whether `logins` lists an email address (`emailNote` applies).
    public static func listsEmail(_ logins: [String]) -> Bool { logins.contains { isValidEmail(normalize($0)) } }
}
