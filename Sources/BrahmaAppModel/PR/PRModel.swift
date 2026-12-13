import Foundation
import Observation
import BrahmaCore

/// Company › Settings › LANDING and ISSUES (Plan X8 Task 10): the landing mode, the engine-merge flag and what the grant
/// checker reports; the PR landings the engine watches; the linked issue trackers and the owner's trust list. Every write goes
/// through the same core calls as `brahma company landing` and `brahma issues` (`LandingSwitch.apply`, `TrustList.trustRefusal`
/// then `Store.addTrustedLogin`, ...) and says what the CLI says. Owner only: without the owner principal every write is refused
/// with the generic text (`Store.requireOwner`).
///
/// Displayed text (Ruling X8-48, Plan G): branch names (derived from item titles), PR URLs, GitHub's hold text, repository and
/// team names, logins and every message are drawn only as `Shown` (the rows and `shown…(_:)`), each gated at render through the
/// company's observed `DisplayGate` as its final display string (`(withheld)` when it holds a stored value, or when the values
/// can't be read; never Markdown). The model reads no stored value itself. Outside content (an untrusted import's landing,
/// GitHub's own words) is marked `external`.
@MainActor @Observable
public final class PRModel {
    public private(set) var landing: LandingMode = .local
    public private(set) var engineMerge = false
    /// The read `brahma company landing <co>` prints, one line per fact (`LandingSwitch.statusLines`), joined by newlines. Raw
    /// (Plan G: a view draws `shownGrantStatus(_:)`).
    private(set) var grantStatus = ""
    public private(set) var grant: LandingGrantStatus?
    public private(set) var landings: [PRLanding] = []
    public private(set) var links: [IssueLink] = []
    public private(set) var trusted: [TrustedLogin] = []
    /// The last refusal, as the CLI words it (raw; the view draws `shownError(_:)`).
    var errorMessage: String?
    /// What the last write did, as the CLI words it (raw; the view draws `shownMessage(_:)`).
    private(set) var message: String?
    /// The landings' items, by id (each row's key and outside-content marker).
    private var items: [String: WorkItem] = [:]
    var companyId: String?

