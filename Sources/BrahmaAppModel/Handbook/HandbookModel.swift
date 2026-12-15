import Foundation
import Observation
import BrahmaCore

public enum HandbookTab: String, CaseIterable, Sendable {
    case pages, memory
}

/// The owner's Handbook (Plan ML): the page tree, a page as the owner reads it (every section, restricted ones marked), its
/// revisions, backlinks and recent changes, an owner-scope search over the handbook, and the owner-only decisions edit,
/// rollback, vouch, status and export. These call the Store directly (never `CompanyTools`). Nothing here persists what it
/// reads: search hits live in memory only, generation-counted (R-243).
@MainActor @Observable
public final class HandbookModel {
    public nonisolated static let exportNeedsEmptyFolder = "Choose an empty folder: the handbook is exported only into an empty folder."
    /// The edit sheet's chip on a tainted page, exactly.
    public nonisolated static let editVouchNotice = "Saving vouches for the whole page, including agent-written text"
    /// Plan G8: `editVouchNotice` as drawn (engine text).
    public nonisolated static var shownEditVouchNotice: Shown { .engine("Saving vouches for the whole page, including agent-written text") }

    let companyId: String
    public var tab: HandbookTab = .pages
    public private(set) var snapshot: HandbookSnapshot = .empty
    /// The selected page's path (as stored).
    private(set) var selection: String?
    /// The revision shown; nil is the current one.
    public private(set) var revision: Int?
    /// The selected page as the owner reads it, at `revision`.
    public private(set) var view: KBView?
    /// The selected page's revisions, oldest first.
    public private(set) var revisions: [KBRevision] = []
    /// The handbook search (owner scope, kb docs only).
    public var query = ""
    public private(set) var searchHits: [MemoryHit] = []
    public private(set) var isSearching = false
    public private(set) var isWorking = false
    /// The last refusal or failure, verbatim (an edit conflict's text is the Store's).
    /// The last failure, as `failure` gated it (drawn as `shownError`).
    var error: String?
    /// The MEMORY tab.
    public let memory: MemoryBrowserModel
    /// Runs after an owner decision (the app refreshes its snapshot).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    @ObservationIgnored let store: Store
    @ObservationIgnored let paths: BrahmaPaths
    /// The vault an edit's values are read from (the write path, `HandbookModel+Save.swift`); never a display read.
    @ObservationIgnored let secretVault: any SecretVault
    /// Plan G2 (spec §6.4): the company's display gate as drawn (`AppModel.displayGate(for:)`, observed: a change redraws
    /// every string drawn through it), and its freshness check (run before a load, a search or an error is gated).
    @ObservationIgnored private let gateNow: @MainActor () -> DisplayGate
    @ObservationIgnored private let refreshGate: @MainActor () async -> Void
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var pageGeneration = 0
    @ObservationIgnored private var listGeneration = 0

    /// The owner principal the owner-only decisions take (final wave B1: `kbVouch`); nil: they refuse with the generic text.
    @ObservationIgnored public var owner: OwnerPrincipal?

    /// Plan G2: the app's model, drawn through the app's observed gate of `companyId`.
    public init(store: Store, companyId: String, paths: BrahmaPaths, secretVault: any SecretVault, owner: OwnerPrincipal? = nil,
                displayGate: @escaping @MainActor () -> DisplayGate, refreshGate: @escaping @MainActor () async -> Void) {
        self.owner = owner
        self.store = store
        self.companyId = companyId
        self.paths = paths
        self.secretVault = secretVault
        self.gateNow = displayGate
        self.refreshGate = refreshGate
        self.memory = MemoryBrowserModel(store: store, companyId: companyId, displayGate: displayGate)
    }

    /// A model on its own (no app): its gate is a `DisplayGateSource` over `secretVault`.
    public convenience init(store: Store, companyId: String, paths: BrahmaPaths, secretVault: any SecretVault, owner: OwnerPrincipal? = nil) {
        let source = DisplayGateSource(store: store, companyId: companyId, vault: secretVault)
        self.init(store: store, companyId: companyId, paths: paths, secretVault: secretVault, owner: owner,
                  displayGate: { source.gate }, refreshGate: { await source.refresh() })
    }

    public var pages: [KBPageSummary] { snapshot.pages }
    public var tree: [HandbookNode] { snapshot.tree }
    /// RECENTLY CHANGED (20).
    public var recent: [KBPageSummary] { snapshot.recent }

    // MARK: Presentation

    /// `kb:<path> · REV <n> · @<owner> · UPDATED <yyyy-MM-dd HH:mm>`, or empty with no page.
    var headerLine: String {
        view.map { shown(HandbookPresentation.header($0, handles: snapshot.handles, timeZone: snapshot.timeZone)) } ?? ""
    }

