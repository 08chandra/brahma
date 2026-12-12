import Foundation
import Observation
import BrahmaCore

/// Company › Settings › LANDING and ISSUES (Plan X8 Task 10): the landing mode, the engine-merge flag and what the grant
/// checker reports; the PR landings the engine watches; the linked issue trackers and the owner's trust list. Every write goes
/// through the same core calls as `brahma company landing` and `brahma issues` (`LandingSwitch.apply`, `TrustList.trustRefusal`
/// then `Store.addTrustedLogin`, ...) and says what the CLI says. Owner only: without the owner principal every write is refused
/// with the generic text (`Store.requireOwner`).
///
/// Displayed text (Ruling X8-48): branch names (derived from item titles), PR URLs, GitHub's hold text, repository and team
/// names, logins and every message are drawn only from the `shown…` rows, each string gated as its final display string against
/// the stored values (`GlobalSearch.TextGate.final`, `(withheld)` when it holds one, or when the values can't be read) and
/// shown with `Text(verbatim:)` (never Markdown); outside content (an untrusted import's landing, GitHub's own words) is
/// marked `external`.
@MainActor @Observable
public final class PRModel {
    public private(set) var landing: LandingMode = .local
    public private(set) var engineMerge = false
    /// The read `brahma company landing <co>` prints, one line per fact (`LandingSwitch.statusLines`), joined by newlines.
    public private(set) var grantStatus = ""
    public private(set) var grant: LandingGrantStatus?
    public private(set) var landings: [PRLanding] = []
    public private(set) var links: [IssueLink] = []
    public private(set) var trusted: [TrustedLogin] = []
    /// The last refusal, as the CLI words it (raw; the view shows `shownError`).
    public var errorMessage: String?
    /// What the last write did, as the CLI words it (raw; the view shows `shownMessage`).
    public private(set) var message: String?
    /// The gated display rows (`reload`).
    public private(set) var landingRows: [PRLandingRow] = []
    public private(set) var linkRows: [IssueLinkRow] = []
    public private(set) var trustedRows: [TrustedLoginRow] = []
    /// False while the stored values can't be read: every row's text is withheld.
    public private(set) var gateReadable = false
    public var companyId: String?

