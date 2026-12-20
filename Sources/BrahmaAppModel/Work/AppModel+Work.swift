import Foundation
import BrahmaCore
import BrahmaEngineClient

public enum ModeBreakdown {
    /// "This week by mode: Quick 3% · Standard 41% · Deep 38% · Plan 4% · Ultra 14%": each mode's share of the week's spend.
    public static func line(_ costByMode: [String: Double]) -> String? {
        let total = costByMode.values.reduce(0, +)
        guard total > 0 else { return nil }
        let parts = WorkMode.allCases.compactMap { mode -> String? in
            guard let cost = costByMode[mode.rawValue], cost > 0 else { return nil }
            return "\(mode.title) \(Int((cost / total * 100).rounded()))%"
        }
        return parts.isEmpty ? nil : "This week by mode: " + parts.joined(separator: " · ")
    }
}

extension AppModel {
    // MARK: Reads

    public var work: WorkSnapshot { snapshot.work }

    /// Asks waiting for the owner in the selected company.
    public var inboxCount: Int { work.inbox.count }

    /// The backlog's raw rows (Plan G6: internal; `backlogRows` is what is drawn).
    var backlogItemRows: [ItemRow] {
        ItemRows.backlog(items: work.items, handles: handles, runs: work.latestRuns, sprints: work.openSprints,
                         includeDone: showDoneItems)
    }

    /// Plan G6 (D1): the backlog as drawn, through the selected company's gate; memoized per row under the gate's token (G6–G9
    /// fix round 1), so a quiet poll re-gates nothing, one changed row re-gates that row, and a value change redraws every row.
    public var backlogRows: [ShownItemRow] {
        let gate = displayGate(for: selectedCompanyId)
        return ShownRows.backlog(backlogItemRows, gate: gate, memo: backlogMemo)
    }

    /// The board's raw columns (Plan G6: internal).
    var boardItemColumns: [BoardColumn] {
        BoardColumns.make(items: work.items, handles: handles, runs: work.latestRuns, sprints: work.openSprints, sprintId: boardSprintId)
    }

    /// Plan G6 (D1): the board as drawn.
    public var boardColumns: [ShownBoardColumn] {
        let gate = displayGate(for: selectedCompanyId)
        let cache = LineCache(gate: gate)
        return boardItemColumns.map { ShownRows.column($0, gate: gate, lines: cache) }
    }

    /// Plan G6: an item's read view as drawn (the backlog inspector), through its company's gate at render.
    public func itemCard(_ item: WorkItem, detail: ItemDetail?, merge: ItemMergeDetail?, pr: ItemPRSource? = nil) -> ShownItemCard {
        ShownRows.itemCard(item: item, row: ItemRows.row(item, handles: handles, run: work.latestRuns[item.id]), detail: detail,
                           merge: merge, pr: pr, gate: displayGate(for: item.companyId), timeZone: ownerTimeZone)
    }

    /// Plan G6: the assignee and reviewer pickers' choices (live agents, sorted), each `@handle` a gated line.
    public var handleChoices: [ShownHandleChoice] {
        let gate = displayGate(for: selectedCompanyId)
        return snapshot.agents.filter { $0.state != .killed }.map(\.name).sorted().map { ShownHandleChoice(handle: $0, shown: gate.line("@" + $0)) }
    }

    /// Plan G6: the open sprints of the board's picker, each name a gated line (the id is the selection value).
    public var sprintChoices: [(id: String, name: Shown)] {
        let gate = displayGate(for: selectedCompanyId)
        return work.openSprints.map { ($0.id, gate.line($0.name)) }
    }

    public var inboxRows: [InboxRow] { InboxRows.make(work, handles: handles) }

    /// One line per open sprint (pending approval, active or in review).
    var sprintLines: [String] { work.openSprints.map { SprintText.line($0, items: work.items) } }

    var sprintLine: String? { sprintLines.first }

