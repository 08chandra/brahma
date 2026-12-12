import Foundation
import BrahmaCore

/// Final wave B6, item 18 (C7a completeness): the private cards an item, ask, release or run ref opens to — the 3a item sheet's
/// read view, the Inbox card, L's release inspector, `TerminalPreviewView` — fed with GATED copies of the rows those views draw
/// (every agent-written field built as its final display string, then gated against the stored values of the injected vault;
/// Rulings 53–56). Each loader reads the stored values per call and returns nil when it can't (fail closed: the view shows no
/// agent text), or when there is no owner principal.
/// B6 fix round 1 (I-1) and Ruling FW-B6-3: an ask's Inbox card, in the Inbox and in a ref body, every part gated — the row, and the live card its kind has (deploy, human
/// task, access), nil when it has none.
public struct RefAskCard: Equatable, Sendable {
    public var row: InboxRow
    public var deploy: DeployCard?
    public var task: HumanTaskCard?
    public var access: AccessCard?
    /// Controller Ruling FW-B6-2: false when a field the owner decides on was withheld in the gated copy (a deploy's commands,
    /// an access ask's value or role, a human task's post text or a field prefix), or (FW-B6-3b) any field of the gated row
    /// (title, summary, details, options, proposal, …): the ref body then draws the card READ-ONLY
    /// (no Approve, Done, Reject or Decline) with a notice to decide it with the CLI, so nothing is approved unseen. Ruling
    /// FW-B6-3: the Inbox draws the same copy, so it is read-only there too.
    public var actionable: Bool
}

/// Re-review 2, I-A: an ask's proposal document as a card shows it (`AppModel.gatedDocument`).
public struct GatedDocument: Sendable {
    /// The rendered document (or why it can't be shown); nil without one, or when withheld.
    public var result: Result<AttributedString, SafeMarkdownError>?
    /// It holds a stored value (or the values can't be read): not shown, and the card is read-only.
    public var withheld: Bool
}

public struct RefItemCard: Equatable, Sendable {
    /// The backlog row (title, blocked reason, review flags, people, team and sprint gated).
    public var row: ItemRow
    /// The item's status (the chip).
    public var status: WorkItemStatus
    /// `$ <command>` of its check, gated; nil without one.
    public var checkCommand: String?
    /// Events, dependencies and the check tail, gated (nil when the detail could not be read).
    public var detail: ItemDetail?
    /// The MERGE section's lines, gated.
    public var merge: ItemMergeLines
    /// Plan X8 Task 10: the PR and ORIGIN lines, gated (nil when the landing could not be read).
    public var pr: ItemPRLines? = nil
}

extension AppModel {
    /// The stored values for a card, or nil (no principal, or the vault can't be read).
    func cardGate() async -> GlobalSearch.TextGate? {
        guard let companyId = selectedCompanyId, owner != nil else { return nil }
        let store = self.store, vault = self.secretVault
        let task = Task.detached { () throws -> [(name: String, value: String)] in try store.knownSecretValues(companyId: companyId, vault: vault) }
        guard let known = try? await task.value else { return nil }
        return GlobalSearch.TextGate(knownValues: known)
    }

    /// Task 10 fix round 1 (X8-51): the item inspector's header title, through the stored-value gate — an imported title is
    /// outside content. Withheld when it holds a stored value or the values can't be read (no principal, the vault unreadable);
    /// nil without the item.
    public func gatedItemTitle(itemKey: String) async -> String? {
        guard let item = item(key: itemKey) else { return nil }
        guard let gate = await cardGate() else { return RefBodies.withheldLine }
        return gate.final(item.title, max: SafeTitle.max) ?? RefBodies.withheldLine
    }