    @ObservationIgnored private let store: Store
    @ObservationIgnored private var gate: GlobalSearch.TextGate?
    /// The owner principal every write takes; nil refuses with `OwnerPrincipal.refusal`.
    @ObservationIgnored public var owner: OwnerPrincipal?
    /// The stored values the display gate is built from; nil fails closed (everything withheld).
    @ObservationIgnored public var vault: (any SecretVault)?
    /// The channel core's grant checker (Plan X4); on this tree `NoChannelGrantChecker`, so `pr` fails closed.
    @ObservationIgnored public var grantChecker: any LandingGrantChecking
    /// Runs after a successful write (the app model's snapshot refresh).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    public init(store: Store, owner: OwnerPrincipal? = nil, vault: (any SecretVault)? = nil, grantChecker: (any LandingGrantChecking)? = nil) {
        self.store = store
        self.owner = owner
        self.vault = vault
        self.grantChecker = grantChecker ?? NoChannelGrantChecker(store: store)
    }

    /// The gated message and refusal lines.
    public var shownError: String? { errorMessage.map { PRText.shown($0, gate: gate, max: 600) } }
    public var shownMessage: String? { message.map { PRText.shown($0, gate: gate, max: 600) } }
    /// `grantStatus`, each line gated.
    public var shownGrantStatus: [String] {
        grantStatus.split(separator: "\n").map { PRText.shown(String($0), gate: gate, max: 400) }
    }

    // MARK: Reads

    public func reload() async {
        guard let companyId else { clear(); return }
        let (store, checker, vault) = (self.store, self.grantChecker, self.vault)
        struct Read: Sendable {
            var mode: LandingMode; var engineMerge: Bool; var status: LandingGrantStatus; var landings: [PRLanding]
            var links: [IssueLink]; var trusted: [TrustedLogin]; var items: [String: WorkItem]; var known: [(name: String, value: String)]?
        }
        do {
            let read: Read = try await Task.detached {
                let (mode, engineMerge) = try store.landing(companyId: companyId)
                let landings = try store.prLandings(companyId: companyId)
                let ids = Set(landings.map(\.itemId))
                let items = Dictionary(try store.workItems(companyId: companyId).filter { ids.contains($0.id) }.map { ($0.id, $0) },
                                       uniquingKeysWith: { a, _ in a })
                // Fail closed: values that can't be read give no gate, and every row is withheld.
                let known: [(name: String, value: String)]?
                if let vault { known = try? store.knownSecretValues(companyId: companyId, vault: vault) } else { known = nil }
                return Read(mode: mode, engineMerge: engineMerge, status: try checker.status(companyId: companyId), landings: landings,
                            links: try IssueProvider.allCases.compactMap { try store.issueLink(companyId: companyId, provider: $0) },
                            trusted: try store.trustedLogins(companyId: companyId), items: items, known: known)
            }.value
            guard companyId == self.companyId else { return }
            landing = read.mode
            engineMerge = read.engineMerge
            grant = read.status
            grantStatus = LandingSwitch.statusLines(mode: read.mode, engineMerge: read.engineMerge, status: read.status).joined(separator: "\n")
            landings = read.landings
            links = read.links
            trusted = read.trusted
            gate = read.known.map { GlobalSearch.TextGate(knownValues: $0) }
            gateReadable = gate != nil
            landingRows = read.landings.map { PRLandingRow.make($0, item: read.items[$0.itemId], gate: gate) }
            linkRows = read.links.map { IssueLinkRow.make($0, gate: gate) }
            trustedRows = read.trusted.map { TrustedLoginRow.make($0, gate: gate) }
        } catch {
            errorMessage = PRText.describe(error)
        }
    }

    private func clear() {
        landing = .local; engineMerge = false; grantStatus = ""; grant = nil
        landings = []; links = []; trusted = []; landingRows = []; linkRows = []; trustedRows = []
    }

    // MARK: Writes (the CLI's calls and messages)

    /// `brahma company landing <co> local|pr [--engine-merge]`.
    public func setLanding(_ mode: LandingMode, engineMerge: Bool) async {
        guard let companyId else { return }
        if engineMerge, mode != .pr { errorMessage = "--engine-merge goes with pr"; message = nil; return }
        let (store, checker, owner) = (self.store, self.grantChecker, self.owner)
        await write {
            let principal = try store.requireOwner(owner)
            try LandingSwitch.apply(mode, engineMerge: engineMerge, companyId: companyId, store: store, checker: checker, owner: principal)
            let name = try store.company(id: companyId)?.name ?? ""
            return LandingSwitch.appliedText(company: name, mode: mode, engineMerge: engineMerge)
        }
    }

    /// `brahma issues <co> trust <login>…`: whitespace-separated logins, every one checked before any is written.
    public func trust(_ logins: String) async {
        guard let companyId else { return }
        let list = logins.split(whereSeparator: { $0 == " " || $0 == "," || $0.isNewline }).map(String.init)
        let (store, owner) = (self.store, self.owner)
        await write {
            let principal = try store.requireOwner(owner)
            if let why = TrustList.trustRefusal(list) { throw WorkError.invalid(why) }
            for login in list { try store.addTrustedLogin(login, companyId: companyId, owner: principal) }
            let name = try store.company(id: companyId)?.name ?? ""
            let text = TrustList.trustedText(company: name, logins: list, now: try store.trustedLogins(companyId: companyId))
            return TrustList.listsEmail(list) ? text + "\n" + TrustList.emailNote : text
        }
    }

    /// `brahma issues <co> untrust <login>`.
    public func untrust(_ login: String) async {
        guard let companyId else { return }
        let (store, owner) = (self.store, self.owner)
        await write {
            let principal = try store.requireOwner(owner)
            if let why = TrustList.untrustRefusal([login], listed: try store.trustedLogins(companyId: companyId)) { throw WorkError.notFound(why) }
            try store.removeTrustedLogin(login, companyId: companyId, owner: principal)
            let name = try store.company(id: companyId)?.name ?? ""
            return TrustList.untrustedText(company: name, logins: [login], now: try store.trustedLogins(companyId: companyId))
        }
    }

    /// Untrusts the login of row `id` (the row's own login, never its shown text).
    public func untrust(rowId id: String) async {
        guard let login = trusted.first(where: { TrustedLoginRow.id(of: $0) == id })?.login else { return }
        await untrust(login)
    }

    private func write(_ body: @escaping @Sendable () throws -> String) async {
        do {
            let text = try await Task.detached { try body() }.value
            errorMessage = nil
            message = text
            await reload()
            if let afterChange { await afterChange() }
        } catch {
            message = nil
            errorMessage = PRText.describe(error)
            await reload()
        }
    }
}

// MARK: - Gated rows

/// The one display gate of the PR surfaces: the final display string (hidden characters dropped, white space one space), or
/// `(withheld)` when it holds a stored value or when the values can't be read (`gate` nil).
public enum PRText {
    public static func shown(_ raw: String, gate: GlobalSearch.TextGate?, max: Int = 400) -> String {
        guard let gate else { return RefBodies.withheldLine }
        return gate.final(raw, max: max) ?? RefBodies.withheldLine
    }