    /// Ruling FW-B6-6: the stored-value gate the page, the lists and the search are drawn against; nil when unreadable.
    /// Plan G2: the company's observed display gate (FW-B6-10 (M1): every string drawn through it redraws when the values
    /// change; the gate is replaced only then, so a poll that reads the same values redraws nothing).
    private var gate: GlobalSearch.TextGate? { gateNow().textGate }

    /// Ruling FW-B6-10 (N2): the Handbook search's words when the stored values can't be read (no result can be checked).
    public nonisolated static let searchNeedsValues =
        "Search shows nothing: the company's stored secrets couldn't be read, so no result could be checked."

    /// Ruling FW-B6-11 (3): what an error reads when the stored values can't be read with it (nothing in it can be checked).
    public nonisolated static let errorNeedsValues =
        "That didn't work, and the company's stored secrets couldn't be read, so the details aren't shown."

    /// Ruling FW-B6-10 (M3): an error message as drawn: `path` (agent-written) shown through the gate, and the whole
    /// message withheld if it still holds a value. Ruling FW-B6-11 (3): gated against the values read now, with the
    /// error (not the last gate drawn); unreadable: `errorNeedsValues`, nothing of the message.
    func failure(_ message: String, path: String? = nil) async -> String {
        // Plan G2: the gate is checked for freshness first (`refreshGate`), so it holds the values current with the error.
        await refreshGate()
        guard let gate = gateNow().textGate else { return Self.errorNeedsValues }
        var m = message
        if let path, !path.isEmpty {
            m = m.replacingOccurrences(of: path, with: HandbookPresentation.shown(path, gate: gate), options: .caseInsensitive)
        }
        return HandbookPresentation.shown(m, gate: gate)
    }

    public var blocks: [KBBlock] { view.map { HandbookPresentation.blocks($0.text, gate: gate) } ?? [] }

    /// Ruling FW-B6-9 (1): what the views draw as plain text, each gated and marked (`HandbookPresentation.shown`).
    /// The search's hits as drawn (`target` is what a click selects).
    var hitRows: [HandbookHitRow] { HandbookPresentation.hitRows(searchHits, gate: gate) }
    /// The tree as drawn.
    var treeRows: [HandbookTreeRow] { HandbookPresentation.treeRows(tree, gate: gate) }
    /// The selected page's title as drawn.
    var pageTitle: String? { view.map { shown($0.page.title) } }
    /// The selected page's taint reason as drawn.
    var taintReason: String? { view?.taintReason.map(shown) }
    /// Any other handbook string drawn as plain text (a recent page's title, a backlink, a taint reason).
    func shown(_ s: String) -> String { HandbookPresentation.shown(s, gate: gate) }

    /// The page-level restriction's chip, if any.
    var pageRestrictedChip: String? {
        view?.page.pageRestriction.flatMap { HandbookPresentation.restrictedChip([$0]) }
    }

    func revisionLabel(_ r: KBRevision) -> String {
        shown(HandbookPresentation.revisionLabel(r, handles: snapshot.handles, timeZone: snapshot.timeZone))
    }

    func recentLine(_ p: KBPageSummary) -> String { HandbookPresentation.recentLine(p, timeZone: snapshot.timeZone) }

    // MARK: Plan G8: what the views draw, typed `Shown`

