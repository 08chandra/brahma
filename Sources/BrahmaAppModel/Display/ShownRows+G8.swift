import Foundation
import BrahmaCore

// Plan G8 (D1): the memory browser, the resources library, the pending drops and the Handbook draw only these: every field
// company text gated through the observed gate, engine words as engine text; action values (refs, ids, keys) never drawn.

/// A library row as drawn.
public struct ShownResourceRow: Equatable, Identifiable, Sendable {
    public var id: String
    /// The resource's ref (an action value: vouch, scope, purge), never drawn.
    public var actionRef: String
    public var ref: Shown
    /// `ref` with ` · in <parent>` (the inspector's Ref row).
    public var refLine: Shown
    public var name: Shown
    public var kindLabel: Shown
    public var sizeText: Shown
    public var scopeLabel: Shown
    public var readersText: Shown
    public var sha12: Shown
    public var mirrorPath: Shown
    public var addedText: Shown
    /// The trust chip's tooltip (its reason is the engine's or an outside source's words).
    public var trustTooltip: Shown
    public var isExternal: Bool
    /// `I vouch for this file` or `Mark untrusted` (engine text).
    public var trustAction: Shown
    public var scan: Scan
    public var purgeNote: Shown?
    /// The purge dialog's title (an engine line when the ref holds a value).
    public var purgeConfirm: Shown
    public var isPurged: Bool
    public var isChild: Bool
    public var canVouch: Bool
    public var canChangeScope: Bool
    public var canPurge: Bool

    public enum Scan: Equatable, Sendable { case none, redacted, flagged }
}

/// A pending drop's chip as drawn.
public struct ShownPendingDrop: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kindLabel: Shown
    public var name: Shown
    public var sizeText: Shown?
    public var skippedNote: Shown?
    /// The skipped paths, one per line (the tooltip).
    public var skippedHelp: Shown
    public var removeLabel: Shown
    public var trustTooltip: Shown
    public var isExternal: Bool
}

extension TrustChip {
    /// Plan G8: the chip's tooltip (`text`, then the reason in parentheses for an external one), gated: the reason can be an
    /// outside source's words.
    func shownTooltip(gate: DisplayGate) -> Shown {
        if case .external(let reason) = self { return gate.line(text + " (" + reason + ")", max: 400) }
        return .engine("FROM YOU")
    }

    /// The chip's button (engine text).
    public var shownAction: Shown { isExternal ? .engine("I vouch for this file") : .engine("Mark untrusted") }

    /// The chip's label and the words after it (engine text: `TrustChip.externalText`, `fromYouText`).
    public var shownLabel: Shown { isExternal ? .engine("EXTERNAL") : .engine("FROM YOU") }
    public var shownDetail: Shown? {
        isExternal ? .engine("agents read it as untrusted data; a session that opens it loses merge/approve tools until it starts fresh") : nil
    }
}

extension ResourceRow {
    /// Plan G8: the row as drawn through `gate`.
    public func shown(gate: DisplayGate) -> ShownResourceRow {
        let scan: ShownResourceRow.Scan = scanChip == "REDACTED" ? .redacted : scanChip == "FLAGGED" ? .flagged : .none
        return ShownResourceRow(
            id: idText, actionRef: ref, ref: gate.line(ref), refLine: gate.line(ref + (parentRef.map { " · in " + $0 } ?? "")),
            name: gate.line(name, max: 400), kindLabel: gate.line(kindLabel), sizeText: gate.line(sizeText),
            scopeLabel: gate.line(scopeLabel), readersText: gate.line(readersText, max: 400), sha12: gate.line(sha12),
            mirrorPath: mirrorPath.map { gate.line($0, max: 400) } ?? .engine("—"), addedText: gate.line(addedText),
            trustTooltip: isPurged ? .engine("PURGED") : trustChip.shownTooltip(gate: gate), isExternal: trustChip.isExternal,
            trustAction: trustChip.shownAction, scan: scan,
            purgeNote: ResourcesPresentation.purgeNote(self).map { gate.line($0, max: 400) },
            purgeConfirm: gate.holds(ref) ? .engine("Purge this resource? This deletes the file and its search text. Backups made since it was added still contain it, and transcripts made since then may.")
                                          : gate.line(ResourcesPresentation.purgeConfirmText(ref), max: 400),
            isPurged: isPurged, isChild: isChild, canVouch: canVouch, canChangeScope: canChangeScope, canPurge: canPurge)
    }
}

extension PendingDrop {
    /// Plan G8: the chip as drawn through `gate` (names, link hosts and skipped paths are text an outside source chose).
    public func shown(gate: DisplayGate) -> ShownPendingDrop {
        ShownPendingDrop(id: id, kindLabel: gate.line(kindLabel), name: gate.line(name, max: 400),
                         sizeText: sizeText.isEmpty ? nil : gate.line(sizeText), skippedNote: skippedNote.map { gate.line($0) },
                         skippedHelp: gate.show(plan.skipped.joined(separator: "\n")),
                         removeLabel: gate.holds(name) ? .engine("Remove this drop") : gate.line("Remove " + name, max: 400),
                         trustTooltip: chip.shownTooltip(gate: gate), isExternal: chip.isExternal)
    }
}

extension AppModel {
    /// Plan G8: the library as drawn through the observed gate.
    public var shownResourceRows: [ShownResourceRow] {
        let gate = displayGate(for: selectedCompanyId)
        return resourceRows.map { $0.shown(gate: gate) }
    }
}

extension ResourceDropModel {
    /// Plan G8: the company's observed gate (`.unread` without an app or a company: everything withheld).
    public var displayGate: DisplayGate { app?.displayGate(for: companyId) ?? .unread }
    /// The pending drops as drawn.
    public var shownPending: [ShownPendingDrop] {
        let gate = displayGate
        return pending.map { $0.shown(gate: gate) }
    }
    /// A team or item key in the scope menu, gated.
    public func shownChoice(_ s: String) -> Shown { displayGate.line(s) }
    /// The scope chip (`SCOPE · TEAM <t>` …), uppercased after the gate saw it as written.
    public var shownScopeLabel: Shown {
        guard !scopeLabel.isEmpty else { return .engine("SCOPE · …") }
        let gate = displayGate
        return gate.holds(scopeLabel) ? .withheldLine : gate.line(scopeLabel.uppercased())
    }
    /// The trust chip's tooltip of a drop (for a library row it is `ShownResourceRow.trustTooltip`).
    public func shownTooltip(_ chip: TrustChip) -> Shown { chip.shownTooltip(gate: displayGate) }
}

extension SecretSheetState {
    /// Plan G8: the sheet's title (the finding's label and line) and its error, as drawn through `gate`.
    public func shownTitle(gate: DisplayGate) -> Shown { gate.line(title, max: 400) }
    public func shownError(gate: DisplayGate) -> Shown? { error.map { gate.line($0, max: 400) } }
}

extension MemoryBrowserModel {
    /// Plan G8: the delete alert's confirmation for the row with `id` (its ref, an action value, is never drawn).
    public func confirmAndDelete(id: EntityID) async {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        confirmDelete = row.ref
        _ = await delete(row)
    }
}