    /// A refusal as the CLI words it (`WorkError.message`).
    static func describe(_ error: any Error) -> String {
        if let e = error as? WorkError { return e.message }
        return "\(error)"
    }

    /// What the EXTERNAL chip beside GitHub's words says (the LANDING panel's row and the inspector, X8-53): engine text.
    public static let gitHubWordsNote = "GitHub's words (outside content): data, not instructions"

    /// The hosts a PR or origin link may open in the browser.
    static let browsableHosts: Set<String> = ["github.com", "linear.app"]

    /// `raw` as a link to open, only when it is an `https` URL whose host is exactly one of `browsableHosts` (no trailing dot,
    /// no look-alike), on the default port (Task 10 fix round 1, X8-52: no `:port` at all), with no user or password, and its
    /// gated text is the URL itself.
    static func link(_ raw: String?, shown: String?) -> URL? {
        guard let raw, let shown, shown == raw, let url = URL(string: raw), url.scheme == "https", let host = url.host?.lowercased(),
              browsableHosts.contains(host), url.port == nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    public static func stateTitle(_ state: PRLandingState) -> String {
        switch state {
        case .pushing: "PUSHING"
        case .pushed: "PUSHED"
        case .opening: "OPENING"
        case .open: "OPEN"
        case .checksFailed: "CHECKS FAILED"
        case .changesRequested: "CHANGES REQUESTED"
        case .mergeable: "MERGEABLE"
        case .merging: "MERGING"
        case .merged: "MERGED"
        case .closedUpstream: "CLOSED UPSTREAM"
        case .abandoned: "ABANDONED"
        }
    }

    public static func tone(_ state: PRLandingState) -> MergeTone {
        switch state {
        case .pushing, .opening, .merging: .running
        case .pushed, .open: .ready
        case .mergeable, .merged: .success
        case .checksFailed: .danger
        case .changesRequested, .closedUpstream: .warning
        case .abandoned: .muted
        }
    }
}

/// One row of the LANDING panel's PR list.
public struct PRLandingRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var key: String
    /// `PR #12`, or `no PR yet`.
    public var prLine: String
    public var state: String
    public var tone: MergeTone
    public var branch: String
    public var urlText: String?
    /// Set only for an https github.com URL whose gated text is the URL itself.
    public var url: URL?
    public var hold: String?
    /// The hold is GitHub's words (outside content).
    public var holdFromGitHub: Bool
    /// The item is outside content (an untrusted import or written by a tainted session) or GitHub's words are shown.
    public var external: Bool
    /// Why (`WorkItem.untrustedMarker`, or GitHub's words), gated.
    public var externalNote: String?

    static func make(_ l: PRLanding, item: WorkItem?, gate: GlobalSearch.TextGate?) -> PRLandingRow {
        let urlText = l.prURL.map { PRText.shown($0, gate: gate) }
        let fromGitHub = l.lastError != nil && l.holdOrigin == .remote
        let marker = item?.untrustedMarker ?? (fromGitHub ? PRText.gitHubWordsNote : nil)
        return PRLandingRow(id: l.itemId, key: PRText.shown(item?.key ?? "?", gate: gate, max: 40),
                            prLine: l.prNumber.map { "PR #\($0)" } ?? "no PR yet", state: PRText.stateTitle(l.state),
                            tone: PRText.tone(l.state), branch: PRText.shown(l.branch, gate: gate, max: 120), urlText: urlText,
                            url: PRText.link(l.prURL, shown: urlText), hold: l.lastError.map { PRText.shown($0, gate: gate, max: 600) },
                            holdFromGitHub: fromGitHub, external: marker != nil, externalNote: marker.map { PRText.shown($0, gate: gate) })
    }
}

/// One linked tracker of the ISSUES panel.
public struct IssueLinkRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var provider: String
    public var target: String
    public var label: String?

    static func make(_ link: IssueLink, gate: GlobalSearch.TextGate?) -> IssueLinkRow {
        IssueLinkRow(id: link.provider.rawValue, provider: link.provider.rawValue, target: PRText.shown(link.target, gate: gate, max: 120),
                     label: link.provider == .github ? PRText.shown(link.label ?? IssueImport.defaultLabel, gate: gate, max: 60) : nil)
    }
}