    /// Task 10 fix round 2 (Ruling 5): the backlog rows' titles through the same gate as the inspector header (the EXTERNAL
    /// chip alone is not enough): each row's key to its title as drawn — withheld when it holds a stored value, every one
    /// withheld when the values can't be read. One read of the values for all rows.
    public func gatedRowTitles(_ rows: [ItemRow]) async -> [String: String] {
        let gate = await cardGate()
        var out: [String: String] = [:]
        for row in rows { out[row.key] = gate?.final(row.title, max: SafeTitle.max) ?? RefBodies.withheldLine }
        return out
    }

    /// X8 final wave: any list of titles (the board's cards, the merge queue's rows) through the same gate as the backlog's:
    /// each raw title to its text as drawn — withheld when it holds a stored value, every one withheld when the values can't
    /// be read. One read of the values for all.
    public func gatedTitles(_ titles: [String]) async -> [String: String] {
        let gate = await cardGate()
        var out: [String: String] = [:]
        for title in titles { out[title] = gate?.final(title, max: SafeTitle.max) ?? RefBodies.withheldLine }
        return out
    }

    /// The 3a item sheet's read view of item `itemId` (`ItemReadView`), gated.
    public func refItemCard(itemId: String) async -> RefItemCard? {
        guard let item = work.items.first(where: { $0.id == itemId }), let gate = await cardGate() else { return nil }
        let row = ItemRows.row(item, handles: handles, run: work.latestRuns[item.id])
        let detail = await itemDetail(key: item.key)
        let merge = await itemMergeDetail(itemKey: item.key)
        let store = self.store
        let landing = try? await Task.detached { try store.prLanding(itemId: item.id) }.value
        var card = Self.gatedItemCard(item: item, row: row, detail: detail, merge: merge, gate: gate)
        // A landing that can't be read shows the origin alone (its marker included).
        card.pr = ItemPRLines.make(item: item, landing: landing, gate: gate)
        return card
    }

    nonisolated static func gatedItemCard(item: WorkItem, row: ItemRow, detail: ItemDetail?, merge: ItemMergeDetail?,
                                          gate: GlobalSearch.TextGate) -> RefItemCard {
        func one(_ s: String) -> String { gate.final(s, max: 400) ?? RefBodies.withheldLine }
        func block(_ s: String) -> String { gate.holdsSecret(s) ? RefBodies.withheldText : s }
        var r = row
        r.title = gate.final(row.title, max: SafeTitle.max) ?? RefBodies.withheldLine
        r.assignee = row.assignee.map(one); r.reviewer = row.reviewer.map(one)
        r.team = row.team.map(one); r.sprintName = row.sprintName.map(one)
        r.blockedReason = row.blockedReason.map(one)
        r.reviewFlags = row.reviewFlags.map(one)
        var d = detail
        if var dd = d {
            dd.events = dd.events.map { e in var e = e; e.text = one(e.text); e.actor = one(e.actor); return e }
            dd.dependencies = dd.dependencies.map { dep in var dep = dep; dep.title = one(dep.title); return dep }
            dd.checkTail = dd.checkTail.map(block)
            dd.branch = dd.branch.map(one); dd.worktree = dd.worktree.map(one)
            d = dd
        }
        return RefItemCard(row: r, status: item.status, checkCommand: item.checkSpec.map { one("$ " + $0.command) }, detail: d,
                           merge: (merge?.lines ?? ItemMergeLines()).gated(gate))
    }

    /// The Inbox card of ask `askId` (`InboxRowCard`), its row gated: summary, question, details, options, recommendation,
    /// stakes, proposal and the decided/internal lines. The proposal's document is read through the stored values when the
    /// card shows it (`gatedDocument`, re-review 2 I-A). B6 fix round 1 (I-1): a deploy, human-task or grant ask's live card is a gated copy too
    /// (`gatedDeployCard`, `gatedHumanTaskCard`, `gatedAccessCard`), never the Inbox's own card.
    public func refAskRow(askId: String) async -> RefAskCard? {
        guard let row = inboxRows.first(where: { $0.id == askId }), let gate = await cardGate() else { return nil }
        return gatedAskCard(row: row, gate: gate)
    }

