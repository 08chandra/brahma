import Foundation
import Observation
import BrahmaCore

/// Plan C Task C6b: the CHANGES tab (collab design §1.6, Codex-style live diffs). The board of every leased worktree, and for the
/// selected item its live diff in the chosen compare mode, streamed from C5b's `LiveChanges` while the tab or a live ref body is
/// visible (`start`/`stop`), re-parsed off the main actor on every yield with the scroll stop kept, with the owner's inline
/// comments placed as markers (`DiffAnchoring.relocate`) or counted as outdated per file.
///
/// Every string shown — paths, hunk headers, lines, summaries, titles, comment text — is the engine's gated final string
/// (`Store.finishChanges`, `changesBoard`, `diffComments`; Rulings 53–56); nothing is transformed after the gate. The stored values
/// come from the injected loader on every subscription and refresh; a loader that throws refuses (nothing is shown).
///
/// Fix round 1: files and comments are matched on the engine's identity (`ChangedFile.patchIndex`, the section's index in the
/// patch), never on the path text (I-1); a stream that ends is shown STALE and resubscribed with backoff, the generic refusal after
/// `maxRetries` (I-2); the board reloads on its own cadence (`ChangesLimits.idleInterval`), never on the app tick (I-3); the
/// header chips (TAINTED with a gated reason, LIVE/STALE, UNCOMMITTED, TRUNCATED, HIDDEN CHARACTERS) follow every yield (I-4,
/// M-3); nothing is read without the minted owner principal (M-1).
/// Item 16 (C6b N-2, C7c m-3): where a review marker sits — the engine's file identity (`ChangedFile.patchIndex`, the diff's file
/// index), the side and the line number on that side. Never the display path, which two files may share.
public struct DiffMarkerKey: Hashable, Sendable {
    public var section: Int
    public var side: String
    public var line: Int

    public init(section: Int, side: String, line: Int) { self.section = section; self.side = side; self.line = line }
}

@MainActor @Observable public final class ChangesTabModel {
    /// Where the view mode is kept, per company: `brahma.changes.mode.<companyId>` (JSON, every access `try?`).
    public static let modeKeyPrefix = "brahma.changes.mode."
    /// `"The stored secrets can't be read, so no changes are shown."`
    public static let refusedText = "The stored secrets can't be read, so no changes are shown."
    /// Ruling C6b-2: the parse disagreed with the engine's sections; nothing of the diff is drawn.
    public nonisolated static let unverifiedText = "diff couldn't be verified"
    /// R2-4: the header chip of that refusal state (in place of LIVE or STALE).
    public nonisolated static let unverifiedChip = "UNVERIFIED"
    /// Stream ends in a row (no yield between them) before the model gives up with the generic refusal (with `backoff`, about 15 s
    /// of patience: a git call that timed out or was starved under load recovers; a refusal costs no git work per attempt).
    public static let maxRetries = 5
    /// The board's reload cadence while the model runs: the engine's idle cadence (one diff per worktree per 10 s, within the
    /// "≤ 1 recompute per 2 s per (item, compare)" cap).
    public static let boardInterval: Duration = ChangesLimits.idleInterval

    @ObservationIgnored let store: Store
    @ObservationIgnored let live: LiveChanges
    public let companyId: String
    /// Ruling C6-2(b) / M-1: nil in a process with no owner surface — the model then refuses every read.
    @ObservationIgnored let owner: OwnerPrincipal?
    @ObservationIgnored let knownValues: @Sendable () throws -> [(name: String, value: String)]
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let clock: @Sendable () -> Date
    /// Final wave B5 (item 14, C6b-3): how the board loop and a retry wait (`Task.sleep` in the app; a test clock in tests), and the
    /// retry schedule (`backoff` in the app; tests shorten it). Nothing of the model's timing is on the wall clock otherwise.
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored let retryDelay: @Sendable (Int) -> Duration

