import Foundation

/// How a Linear issue becomes a backlog item (Plan X8 Task 8; spec §8.5.2, §8.4.11, §9.4, decision 18): exactly as a GitHub
/// issue does (Task 7, `IssueImport`) — title and description EXTERNAL (`ExternalText`, never instructions), bounded by
/// `IssueImport.limits` with a marker, created by the engine through the ordinary item path, deduped by origin, carrying its
/// origin (`https://linear.app/<workspace>/issue/<IDENT>`, the creator's email, the identifier) — and tainting every reader
/// with `linear <IDENT> by <email>` (Ruling 24's predicate, Ruling 44's `(untrusted)` listings, Ruling 46's restore carry all
/// apply unchanged: the item is an untrusted import).
///
/// Trust (decision, fail closed): EVERY Linear issue imports EXTERNAL, whatever its creator's email and whether the owner
/// listed it (`brahma issues <co> trust <email>` is accepted, and `TrustList.isTrusted(login:)` answers for an email, but the
/// import does not raise trust on it). Rulings X8-43/43b require an issue's trust to rest on its author AND every account
/// that edited it; the pinned query (`issuesQuery`) reads no edit history, Linear's `Issue.history` does not reliably name who
/// wrote a collaboratively edited description, and Linear creates issues whose text is someone else's under a member's name
/// (integrations, Slack asks, intake) — so a creator's email is no proof of who wrote the text. Trusting Linear text needs a
/// pinned, fail-closed edit rule first (X4 or later). With nothing ever trusted, the edit re-check, the unreadable-history
/// hold and the trust-drop alerts of Task 7 have nothing to act on: an issue already imported is left as it is.
///
/// No write-back in v1 (spec §8.4.11 "later"): the seam has no mutation.
public enum LinearImport {
    /// The pinned host and endpoint X4's adapter talks to (no other host, no redirect).
    public static let host = "api.linear.app"
    public static let endpoint = "https://api.linear.app/graphql"

    /// The engine-only secret holding the key (Ruling X8-19: `SecretName.engineOnly`; never injectable, never a test key).
    public static let secretName = "LINEAR_API_KEY"

    /// The issues query, pinned byte for byte (the brief; `LinearImportTests.queryPinned`): the linked team's issues not
    /// completed or canceled, updated strictly after `$cursor`, 50 at a time, and exactly the fields `LinearIssue` holds.
    public static let issuesQuery = #"issues(filter: { team: { key: { eq: $team } }, state: { type: { nin: ["completed","canceled"] } }, updatedAt: { gt: $cursor } }, first: 50) { nodes { id identifier title description url creator { email name } } }"#

    /// Issues per poll: the query's `first`.
    public static let perPoll = 50

    /// The cursor of a link never polled: every open issue of the team (a null `$cursor` is never sent).
    public static let epoch = Date(timeIntervalSince1970: 0)