    /// One Handbook string as drawn (single line, hidden characters as markers): `DisplayGate.show` through the observed
    /// gate, as `shown(_:)`.
    public func shownText(_ s: String) -> Shown { gateNow().show(s, multiline: false) }
    /// `kb:<path> · REV <n> · @<owner> · UPDATED …`, or empty with no page.
    public var shownHeaderLine: Shown {
        view.map { shownText(HandbookPresentation.header($0, handles: snapshot.handles, timeZone: snapshot.timeZone)) } ?? .empty
    }
    public var shownPageTitle: Shown? { view.map { shownText($0.page.title) } }
    public var shownTaintReason: Shown? { view?.taintReason.map(shownText) }
    /// The page-level restriction's chip (its roles are company text).
    public var shownPageRestrictedChip: Shown? { pageRestrictedChip.map(shownText) }
    public func shownRevisionLabel(_ r: KBRevision) -> Shown {
        shownText(HandbookPresentation.revisionLabel(r, handles: snapshot.handles, timeZone: snapshot.timeZone))
    }
    public func shownRecentLine(_ p: KBPageSummary) -> Shown {
        .engine("\(p.updatedAt, pattern: "yyyy-MM-dd HH:mm", timeZone: snapshot.timeZone) · REV \(p.revision)")
    }
    /// The last failure as drawn (`failure` already gated it with the values read then; drawn through today's gate too).
    public var shownError: Shown? {
        error.map { $0 == RefBodies.withheldText || $0 == RefBodies.withheldLine ? .withheld : gateNow().line($0, max: 1000) }
    }
    public func dismissError() { error = nil }
    /// A failure the view met (the export's), gated as the model's own are.
    public func report(_ message: String) async { error = await failure(message, path: selection) }
    /// The search's hits as drawn (`target` is what a click selects).
    public var shownHitRows: [ShownHandbookHitRow] {
        HandbookPresentation.hitRows(searchHits, gate: gate).map {
            ShownHandbookHitRow(id: $0.id, ref: shownText($0.ref), target: $0.target, text: shownText($0.text), tainted: $0.tainted)
        }
    }
    /// The tree as drawn (`path` is what a click selects).
    public var shownTreeRows: [ShownHandbookTreeRow] {
        HandbookTree.rows(tree).map { row in
            ShownHandbookTreeRow(idText: row.id.raw, path: row.node.path, title: shownText(row.node.title),
                                 chips: HandbookTree.shownChips(row.node.chips), isPage: row.node.isPage,
                                 hasChildren: !row.node.children.isEmpty, depth: row.depth)
        }
    }
    /// The page's sections as drawn: the heading and restriction chip `Shown`; the Markdown (already withheld whole when it
    /// holds a value) rendered by `SafeMarkdown`.
    public var shownBlocks: [ShownKBBlock] {
        blocks.map { b in
            ShownKBBlock(idText: b.idText, heading: b.heading.map { $0 == RefBodies.withheldText ? .withheld : shownText($0) }, level: b.level,
                         restrictedChip: b.restrictedChip.map(shownText),
                         rendered: gateNow().markdown(b.markdown.isEmpty ? AttributedString() : SafeMarkdown.renderPrechecked(b.markdown)), isEmpty: b.markdown.isEmpty)
        }
    }

    /// Edit: an owner page (never an engine-generated one), at its current revision, whose text the editor may show raw
    /// (Ruling FW-B6-9 (1): `HandbookPresentation.editable`).
    /// Plan G10 (D6): true too when the page holds a stored value the redactor can take out (`editDraft`): it opens redacted.
    public var canEdit: Bool {
        view.map { $0.page.autoKind == nil } ?? false && editDraft != nil && revision == nil && !isWorking
    }

    /// Plan G10 (spec §6.7): the text the editor opens on. A clean page: its own text. A page holding a stored value: the
    /// text with each value as `[redacted NAME]` (the value never enters the editor), or nil when a value survives the
    /// redaction. Nil when the values can't be read (no editor opens).
    public var editDraft: RedactedDraft? {
        guard let view else { return nil }
        let gate = gateNow()
        guard gate.isRead else { return nil }
        // The draft (the page itself when clean) must pass both checks: the gate's, and the editor's raw-or-rendered one.
        guard let draft = gate.redacted(view.text), HandbookPresentation.editable(draft.text, gate: gate.textGate) else { return nil }
        return draft
    }
    /// G10–G12a fix round 1 (MUST 2): the company gate's token. An open editor watches it: a value stored while it is open
    /// changes it, and the editor's text is redacted again (`redraft`).
    public var gateToken: GateToken { GateToken(raw: gateNow().fingerprint) }

    /// The editor's current text through the gate now: redacted where it holds a value (stored since the editor opened, or
    /// typed); nil when a value survives the redaction or the values can't be read (the editor closes).
    public func redraft(_ text: String) -> RedactedDraft? {
        let gate = gateNow()
        guard gate.isRead, let draft = gate.redacted(text), HandbookPresentation.editable(draft.text, gate: gate.textGate) else {
            return nil
        }
        return draft
    }
    /// Final fix wave (MUST 2, D6): what an open editor does when the gate changes. The editor never closes on its own: an
    /// unread gate (a transient vault failure too) pauses it, the draft kept and hidden, Save off, until the values read again;
    /// a text holding a value the redactor can't take out locks it (Cancel closes it, said in the notice).
    public enum EditorGate: Equatable, Sendable {
        case editable(RedactedDraft)
        case paused
        case locked

        public var notice: Shown? {
            switch self {
            case .editable: nil
            case .paused: EngineLabels.editingPaused
            case .locked: EngineLabels.editingLocked
            }
        }
    }