    /// "7D on pace" / "7D ahead by 12%".
    var paceLine: String? { UsageText.pace(work.pace) }

    /// Why nothing is running; nil while anything runs.
    var stallLine: String? { work.stall.running == 0 ? work.stall.reasons.first : nil }

    var holdBanner: String? { work.hold.map(HoldText.banner) }

    /// The owner's emergency stop (Task 7c): whether it holds, and the `danger` banner while it does.
    public var isStopped: Bool { snapshot.stop != nil }
    var stopBanner: String? { snapshot.stop.map { $0.unfinishedRestore?.sentence ?? EmergencyStop.bannerText } }

    public var canRetryEngine: Bool { work.hold.map(HoldText.canRetry) ?? false }

    public var autonomy: AutonomyPreset { selectedCompany?.company.autonomy ?? .important }

    public var pack: IndustryPack? { selectedCompany.flatMap { store.catalog.pack($0.company.packId) } }

    /// The plan-tier confirmation alert, when the CLI reports another plan than the configured one.
    var planMismatchAlert: String? { work.planMismatch }

    var modeBreakdownLine: String? { ModeBreakdown.line(work.costByMode) }

    /// The Budget view's Advanced row: the company's Ultra allowance and how much of it this week used (Task 14u).
    var ultraAllowanceLine: String? { work.ultraAllowance }

    public func item(key: String) -> WorkItem? {
        let k = key.uppercased()
        return work.items.first { $0.key == k }
    }

    /// Final fix wave (should-fix 9): the item a board drag names by its engine id (the drag carries no company text).
    public func item(dragId: String) -> WorkItem? { work.items.first { $0.id == dragId } }

    public var selectedItem: WorkItem? { selectedItemKey.flatMap(item(key:)) }

    /// The org the new-company form would create, with the seat budget of the owner's plan tier.
    public func orgPreview(_ form: CompanyForm) -> OrgPreview? {
        form.preview(catalog: store.catalog, seatBudget: store.seatBudget())
    }

    // MARK: Items

    @discardableResult
    public func createItem(_ form: ItemForm) async -> WorkItem? {
        if let message = form.validate(knownHandles: Set(snapshot.agents.map(\.name))) { errorMessage = message; return nil }
        guard let companyId = selectedCompanyId else { errorMessage = "Select a company first"; return nil }
        let item = await ownerWrite("create the item") { store in
            var draft = WorkItemDraft(type: WorkItemType(form.type.trimmingCharacters(in: .whitespaces)), title: form.trimmedTitle,
                                      description: form.description, acceptanceCriteria: form.acceptanceCriteria,
                                      checkSpec: form.checkSpec, priority: form.priority, tier: form.tier,
                                      status: form.startReady ? .ready : .backlog, intensity: form.intensity,
                                      touchPaths: form.touchPathList)
            draft.ownerId = try Self.agentId(store, companyId, form.assignee)
            draft.reviewerId = try Self.agentId(store, companyId, form.reviewer)
            if let key = Self.key(form.parentKey) {
                guard let parent = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no item \(key)") }
                draft.parentId = parent.id
            }
            return try store.createWorkItem(companyId: companyId, by: .owner, draft: draft)
        }
        if let item { selectedItemKey = item.key }
        return item
    }