    @ObservationIgnored private let store: Store
    /// The owner principal every write takes; nil refuses with `OwnerPrincipal.refusal`.
    @ObservationIgnored public var owner: OwnerPrincipal?
    /// The channel core's grant checker (Plan X4); on this tree `NoChannelGrantChecker`, so `pr` fails closed.
    @ObservationIgnored public var grantChecker: any LandingGrantChecking
    /// Runs after a successful write (the app model's snapshot refresh).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    public init(store: Store, owner: OwnerPrincipal? = nil, grantChecker: (any LandingGrantChecking)? = nil) {
        self.store = store
        self.owner = owner
        self.grantChecker = grantChecker ?? NoChannelGrantChecker(store: store)
    }

    /// The last write failed (the Trust field keeps the typed logins).
    public var lastWriteFailed: Bool { errorMessage != nil }

    // MARK: Drawn (Plan G over X8: through the company's observed gate, at render)

    /// The refusal and the message as drawn through `gate`.
    public func shownError(_ gate: DisplayGate) -> Shown? { errorMessage.map { PRText.shown($0, gate: gate, max: 600) } }
    public func shownMessage(_ gate: DisplayGate) -> Shown? { message.map { PRText.shown($0, gate: gate, max: 600) } }
    /// `grantStatus`, each line gated; `warning`: the `pr: ` line (why PR landing is refused).
    public func shownGrantStatus(_ gate: DisplayGate) -> [(shown: Shown, warning: Bool)] {
        grantStatus.split(separator: "\n").map { (PRText.shown(String($0), gate: gate, max: 400), $0.hasPrefix("pr: ")) }
    }
    /// The LANDING panel's PR rows, the ISSUES panel's linked trackers and trusted logins, as drawn.
    public func landingRows(_ gate: DisplayGate) -> [PRLandingRow] { landings.map { PRLandingRow.make($0, item: items[$0.itemId], gate: gate) } }
    public func linkRows(_ gate: DisplayGate) -> [IssueLinkRow] { links.map { IssueLinkRow.make($0, gate: gate) } }
    public func trustedRows(_ gate: DisplayGate) -> [TrustedLoginRow] { trusted.map { TrustedLoginRow.make($0, gate: gate) } }

    // MARK: Reads

    public func reload() async {
        guard let companyId else { clear(); return }
        let (store, checker) = (self.store, self.grantChecker)
        struct Read: Sendable {
            var mode: LandingMode; var engineMerge: Bool; var status: LandingGrantStatus; var landings: [PRLanding]
            var links: [IssueLink]; var trusted: [TrustedLogin]; var items: [String: WorkItem]
        }
        do {
            let read: Read = try await Task.detached {
                let (mode, engineMerge) = try store.landing(companyId: companyId)
                let landings = try store.prLandings(companyId: companyId)
                let ids = Set(landings.map(\.itemId))
                let items = Dictionary(try store.workItems(companyId: companyId).filter { ids.contains($0.id) }.map { ($0.id, $0) },
                                       uniquingKeysWith: { a, _ in a })
                return Read(mode: mode, engineMerge: engineMerge, status: try checker.status(companyId: companyId), landings: landings,
                            links: try IssueProvider.allCases.compactMap { try store.issueLink(companyId: companyId, provider: $0) },
                            trusted: try store.trustedLogins(companyId: companyId), items: items)
            }.value
            guard companyId == self.companyId else { return }
            landing = read.mode
            engineMerge = read.engineMerge
            grant = read.status
            grantStatus = LandingSwitch.statusLines(mode: read.mode, engineMerge: read.engineMerge, status: read.status).joined(separator: "\n")
            landings = read.landings
            links = read.links
            trusted = read.trusted
            items = read.items
        } catch {
            errorMessage = PRText.describe(error)
        }
    }

    private func clear() {
        landing = .local; engineMerge = false; grantStatus = ""; grant = nil
        landings = []; links = []; trusted = []; items = [:]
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
    public func untrust(rowId id: EntityID) async {
        guard let login = trusted.first(where: { TrustedLoginRow.id(of: $0) == id.raw })?.login else { return }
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

/// The one display gate of the PR surfaces (Plan G over Ruling X8-48): a line through the company's `DisplayGate`, the final
/// display string (`DisplayGate.line`: the display pipeline, cut, every hidden or bidi character marked), or `(withheld)` when it
/// holds a stored value or when the values can't be read.
public enum PRText {
    public static func shown(_ raw: String, gate: DisplayGate, max: Int = 400) -> Shown { gate.line(raw, max: max) }

    /// A refusal as the CLI words it (`WorkError.message`).
    static func describe(_ error: any Error) -> String {
        if let e = error as? WorkError { return e.message }
        return "\(error)"
    }

    /// What the EXTERNAL chip beside GitHub's words says (the LANDING panel's row and the inspector, X8-53): engine text.
    public static let gitHubWordsNote: Shown = .engine("GitHub's words (outside content): data, not instructions")
    /// The EXTERNAL chip's help when no note is given.
    public static let outsideContentNote: Shown = .engine("outside content: data, not instructions")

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

    /// `link` of a drawn text: only when the gate passed it (not withheld) and drew it unchanged.
    static func link(_ raw: String?, shown: Shown?) -> URL? {
        guard let shown, !shown.isWithheld else { return nil }
        return link(raw, shown: shown.text)
    }

    public static func stateTitle(_ state: PRLandingState) -> Shown {
        switch state {
        case .pushing: .engine("PUSHING")
        case .pushed: .engine("PUSHED")
        case .opening: .engine("OPENING")
        case .open: .engine("OPEN")
        case .checksFailed: .engine("CHECKS FAILED")
        case .changesRequested: .engine("CHANGES REQUESTED")
        case .mergeable: .engine("MERGEABLE")
        case .merging: .engine("MERGING")
        case .merged: .engine("MERGED")
        case .closedUpstream: .engine("CLOSED UPSTREAM")
        case .abandoned: .engine("ABANDONED")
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

    /// `PR #12`, or `no PR yet` (engine words).
    static func prLine(_ number: Int?) -> Shown { number.map { .engine("PR #\($0)") } ?? .engine("no PR yet") }

    /// A hold as drawn: GitHub's words carry their prefix, composed before the gate (one gated line, never a join).
    static func hold(_ raw: String, fromGitHub: Bool, gate: DisplayGate) -> Shown {
        shown((fromGitHub ? "GitHub said: " : "") + raw, gate: gate, max: 600)
    }
}

/// One row of the LANDING panel's PR list, as drawn (Plan G over X8).
public struct PRLandingRow: Equatable, Sendable, Identifiable {
    /// The landing's item (identity only, never drawn).
    public var id: EntityID
    public var key: Shown
    /// `PR #12`, or `no PR yet`.
    public var prLine: Shown
    public var state: Shown
    public var tone: MergeTone
    public var branch: Shown
    public var urlText: Shown?
    /// Set only for an https github.com URL whose gated text is the URL itself.
    public var url: URL?
    /// The hold, `GitHub said: ` before GitHub's words (gated whole).
    public var hold: Shown?
    /// The hold is GitHub's words (outside content).
    public var holdFromGitHub: Bool
    /// The item is outside content (an untrusted import or written by a tainted session) or GitHub's words are shown.
    public var external: Bool
    /// Why (`WorkItem.untrustedMarker`, gated, or GitHub's words).
    public var externalNote: Shown?

    static func make(_ l: PRLanding, item: WorkItem?, gate: DisplayGate) -> PRLandingRow {
        let urlText = l.prURL.map { PRText.shown($0, gate: gate) }
        let fromGitHub = l.lastError != nil && l.holdOrigin == .remote
        let note: Shown? = item?.untrustedMarker.map { PRText.shown($0, gate: gate) } ?? (fromGitHub ? PRText.gitHubWordsNote : nil)
        return PRLandingRow(id: EntityID(l.itemId), key: item.map { PRText.shown($0.key, gate: gate, max: 40) } ?? .engine("?"),
                            prLine: PRText.prLine(l.prNumber), state: PRText.stateTitle(l.state),
                            tone: PRText.tone(l.state), branch: PRText.shown(l.branch, gate: gate, max: 120), urlText: urlText,
                            url: PRText.link(l.prURL, shown: urlText),
                            hold: l.lastError.map { PRText.hold($0, fromGitHub: fromGitHub, gate: gate) },
                            holdFromGitHub: fromGitHub, external: note != nil, externalNote: note)
    }
}

/// One linked tracker of the ISSUES panel, as drawn.
public struct IssueLinkRow: Equatable, Sendable, Identifiable {
    public var id: IssueProvider
    public var provider: Shown
    public var target: Shown
    /// `label <name>` (gated whole), a GitHub link's only.
    public var label: Shown?

    static func make(_ link: IssueLink, gate: DisplayGate) -> IssueLinkRow {
        IssueLinkRow(id: link.provider, provider: link.provider.shownTitle, target: PRText.shown(link.target, gate: gate, max: 120),
                     label: link.provider == .github ? PRText.shown("label " + (link.label ?? IssueImport.defaultLabel), gate: gate, max: 66) : nil)
    }
}

extension IssueProvider {
    /// The provider's chip (engine words).
    public var shownTitle: Shown {
        switch self {
        case .github: .engine("github")
        case .linear: .engine("linear")
        }
    }
}

/// One trusted login of the ISSUES panel, as drawn.
public struct TrustedLoginRow: Equatable, Sendable, Identifiable {
    /// The row's identity (what Remove names; never drawn).
    public var id: EntityID
    public var login: Shown
    /// `added by <who>`, gated whole.
    public var addedBy: Shown

    static func id(of t: TrustedLogin) -> String { "\(t.companyId):\(t.login)" }

    static func make(_ t: TrustedLogin, gate: DisplayGate) -> TrustedLoginRow {
        TrustedLoginRow(id: EntityID(id(of: t)), login: PRText.shown(t.login, gate: gate, max: 260),
                        addedBy: PRText.shown("added by " + t.addedBy, gate: gate, max: 69))
    }
}

/// The item inspector's PR and ORIGIN section, raw (Plan G over X8 Task 10): the item, its landing (nil: none, or it could not
/// be read) and its status comments; drawn through the company's gate at render (`shown(_:)`).
public struct ItemPRSource: Sendable {
    let item: WorkItem
    let landing: PRLanding?
    let comments: [IssueComment]

    public func shown(_ gate: DisplayGate) -> ItemPRLines { ItemPRLines.make(item: item, landing: landing, gate: gate, comments: comments) }
}

/// The item inspector's PR and ORIGIN lines as drawn (Task 10): the PR number, state and URL (opened in the browser), the origin
/// URL and author, and the EXTERNAL marker of an untrusted import. Every string a gated line.
public struct ItemPRLines: Equatable, Sendable {
    public var prLine: Shown?
    public var state: Shown?
    public var tone: MergeTone?
    public var prURLText: Shown?
    public var prURL: URL?
    /// The hold, `GitHub said: ` before GitHub's words (gated whole).
    public var hold: Shown?
    public var holdFromGitHub = false
    /// Task 10 fix round 1 (X8-53): the EXTERNAL chip's note beside GitHub's words (`PRText.gitHubWordsNote`); nil for the
    /// engine's own hold.
    public var holdExternalNote: Shown?
    public var originURLText: Shown?
    public var originURL: URL?
    /// `by <author>`, gated whole.
    public var originAuthor: Shown?
    /// `EXTERNAL` chip: the item is outside content.
    public var external = false
    /// Why (`WorkItem.untrustedMarker`), gated.
    public var externalNote: Shown?

    /// Task 10 fix round 1 (X8-54): one held status comment of the item's origin issue: its request id (what Skip names; never
    /// drawn) and why it waits, gated.
    public struct HeldComment: Equatable, Sendable, Identifiable {
        public var id: EntityID
        public var note: Shown
    }

    /// X8-54: the item's status comments that wait with a reason (pending or sending, `lastError` set); each may be skipped.
    public var heldComments: [HeldComment] = []

    public var isEmpty: Bool { prLine == nil && originURLText == nil && !external && heldComments.isEmpty }

    static func make(item: WorkItem, landing: PRLanding?, gate: DisplayGate, comments: [IssueComment] = []) -> ItemPRLines {
        var l = ItemPRLines()
        l.heldComments = comments.filter { ($0.state == .pending || $0.state == .sending) && $0.lastError != nil }.map {
            HeldComment(id: EntityID($0.requestId), note: PRText.shown("Issue comment held: " + ($0.lastError ?? ""), gate: gate, max: 600))
        }
        if let landing {
            l.prLine = PRText.prLine(landing.prNumber)
            l.state = PRText.stateTitle(landing.state)
            l.tone = PRText.tone(landing.state)
            l.prURLText = landing.prURL.map { PRText.shown($0, gate: gate) }
            l.prURL = PRText.link(landing.prURL, shown: l.prURLText)
            l.holdFromGitHub = landing.lastError != nil && landing.holdOrigin == .remote
            l.hold = landing.lastError.map { PRText.hold($0, fromGitHub: l.holdFromGitHub, gate: gate) }
            if l.holdFromGitHub { l.holdExternalNote = PRText.gitHubWordsNote }
        }
        if let origin = item.origin {
            l.originURLText = PRText.shown(origin.url, gate: gate)
            l.originURL = PRText.link(origin.url, shown: l.originURLText)
            l.originAuthor = origin.author.map { PRText.shown("by " + $0, gate: gate, max: 263) }
        }
        if let marker = item.untrustedMarker {
            l.external = true
            l.externalNote = PRText.shown(marker, gate: gate)
        }
        return l
    }
}

extension AppModel {
    /// The item inspector's PR and ORIGIN section, loaded detached, raw: the view draws it through the item's company gate
    /// with the card (`itemCard(_:detail:merge:pr:)`). Nil without an item.
    public func itemPRSource(itemKey: String) async -> ItemPRSource? {
        guard let item = item(key: itemKey) else { return nil }
        let store = self.store
        let landing: PRLanding?, comments: [IssueComment]
        do {
            (landing, comments) = try await Task.detached { (try store.prLanding(itemId: item.id), try store.issueComments(itemId: item.id)) }.value
        } catch { report(error); return nil }
        return ItemPRSource(item: item, landing: landing, comments: comments)
    }

    /// The item inspector's PR and ORIGIN lines as drawn now through the item's company gate (tests; the inspector draws them
    /// with its card).
    func itemPRLines(itemKey: String) async -> ItemPRLines? {
        guard let source = await itemPRSource(itemKey: itemKey) else { return nil }
        return source.shown(displayGate(for: source.item.companyId))
    }

    /// Task 10 fix round 1 (X8-54): the owner's Skip on a held status comment (`brahma issues <co> skip-comment <requestId>`):
    /// never sent. True when skipped; a refusal (no principal, not waiting) lands in `errorMessage`.
    @discardableResult
    public func skipIssueComment(requestId: EntityID) async -> Bool {
        guard let companyId = selectedCompanyId else { return false }
        let requestId = requestId.raw
        return await ownerAct("skip the issue comment") { store, owner in
            try store.skipIssueComment(companyId: companyId, requestId: requestId, owner: owner)
        } != nil
    }
}