    /// Every leased worktree's live changes vs `main` (the engine's rows), and the same as the view draws them.
    public private(set) var board: [BoardRow] = []
    public private(set) var rows: [BoardRowView] = []
    /// Board reloads so far (tests: the cadence holds).
    public private(set) var boardLoads = 0
    public private(set) var selectedKey: String?
    public private(set) var compare: CompareMode = .main
    /// `base`, `r<n>`…, `head`, `worktree` of the selected item (the compare picker).
    public private(set) var revisions: [ItemRevision] = []
    public private(set) var snapshot: ChangesSnapshot?
    public private(set) var diff: DiffModel?
    /// The snapshot's files as the file list draws them (engine paths and summaries; `fileIndex` into `diff`).
    public private(set) var files: [ChangedFileRow] = []
    public private(set) var changeStops: [DiffStop] = []
    public private(set) var stopIndex: Int?
    /// The selected item's review comments (resolved ones included), and the unresolved ones of this compare placed on the
    /// diff; `outdated` counts, per path, those whose line is not in the diff any more.
    public private(set) var comments: [DiffComment] = []
    /// Item 16 (C6b N-2, C7c m-3): keyed by the engine's file identity (the section index), the side and the line — never by the
    /// display path, which two files may share (both withheld, or alike after the display transform).
    public private(set) var markers: [DiffMarkerKey: [DiffComment]] = [:]
    public private(set) var outdated: [String: Int] = [:]
    /// The diff was opened from a show answer (`params["at"]`) and has changed since the agent showed it.
    public var changedSinceShown = false
    /// Between `start()` and `stop()` (or the model giving up): the stream runs (or is being retried) for the selected item.
    public private(set) var isRunning = false
    /// The stream is open and what is shown is its latest yield; false once it ended (the view shows STALE) or before the first yield.
    public private(set) var isLive = false
    /// Stream ends since the last yield (the retry backoff grows with it).
    public private(set) var retryAttempt = 0
    /// The header chips of the shown diff, gated as final strings and rebuilt on every yield.
    public private(set) var chips: [RefChip] = []
    /// The engine's words when the board or the stream can't be read (never a value), or nil.
    public private(set) var error: String?

    /// C7c fix round 1 (I-1): the inline review the owner is writing, held here (not in a diff row) so live yields, a refused
    /// yield or a row that goes away never lose it. It posts against the key and compare it was started on.
    public struct ReviewSession: Equatable, Sendable {
        public var draft: ReviewDraft
        public let key: String
        public let compare: CompareMode
        /// The refusal or validation problem of the last post (shown on the draft, never in the window's alert).
        public var error: String?
        public var posting = false
    }

    public internal(set) var review: ReviewSession?
    /// The owner moved to the current stop with ⌘↓/⌘↑ and has not scrolled away since.
    public private(set) var followsStop = false
    /// Explicit stop moves (⌘↓/⌘↑): the pane scrolls on each.
    public private(set) var stopMoves = 0

    private var modeStorage: DiffViewMode
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var boardTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var shownAt: String?
    /// The values the running subscription was gated with (the chips are gated with the same).
    @ObservationIgnored private var known: [(name: String, value: String)] = []

