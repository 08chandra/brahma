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

    public let companyId: String
    public var tab: HandbookTab = .pages
    public private(set) var snapshot: HandbookSnapshot = .empty
    /// The selected page's path (as stored).
    public private(set) var selection: String?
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
    public var error: String?
    /// The MEMORY tab.
    public let memory: MemoryBrowserModel
    /// Runs after an owner decision (the app refreshes its snapshot).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let paths: BrahmaPaths
    @ObservationIgnored private let secretVault: any SecretVault
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var pageGeneration = 0
    @ObservationIgnored private var listGeneration = 0

    /// The owner principal the owner-only decisions take (final wave B1: `kbVouch`); nil: they refuse with the generic text.
    @ObservationIgnored public var owner: OwnerPrincipal?

    public init(store: Store, companyId: String, paths: BrahmaPaths, secretVault: any SecretVault, owner: OwnerPrincipal? = nil) {
        self.owner = owner
        self.store = store
        self.companyId = companyId
        self.paths = paths
        self.secretVault = secretVault
        self.memory = MemoryBrowserModel(store: store, companyId: companyId)
    }

    public var pages: [KBPageSummary] { snapshot.pages }
    public var tree: [HandbookNode] { snapshot.tree }
    /// RECENTLY CHANGED (20).
    public var recent: [KBPageSummary] { snapshot.recent }

    // MARK: Presentation

    /// `kb:<path> · REV <n> · @<owner> · UPDATED <yyyy-MM-dd HH:mm>`, or empty with no page.
    public var headerLine: String {
        view.map { shown(HandbookPresentation.header($0, handles: snapshot.handles, timeZone: snapshot.timeZone)) } ?? ""
    }

    /// Ruling FW-B6-6: the stored-value gate read with the page (FW-B6-9: and with the lists and the search); nil until
    /// read, or when unreadable. Observed (Ruling FW-B6-10 (M1)): every string drawn through it redraws when the values
    /// change; it is replaced only then (`setGate`), so a poll that reads the same values redraws nothing.
    private var gate: GlobalSearch.TextGate?

    private func setGate(_ known: [(name: String, value: String)]?) {
        let new = known.map { GlobalSearch.TextGate(knownValues: $0) }
        switch (new, gate) {
        case (nil, nil): return
        case let (new?, old?) where new.sameValues(as: old): return
        default: gate = new
        }
    }

    /// Ruling FW-B6-10 (N2): the Handbook search's words when the stored values can't be read (no result can be checked).
    public nonisolated static let searchNeedsValues =
        "Search shows nothing: the company's stored secrets couldn't be read, so no result could be checked."

    /// Ruling FW-B6-11 (3): what an error reads when the stored values can't be read with it (nothing in it can be checked).
    public nonisolated static let errorNeedsValues =
        "That didn't work, and the company's stored secrets couldn't be read, so the details aren't shown."

    /// Ruling FW-B6-10 (M3): an error message as drawn: `path` (agent-written) shown through the gate, and the whole
    /// message withheld if it still holds a value. Ruling FW-B6-11 (3): gated against the values read now, with the
    /// error (not the last gate drawn); unreadable: `errorNeedsValues`, nothing of the message.
    private func failure(_ message: String, path: String? = nil) async -> String {
        let (store, companyId, vault) = (self.store, self.companyId, self.secretVault)
        let known = await Task.detached { try? store.knownSecretValues(companyId: companyId, vault: vault) }.value
        guard let known else { return Self.errorNeedsValues }
        let gate = GlobalSearch.TextGate(knownValues: known)
        var m = message
        if let path, !path.isEmpty {
            m = m.replacingOccurrences(of: path, with: HandbookPresentation.shown(path, gate: gate), options: .caseInsensitive)
        }
        return HandbookPresentation.shown(m, gate: gate)
    }

    public var blocks: [KBBlock] { view.map { HandbookPresentation.blocks($0.text, gate: gate) } ?? [] }

    /// Ruling FW-B6-9 (1): what the views draw as plain text, each gated and marked (`HandbookPresentation.shown`).
    /// The search's hits as drawn (`target` is what a click selects).
    public var hitRows: [HandbookHitRow] { HandbookPresentation.hitRows(searchHits, gate: gate) }
    /// The tree as drawn.
    public var treeRows: [HandbookTreeRow] { HandbookPresentation.treeRows(tree, gate: gate) }
    /// The selected page's title as drawn.
    public var pageTitle: String? { view.map { shown($0.page.title) } }
    /// The selected page's taint reason as drawn.
    public var taintReason: String? { view?.taintReason.map(shown) }
    /// Any other handbook string drawn as plain text (a recent page's title, a backlink, a taint reason).
    public func shown(_ s: String) -> String { HandbookPresentation.shown(s, gate: gate) }

    /// The page-level restriction's chip, if any.
    public var pageRestrictedChip: String? {
        view?.page.pageRestriction.flatMap { HandbookPresentation.restrictedChip([$0]) }
    }

    public func revisionLabel(_ r: KBRevision) -> String {
        shown(HandbookPresentation.revisionLabel(r, handles: snapshot.handles, timeZone: snapshot.timeZone))
    }

    public func recentLine(_ p: KBPageSummary) -> String { HandbookPresentation.recentLine(p, timeZone: snapshot.timeZone) }

    /// Edit: an owner page (never an engine-generated one), at its current revision, whose text the editor may show raw
    /// (Ruling FW-B6-9 (1): `HandbookPresentation.editable`).
    public var canEdit: Bool {
        view.map { $0.page.autoKind == nil && HandbookPresentation.editable($0.text, gate: gate) } ?? false && revision == nil && !isWorking
    }
    /// `Roll back to this revision`: an older revision of an owner page is shown.
    public var canRollback: Bool { view.map { $0.page.autoKind == nil } ?? false && revision != nil && !isWorking }
    /// `I vouch for this page`: the page is tainted now.
    public var canVouch: Bool { view?.page.tainted == true && !isWorking }
    /// An owner edit of a tainted page is an explicit vouch: the owner's whole-page write clears the page's taint (Task 4), so
    /// the edit sheet says so (`editVouchNotice`) and its primary button is `Save and vouch`.
    public var editVouches: Bool { view?.page.tainted == true }
    /// The edit sheet's primary button.
    public var saveTitle: String { editVouches ? "Save and vouch" : "Save" }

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
        let (store, companyId, vault) = (self.store, self.companyId, self.secretVault)
        do {
            let (snap, known) = try await Task.detached {
                (try HandbookSnapshot.load(store: store, companyId: companyId), try? store.knownSecretValues(companyId: companyId, vault: vault))
            }.value
            guard gen == listGeneration else { return }
            // Ruling FW-B6-9 (1): the lists' titles are drawn against the values read with them.
            setGate(known)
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
        let (store, companyId, revision, vault) = (self.store, self.companyId, self.revision, self.secretVault)
        do {
            let (view, revisions, known) = try await Task.detached { () -> (KBView?, [KBRevision], [(name: String, value: String)]?) in
                // Ruling FW-B6-6: the stored values the page is rendered against (nil: unreadable, every section withheld).
                let known = try? store.knownSecretValues(companyId: companyId, vault: vault)
                guard let view = try store.kbRead(companyId: companyId, reader: .owner, path: selection, revision: revision) else {
                    return (nil, [], known)
                }
                return (view, try store.kbRevisions(companyId: companyId, path: view.page.path), known)
            }.value
            guard gen == pageGeneration else { return }
            setGate(known)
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
        let (store, companyId, vault) = (self.store, self.companyId, self.secretVault)
        do {
            // Ruling FW-B6-10 (N2): matched on the vault-blanked text and cut by the gate (`MemoryIndex.gatedSearch`); no
            // values read, no hits.
            let (hits, known) = try await Task.detached { () -> ([MemoryHit], [(name: String, value: String)]?) in
                let known = try? store.knownSecretValues(companyId: companyId, vault: vault)
                let gate = known.map { GlobalSearch.TextGate(knownValues: $0) }
                return (try MemoryIndex(store: store).gatedSearch(companyId: companyId, scope: .owner, query: q, sources: [.kb],
                                                                  limit: MemoryPolicy.maxHits, now: Store.now(), gate: gate), known)
            }.value
            guard gen == searchGeneration else { return }
            // Ruling FW-B6-9 (1): the hits are drawn against the values read with them (`hitRows`).
            setGate(known)
            searchHits = hits
            if known == nil { self.error = Self.searchNeedsValues }
        } catch {
            let message = await failure("Search failed: \(error)")
            guard gen == searchGeneration else { return }
            self.error = message
        }
    }

    // MARK: Owner decisions

    /// Owner: saves the whole page as `edit` on `baseRevision`. A conflict (or any refusal) sets `error` to the Store's text,
    /// exactly, and returns false. The text is checked against the company's stored secret values (`app.secretVault`).
    public func save(edit: String, baseRevision: Int) async -> Bool {
        guard let path = selection else { return false }
        let (store, companyId, paths, vault) = (self.store, self.companyId, self.paths, self.secretVault)
        return await decide("save kb:\(path)") {
            let known: [(name: String, value: String)]
            do {
                known = try store.knownSecretValues(companyId: companyId, vault: vault)
            } catch {
                throw WorkError.invalid("Couldn't read the company's secrets to check this edit, so it was not saved: \(error)")
            }
            _ = try store.kbWrite(companyId: companyId, by: .owner, path: path, body: edit, baseRevision: baseRevision,
                              knownValues: known, paths: paths)
        }
    }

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
    private func decide(_ what: String, _ body: @escaping @Sendable () throws -> Void) async -> Bool {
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