    /// Re-review 2, I-A: the proposal document of `row`, read through the owner's stored values. `withheld` when its text holds
    /// one, or when the values can't be read (fail closed): nothing of it is shown and the card is read-only.
    public func gatedDocument(for row: InboxRow) async -> GatedDocument {
        guard let path = row.documentPath else { return GatedDocument(result: nil, withheld: false) }
        guard let gate = await cardGate() else { return GatedDocument(result: nil, withheld: true) }
        switch SafeMarkdown.loadText(documentPath: path, workspace: work.workspace) {
        case .failure(let e): return GatedDocument(result: .failure(e), withheld: false)
        case .success(let text):
            // Ruling FW-B6-6: the raw and the rendered text gated (`SafeMarkdown.renderGated`).
            guard let rendered = SafeMarkdown.renderGated(text, gate: gate) else { return GatedDocument(result: nil, withheld: true) }
            return GatedDocument(result: .success(rendered), withheld: false)
        }
    }

    /// Ruling FW-B6-6: a file preview's Markdown, rendered only when neither its text nor its rendered text holds a stored
    /// value; nil then, or when the values can't be read.
    public func renderGatedMarkdown(_ text: String) async -> AttributedString? {
        guard let gate = await cardGate() else { return nil }
        return SafeMarkdown.renderGated(text, gate: gate)
    }

    /// Ruling FW-B6-5: what a read-only card says in place of its actions: the exact Terminal commands that print ask `ref` in
    /// full (stored secrets redacted, hidden characters marked) and decide it.
    public func hiddenDetailsNotice(ref: String, kind: AskKind, isFileRequest: Bool = false) -> String {
        let slug = selectedCompany?.company.slug ?? "<company>"
        return "Some details are hidden here (they hold one of your stored values), so this can't be decided in the app. Read it "
            + "in full with `\(AskInspection.showCommand(companySlug: slug, ref: ref))`, then decide with `"
            + AskInspection.decideCommand(kind: kind, isFileRequest: isFileRequest, companySlug: slug, ref: ref) + "`."
    }

    /// Ruling FW-B6-3: the stored-value gate the Inbox's own cards are drawn through (read once per Inbox load); nil when the
    /// stored values can't be read or there is no owner principal (the Inbox then draws its live cards with no agent text and
    /// no actions).
    public func inboxCardGate() async -> GlobalSearch.TextGate? { await cardGate() }

    /// Ruling FW-B6-3: the gated card of ask row `row`, the one implementation behind both the Inbox and an ask ref's body:
    /// the row and its deploy, human-task or access card as gated copies, `actionable` false when a field the owner decides
    /// on is withheld.
    public func gatedAskCard(row: InboxRow, gate: GlobalSearch.TextGate) -> RefAskCard {
        Self.gatedAskCard(row: row, deploy: deployCard(for: row.id), task: humanTaskCard(for: row.id), access: accessCard(askId: row.id),
                          gate: gate)
    }

    nonisolated static func gatedAskCard(row: InboxRow, deploy: DeployCard?, task: HumanTaskCard?, access: AccessCard?,
                                         gate: GlobalSearch.TextGate) -> RefAskCard {
        let (shown, rowWithheld) = gatedInboxRowWithholding(row, gate: gate)
        return RefAskCard(row: shown,
                          deploy: deploy.map { gatedDeployCard($0, gate: gate) },
                          task: task.map { gatedHumanTaskCard($0, gate: gate) },
                          access: access.map { gatedAccessCard($0, gate: gate) },
                          actionable: !rowWithheld && !hidesDecisionDetails(deploy: deploy, task: task, access: access, gate: gate))
    }