    public init(store: Store, live: LiveChanges, companyId: String, owner: OwnerPrincipal?,
                knownValues: @escaping @Sendable () throws -> [(name: String, value: String)],
                defaults: UserDefaults = .standard, clock: @escaping @Sendable () -> Date = { Store.now() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                retryDelay: @escaping @Sendable (Int) -> Duration = { ChangesTabModel.backoff($0) }) {
        self.store = store; self.live = live; self.companyId = companyId; self.owner = owner; self.knownValues = knownValues
        self.defaults = defaults; self.clock = clock; self.sleep = sleep; self.retryDelay = retryDelay
        modeStorage = Self.loadMode(companyId: companyId, defaults: defaults)
    }

    // MARK: View mode

    /// Unified or split, saved per company as it changes.
    public var mode: DiffViewMode {
        get { modeStorage }
        set {
            modeStorage = newValue
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.modeKeyPrefix + companyId) }
        }
    }

    static func loadMode(companyId: String, defaults: UserDefaults) -> DiffViewMode {
        guard let data = defaults.data(forKey: modeKeyPrefix + companyId), let mode = try? JSONDecoder().decode(DiffViewMode.self, from: data) else {
            return .unified
        }
        return mode
    }

    // MARK: Selection

    /// Selects a board row (nil clears): the compare returns to `main`, what was shown is dropped, and the stream follows while
    /// running. Final wave B3 (item 17, C7c I-A): an open review draft is dropped only by this explicit owner choice of ANOTHER
    /// item (or of nothing); selecting the draft's own item again keeps it.
    public func select(_ key: String?) {
        guard key != selectedKey else { return }
        reset()
        if review?.key != key { review = nil }
        followsStop = false
        selectedKey = key
        compare = .main
        shownAt = nil
        resubscribe()
        if isRunning, key != nil { Task { await refreshItem() } }
    }

    /// A live diff ref opened in the OPENED tab: that item in that compare; `shownAt` is the patch hash it was shown at (a show
    /// answer's `params["at"]`), against which `changedSinceShown` is set on every yield. Final wave B3 (item 17, C7c I-A): a show
    /// is paced by refs and answers, never by the owner's typing, so it NEVER drops an open review draft — the draft carries its
    /// own key and compare, `canPostReview` holds it back until they are shown again, and only `select` or `cancelReview` ends it.
    public func show(key: String, compare: CompareMode, shownAt: String? = nil) {
        self.shownAt = shownAt
        guard key != selectedKey || compare != self.compare else {
            changedSinceShown = shownAt.flatMap { at in snapshot.map { at != $0.patchHash } } ?? false
            return
        }
        reset()
        followsStop = false
        selectedKey = key
        self.compare = compare
        resubscribe()
        if isRunning { Task { await refreshItem() } }
    }

    public func setCompare(_ m: CompareMode) {
        guard m != compare else { return }
        compare = m
        followsStop = false
        clearShown()
        resubscribe()
    }

    private func clearShown() {
        snapshot = nil
        diff = nil
        files = []
        changeStops = []
        stopIndex = nil
        markers = [:]
        outdated = [:]
        chips = []
        changedSinceShown = false
        isLive = false
        retryAttempt = 0
    }

    private func reset() {
        clearShown()
        revisions = []
        comments = []
        error = nil
    }

    // MARK: Navigation

    /// The stop the view scrolls to.
    public var currentStop: DiffStop? {
        guard let i = stopIndex, changeStops.indices.contains(i) else { return nil }
        return changeStops[i]
    }

    public func nextChange() {
        stopIndex = DiffStops.next(stopIndex, count: changeStops.count)
        movedToStop()
    }

    public func previousChange() {
        stopIndex = DiffStops.previous(stopIndex, count: changeStops.count)
        movedToStop()
    }

    private func movedToStop() {
        guard stopIndex != nil else { return }
        followsStop = true
        stopMoves += 1
    }

    /// C7c fix round 1 (I-1): the owner scrolled (or jumped to a file) away from the current stop: live yields leave the pane
    /// where it is until the next ⌘↓/⌘↑.
    public func ownerScrolled() { followsStop = false }

    /// A live yield may bring the pane back to the current stop only while the owner follows it and no review is open.
    public var rescrollsOnYield: Bool { followsStop && review == nil }

    // MARK: Inline review in progress (C7c fix round 1, I-1)

    /// Starts a review on `anchor` of the selected item in the shown compare. A draft with text in it is never replaced by
    /// another line's "+" (false); the same line keeps its draft.
    @discardableResult
    public func beginReview(_ anchor: DiffAnchor) -> Bool {
        guard let key = selectedKey else { return false }
        if let review {
            if review.draft.anchor == anchor && review.key == key { return true }
            if !review.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        }
        review = ReviewSession(draft: ReviewDraft(anchor: anchor), key: key, compare: compare)
        return true
    }

    public func setReviewText(_ text: String) {
        review?.draft.text = text
        review?.error = nil
    }

    public func cancelReview() { review = nil }

    /// The draft can be posted: its item and compare are the ones shown, and a verified diff of them is on screen.
    public var canPostReview: Bool {
        guard let review, !review.posting else { return false }
        return review.key == selectedKey && review.compare == compare && diff != nil && error == nil
    }

    func setReviewPosting(_ posting: Bool) {
        review?.posting = posting
        if posting { review?.error = nil }
    }

    func reviewFailed(_ message: String) {
        review?.posting = false
        review?.error = message
    }

    // MARK: Anchors

    /// The anchor of the line at `index` of hunk `hunk` of `diff.files[fileIndex]` on `side` (`old`/`new`), with the ENGINE's
    /// display path (the snapshot's), the header as numbers only and the shown text: what a review draft and the engine's
    /// `addDiffComment` take. Nil when that line has no number on that side or the file is not the snapshot's.
    public func anchor(fileIndex: Int, hunk: Int, index: Int, side: String) -> DiffAnchor? {
        guard side == "old" || side == "new", let diff, let snapshot, diff.files.indices.contains(fileIndex), diff.files[fileIndex].hunks.indices.contains(hunk),
              diff.files[fileIndex].hunks[hunk].lines.indices.contains(index),
              let file = snapshot.files.first(where: { $0.patchIndex == fileIndex }),
              // Final wave B4 (B3 re-review m-1): a comment names its file by display path; one that more than one file shows
              // (both withheld, or cut to the same 512 characters) could land on the wrong file, so no anchor is made for it.
              snapshot.files.filter({ $0.path == file.path }).count == 1 else { return nil }
        let h = diff.files[fileIndex].hunks[hunk]
        let line = h.lines[index]
        guard let number = side == "old" ? line.oldNo : line.newNo else { return nil }
        return DiffAnchor(path: file.path, side: side, line: number, hunkHeader: DiffAnchoring.headerRange(h.header) ?? h.header, lineText: line.text)
    }

    // MARK: The stream

    /// Subscribes to the selected item's live changes (`LiveChanges.watch`) and starts the board's reload loop. Called when the
    /// CHANGES tab or a live ref body becomes visible. Without an owner principal nothing is read (M-1).
    public func start() {
        guard !isRunning else { return }
        guard owner != nil else {
            error = OwnerPrincipal.refusal
            return
        }
        isRunning = true
        retryAttempt = 0
        resubscribe()
        boardTask?.cancel()
        let sleep = self.sleep
        boardTask = Task { [weak self] in
            // N-5 / R2-2: the model is held only inside the `do` scope, around its reload; the strong reference ends before the
            // sleep, and the weak one is re-checked after it (a dropped model ends the loop).
            while !Task.isCancelled {
                do {
                    guard let model = self, model.isRunning else { return }
                    await model.refreshBoard()
                }
                try? await sleep(Self.boardInterval)
            }
        }
        if selectedKey != nil { Task { await refreshItem() } }
    }

    /// Cancels the stream, the retry and the board loop (the engine's loop stops once no observer is left). What was shown stays
    /// until the next start, marked not live.
    public func stop() {
        isRunning = false
        isLive = false
        generation += 1
        watchTask?.cancel()
        watchTask = nil
        retryTask?.cancel()
        retryTask = nil
        boardTask?.cancel()
        boardTask = nil
        if snapshot != nil { rebuildChips() }
    }

    private func resubscribe() {
        generation += 1
        watchTask?.cancel()
        watchTask = nil
        retryTask?.cancel()
        retryTask = nil
        guard isRunning, let key = selectedKey, owner != nil else { return }
        let gen = generation
        let (live, companyId, compare, loader) = (self.live, self.companyId, self.compare, self.knownValues)
        watchTask = Task { [weak self] in
            let known: [(name: String, value: String)]
            do {
                known = try await Task.detached { try loader() }.value
            } catch {
                // Ruling 53: without the stored values nothing is gated, so nothing is shown.
                self?.refuse(gen)
                return
            }
            self?.known = known
            let stream = await live.watch(companyId: companyId, key: key, compare: compare, reader: .owner, knownValues: known)
            for await snapshot in stream {
                if Task.isCancelled { break }
                // R2-3: decoded paths are gated as their final display strings with the same known values.
                let parsed = await Task.detached(priority: .userInitiated) {
                    DiffModel.parse(patch: snapshot.patch, gate: GlobalSearch.TextGate(knownValues: known))
                }.value
                guard let self, !Task.isCancelled else { break }
                self.apply(snapshot, parsed, gen: gen)
            }
            guard let self, !Task.isCancelled else { return }
            self.streamEnded(gen)
        }
    }

    private func refuse(_ gen: Int) {
        guard gen == generation else { return }
        error = Self.refusedText
    }

    /// I-2: the stream ended (access refused, the item or worktree gone, a git failure): what is shown is no longer live. Up to
    /// `maxRetries` resubscriptions with backoff; past that the generic refusal, and the model stops (a new `start()` tries again).
    private func streamEnded(_ gen: Int) {
        guard gen == generation else { return }
        isLive = false
        retryAttempt += 1
        if snapshot != nil { rebuildChips() }
        guard retryAttempt <= Self.maxRetries else {
            error = Store.refUnavailable
            isRunning = false
            watchTask = nil
            boardTask?.cancel()
            boardTask = nil
            return
        }
        let (wait, sleep) = (retryDelay(retryAttempt), self.sleep)
        retryTask = Task { [weak self] in
            try? await sleep(wait)
            guard let self, !Task.isCancelled, gen == self.generation, self.isRunning else { return }
            self.resubscribe()
        }
    }

    /// 500 ms, 1 s, 2 s, … (doubling; never over 30 s).
    public nonisolated static func backoff(_ attempt: Int) -> Duration {
        let n = max(1, min(attempt, 7))
        return min(.milliseconds(500 << (n - 1)), .seconds(30))
    }

    /// A yield: the snapshot and its parse, the scroll stop kept on the same file when it still exists, the "changed since shown"
    /// flag, the chips and the markers.
    /// The generation a yield must carry to be applied (tests feed `apply` directly with it).
    var currentGeneration: Int { generation }

    func apply(_ snapshot: ChangesSnapshot, _ parsed: DiffModel, gen: Int) {
        guard gen == generation else { return }
        retryAttempt = 0
        // Ruling C6b-2: the parse must agree with the engine's sections before anything of it is drawn. R2-4 (final wave B3,
        // item 15): a refused yield shows nothing, so nothing of it is live — not the flag, not a chip, anywhere.
        if let problem = Self.verify(parsed, against: snapshot) {
            isLive = false
            self.snapshot = snapshot
            diff = nil
            files = []
            changeStops = []
            stopIndex = nil
            markers = [:]
            outdated = [:]
            changedSinceShown = shownAt.map { $0 != snapshot.patchHash } ?? false
            error = problem
            rebuildChips()
            return
        }
        isLive = true
        let previous: (DiffStop, DiffModel)? = currentStop.flatMap { stop in diff.map { (stop, $0) } }
        self.snapshot = snapshot
        diff = parsed
        files = ChangesFiles.rows(snapshot, diff: parsed)
        changeStops = parsed.changeStops
        error = nil
        if let (stop, old) = previous {
            stopIndex = DiffStops.relocate(stop, from: old, in: parsed).flatMap { moved in changeStops.firstIndex(of: moved) }
        } else {
            stopIndex = nil
        }
        changedSinceShown = shownAt.map { $0 != snapshot.patchHash } ?? false
        rebuildChips()
        placeMarkers()
    }

    /// Ruling C6b-2: nil when `diff`'s sections are the engine's (`sectionPaths`: the same count, the same path at every index) and
    /// (R2-1) every hunk of every section has the engine's line counts and (N3-1) start lines (`sectionHunks`), else
    /// `unverifiedText`: a parse that reads any line or hunk header differently from the engine never has its markers or numbers drawn.
    public nonisolated static func verify(_ diff: DiffModel, against snapshot: ChangesSnapshot) -> String? {
        verify(diff, paths: snapshot.sectionPaths, hunks: snapshot.sectionHunks)
    }

    /// C7a fix round 1 (I-1): the same check against any engine identity (`ChangesPatch.identity` of a static diff or commit).
    public nonisolated static func verify(_ diff: DiffModel, paths: [String], hunks: [[HunkSpan]]) -> String? {
        guard diff.files.map(\.path) == paths, spans(diff) == hunks else { return unverifiedText }
        return nil
    }

    /// R2-1: the app parse's start lines (N3-1) and line counts per file and hunk, in the engine's `HunkSpan` terms.
    public nonisolated static func spans(_ diff: DiffModel) -> [[HunkSpan]] {
        diff.files.map { file in
            file.hunks.map { h in
                HunkSpan(oldStart: h.oldStart, newStart: h.newStart, old: h.lines.filter { $0.oldNo != nil }.count, new: h.lines.filter { $0.newNo != nil }.count,
                         shown: h.lines.filter { $0.oldNo != nil || $0.newNo != nil }.count)
            }
        }
    }

    // MARK: Chips

    private func rebuildChips() {
        guard let snapshot else { chips = []; return }
        // Final wave B4 (B3 re-review I-1): a refusal is never LIVE, whatever raised it.
        chips = Self.chips(for: snapshot, diff: diff, live: isLive && error == nil, gate: GlobalSearch.TextGate(knownValues: known))
    }

    /// Final wave B4 (B3 re-review I-1, C7a m-2): a refusal raised by a board or item reload is the refusal state — what is
    /// shown is no longer live, and the chips say so (STALE over a kept diff) — so no header, the CHANGES tab's or the OPENED
    /// tab's, says LIVE over a refusal. The next verified yield is live again (`apply`).
    private func refuseShown() {
        isLive = false
        if snapshot != nil { rebuildChips() }
    }

    /// The header chips of a shown diff (color tokens: UNCOMMITTED, TAINTED, TRUNCATED, HIDDEN CHARACTERS and UNVERIFIED
    /// `warning`; LIVE `running`; STALE `text2`). The taint reason is gated as a final string (nil → the bare chip). R2-4 (final
    /// wave B3, item 15): `diff` nil is the refusal state — the parse could not be verified against the engine's reading, nothing
    /// is drawn — and it is never LIVE or STALE; it says UNVERIFIED. TRUNCATED covers the engine's cut and the parse's (item 19).
    public nonisolated static func chips(for snapshot: ChangesSnapshot, diff: DiffModel?, live: Bool, gate: GlobalSearch.TextGate) -> [RefChip] {
        var out: [RefChip] = []
        if snapshot.target == "worktree" { out.append(RefChip(text: "UNCOMMITTED", tone: .warn)) }
        if diff != nil {
            out.append(live ? RefChip(text: "LIVE", tone: .busy) : RefChip(text: "STALE", tone: .idle))
        } else {
            out.append(RefChip(text: unverifiedChip, tone: .warn))
        }
        if snapshot.tainted {
            out.append(RefChip(text: gate.final("TAINTED · \(snapshot.taintReason ?? "outside content")", max: SafeTitle.max) ?? "TAINTED", tone: .warn))
        }
        if snapshot.truncated || diff?.truncated == true { out.append(RefChip(text: "TRUNCATED", tone: .warn)) }
        if diff?.hasHidden == true { out.append(RefChip(text: "HIDDEN CHARACTERS", tone: .warn)) }
        return out
    }

    // MARK: Board, revisions and comments

    /// Reloads the board and the selected item's revisions and comments now (an owner action: the tab opened, a review posted).
    public func refresh() async {
        await refreshBoard()
        await refreshItem()
    }

    /// Reloads the board (`Store.changesBoard`: one diff per leased worktree) off the main actor. On its own cadence while the
    /// model runs (`boardInterval`), never on the app tick (I-3).
    public func refreshBoard() async {
        guard owner != nil else { error = OwnerPrincipal.refusal; return }
        let (store, companyId, loader, now) = (self.store, self.companyId, self.knownValues, clock())
        let gen = generation
        do {
            let board = try await Task.detached { () -> [BoardRow] in
                let known = try loader()
                return try store.changesBoard(companyId: companyId, reader: .owner, knownValues: known, now: now)
            }.value
            boardLoads += 1
            self.board = board
            rows = BoardRows.make(board, now: now)
            if error == Self.refusedText { error = nil }
        } catch {
            // M-7: a failure of a stale load never overwrites the state of what is selected now.
            guard gen == generation else { return }
            self.error = (error as? WorkError)?.message ?? Self.refusedText
            refuseShown()
        }
    }

    /// Reloads the selected item's revisions and comments off the main actor (no git diff: engine records and `diffComments`).
    public func refreshItem() async {
        guard owner != nil else { error = OwnerPrincipal.refusal; return }
        guard let key = selectedKey else { return }
        let (store, companyId, loader) = (self.store, self.companyId, self.knownValues)
        let gen = generation
        do {
            let (revisions, comments) = try await Task.detached { () -> ([ItemRevision], [DiffComment]) in
                let known = try loader()
                let revisions = try store.itemRevisions(companyId: companyId, key: key)
                let comments = try store.diffComments(companyId: companyId, key: key, reader: .owner, knownValues: known)
                return (revisions, comments)
            }.value
            guard key == selectedKey else { return }
            self.revisions = revisions
            self.comments = comments
            placeMarkers()
        } catch {
            // M-7: the key may have changed meanwhile; only the current selection's error is shown.
            guard gen == generation, key == selectedKey else { return }
            self.error = (error as? WorkError)?.message ?? Self.refusedText
            refuseShown()
        }
    }

    /// The unresolved comments of this compare on the diff: each at the line `DiffAnchoring.relocate` finds for its text within
    /// the re-anchor window, in the section the engine's file identity names (`patchIndex`, never the path text: I-1), keyed by that
    /// section, the side and the line (item 16); the rest count as outdated per path.
    private func placeMarkers() {
        guard let snapshot, let diff else {
            markers = [:]
            outdated = [:]
            return
        }
        (markers, outdated) = Self.place(comments, snapshot: snapshot, diff: diff, compare: compare)
    }

    /// The pure placement `placeMarkers` applies (tests feed it a snapshot whose display paths collide).
    nonisolated static func place(_ comments: [DiffComment], snapshot: ChangesSnapshot, diff: DiffModel, compare: CompareMode)
        -> (markers: [DiffMarkerKey: [DiffComment]], outdated: [String: Int]) {
        let canonical = compare.ref(key: snapshot.key).canonical
        var placed: [DiffMarkerKey: [DiffComment]] = [:]
        var stale: [String: Int] = [:]
        for c in comments where c.resolvedAt == nil && c.compare == canonical {
            // Final wave B4 (B3 re-review m-1): a display path more than one file shows names no file; the comment counts as
            // outdated under that path instead of landing on the first.
            guard let file = snapshot.files.first(where: { $0.path == c.path }), snapshot.files.filter({ $0.path == c.path }).count == 1,
                  let section = file.patchIndex, diff.files.indices.contains(section),
                  let line = DiffAnchoring.relocate(c, in: snapshot.patch, sectionIndex: section),
                  Self.anchor(in: diff.files[section], path: file.path, side: c.side, line: line) != nil else {
                stale[c.path, default: 0] += 1
                continue
            }
            placed[DiffMarkerKey(section: section, side: c.side, line: line), default: []].append(c)
        }
        return (placed, stale)
    }

    /// The anchor of `line` on `side` of the parsed `file`, carrying the engine's display `path`; nil when that line is not shown.
    nonisolated static func anchor(in file: DiffFile, path: String, side: String, line: Int) -> DiffAnchor? {
        for hunk in file.hunks {
            if let l = hunk.lines.first(where: { (side == "old" ? $0.oldNo : $0.newNo) == line }) {
                return DiffAnchor(path: path, side: side, line: line, hunkHeader: DiffAnchoring.headerRange(hunk.header) ?? hunk.header, lineText: l.text)
            }
        }
        return nil
    }
}
