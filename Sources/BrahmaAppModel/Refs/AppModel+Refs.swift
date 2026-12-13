import Foundation
import BrahmaCore

/// Plan C Task C6: the owner's preview navigation, the chat inspector, the Show bar's asks and auto-opened answers, and the
/// owner's Collab actions (share, quote, reply, file asks, drops, vouch, purge, export, view original). Writes go through the
/// Store as the owner, off the main actor, then `tick(forceSnapshot: true)`; errors land in `errorMessage`.
extension AppModel {
    // MARK: Context

    /// What a render needs (`RefBodies`, `AttachmentCards`). Ruling G-R (a): the company's display gate, checked for freshness
    /// (`freshDisplayGate`), carries the values; no render reads the vault. Values that can't be read throw (Ruling 53): every
    /// render refuses, nothing is shown ungated.
    func renderContext(companyId: String, scratchPrefix: String = "open-tab") async throws -> RefRenderContext {
        let owner = try store.requireOwner(self.owner)
        let gate = await freshDisplayGate(for: companyId)
        return try RefRenderContext(companyId: companyId, owner: owner, gate: gate, paths: paths, archives: refArchives(store, paths, companyId),
                                    timeZone: ownerTimeZone, tempRoot: try ensureRenderScratch(), handles: handles, now: clock(), scratchPrefix: scratchPrefix)
    }

    /// Ruling C6-2(b): the owner principal, or the generic refusal in `errorMessage` and nil (no Store call is made).
    func ownerOrRefuse() -> OwnerPrincipal? {
        guard let owner else {
            errorMessage = OwnerPrincipal.refusal
            return nil
        }
        return owner
    }

    /// M4: where per-open and per-card copies of gated bytes live: `<data home>/tmp/preview`, 0700, never the shared TMPDIR. Opens
    /// (`open-*`) are removed when the slot changes or closes; everything is removed at launch.
    public var renderScratch: URL { paths.tmpDir.appending(path: "preview", directoryHint: .isDirectory) }

    func ensureRenderScratch() throws -> URL { try Self.ensureRenderScratch(paths: paths) }