    /// A Linear team key as the link stores it: an ASCII letter, then letters and digits, 1 to 10 in all, uppercased. Nil for
    /// anything else (whitespace, punctuation, non-ASCII).
    public static func validTeam(_ raw: String) -> String? {
        let scalars = Array(raw.unicodeScalars)
        guard (1...10).contains(scalars.count), scalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }),
              CharacterSet.letters.contains(scalars[0]) else { return nil }
        return raw.uppercased()
    }

    /// `<TEAM>-<n>`: the team's key, a hyphen, 1 to 9 digits not starting with 0.
    static func validIdentifier(_ identifier: String, team: String) -> Bool {
        guard identifier.hasPrefix(team + "-") else { return false }
        let number = identifier.dropFirst(team.count + 1)
        return (1...9).contains(number.count) && number.allSatisfy { $0.isASCII && $0.isNumber } && number.first != "0"
    }

    /// The item's origin: `https://linear.app/<workspace>/issue/<IDENT>` (canonical, `IssueImport.canonicalOriginURL`), from a
    /// `url` of exactly `https://linear.app/<workspace>/issue/<IDENT>[/<slug>]` whose identifier is the node's, of the linked
    /// team. The title slug is dropped (a rename must not import the issue twice). Nil for any other URL: not imported.
    public static func originURL(url: String, identifier: String, team: String) -> String? {
        guard validIdentifier(identifier, team: team) else { return nil }
        let parts = url.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (6...7).contains(parts.count), parts[0] == "https:", parts[1].isEmpty, parts[2].lowercased() == "linear.app",
              (1...64).contains(parts[3].count),
              parts[3].unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }),
              parts[4] == "issue", parts[5] == identifier else { return nil }
        return IssueImport.canonicalOriginURL("https://linear.app/\(parts[3])/issue/\(identifier)")
    }

    /// Whether a (canonical) origin is a Linear issue's.
    public static func isLinearOrigin(_ url: String) -> Bool { IssueImport.canonicalOriginURL(url).hasPrefix("https://linear.app/") }

    /// What the import of one Linear issue holds once typed. Never trusted (the decision above).
    public struct Snapshot: Equatable, Sendable {
        public var identifier: String
        /// The canonical origin (`originURL`).
        public var url: String
        /// `creator.email`, lowercased; nil when Linear gave none or one that is not an email address.
        public var author: String?
        public var title: ExternalText
        public var body: ExternalText
        /// SHA-256 of the title and description as Linear reported them (`IssueImport.contentHash`).
        public var hash: String

        public var trusted: Bool { false }
        public var source: String { LinearImport.taintSource(identifier: identifier, email: author) }
    }

    /// The snapshot of a node of `team`, or nil when it is not importable: no title left once flattened, or an identifier or
    /// URL that is not the team's issue on `linear.app`.
    public static func snapshot(_ issue: LinearIssue, team: String) -> Snapshot? {
        guard let url = originURL(url: issue.url, identifier: issue.identifier, team: team),
              let title = IssueImport.boundedTitle(issue.title) else { return nil }
        let body = issue.description ?? ""
        let author = issue.creator?.email.map(TrustList.normalize).flatMap { TrustList.isASCII($0) && TrustList.isValidEmail($0) ? $0 : nil }
        let source = taintSource(identifier: issue.identifier, email: author)
        return Snapshot(identifier: issue.identifier, url: url, author: author,
                        title: ExternalText(text: title, source: source),
                        body: ExternalText(text: IssueImport.boundedBody(body, bytes: body.utf8.count), source: source),
                        hash: IssueImport.contentHash(title: issue.title, body: body))
    }

    /// The taint source of a Linear import: `linear <IDENT> by <email>`. The identifier is shown only as `<KEY>-<n>` (else `?`),
    /// the email only as an ASCII address (else `unknown`): the source line is engine text.
    public static func taintSource(identifier: String?, email: String?) -> String {
        "linear \(shownIdentifier(identifier)) by \(shownEmail(email))"
    }

    static func shownIdentifier(_ identifier: String?) -> String {
        guard let identifier, let dash = identifier.lastIndex(of: "-"), let team = validTeam(String(identifier[..<dash])),
              team == String(identifier[..<dash]), validIdentifier(identifier, team: team) else { return "?" }
        return identifier
    }

    static func shownEmail(_ email: String?) -> String {
        guard let email else { return "unknown" }
        let key = TrustList.normalize(email)
        return TrustList.isASCII(email) && TrustList.isValidEmail(key) ? key : "unknown"
    }

    /// What `brahma issues <co> link linear <team>` says without a connected Linear channel: fail closed.
    public static func needsChannelText(team: String) -> String {
        "issue import needs a linear channel connected with a read-only, non-admin API key to read team \(team); "
            + "see brahma accounts connect <company> linear"
    }

    /// The key, read at the moment of use from the vault into a `TokenHandle` (`TokenHandle.load`: engine-only names only, never
    /// a test key, never prompting). X4's `LinearAPI` adapter is built from this and nothing else.
    public static func apiKey(companyId: String, store: Store, vault: any SecretVault) throws -> TokenHandle {
        try TokenHandle.load(companyId: companyId, name: secretName, store: store, vault: vault)
    }
}