    @discardableResult
    public func updateItem(key: String, _ form: ItemForm) async -> WorkItem? {
        if let message = form.validate(knownHandles: Set(snapshot.agents.map(\.name))) { errorMessage = message; return nil }
        guard let companyId = selectedCompanyId else { errorMessage = "Select a company first"; return nil }
        // G10–G12a fix round 1 (MUST 2): the gate as of this write, not as of when the form opened.
        let gate = await freshDisplayGate(for: companyId)
        return await ownerWrite("save the item") { store in
            guard let current = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no item \(key)") }
            // Plan G10 (spec §6.7): a locked field (it held a value the redactor couldn't take out) is never written back;
            // a field that would be written with a `[redacted …]` placeholder left in it is refused, here in the model.
            // Fix round 1 (MUST 2): a changed field that holds a stored value now (or with the values unread) is refused.
            let stored = ItemForm(item: current, handles: [:])
            var form = form
            for field in form.lockedFields { form[field] = stored[field] }
            let changed = ItemForm.Field.allCases.filter { form[$0] != stored[$0] }
            let left = changed.flatMap { RedactedDraft.remaining(in: form[$0]) }
            if !left.isEmpty { throw WorkError.invalid(RedactedDraft.refusal(left)) }
            let holding = changed.filter { gate.holds(form[$0]) }
            if !holding.isEmpty { throw WorkError.invalid(ItemForm.holdsValueRefusal(holding)) }
            // Only what changed goes in, so an untouched check keeps its revision.
            var patch = WorkItemPatch()
            if form.type != current.type.rawValue { patch.type = WorkItemType(form.type) }
            if form.trimmedTitle != current.title { patch.title = form.trimmedTitle }
            if form.description != current.description { patch.description = form.description }
            if form.acceptanceCriteria != current.acceptanceCriteria { patch.acceptanceCriteria = form.acceptanceCriteria }
            let newCheck = form.checkSpec
            if newCheck?.command != current.checkSpec?.command || newCheck?.timeoutSeconds != current.checkSpec?.timeoutSeconds {
                patch.checkSpec = .some(newCheck.map { spec in
                    var s = current.checkSpec ?? spec
                    s.command = spec.command; s.timeoutSeconds = spec.timeoutSeconds
                    return s
                })
            }
            if form.priority != current.priority { patch.priority = form.priority }
            if form.tier != current.tier { patch.tier = form.tier }
            if form.intensity != current.intensity { patch.intensity = form.intensity }
            if form.touchPathList != current.touchPaths { patch.touchPaths = form.touchPathList }
            let owner = try Self.agentId(store, companyId, form.assignee)
            if owner != current.ownerId { patch.ownerId = .some(owner) }
            let reviewer = try Self.agentId(store, companyId, form.reviewer)
            if reviewer != current.reviewerId { patch.reviewerId = .some(reviewer) }
            return try store.updateWorkItem(id: current.id, by: .owner, patch: patch)
        }
    }

    /// The owner can move an item between Backlog, Ready and Blocked; In review and Done are written only by the engine.
    @discardableResult
    public func moveItem(key: String, to status: WorkItemStatus, reason: String = "blocked by the owner") async -> WorkItem? {
        guard let companyId = selectedCompanyId else { return nil }
        return await ownerWrite("move the item") { store in
            guard let item = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no item \(key)") }
            return try store.updateWorkItem(id: item.id, by: .owner,
                                            patch: WorkItemPatch(status: status, blockedReason: status == .blocked ? reason : nil))
        }
    }