    /// `<data home>/tmp/preview`, made 0700 and re-asserted 0700 on every use (the cards path included).
    nonisolated static func ensureRenderScratch(paths: BrahmaPaths) throws -> URL {
        _ = try paths.ensureTmpDir()
        let dir = paths.tmpDir.appending(path: "preview", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Removes one surface's copies (`prefix`: `open-tab`, `open-inspector`, `card`), and with `all` everything left there. The
    /// tab's and the inspector's copies are separate, so opening or closing a tab never removes what the inspector shows.
    func cleanRenderScratch(prefix: String = "open-tab", all: Bool = false) {
        let dir = renderScratch
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where all || PathBytes.hasPrefix(name, prefix + "-") {
            try? BoundedRemoval.remove(dir.appending(path: name), strictlyUnder: dir)
        }
    }

    /// Safety audit: removes one render copy (a file or a tree) only when it is strictly below `renderScratch`
    /// (`ContainedRemoval`): never the folder itself, a sibling sharing its name, a `..` escape, or a path through a link.
    func removeRenderCopy(_ url: URL) {
        ContainedRemoval.removeTree(url, below: renderScratch)
    }

    /// Builds a chat message's cards off-main: its `messageRef` rows resolved for the owner, each an `AttachmentCard` (locked ones a
    /// kind chip alone). Ruling G-R (a): each call gates through the company's display gate as last published (`displayGateBox`,
    /// readable off the main actor); values that can't be read show no cards (fail closed).
    func makeCardMaker(companyId: String) -> @Sendable (Message) throws -> [AttachmentCard] {
        let store = self.store, paths = self.paths, gates = self.displayGateBox, archives: @Sendable (Store, BrahmaPaths, String) -> any ArchiveReader = refArchives, tz = ownerTimeZone, handles = self.handles
        let owner = self.owner
        return { message in
            // Ruling C6-2(b): no principal, no cards (and no Store read).
            let owner = try store.requireOwner(owner)
            let rows = try store.messageRefs(companyId: companyId, messageId: message.id)
            guard !rows.isEmpty else { return [] }
            let tmp = try Self.ensureRenderScratch(paths: paths)
            let ctx = try RefRenderContext(companyId: companyId, owner: owner, gate: gates.gate(for: companyId), paths: paths,
                                           archives: archives(store, paths, companyId), timeZone: tz, tempRoot: tmp, handles: handles,
                                           now: Store.now(), scratchPrefix: "card")
            return try rows.compactMap(\.workRef).map { ref in
                try AttachmentCards.make(try store.resolveRef(ref, for: .owner, companyId: companyId), store: store, context: ctx)
            }
        }
    }

    // MARK: Opened slot

    /// Opens `ref` in the OPENED slot (`origin`), selects the tab unless told otherwise, and loads its body (a `refRead(via: tab)`
    /// row). The title is the engine's, gated as a final string before it is kept.
    public func openRef(_ ref: WorkRef, origin: OpenOrigin, steps: [WorkRef]? = nil, stepIndex: Int? = nil, select: Bool = true) async {
        guard let companyId = selectedCompanyId, ownerOrRefuse() != nil else { return }
        let store = self.store
        // Ruling G-R (a): the company's display gate, fresh.
        let gate = await freshDisplayGate(for: companyId)
        guard gate.isRead else {
            errorMessage = "Couldn't open \(ref.kind.rawValue): the stored secrets can't be read, so nothing is shown."
            return
        }
        let title = await Self.gatedTitle(for: ref, store: store, companyId: companyId, gate: gate)
        guard companyId == selectedCompanyId else { return }
        let opened = OpenedRef(ref: OpenedRef.stripped(ref), title: title, kindChip: OpenedRef.kindChip(for: ref), origin: origin,
                               steps: steps?.map(OpenedRef.stripped), stepIndex: stepIndex)
        previewNav.open(opened, select: select)
        if select {
            selectPreviewTab(PreviewTabID.ref)
            autoOpenBadge = 0
        }
        saveNav()
        await loadOpenedBody()
    }

    /// Opens `refs` as the steps of one answer (⌥Enter on several top candidates).
    public func openSteps(_ refs: [WorkRef]) async {
        guard let first = refs.first else { return }
        await openRef(first, origin: .owner, steps: refs.count > 1 ? refs : nil, stepIndex: refs.count > 1 ? 0 : nil)
    }

    public func step(to i: Int) async {
        previewNav.step(to: i)
        saveNav()
        await loadOpenedBody()
    }

    public func goBack() async {
        guard previewNav.goBack() else { return }
        selectPreviewTab(PreviewTabID.ref)
        saveNav()
        await loadOpenedBody()
    }

    public func goForward() async {
        guard previewNav.goForward() else { return }
        selectPreviewTab(PreviewTabID.ref)
        saveNav()
        await loadOpenedBody()
    }

    /// Closes the OPENED tab (history keeps the ref for Back).
    public func closeOpened() {
        previewNav.close()
        openedBody = nil
        cleanRenderScratch(prefix: "open-tab")
        if selectedPreviewTab == PreviewTabID.ref { selectPreviewTab(nil) }
        saveNav()
        updateChangesVisibility()
    }

    /// C6b: the live changes stream runs only while the CHANGES tab, or a live item diff in the OPENED tab, is visible. Final wave
    /// B3 (item 21): the shared model follows the OPENED tab's live diff only while that tab is the visible one — a body loaded
    /// behind the CHANGES tab (a background auto-open, a step) leaves what the owner is looking at where it is; the model moves
    /// when the owner selects the OPENED tab (here), and the draft, if any, moves with it (`ChangesTabModel.show`).
    func updateChangesVisibility() {
        guard let changes else { return }
        var liveOpened = false
        if case .changes(let key, let compare)? = openedBody?.content, let opened = previewNav.opened {
            liveOpened = true
            if selectedPreviewTab == PreviewTabID.ref { changes.show(key: key, compare: compare, shownAt: opened.ref.params["at"]) }
        }
        if selectedPreviewTab == PreviewTabID.changes || (selectedPreviewTab == PreviewTabID.ref && liveOpened) {
            changes.start()
        } else {
            changes.stop()
        }
    }

    /// The owner looked at the OPENED tab: the background badge clears.
    public func sawOpened() { autoOpenBadge = 0 }

    func saveNav() {
        guard let companyId = selectedCompanyId else { return }
        previewNav.selection = selectedPreviewTab == PreviewTabID.ref ? PreviewTabID.ref : ""
        PreviewNavStore.save(previewNav, companyId: companyId, defaults: navDefaults)
    }

    /// Loads the per-company navigation when the selection changes, and the opened body with it.
    func loadPreviewNav(companyId: String) {
        previewNav = PreviewNavStore.load(companyId: companyId, defaults: navDefaults)
        openedBody = nil
        chatInspector = nil
        inspectorBody = nil
        waitingChips = []
        autoOpenBadge = 0
        ownerRequestUsage = nil
        if previewNav.selection == PreviewTabID.ref, previewNav.opened != nil { selectedPreviewTab = PreviewTabID.ref }
        wireShowBar(companyId: companyId)
        wireChanges(companyId: companyId)
        if previewNav.opened != nil {
            Task {
                await refreshOpenedTitle()
                await loadOpenedBody()
            }
        }
    }

    /// C6b: the CHANGES model of the selected company over the live engine; the stored values come from the injected vault on
    /// every subscription and refresh (a vault that can't be read shows nothing); without the owner principal it reads nothing (M-1).
    func wireChanges(companyId: String) {
        changes?.stop()
        let store = self.store, vault = self.secretVault
        changes = ChangesTabModel(store: store, live: liveChanges, companyId: companyId, owner: owner,
                                  knownValues: StoredValues.reader(store, companyId: companyId, vault: vault), defaults: navDefaults, clock: clock)
        updateChangesVisibility()
    }

    /// I-4: the OPENED tab's body for a live item diff, its header carrying the changes model's chips (UNCOMMITTED, LIVE/STALE,
    /// TAINTED with the gated reason, TRUNCATED, HIDDEN CHARACTERS), rebuilt on every yield. Ruling C6b-1: the static render's
    /// chips stand until the model has a snapshot of this key and compare; only then are its UNCOMMITTED and TAINTED chips replaced
    /// by the model's — and a static TAINTED chip is never dropped unless the model shows one (the warning is a floor).
    func liveOpenedBody(_ body: RefBody) -> RefBody {
        guard case .changes(let key, let compare) = body.content, let changes, changes.selectedKey == key, changes.compare == compare,
              changes.snapshot != nil else { return body }
        var live = body
        let staticTainted = body.header.chips.first { $0.text.hasPrefix("TAINTED") }
        var chips = body.header.chips.filter { $0.text != "UNCOMMITTED" && !$0.text.hasPrefix("TAINTED") } + changes.chips
        if let staticTainted, !chips.contains(where: { $0.text.hasPrefix("TAINTED") }) { chips.append(staticTainted) }
        // Final wave B4 (B3 re-review I-1, C7a m-2): the model's refusal (a board or item reload that refused) is never LIVE here
        // either, whatever chips the model kept from its last verified yield.
        if changes.error != nil { chips = chips.map { $0.text == "LIVE" ? RefChip(text: "STALE", tone: .idle) : $0 } }
        live.header.chips = chips
        return live
    }

    /// M12: the stored navigation keeps canonicals only; the title is resolved and gated again here.
    func refreshOpenedTitle() async {
        guard let companyId = selectedCompanyId, let opened = previewNav.opened else { return }
        let store = self.store
        let gate = await freshDisplayGate(for: companyId)
        guard gate.isRead else { return }
        let title = await Self.gatedTitle(for: opened.ref, store: store, companyId: companyId, gate: gate)
        guard previewNav.opened == opened else { return }
        previewNav.opened?.title = title
    }

    /// The engine title of `ref` for the owner, gated as a final string; an ask's through `ownerShownTitle` (I3).
    nonisolated static func gatedTitle(for ref: WorkRef, store: Store, companyId: String, gate displayGate: DisplayGate) async -> String {
        await Task.detached {
            guard let gate = displayGate.textGate else { return ref.kind.rawValue }   // (unread: the engine's word for the kind)
            if let ask = RefBodies.askTitle(for: ref, store: store, companyId: companyId, gate: displayGate) { return ask }
            let resolved = try? store.resolveRef(ref, for: .owner, companyId: companyId)
            return resolved.flatMap { gate.final($0.title, max: SafeTitle.max) }.flatMap { $0.isEmpty ? nil : $0 }
                ?? gate.final(ref.canonical, max: SafeTitle.max) ?? ref.kind.rawValue
        }.value
    }

    /// Renders the opened ref off-main; a body for a ref the owner has since left is dropped.
    func loadOpenedBody() async {
        guard let opened = previewNav.opened, let companyId = selectedCompanyId else {
            openedBody = nil
            return
        }
        openGeneration += 1
        let gen = openGeneration
        cleanRenderScratch(prefix: "open-tab")
        let body = await renderBody(for: opened, companyId: companyId, via: Store.tabReadVia)
        guard gen == openGeneration, previewNav.opened == opened, companyId == selectedCompanyId else { return }
        openedBody = body
        // C6b: a live item diff is the changes model's (`at` is the patch hash a show answer showed it at) — item 21: re-targeted
        // in `updateChangesVisibility`, only while the OPENED tab is the visible one.
        updateChangesVisibility()
    }

    /// The body of `opened` for the owner: the ref's (`RefBodies`), or, for an answer message opened from its card, the answer
    /// card (`RefBodies.answerBody`). A `show` answer's steps carry an `ANSWERED BY` chip and `UNVERIFIED` when its citations
    /// don't hold. A refusal shows the engine's words, never a value.
    func renderBody(for opened: OpenedRef, companyId: String, via: String?) async -> RefBody {
        let store = self.store
        let ctx: RefRenderContext
        do { ctx = try await renderContext(companyId: companyId, scratchPrefix: via == Store.inspectorReadVia ? "open-inspector" : "open-tab") } catch let e as WorkError {
            return RefBody(header: RefHeader(title: opened.title, subtitle: "", chips: [], actions: []), content: .unavailable(e.message))
        } catch {
            return RefBody(header: RefHeader(title: opened.title, subtitle: "", chips: [], actions: []),
                           content: .unavailable("REFUSED · the stored secrets can't be read"))
        }
        let owner = ctx.owner
        let gate = ctx.textGate
        do {
            if case .showAnswer(let requestId, let by, _) = opened.origin {
                let request = try? await Task.detached { try store.showRequest(companyId: companyId, id: requestId) }.value
                let answer: Message? = try? await Task.detached { () -> Message? in
                    guard let id = request?.answerMessageId else { return nil }
                    return try store.message(companyId: companyId, id: id, owner: owner)
                }.value
                if opened.ref.kind == .message, let answer, answer.id == opened.ref.id {
                    let refs = try await Task.detached { try store.messageRefs(companyId: companyId, messageId: answer.id).compactMap(\.workRef) }.value
                    let title = try? await Task.detached { try store.showAnswerTitle(companyId: companyId, messageId: answer.id, gate: gate) }.value
                    try? await Task.detached { try store.recordOwnerRead(companyId: companyId, ref: opened.ref, via: via ?? Store.tabReadVia,
                                                                         tainted: answer.taintedOrigin || answer.fromTaintedSession, owner: owner) }.value
                    return RefBodies.answerBody(message: answer, refs: refs, by: by, gate: ctx.textGate, title: title ?? nil)
                }
                let resolved = try await Task.detached { try store.resolveRef(opened.ref, for: .owner, companyId: companyId) }.value
                var body = try await RefBodies.body(for: resolved, store: store, companyId: companyId, context: ctx, via: via)
                let who = answer?.senderId == ConciergeCaps.agentId ? "Brahma (concierge)" : by
                if let chip = gate.final("ANSWERED BY \(who)", max: SafeTitle.max) { body.header.chips.append(RefChip(text: chip, tone: .idle)) }
                if answer?.answerVerified == false { body.header.chips.append(RefChip(text: "UNVERIFIED", tone: .warn)) }
                // I6: a tainted answer keeps its untrusted chip on every step it opened.
                if let answer, answer.taintedOrigin || answer.fromTaintedSession {
                    body.header.chips.append(RefChip(text: gate.final("TAINTED · \(answer.taintSource ?? "outside content")", max: SafeTitle.max) ?? "TAINTED",
                                                     tone: .warn))
                }
                // Final wave B6 (item 18): the steps' note strip — this step's own note, else the answer's (gated final strings).
                if opened.steps != nil, let answer {
                    let refs = (try? await Task.detached {
                        try store.messageRefs(companyId: companyId, messageId: answer.id).filter { !$0.inline }.compactMap(\.workRef)
                    }.value) ?? []
                    body.stepNote = RefBodies.stepNote(answer: answer, refs: refs, index: opened.stepIndex, gate: gate)
                }
                return body
            }
            let resolved = try await Task.detached { try store.resolveRef(opened.ref, for: .owner, companyId: companyId) }.value
            return try await RefBodies.body(for: resolved, store: store, companyId: companyId, context: ctx, via: via)
        } catch let e as WorkError {
            return RefBody(header: RefHeader(title: opened.title, subtitle: "", chips: [], actions: []),
                           content: .unavailable(gate.final(e.message, max: 400) ?? RefBodies.unavailableText))
        } catch {
            return RefBody(header: RefHeader(title: opened.title, subtitle: "", chips: [], actions: []), content: .unavailable(RefBodies.unavailableText))
        }
    }

    // MARK: Chat inspector

    /// Opens a card's ref in chat's right-side inspector split, without leaving the thread (a `refRead(via: inspector)` row).
    public func openInInspector(_ ref: WorkRef, messageId: String) async {
        guard let companyId = selectedCompanyId, ownerOrRefuse() != nil else { return }
        let store = self.store
        let gate = await freshDisplayGate(for: companyId)
        guard gate.isRead else {
            errorMessage = "Couldn't open \(ref.kind.rawValue): the stored secrets can't be read, so nothing is shown."
            return
        }
        let title = await Self.gatedTitle(for: ref, store: store, companyId: companyId, gate: gate)
        let opened = OpenedRef(ref: OpenedRef.stripped(ref), title: title, kindChip: OpenedRef.kindChip(for: ref), origin: .card(messageId: messageId))
        chatInspector = opened
        inspectorBody = nil
        cleanRenderScratch(prefix: "open-inspector")
        let body = await renderBody(for: opened, companyId: companyId, via: Store.inspectorReadVia)
        guard chatInspector == opened else { return }
        inspectorBody = body
    }

    public func closeInspector() {
        chatInspector = nil
        inspectorBody = nil
        cleanRenderScratch(prefix: "open-inspector")
    }

    /// "Open in preview": the inspector's ref moves to the OPENED slot.
    public func moveInspectorToPreview() async {
        guard let r = chatInspector else { return }
        closeInspector()
        select(.missionControl)
        await openRef(r.ref, origin: r.origin)
    }

    // MARK: Show bar

    /// Wires the bar to the selected company's engine (the stored values come from the injected vault on every call).
    func wireShowBar(companyId: String) {
        let store = self.store, vault = self.secretVault
        showBar.backend = .live(store: store, companyId: companyId, files: showFiles, commits: showCommits,
                                knownValues: StoredValues.reader(store, companyId: companyId, vault: vault))
        showBar.close()
        Task { await showBar.update(query: "") }
    }

    /// Opens the bar (`.bar` atop the preview, `.overlay` for ⌘K); "Ask to explain" passes `.explain` and the ref.
    public func openShow(presentation: ShowPresentation, kind: ShowKind = .show, attachedRef: WorkRef? = nil) {
        showBar.open(presentation: presentation, kind: kind, attachedRef: attachedRef)
    }

    /// Applies what a key produced: opens a hit, opens steps, submits an ask, opens the search view, or closes.
    public func perform(_ action: ShowAction) async {
        switch action {
        case .open(let opened):
            showBar.close()
            if chatInspector != nil || (sidebarSelection != .missionControl && showBar.presentation == .overlay) {
                await openInInspector(opened.ref, messageId: "")
            } else {
                await openRef(opened.ref, origin: opened.origin)
            }
        case .openSteps(let refs):
            showBar.close()
            await openSteps(refs)
        case .ask(let draft):
            await submitAsk(draft)
        case .seeAll(let q):
            showBar.close()
            search.query = q
            await runSearch()
        case .close, .none:
            break
        }
    }

    /// The owner's Enter on the ASK row: one show request to the routed target with the candidates filtered for it
    /// (`ShowCandidates.lines`), then a waiting chip. Nothing is sent before this.
    public func submitAsk(_ draft: ShowAskDraft) async {
        guard let companyId = selectedCompanyId else { return }
        let store = self.store, vault = self.secretVault, result = showBar.result, now = clock()
        let reader: Reader
        switch draft.target.target {
        case .concierge: reader = .concierge
        case .agent(let id): reader = .agent(id)
        }
        let created: ShowRequest? = await ownerAct("ask") { store, owner in
            let known = try StoredValues.read(store, companyId: companyId, vault: vault)
            let gate = StoredValues.textGate(known)
            let candidates = try result.map { try ShowCandidates.lines(result: $0, for: reader, store: store, companyId: companyId, gate: gate).lines } ?? []
            return try store.createShowRequest(companyId: companyId, kind: draft.kind, query: draft.query,
                                               attachedRef: draft.attachedRef?.canonical, routed: draft.target, candidates: candidates, now: now,
                                               owner: owner)
        }
        guard created != nil else { return }
        showBar.close()
        await refreshCollab()
    }

    /// The owner cancels an open request from its waiting chip.
    /// Plan G12b: by the waiting chip's id.
    public func cancelShowRequest(_ id: EntityID) async { await cancelShowRequest(id.raw) }

    func cancelShowRequest(_ id: String) async {
        guard let companyId = selectedCompanyId else { return }
        let now = clock()
        _ = await ownerAct("cancel the request") { store, owner in try store.cancelShowRequest(companyId: companyId, id: id, now: now, owner: owner) }
        waitingChips.removeAll { $0.requestId == id }
        await refreshCollab()
    }

    /// Per tick: the waiting chips, the Budget line and the auto-opens (`ShowAnswerRouter`).
    public func refreshCollab() async {
        guard let companyId = selectedCompanyId, let owner else { return }
        let store = self.store, now = clock(), tz = ownerTimeZone
        let usage = snapshot.usage, mode = selectedCompany?.company.usageMode ?? .balanced
        // Plan G2: the company's observed display gate (no vault read per tick); unread refuses as the read did.
        guard let gate = displayGate(for: companyId).textGate else {
            waitingChips = []   // nothing can be checked: no chip text is shown (the banner says why, owner decision 2)
            return
        }
        // Plan X1 Task 15: the gate as the usage step applies it under the pacing preset.
        let preset = snapshot.work.pacing, reserve = snapshot.work.pacedReserve
        let dailyClosed = snapshot.work.dailyShareClosure.map { UsageDecision.closed(until: $0.reopensAt) }
        do {
            let (chips, usageLine) = try await Task.detached { () -> ([WaitingChip], OwnerRequestUsage) in
                var chips: [WaitingChip] = []
                for r in try store.openShowRequests(companyId: companyId, owner: owner) {
                    // I4: the assembled chip text is what is gated.
                    func chip(_ text: String) -> WaitingChip { WaitingChip(text: gate.final(text, max: 200) ?? "(withheld)", requestId: r.id) }
                    switch r.showTarget {
                    case .concierge:
                        chips.append(chip("Brahma is answering: \(r.query)"))
                    case .agent(let id):
                        guard let agent = try store.agent(id: id) else { continue }
                        let turn = try store.lastTurn(agentId: id)
                        let running = turn.flatMap { $0.outcome == .inProgress && $0.endedAt == nil ? $0 : nil }
                        let eta = ShowETA.text(agent: agent, running: running, recentDurations: try store.recentTurnDurations(agentId: id),
                                               gate: dailyClosed.flatMap { $0 == .open ? nil : $0 }
                                                   ?? UsageGate.evaluateParts(usage, mode: mode, now: now, reserve: reserve,
                                                                              threshold: preset.fiveHourThreshold(mode),
                                                                              burst: preset.weeklyBurst).combined,
                                               now: now, tz: tz)
                        chips.append(chip("@\(agent.name) · \(eta): \(r.query)"))
                    }
                }
                return (chips, try store.ownerRequestUsage(companyId: companyId, now: now))
            }.value
            guard companyId == selectedCompanyId else { return }
            waitingChips = chips
            ownerRequestUsage = usageLine
        } catch {
            report(error)
            return
        }
        await pollAutoOpens()
    }

    /// Answered requests not yet opened: each is opened per `ShowAnswerRouter.decide` (selected only while its chip still shows,
    /// never taking focus), then marked opened. Unsolicited answers are cards only and never reach here.
    public func pollAutoOpens() async {
        guard let companyId = selectedCompanyId else { return }
        let store = self.store, now = clock()
        let autos = (try? await Task.detached { try store.pendingAutoOpens(companyId: companyId) }.value) ?? []
        for auto in autos {
            guard companyId == selectedCompanyId else { return }
            let visible = waitingChips.contains { $0.requestId == auto.requestId }
            let decision = ShowAnswerRouter.decide(auto: auto, waitingChipVisible: visible)
            // Item 17: queued (not opened, not marked) while it would disturb an open review draft; the next poll tries again.
            if defersAutoOpen(decision) { continue }
            // Plan G2: the title is gated by the company's display gate, checked for freshness (unread: no title).
            let gate = await freshDisplayGate(for: companyId).textGate
            let title = (try? await Task.detached { () -> String? in
                guard let gate else { return nil }
                return try store.showAnswerTitle(companyId: companyId, messageId: auto.answerMessageId, gate: gate)
            }.value) ?? nil
            await applyAutoOpen(auto, decision: decision, title: title ?? "answered")
            _ = try? await Task.detached { try store.markAutoOpened(companyId: companyId, id: auto.requestId, now: now) }.value
            waitingChips.removeAll { $0.requestId == auto.requestId }
        }
    }

    /// Final wave B3 (item 17, C7c I-A): a background auto-open is QUEUED (left pending, opened by a later poll) while the OPENED tab
    /// is the visible one and the owner has a review draft with text: opening would swap what the owner is looking at and move the
    /// shared CHANGES model under the draft. An answer the owner is waiting for (`.openAndSelect`) still opens; a hidden slot takes
    /// the background open at once (item 21 keeps the model where it is).
    func defersAutoOpen(_ decision: AutoOpenDecision) -> Bool {
        guard decision == .openInBackground, selectedPreviewTab == PreviewTabID.ref, let draft = changes?.review?.draft else { return false }
        return !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Opens an answer per `decision`: in the slot and selected, or in the background with a badge and a notification through
    /// 5-lite's batching (`notifyOwner`); `.cardOnly` changes nothing.
    public func applyAutoOpen(_ auto: AutoOpen, decision: AutoOpenDecision, title: String) async {
        guard let first = auto.refs.first, let companyId = selectedCompanyId else { return }
        let steps = auto.refs.count > 1 ? auto.refs.map(OpenedRef.stripped) : nil
        let opened = OpenedRef(ref: OpenedRef.stripped(first), title: title, kindChip: OpenedRef.kindChip(for: first),
                               origin: .showAnswer(requestId: auto.requestId, by: auto.by, concierge: auto.concierge), steps: steps, stepIndex: steps == nil ? nil : 0)
        switch decision {
        case .cardOnly:
            return
        case .openAndSelect:
            previewNav.open(opened, select: true)
            selectPreviewTab(PreviewTabID.ref)
            autoOpenBadge = 0
        case .openInBackground:
            previewNav.open(opened, select: false)
            autoOpenBadge += 1
            let store = self.store, now = clock()
            let by = auto.by
            _ = try? await Task.detached {
                try store.notifyOwner(companyId: companyId, title: "\(by) answered", body: title, now: now)
            }.value
        }
        saveNav()
        await loadOpenedBody()
    }

    /// `"OWNER REQUESTS · 2.1% 5H · 0.4% 7D"` (Budget, one line; design §2.4).
    var ownerRequestsBudgetLine: String {
        let (five, week) = ownerRequestUsage.map { ($0.share5h, $0.share7d) } ?? (0, 0)
        return "OWNER REQUESTS · \(String(format: "%.1f", five))% 5H · \(String(format: "%.1f", week))% 7D"
    }

    // MARK: Deep links

    /// `ref:<companyId>/<canonical>`: selects the company and opens the ref, view-only (nothing is asked, shared, granted or spent).
    func applyRef(companyId: String, canonical: String) async {
        guard snapshot.companies.contains(where: { $0.id.raw == companyId }) else {
            errorMessage = "No company \(companyId.prefix(40))"
            return
        }
        if companyId != selectedCompanyId { await selectCompany(companyId) }
        guard companyId == selectedCompanyId else { return }
        let slug = selectedCompany?.company.slug ?? ""
        let prefixes: Set<String> = [Store.keyPrefix(slug: slug)]
        let context = RefContext(companyId: companyId, keyPrefixes: prefixes, allowInternal: true)
        guard let ref = WorkRef.parse(canonical, context: context) else {
            errorMessage = "Not a ref: \(canonical.prefix(80))"
            return
        }
        select(.missionControl)
        await openRef(ref, origin: .owner)
    }

    // MARK: Owner actions

    /// The owner shares `refs` with `to` (`@handle`, `#channel`) with a note (`Store.ownerShare`).
    @discardableResult
    public func share(refs: [WorkRef], to: String, note: String?, replyTo: String? = nil) async -> Bool {
        guard let companyId = selectedCompanyId, let owner = ownerOrRefuse() else { return false }
        let paths = self.paths, vault = self.secretVault, archives: @Sendable (Store, BrahmaPaths, String) -> any ArchiveReader = refArchives, now = clock()
        return await ownerWrite("share") { store in
            let known = try StoredValues.read(store, companyId: companyId, vault: vault)
            _ = try store.ownerShare(companyId: companyId, refs: refs.map(\.canonical), to: to, note: note, replyTo: replyTo, knownValues: known,
                                     paths: paths, now: now, archives: archives(store, paths, companyId), owner: owner)
            return true
        } ?? false
    }

    /// Quotes a message into a conversation: a share of `msg:<id>` (readers of the source see its text; others a locked chip).
    @discardableResult
    public func quote(messageId: String, to: String) async -> Bool {
        await share(refs: [WorkRef(kind: .message, id: messageId)], to: to, note: nil)
    }

    /// Replies in the thread of `rootId` as the owner. Returns the router's refusal when the reply carried `@here`/`@team`
    /// (a thread reply never broadcasts), for the composer to show.
    public func reply(inThread rootId: String, text: String) async -> String? {
        guard let companyId = selectedCompanyId, let owner = ownerOrRefuse() else { return nil }
        let now = clock()
        let result: PostResult? = await ownerWrite("reply") { store in
            do { return try store.ownerThreadReply(companyId: companyId, rootId: rootId, text: text, now: now, owner: owner) }
            catch let e as ThreadError { throw WorkError.notFound(e.message) }
            catch let e as RouterError { throw WorkError.invalid("\(e)") }
        }
        return result?.broadcastRefusal
    }

    /// Asks `handle` for a file (a `fileAsk` DM that wakes the agent), optionally for an item.
    @discardableResult
    public func sendFileAsk(to handle: String, description: String, item: String?) async -> Bool {
        guard let companyId = selectedCompanyId else { return false }
        let now = clock()
        return await ownerAct("ask for a file") { store, owner in
            _ = try store.sendFileAsk(companyId: companyId, toHandle: handle, description: description, itemKey: item, now: now, owner: owner)
            return true
        } ?? false
    }

    /// Answers an agent's file request with `files` (ML's drop pipeline in `.inbox(askId:)`, committed through `Store.ownerDrop`).
    @discardableResult
    public func answerFileRequest(askId: String, files: [URL]) async -> Bool {
        await drop(files, on: .inbox(askId: askId))
    }

    /// Drops `urls` in `context`: ML's `ResourceDropModel` inspects them and commits them as one message through `Store.ownerDrop`.
    @discardableResult
    public func drop(_ urls: [URL], on context: DropContext) async -> Bool {
        let model = ResourceDropModel(app: self, context: context, defaults: dropDefaults)
        await model.add(urls: urls)
        guard !model.pending.isEmpty else { return false }
        return await model.commit(message: "")
    }

    /// The owner vouches for `ref`: a resource through ML's `vouch(resource:)`; an item, or a file or diff on its branch, clears its
    /// tainted commits (`vouchItem`).
    public func vouch(_ ref: WorkRef) async {
        guard let companyId = selectedCompanyId else { return }
        switch ref.kind {
        case .resource:
            await vouch(resource: "F-\(ref.id)")
        case .item, .file, .diff:
            let key = ref.kind == .item ? ref.id : (ref.itemKey ?? "")
            guard !key.isEmpty else { errorMessage = "Nothing to vouch for: \(ref.canonical.prefix(80)) is not an item's work."; return }
            guard let owner = ownerOrRefuse() else { return }
            let now = clock()
            await ownerWrite("vouch for \(key)") { store in
                guard let item = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no work item \(key)") }
                try store.vouchItem(itemId: item.id, now: now, owner: owner)
            }
        default:
            errorMessage = "Nothing to vouch for: \(ref.kind.rawValue) refs carry no taint of their own."
        }
    }

    /// The owner purges `ref` for good: a resource through ML's `purge(resource:)` (its confirmation set here: the header's alert
    /// confirmed), anything else through C2b's `Store.purge`. The opened slot closes when it showed the purged ref.
    @discardableResult
    public func purge(_ ref: WorkRef) async -> RefPurgeReport? {
        guard let companyId = selectedCompanyId else { return nil }
        // M6: the confirmation token comes only from the view's explicit owner confirmation (`confirmPurge`), never from here.
        if ref.kind == .resource {
            // A refused purge (no confirmation) changes nothing, the tab included.
            guard await purge(resource: "F-\(ref.id)") != nil else { return nil }
            if previewNav.opened?.ref == ref { closeOpened() }
            return nil
        }
        guard confirmPurge == ref.canonical else {
            errorMessage = "Confirm the purge of \(ref.canonical.prefix(80)) first."
            return nil
        }
        confirmPurge = nil
        guard let owner = ownerOrRefuse() else { return nil }
        let paths = self.paths, vault = self.secretVault, now = clock()
        let report: RefPurgeReport? = await ownerWrite("purge \(ref.canonical.prefix(60))") { store in
            let known = try StoredValues.read(store, companyId: companyId, vault: vault)
            return try store.purge(companyId: companyId, ref: ref, contentVault: ContentVault(paths: paths), paths: paths, knownValues: known, now: now,
                                   owner: owner)
        }
        if previewNav.opened?.ref == ref { closeOpened() }
        return report
    }

    /// Save As…: writes what `ref` holds to `url` (the owner's save panel; `Store.exportRef`: gated, quarantined, recorded).
    @discardableResult
    public func export(_ ref: WorkRef, to url: URL) async -> URL? {
        guard let companyId = selectedCompanyId else { return nil }
        let paths = self.paths, vault = self.secretVault, archives: @Sendable (Store, BrahmaPaths, String) -> any ArchiveReader = refArchives, now = clock()
        return await ownerAct("save \(ref.canonical.prefix(60))") { store, owner in
            let known = try StoredValues.read(store, companyId: companyId, vault: vault)
            return try store.exportRef(companyId: companyId, ref: ref, to: url, knownValues: known, paths: paths,
                                       archives: archives(store, paths, companyId), now: now, owner: owner)
        }
    }

    /// View original (owner only): the bytes of `ref` as they are, through `gatedBytes` (a vouched PDF is its flattened copy).
    public func viewOriginal(_ ref: WorkRef) async -> Data? {
        guard let companyId = selectedCompanyId, let owner = ownerOrRefuse() else { return nil }
        let paths = self.paths, vault = self.secretVault, archives: @Sendable (Store, BrahmaPaths, String) -> any ArchiveReader = refArchives, now = clock()
        return await ownerWrite("view the original of \(ref.canonical.prefix(60))") { store in
            let known = try StoredValues.read(store, companyId: companyId, vault: vault)
            return try store.viewOriginal(companyId: companyId, ref: ref, knownValues: known, paths: paths, now: now,
                                          archives: archives(store, paths, companyId), owner: owner)
        }
    }

    /// The text Copy ref puts on the pasteboard: Ruling 58's escaped JSON literal of the canonical ref (what `open_ref` and the app
    /// take back as is), gated as a final string; an empty string when it holds a stored value. Off the main actor (M5).
    public func copyRef(_ ref: WorkRef) async -> String {
        guard let companyId = selectedCompanyId else { return "" }
        // Plan G2: the company's display gate, checked for freshness (unread: nothing is copied).
        guard let gate = await freshDisplayGate(for: companyId).textGate else { return "" }
        return await Task.detached {
            guard let literal = PasteableRef.literal(OpenedRef.stripped(ref).canonical) else { return "" }
            return gate.holdsSecret(literal) || gate.holdsSecret(ref.canonical) ? "" : literal
        }.value
    }
}