/// The seam a channel core (Plan X4) fills in for `brahma issues <co> link linear <team>`: whether the company has a Linear
/// channel connected with a key that passed `LinearKeyCheck.readBack`.
public protocol LinearChannelChecking: Sendable {
    func linearConnected(companyId: String) throws -> Bool
}

/// This tree has no Linear channel: `link linear` fails closed until a channel core replaces this.
public struct NoChannelLinearChecker: LinearChannelChecking {
    let store: Store

    public init(store: Store) { self.store = store }

    public func linearConnected(companyId: String) throws -> Bool { false }
}

extension IssueLinkSwitch {
    /// `link linear <team>`: the team key validated (`LinearImport.validTeam`), then the channel (fail closed:
    /// `LinearImport.needsChannelText`), then the owner-only `Store.setIssueLink` with a fresh cursor and no label.
    @discardableResult
    public static func linkLinear(companyId: String, team raw: String, store: Store, checker: any LinearChannelChecking) throws -> IssueLink {
        guard let team = LinearImport.validTeam(raw) else {
            throw WorkError.invalid("a Linear team key is a letter, then letters and digits (1 to 10), such as ENG")
        }
        guard try checker.linearConnected(companyId: companyId) else { throw WorkError.forbidden(LinearImport.needsChannelText(team: team)) }
        let link = IssueLink(companyId: companyId, provider: .linear, target: team)
        try store.setIssueLink(link, by: .owner)
        return link
    }
}