    /// The editor's current text through the gate now (`EditorGate`).
    public func editorGate(_ text: String) -> EditorGate {
        guard gateNow().isRead else { return .paused }
        return redraft(text).map(EditorGate.editable) ?? .locked
    }
    /// `Roll back to this revision`: an older revision of an owner page is shown.
    public var canRollback: Bool { view.map { $0.page.autoKind == nil } ?? false && revision != nil && !isWorking }
    /// `I vouch for this page`: the page is tainted now.
    public var canVouch: Bool { view?.page.tainted == true && !isWorking }
    /// An owner edit of a tainted page is an explicit vouch: the owner's whole-page write clears the page's taint (Task 4), so
    /// the edit sheet says so (`editVouchNotice`) and its primary button is `Save and vouch`.
    public var editVouches: Bool { view?.page.tainted == true }
    /// The edit sheet's primary button.
    var saveTitle: String { editVouches ? "Save and vouch" : "Save" }
    public var shownSaveTitle: Shown { editVouches ? .engine("Save and vouch") : .engine("Save") }

    // MARK: Loading

    /// Reloads the lists and the selected page.
    public func reload() async {
        await refreshLists()
        if selection != nil { await loadPage() }
    }

    /// The poll's refresh while the Handbook is shown: the lists, and the selected page when it changed underneath.
    public func refresh() async {
        let before = selectedSummary
        await refreshLists()
        if let after = selectedSummary, after != before { await loadPage() }
        if tab == .memory { await memory.reload() }
    }

    private var selectedSummary: KBPageSummary? {
        guard let selection else { return nil }
        return snapshot.pages.first { $0.path.lowercased() == selection.lowercased() }
    }

    private func refreshLists() async {
        listGeneration += 1
        let gen = listGeneration
        let (store, companyId) = (self.store, self.companyId)
        do {
            let snap = try await Task.detached { try HandbookSnapshot.load(store: store, companyId: companyId) }.value
            // Ruling FW-B6-9 (1): the lists' titles are drawn against the values current with them.
            await refreshGate()
            guard gen == listGeneration else { return }
            if snap != snapshot { snapshot = snap }
        } catch {
            let message = await failure("Couldn't read the handbook: \(error)")
            guard gen == listGeneration else { return }
            self.error = message
        }
    }

    /// Shows `path` (a `kb:` prefix and a `#section` are dropped) at its current revision; nil clears the selection.
    public func select(_ path: String?) async {
        guard let path else {
            pageGeneration += 1
            selection = nil; revision = nil; view = nil; revisions = []
            return
        }
        selection = HandbookPresentation.path(ofRef: path)
        revision = nil
        await loadPage()
    }

    /// Shows revision `number` of the selected page (nil or the current number: the current revision).
    public func show(revision number: Int?) async {
        guard selection != nil else { return }
        revision = number == view?.page.revision ? nil : number
        await loadPage()
    }

    private func loadPage() async {
        guard let selection else { return }
        pageGeneration += 1
        let gen = pageGeneration
        let (store, companyId, revision) = (self.store, self.companyId, self.revision)
        do {
            let (view, revisions) = try await Task.detached { () -> (KBView?, [KBRevision]) in
                guard let view = try store.kbRead(companyId: companyId, reader: .owner, path: selection, revision: revision) else {
                    return (nil, [])
                }
                return (view, try store.kbRevisions(companyId: companyId, path: view.page.path))
            }.value
            // Ruling FW-B6-6: the page is rendered against the values current with it (unreadable: every section withheld).
            await refreshGate()
            guard gen == pageGeneration else { return }
            self.view = view
            self.revisions = revisions
            if let view {
                self.selection = view.page.path
            } else {
                let message = await failure("No handbook page kb:\(selection)", path: selection)
                guard gen == pageGeneration else { return }
                self.error = message
            }
        } catch let e as WorkError {
            let message = await failure(e.message, path: selection)
            guard gen == pageGeneration else { return }
            self.error = message
        } catch {
            let message = await failure("Couldn't read kb:\(selection): \(error)", path: selection)
            guard gen == pageGeneration else { return }
            self.error = message
        }
    }

    // MARK: Search