    @discardableResult
    public func setPriority(key: String, _ priority: Int) async -> WorkItem? {
        guard let companyId = selectedCompanyId else { return nil }
        return await ownerWrite("set the priority") { store in
            guard let item = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no item \(key)") }
            return try store.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(priority: priority))
        }
    }

    @discardableResult
    public func setIntensity(key: String, _ intensity: WorkIntensity) async -> WorkItem? {
        guard let companyId = selectedCompanyId else { return nil }
        return await ownerWrite("set the intensity") { store in
            guard let item = try store.workItem(companyId: companyId, key: key) else { throw WorkError.notFound("no item \(key)") }
            return try store.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(intensity: intensity))
        }
    }

    // MARK: Inbox (owner decisions: only these Store paths)

    @discardableResult
    public func decide(askId: String, approve: Bool, note: String = "", acknowledgeChange: Bool = false) async -> Ask? {
        decideObserver?(askId, approve, note, acknowledgeChange, owner)
        return await ownerAct(approve ? "approve" : "reject") { store, owner in
            try store.ownerDecide(askId: askId, approve: approve, note: note, acknowledgeChange: acknowledgeChange, owner: owner)
        }
    }

    @discardableResult
    public func answer(askId: String, text: String) async -> Ask? {
        await ownerAct("send the answer") { store, owner in try store.ownerAnswer(askId: askId, text: text, owner: owner) }
    }

    /// Acknowledges an FYI or an engine alert.
    @discardableResult
    public func acknowledge(askId: String) async -> Ask? {
        await ownerAct("acknowledge") { store, owner in try store.acknowledge(askId: askId, owner: owner) }
    }

    /// The restore alert's action (Plan C P2, Ruling 26): the owner vouches for the commits a restore over an unreadable
    /// database could not place in the alert's company (`Store.vouchRestoredCommits`, the same path as
    /// `brahma vouch restore`). Any other ask, or one no longer pending, is refused. Final wave B1, Ruling 28: only the epochs
    /// the row showed (`InboxRow.restoreEpochIds`) are cleared, and only those still open.
    public func vouchRestoredCommits(askId: String, epochIds: [String]) async {
        _ = await ownerAct("vouch for the restored commits") { store, owner in
            guard let ask = try store.ask(id: askId), ask.kind == .engineAlert, ask.subjectId == Store.restoreAlertSubject,
                  ask.status == .pendingOwner else {
                throw WorkError.invalid("only a pending restore alert can vouch for restored commits")
            }
            try store.vouchRestoredCommits(companyId: ask.companyId, epochIds: epochIds, now: Date(), owner: owner)
        }
    }

    /// The action of the alert about a file the secret gate refused for its structure (C2b fix round 5, Ruling 38): the
    /// owner vouches for exactly the bytes it refused (`Store.vouchFile(alertAskId:)`, the same path as `brahma vouch file`;
    /// the alert is closed). Any other ask is refused. C2b-carry (b): a file whose name collides with another refused file's
    /// (the row's `fileVouchSides`, shown side by side) vouches only with `acknowledgeAmbiguity`, the owner's explicit
    /// confirmation; without it the vouch is refused and nothing is vouched.
    public func vouchFile(askId: String, acknowledgeAmbiguity: Bool = false) async {
        _ = await ownerAct("vouch for the file") { store, owner in
            try store.vouchFile(alertAskId: askId, acknowledgeAmbiguity: acknowledgeAmbiguity, now: Date(), owner: owner)
        }
    }

    @discardableResult
    public func rescind(askId: String, note: String = "") async -> Ask? {
        await ownerAct("take it back") { store, owner in try store.ownerRescind(askId: askId, note: note, owner: owner) }
    }

    /// Sends a decision back with a new direction.
    @discardableResult
    public func replan(askId: String, text: String) async -> Ask? {
        await ownerAct("send it back") { store, owner in try store.ownerReplan(askId: askId, text: text, owner: owner) }
    }

    // MARK: Company

    public func setAutonomy(_ preset: AutonomyPreset) async {
        guard let companyId = selectedCompanyId else { return }
        // Only the autonomy column is written, so a setting changed elsewhere since the last snapshot is not overwritten.
        await ownerAct("change autonomy") { store, owner in try store.setAutonomy(companyId: companyId, preset, owner: owner) }
    }

    public func setManager(agentId: String, managerId: String?) async {
        await ownerWrite("change the reporting line") { store in try store.setManager(agentId: agentId, managerId: managerId) }
    }

    /// Runs the doctor again in the engine service (`Recheck`, Plan R Task 19); a pass ends an account or CLI hold. A failure
    /// leaves the hold and says why.
    public func retryEngine() async {
        guard let engine else { errorMessage = "Brahma isn't connected to its engine. See Settings › Engine."; return }
        let line: DoctorLine
        switch await engine.recheck() {
        case .finished(let finished): line = finished
        case .requested:
            // Review B5: not the same as a check that did not finish.
            errorMessage = "Brahma's engine isn't running, so it was asked to start again from its check. Its state is in Settings › Engine."
            return
        case .unfinished:
            errorMessage = "Brahma's engine did not finish its check in time. See Settings › Engine."
            return
        case .notSent:
            errorMessage = "Brahma's engine did not take the check. See Settings › Engine."
            return
        }
        guard line.failed == 0 else {
            errorMessage = "Claude Code check failed (\(line.failed) failed). Run brahma doctor in Terminal for details."
            return
        }
        let now = clock()
        await ownerWrite("resume the engine") { store in try store.clearHoldAfterDoctor(now: now) }
    }

    /// The engine's own Retry or Recheck (a failed or crash-looping service starts again from its doctor; a running one runs
    /// it again).
    public func recheckEngine() async {
        guard let engine else { return }
        _ = await engine.recheck()
    }

    /// STOP EVERYTHING (after the owner confirmed `EmergencyStop.confirmText`): the stop is recorded, then every process group
    /// the engine recorded is signalled from here as well (`EmergencyStop.signalEngineGroups`, the one stop every path shares:
    /// turns in progress and turns still winding down, checks, merges, previews), so an engine that is wedged (or runs in a
    /// terminal) cannot keep agents running. The engine cancels its turns and checks at its next tick.
    /// What the stop could not read (the child-group records, the preview states, the process table) is shown in
    /// `errorMessage` (S4 fix round 1): the processes it names could not be vouched for; everything else was signalled.
    public func stopEverything() async {
        let paths = self.paths
        let signalled = await ownerWrite("stop everything") { store in
            try store.emergencyStop(note: nil, by: "app", now: Date())
            return EmergencyStop.signalEngineGroups(store: store, paths: paths)
        }
        // Ruling 18: the service notices the stop at once rather than at its next tick. Send-only and bounded: a wedged
        // service never holds this up (the row and the signals above already stopped everything).
        engine?.nudge()
        if let problems = signalled?.problems, !problems.isEmpty {
            errorMessage = "Everything is stopped, but Brahma could not check everything it would have stopped: "
                + problems.joined(separator: "; ")
        }
    }

    public func resumeAfterStop() async {
        await ownerWrite("resume") { store in try store.resumeAfterStop(now: Date()) }
    }

    // MARK: Internals

    /// `ownerWrite` for an owner-only Store call (controller Rulings C6-3/C6-4): the body gets this process's owner principal;
    /// without one (a turn's process) it refuses with the generic text before any Store call.
    @discardableResult
    func ownerAct<T: Sendable>(_ what: String, _ body: @escaping @Sendable (Store, OwnerPrincipal) throws -> T) async -> T? {
        let owner = self.owner
        return await ownerWrite(what) { store in try body(store, try store.requireOwner(owner)) }
    }

    /// Runs one owner write off the main actor, then refreshes. A refused write puts its reason in `errorMessage`.
    @discardableResult
    func ownerWrite<T: Sendable>(_ what: String, _ body: @escaping @Sendable (Store) throws -> T) async -> T? {
        let store = self.store
        do {
            let value = try await Task.detached { try body(store) }.value
            await tick(forceSnapshot: true)
            return value
        } catch let e as WorkError {
            errorMessage = e.message
        } catch let e as ResourceError {
            errorMessage = e.message
        } catch let e as OrgError {
            errorMessage = OrgErrorText.message(e)
        } catch {
            errorMessage = "Couldn't \(what): \(error)"
        }
        return nil
    }

    nonisolated private static func key(_ raw: String) -> String? {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return k.isEmpty ? nil : k
    }

    nonisolated private static func agentId(_ store: Store, _ companyId: String, _ raw: String) throws -> String? {
        guard let handle = ItemForm.handle(raw) else { return nil }
        guard let agent = try store.agent(companyId: companyId, name: handle) else { throw WorkError.notFound("no agent @\(handle)") }
        return agent.id
    }
}