/// The Linear import's periodic step (Task 7's `IssueImportStep` shape). Every `IssueImportStep.interval`, for each company
/// with a `linear` link whose target is a team key: one `LinearAPI.issues` read of the pinned query from the link's cursor;
/// of the nodes, the first `LinearImport.perPoll`; each new one becomes an item (`Store.importLinearIssue`), one already
/// imported is left as it is (never trusted, so nothing to narrow), one that is not the team's issue on `linear.app` is
/// skipped with a note.
///
/// The cursor (Ruling 47's settle horizon; the pinned query gives no `updatedAt` per issue, so there is no per-issue cursor):
/// after a poll that read fewer than `perPoll` nodes and wrote them all, it moves to `IssueImportStep.settleSeconds` before
/// Linear's clock (the response `Date`, never later than the engine's), never backward — the last moments are read again next
/// poll, idempotently. A full page may not be everything (the query has no paging): the cursor stays, nothing is skipped, the
/// owner gets one alert (`stalledReason`, while pending) and the company backs off; it moves on once fewer than `perPoll`
/// match. It is written through the engine-only `Store.recordIssuePoll` (Ruling 24), only on the link that was polled.
///
/// "Paused": the owner's stop, a company not running, or no link — no call, no write; checked before the call, after it and
/// before each write; a stop or a relink meanwhile ends the poll with nothing more written (not the cursor, not `lastPolled`).
/// A Linear error, or an item that could not be written, holds the cursor and backs off (`IssueImportStep`'s back-off).
///
/// The step never holds the key: it takes a `LinearAPI`, which X4's adapter builds from `LinearImport.apiKey`. Not wired into
/// `Orchestrator.schedule`: there is no production `LinearAPI` on this tree (the import is dormant).
public actor LinearImportStep {
    /// The engine-alert reason of a poll that cannot move past a full page.
    public static let stalledReason = "linear-import-stalled"

    let store: Store
    let linear: any LinearAPI
    private var due: [String: Date] = [:]
    private var backoff: [String: TimeInterval] = [:]
    private var ticking = false

    public init(store: Store, linear: any LinearAPI) {
        self.store = store
        self.linear = linear
    }

    enum Outcome { case ok, retry }

    /// One step: every company linked to Linear that is due and not paused.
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
            do { link = try store.issueLink(companyId: company.id, provider: .linear) } catch {
                note("\(company.name): the linear link could not be read: \(error)")
                continue
            }
            guard let link else { continue }
            linked.insert(company.id)
            guard !IssueImportStep.paused(store, companyId: company.id) else { continue }
            guard let team = LinearImport.validTeam(link.target), team == link.target else {
                note("\(company.name): the linear link's target '\(Store.flat(link.target, max: 40))' is not a team key; not polled")
                record(company.id, .ok, now: now)
                continue
            }
            let outcome = await poll(company, link: link, team: team, now: now)
            record(company.id, outcome, now: now)
        }
        due = due.filter { linked.contains($0.key) }
        backoff = backoff.filter { linked.contains($0.key) }
    }

    private func record(_ companyId: String, _ outcome: Outcome, now: Date) {
        switch outcome {
        case .ok:
            backoff[companyId] = nil
            due[companyId] = now.addingTimeInterval(IssueImportStep.interval)
        case .retry:
            let delay = backoff[companyId].map { min($0 * 2, IssueImportStep.maxBackoff) } ?? IssueImportStep.firstBackoff
            backoff[companyId] = delay
            due[companyId] = now.addingTimeInterval(delay)
        }
    }

    /// The cursor read back as a time; nil for one that cannot be read (the poll starts over from `LinearImport.epoch`).
    static func since(_ cursor: String?) -> Date? {
        guard let cursor else { return nil }
        return ISO8601DateFormatter().date(from: cursor)
    }

    private func poll(_ company: Company, link: IssueLink, team: String, now: Date) async -> Outcome {
        let previous = Self.since(link.cursor)
        let page: LinearPage
        do { page = try await linear.issues(team: team, cursor: previous ?? LinearImport.epoch, first: LinearImport.perPoll) } catch {
            note("\(company.name): the issues of linear team \(team) could not be read: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        guard case .yes = IssueImportStep.stillPolling(store, link: link) else { return .ok }
        let full = page.issues.count >= LinearImport.perPoll
        for issue in page.issues.prefix(LinearImport.perPoll) {
            switch IssueImportStep.stillPolling(store, link: link) {
            case .yes: break
            case .paused, .relinked: return .ok   // nothing more written, not even the cursor
            }
            guard let snapshot = LinearImport.snapshot(issue, team: team) else {
                note("\(company.name): a linear node (\(Store.flat(issue.identifier, max: 20))) is not an importable issue of team \(team); skipped")
                continue
            }
            do { try store.importLinearIssue(companyId: company.id, snapshot: snapshot, now: now) } catch {
                note("\(company.name): linear \(LinearImport.shownIdentifier(issue.identifier)) could not be imported: \(Store.flat("\(error)", max: 200))")
                return record(company, link: link, cursor: link.cursor, now: now, .retry)
            }
        }
        guard !full else {
            do { try store.raiseLinearImportStalled(companyId: company.id, team: team, since: link.cursor, now: now) } catch {
                note("\(company.name): the stalled-import alert could not be raised: \(Store.flat("\(error)", max: 200))")
            }
            note("\(company.name): linear team \(team) has \(LinearImport.perPoll) or more issues to read from one cursor; held")
            return record(company, link: link, cursor: link.cursor, now: now, .retry)
        }
        let horizon = min(page.serverDate ?? now, now).addingTimeInterval(-IssueImportStep.settleSeconds)
        let next = max(horizon, previous ?? LinearImport.epoch)
        return record(company, link: link, cursor: IssueImportStep.cursorText(next), now: now, .ok)
    }

    /// Records the poll on the link that was polled (never on a link the owner changed meanwhile).
    private func record(_ company: Company, link: IssueLink, cursor: String?, now: Date, _ outcome: Outcome) -> Outcome {
        do {
            try store.recordIssuePoll(companyId: company.id, provider: .linear, target: link.target, label: link.label, cursor: cursor,
                                      lastPolled: now, by: .system)
        } catch {
            note("\(company.name): the linear poll could not be recorded: \(Store.flat("\(error)", max: 200))")
            return .retry
        }
        return outcome
    }

    private nonisolated func note(_ text: String) {
        FileHandle.standardError.write(Data("brahma linear import: \(text)\n".utf8))
    }
}