    /// Searches the handbook as the owner (kb docs only). A blank query clears the hits; an older run's hits are dropped.
    public func runSearch() async {
        searchGeneration += 1
        let gen = searchGeneration
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchHits = []
            isSearching = false
            return
        }
        isSearching = true
        defer { if gen == searchGeneration { isSearching = false } }
        let (store, companyId) = (self.store, self.companyId)
        do {
            // Ruling FW-B6-10 (N2): matched on the vault-blanked text and cut by the gate (`MemoryIndex.gatedSearch`); no
            // values read, no hits. Plan G2: the company's gate, checked for freshness first.
            await refreshGate()
            let gate = self.gate
            let hits = try await Task.detached { () -> [MemoryHit] in
                try MemoryIndex(store: store).gatedSearch(companyId: companyId, scope: .owner, query: q, sources: [.kb],
                                                          limit: MemoryPolicy.maxHits, now: Store.now(), gate: gate)
            }.value
            guard gen == searchGeneration else { return }
            // Ruling FW-B6-9 (1): the hits are drawn against the observed gate (`hitRows`).
            searchHits = hits
            if gate == nil { self.error = Self.searchNeedsValues }
        } catch {
            let message = await failure("Search failed: \(error)")
            guard gen == searchGeneration else { return }
            self.error = message
        }
    }

    // MARK: Owner decisions

    /// Owner: restores revision `number` as a new revision, then shows the current one.
    public func rollback(to number: Int) async -> Bool {
        guard let path = selection else { return false }
        let (store, companyId) = (self.store, self.companyId)
        return await decide("roll back kb:\(path)") { _ = try store.kbRollback(companyId: companyId, path: path, to: number) }
    }

    /// Owner: vouches for the selected page (its taint is cleared).
    public func vouch() async -> Bool {
        guard let path = selection else { return false }
        let (store, companyId, owner) = (self.store, self.companyId, self.owner)
        return await decide("vouch for kb:\(path)") { try store.kbVouch(companyId: companyId, path: path, owner: try store.requireOwner(owner)) }
    }

    /// Owner: sets the selected page's status (`deprecated` is the owner's alone).
    public func setStatus(_ status: KBStatus) async -> Bool {
        guard let path = selection else { return false }
        let (store, companyId) = (self.store, self.companyId)
        return await decide("set the status of kb:\(path)") { try store.kbSetStatus(companyId: companyId, path: path, status: status) }
    }

    /// Owner: exports every page as Markdown into `folder`, which must be empty (or not exist yet). Returns the number of
    /// files written, or the refusal.
    /// Plan G9 (owner decision 6): before the handbook leaves Brahma, every page's path, title and text (as the owner reads
    /// them) through the gate, refreshed first: `.holds` when any holds a stored value or the values can't be read (the view
    /// asks, Cancel the default).
    /// Controller ruling (final review half B): checked against every company's values read now (`allCompaniesStrictNow`); a
    /// stored secret that can't be read refuses the export.
    public func exportCheck() async -> HandoffVerdict {
        guard let gate = await DisplayGateReader.allCompaniesStrictNow(store: store, vault: secretVault) else {
            return .refused(Self.exportHeld)
        }
        let (store, companyId) = (self.store, self.companyId)
        let texts: [String]
        do {
            texts = try await Task.detached {
                try store.kbPages(companyId: companyId, reader: .owner).map { summary in
                    let view = try store.kbRead(companyId: companyId, reader: .owner, path: summary.path)
                    return [summary.path, summary.title, view?.text ?? ""].joined(separator: "\n")
                }
            }.value
        } catch {
            return .refused(.engine("The handbook can't be read for export"))
        }
        return texts.contains { gate.holds($0) } ? .holds(names: []) : .clean
    }

    public nonisolated static let exportHeld: Shown =
        .engine("The handbook wasn't exported: a stored secret can't be read, so it can't be checked. Load secrets, then try again.")

    public func export(to folder: URL) async -> Result<Int, FormError> {
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(atPath: folder.path), !entries.isEmpty {
            return .failure(.invalid(Self.exportNeedsEmptyFolder))
        }
        let (store, companyId) = (self.store, self.companyId)
        isWorking = true
        defer { isWorking = false }
        do {
            let n = try await Task.detached { try HandbookExporter.export(store: store, companyId: companyId, to: folder, force: false) }.value
            return .success(n)
        } catch let e as WorkError {
            if case .conflict = e { return .failure(.invalid(Self.exportNeedsEmptyFolder)) }
            return .failure(.invalid(e.message))
        } catch {
            return .failure(.invalid("Couldn't export the handbook: \(error)"))
        }
    }

    /// Runs one owner decision off-main; on success the current revision is shown and the lists refresh.
    func decide(_ what: String, _ body: @escaping @Sendable () throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do {
            try await Task.detached { try body() }.value
        } catch let e as WorkError {
            error = await failure(e.message, path: selection)
            return false
        } catch {
            self.error = await failure("Couldn't \(what): \(error)", path: selection)
            return false
        }
        revision = nil
        await refreshLists()
        await loadPage()
        await afterChange?()
        return true
    }
}