    /// Ruling FW-B6-2: whether the gated copies of these (ungated) cards withhold a field the owner decides on: a deploy's
    /// commands, an access ask's value (withheld, or cut to fit) or role, a human task's post text or any field prefix. The
    /// same tests `gatedDeployCard` / `gatedAccessCard` / `gatedHumanTaskCard` apply, so a withheld field is never actionable.
    nonisolated static func hidesDecisionDetails(deploy: DeployCard?, task: HumanTaskCard?, access: AccessCard?,
                                                 gate: GlobalSearch.TextGate) -> Bool {
        if let deploy, gate.holdsSecret(deploy.commands) { return true }
        if let access {
            let shown = gate.final(access.value, max: 400)
            if shown == nil || shown != gate.final(access.value, max: .max) { return true }
            if let role = access.role, gate.final(role, max: 400) == nil { return true }
        }
        if let task {
            if let post = task.postText, gate.holdsSecret(post) { return true }
            if task.fields.contains(where: { f in f.prefix.map { !$0.isEmpty && gate.final($0, max: 400) == nil } ?? false }) { return true }
        }
        return false
    }

    /// A deploy card's agent-supplied fields gated: the version, provider, proposer and smoke line as final strings, the
    /// commands (the agent's proposal) as a block, withheld whole when it holds a value. The title is already the owner-shown one.
    nonisolated static func gatedDeployCard(_ card: DeployCard, gate: GlobalSearch.TextGate) -> DeployCard {
        func one(_ s: String) -> String { gate.final(s, max: 400) ?? RefBodies.withheldLine }
        var c = card
        c.title = gate.final(card.title, max: SafeTitle.max) ?? RefBodies.withheldLine
        c.version = one(card.version); c.provider = one(card.provider); c.proposer = one(card.proposer); c.smokeLine = one(card.smokeLine)
        c.commands = gate.holdsSecret(card.commands) ? RefBodies.withheldText : card.commands
        return c
    }

    /// A human task's agent-supplied fields gated: the reason and post text as blocks, each step, link title, field label and
    /// field prefix as a final string. A link's URL is its final string too (https, ASCII, no spaces: shown as stored), and a
    /// URL that holds a value keeps none (nothing shows, nothing to copy). Links are never opened from a card
    /// (`HumanTaskCardView` shows the URL as text with Copy link only). A withheld prefix fails the card's own check (fail
    /// closed: the task is done in the Inbox).
    nonisolated static func gatedHumanTaskCard(_ card: HumanTaskCard, gate: GlobalSearch.TextGate) -> HumanTaskCard {
        func one(_ s: String) -> String { s.isEmpty ? s : (gate.final(s, max: 400) ?? RefBodies.withheldLine) }
        func block(_ s: String) -> String { gate.holdsSecret(s) ? RefBodies.withheldText : s }
        var c = card
        c.title = gate.final(card.title, max: SafeTitle.max) ?? RefBodies.withheldLine
        c.requester = one(card.requester); c.itemKey = card.itemKey.map(one)
        c.reason = block(card.reason); c.postText = card.postText.map(block); c.caption = card.caption.map(one)
        c.steps = card.steps.map(one)
        c.links = card.links.map { HumanTaskLink(title: one($0.title), url: gate.final($0.url, max: .max) ?? "") }
        c.fields = card.fields.map { f in var f = f; f.label = one(f.label); f.prefix = f.prefix.map(one); return f }
        return c
    }

    /// An access ask's agent-supplied fields gated: the requested value and requester as final strings, the reason as a block.
    nonisolated static func gatedAccessCard(_ card: AccessCard, gate: GlobalSearch.TextGate) -> AccessCard {
        var c = card
        c.value = gate.final(card.value, max: 400) ?? RefBodies.withheldLine
        c.requester = gate.final(card.requester, max: 400) ?? RefBodies.withheldLine
        c.reason = gate.holdsSecret(card.reason) ? RefBodies.withheldText : card.reason
        c.role = card.role.flatMap { gate.final($0, max: 400) }
        return c
    }

    nonisolated static func gatedInboxRow(_ row: InboxRow, gate: GlobalSearch.TextGate) -> InboxRow {
        gatedInboxRowWithholding(row, gate: gate).row
    }