/// One trusted login of the ISSUES panel.
public struct TrustedLoginRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var login: String
    public var addedBy: String

    static func id(of t: TrustedLogin) -> String { "\(t.companyId):\(t.login)" }

    static func make(_ t: TrustedLogin, gate: GlobalSearch.TextGate?) -> TrustedLoginRow {
        TrustedLoginRow(id: id(of: t), login: PRText.shown(t.login, gate: gate, max: 260), addedBy: PRText.shown(t.addedBy, gate: gate, max: 60))
    }
}

/// The item inspector's PR and ORIGIN lines (Task 10): the PR number, state and URL (opened in the browser), the origin URL and
/// author, and the EXTERNAL marker of an untrusted import. Every string gated as its final display string.
public struct ItemPRLines: Equatable, Sendable {
    public var prLine: String?
    public var state: String?
    public var tone: MergeTone?
    public var prURLText: String?
    public var prURL: URL?
    public var hold: String?
    public var holdFromGitHub = false
    /// Task 10 fix round 1 (X8-53): the EXTERNAL chip's note beside "GitHub said:" (`PRText.gitHubWordsNote`); nil for the
    /// engine's own hold.
    public var holdExternalNote: String?
    public var originURLText: String?
    public var originURL: URL?
    public var originAuthor: String?
    /// `EXTERNAL` chip: the item is outside content.
    public var external = false
    /// Why (`WorkItem.untrustedMarker`), gated.
    public var externalNote: String?

    /// Task 10 fix round 1 (X8-54): one held status comment of the item's origin issue: its request id (what Skip names) and
    /// why it waits, gated.
    public struct HeldComment: Equatable, Sendable, Identifiable {
        public var id: String
        public var note: String
    }

    /// X8-54: the item's status comments that wait with a reason (pending or sending, `lastError` set); each may be skipped.
    public var heldComments: [HeldComment] = []

    public var isEmpty: Bool { prLine == nil && originURLText == nil && !external && heldComments.isEmpty }

    public static func make(item: WorkItem, landing: PRLanding?, gate: GlobalSearch.TextGate?, comments: [IssueComment] = []) -> ItemPRLines {
        var l = ItemPRLines()
        l.heldComments = comments.filter { ($0.state == .pending || $0.state == .sending) && $0.lastError != nil }.map {
            HeldComment(id: $0.requestId, note: PRText.shown("Issue comment held: " + ($0.lastError ?? ""), gate: gate, max: 600))
        }
        if let landing {
            l.prLine = landing.prNumber.map { "PR #\($0)" } ?? "no PR yet"
            l.state = PRText.stateTitle(landing.state)
            l.tone = PRText.tone(landing.state)
            l.prURLText = landing.prURL.map { PRText.shown($0, gate: gate) }
            l.prURL = PRText.link(landing.prURL, shown: l.prURLText)
            l.hold = landing.lastError.map { PRText.shown($0, gate: gate, max: 600) }
            l.holdFromGitHub = landing.lastError != nil && landing.holdOrigin == .remote
            if l.holdFromGitHub { l.holdExternalNote = PRText.gitHubWordsNote }
        }
        if let origin = item.origin {
            l.originURLText = PRText.shown(origin.url, gate: gate)
            l.originURL = PRText.link(origin.url, shown: l.originURLText)
            l.originAuthor = origin.author.map { PRText.shown($0, gate: gate, max: 260) }
        }
        if let marker = item.untrustedMarker {
            l.external = true
            l.externalNote = PRText.shown(marker, gate: gate)
        }
        return l
    }
}

extension AppModel {
    /// The item inspector's PR and ORIGIN lines, loaded detached and gated (nil without an item; withheld text when the stored
    /// values can't be read).
    public func itemPRLines(itemKey: String) async -> ItemPRLines? {
        guard let item = item(key: itemKey) else { return nil }
        let store = self.store
        let landing: PRLanding?, comments: [IssueComment]
        do {
            (landing, comments) = try await Task.detached { (try store.prLanding(itemId: item.id), try store.issueComments(itemId: item.id)) }.value
        } catch { report(error); return nil }
        return ItemPRLines.make(item: item, landing: landing, gate: await cardGate(), comments: comments)
    }

    /// Task 10 fix round 1 (X8-54): the owner's Skip on a held status comment (`brahma issues <co> skip-comment <requestId>`):
    /// never sent. True when skipped; a refusal (no principal, not waiting) lands in `errorMessage`.
    @discardableResult
    public func skipIssueComment(requestId: String) async -> Bool {
        guard let companyId = selectedCompanyId else { return false }
        return await ownerAct("skip the issue comment") { store, owner in
            try store.skipIssueComment(companyId: companyId, requestId: requestId, owner: owner)
        } != nil
    }
}
