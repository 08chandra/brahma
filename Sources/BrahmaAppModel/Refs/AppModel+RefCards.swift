import Foundation
import BrahmaCore

/// Final wave B6, item 18 (C7a completeness): the private cards an item, ask, release or run ref opens to — the 3a item sheet's
/// read view, the Inbox card, L's release inspector, `TerminalPreviewView` — fed with GATED copies of the rows those views draw
/// (every agent-written field built as its final display string, then gated against the stored values of the injected vault;
/// Rulings 53–56). Each loader reads the stored values per call and returns nil when it can't (fail closed: the view shows no
/// agent text), or when there is no owner principal.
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
}

extension AppModel {
    /// The stored values for a card, or nil (no principal, or the vault can't be read).
    private func cardGate() async -> GlobalSearch.TextGate? {
        guard let companyId = selectedCompanyId, owner != nil else { return nil }
        let store = self.store, vault = self.secretVault
        let task = Task.detached { () throws -> [(name: String, value: String)] in try store.knownSecretValues(companyId: companyId, vault: vault) }
        guard let known = try? await task.value else { return nil }
        return GlobalSearch.TextGate(knownValues: known)
    }

    /// The 3a item sheet's read view of item `itemId` (`ItemReadView`), gated.
    public func refItemCard(itemId: String) async -> RefItemCard? {
        guard let item = work.items.first(where: { $0.id == itemId }), let gate = await cardGate() else { return nil }
        let row = ItemRows.row(item, handles: handles, run: work.latestRuns[item.id])
        let detail = await itemDetail(key: item.key)
        let merge = await itemMergeDetail(itemKey: item.key)
        return Self.gatedItemCard(item: item, row: row, detail: detail, merge: merge, gate: gate)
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
    /// stakes, proposal and the decided/internal lines. The proposal's document is left to the Inbox (nil here: it is read
    /// there, not in a ref body).
    public func refAskRow(askId: String) async -> InboxRow? {
        guard let row = inboxRows.first(where: { $0.id == askId }), let gate = await cardGate() else { return nil }
        return Self.gatedInboxRow(row, gate: gate)
    }

    nonisolated static func gatedInboxRow(_ row: InboxRow, gate: GlobalSearch.TextGate) -> InboxRow {
        func one(_ s: String) -> String { s.isEmpty ? s : (gate.final(s, max: 400) ?? RefBodies.withheldLine) }
        func block(_ s: String) -> String { gate.holdsSecret(s) ? RefBodies.withheldText : s }
        var r = row
        r.title = gate.final(row.title, max: SafeTitle.max) ?? RefBodies.withheldLine
        r.kindTitle = one(row.kindTitle); r.categoryLabel = one(row.categoryLabel); r.requester = one(row.requester)
        r.summary = block(row.summary); r.question = row.question.map(block); r.details = row.details.map(block)
        r.internalLine = one(row.internalLine); r.decidedLine = one(row.decidedLine)
        r.recommendation = row.recommendation.map(block); r.stakes = row.stakes.map(block); r.proposal = row.proposal.map(block)
        r.options = row.options.map { o in
            AskOption(label: one(o.label), pros: block(o.pros), cons: block(o.cons), effort: one(o.effort), risk: one(o.risk))
        }
        r.fileVouchSides = row.fileVouchSides.map { side in var side = side; side.shown = one(side.shown); return side }
        r.documentPath = nil
        r.documentChanged = false
        return r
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
        r.openURL = nil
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