    /// The gated row and whether any of its fields was withheld (Ruling FW-B6-3b (b): the card is then read-only). The original
    /// `documentChanged` is kept (FW-B6-3b (c): approving still asks to acknowledge the change), and so is `documentPath`: the
    /// document itself is gated when it is read (`gatedDocument`, re-review 2 I-A).
    nonisolated static func gatedInboxRowWithholding(_ row: InboxRow, gate: GlobalSearch.TextGate) -> (row: InboxRow, withheld: Bool) {
        var withheld = false
        func one(_ s: String) -> String {
            if s.isEmpty { return s }
            if let shown = gate.final(s, max: 400) { return shown }
            withheld = true
            return RefBodies.withheldLine
        }
        func block(_ s: String) -> String {
            guard gate.holdsSecret(s) else { return s }
            withheld = true
            return RefBodies.withheldText
        }
        var r = row
        if let title = gate.final(row.title, max: SafeTitle.max) { r.title = title } else { r.title = RefBodies.withheldLine; withheld = true }
        // Re-review 2, I-B: a title the engine already held back (it holds a value, or the values aren't loaded) is withheld too.
        if row.title == FileRequestCard.withheld || row.title == Store.titleHeldText { withheld = true }
        r.kindTitle = one(row.kindTitle); r.categoryLabel = one(row.categoryLabel); r.requester = one(row.requester)
        r.summary = block(row.summary); r.question = row.question.map(block); r.details = row.details.map(block)
        r.internalLine = one(row.internalLine); r.decidedLine = one(row.decidedLine)
        r.recommendation = row.recommendation.map(block); r.stakes = row.stakes.map(block); r.proposal = row.proposal.map(block)
        r.options = row.options.map { o in
            AskOption(label: one(o.label), pros: block(o.pros), cons: block(o.cons), effort: one(o.effort), risk: one(o.risk))
        }
        r.fileVouchSides = row.fileVouchSides.map { side in var side = side; side.shown = one(side.shown); return side }
        // Re-review 2, I-A: the document path is kept; the document is gated when it is read (`gatedDocument`).
        return (r, withheld)
    }

    /// L's release inspector for release `ref` (`R-<n>`), its row gated (version, URL host, proposer, rollback plan); no Open (a
    /// ref body turns nothing agent-written into a link).
    public func refReleaseRow(ref: String) async -> ReleaseRow? {
        guard let row = releaseRows.first(where: { $0.ref == ref }), let gate = await cardGate() else { return nil }
        return Self.gatedReleaseRow(row, gate: gate)
    }

    nonisolated static func gatedReleaseRow(_ row: ReleaseRow, gate: GlobalSearch.TextGate) -> ReleaseRow {
        func one(_ s: String) -> String { gate.final(s, max: 400) ?? RefBodies.withheldLine }
        var r = row
        r.version = one(row.version); r.url = one(row.url); r.urlHost = one(row.urlHost); r.proposer = one(row.proposer)
        r.smoke = one(row.smoke); r.statusTitle = one(row.statusTitle); r.rollbackTitle = row.rollbackTitle.map(one)
        r.rollbackDisplay = gate.holdsSecret(row.rollbackDisplay) ? RefBodies.withheldText : row.rollbackDisplay
        r.openURL = nil; r.openText = nil
        return r
    }

    /// The Handbook revision picker: revision `number` of page `path` in the OPENED tab, as the current one is shown
    /// (`RefBodies.kbRevision`); nil when it can't be read (no principal, the vault, or a revision the owner may not see).
    public func refKBRevision(path: String, section: String?, number: Int) async -> RefKBRevision? {
        guard let companyId = selectedCompanyId, owner != nil else { return nil }
        let store = self.store, vault = self.secretVault
        return try? await Task.detached {
            let known = try store.knownSecretValues(companyId: companyId, vault: vault)
            return try RefBodies.kbRevision(path: path, section: section, revision: number, store: store, companyId: companyId, knownValues: known)
        }.value
    }
}
