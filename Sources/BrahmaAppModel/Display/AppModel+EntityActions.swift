import Foundation
import BrahmaCore

/// Plan G12b (ruling G-R11): the actions a view takes on a row it holds by `EntityID` (a company, an ask). The raw id stays in
/// the model; each forwards to the model's own action by the raw id.
extension AppModel {
    public func selectCompany(_ id: EntityID) async { await selectCompany(id.raw) }
    public func setCompanyRunning(_ running: Bool, companyId: EntityID) async { await setCompanyRunning(running, companyId: companyId.raw) }
    public func provideSecret(askId: EntityID, form: SecretsForm) async -> String? { await provideSecret(askId: askId.raw, form: form) }
    public func decide(askId: EntityID, approve: Bool, note: String = "", acknowledgeChange: Bool = false) async -> Ask? {
        await decide(askId: askId.raw, approve: approve, note: note, acknowledgeChange: acknowledgeChange)
    }
    public func answer(askId: EntityID, text: String) async -> Ask? { await answer(askId: askId.raw, text: text) }
    public func vouchFile(askId: EntityID, acknowledgeAmbiguity: Bool = false) async {
        await vouchFile(askId: askId.raw, acknowledgeAmbiguity: acknowledgeAmbiguity)
    }
    public func fileRequestCard(askId: EntityID) async -> FileRequestCard? { await fileRequestCard(askId: askId.raw) }
    public func declineFileRequest(askId: EntityID, note: String) async -> Bool { await declineFileRequest(askId: askId.raw, note: note) }
    public func rescind(askId: EntityID, note: String = "") async -> Ask? { await rescind(askId: askId.raw, note: note) }
    public func replan(askId: EntityID, text: String) async -> Ask? { await replan(askId: askId.raw, text: text) }
    public func rejectDeploy(askId: EntityID, note: String) async { await rejectDeploy(askId: askId.raw, note: note) }
    public func selectPreviewTab(_ id: EntityID) { selectPreviewTab(id.raw) }
    /// Vouches for the restored commits a row's ask lists (the epoch ids stay in the model).
    public func vouchRestoredCommits(_ row: InboxRow) async { await vouchRestoredCommits(askId: row.idText, epochIds: row.restoreEpochIds) }
    public func approveDeploy(askId: EntityID) async { await approveDeploy(askId: askId.raw) }
    public func completeHumanTask(askId: EntityID, form: HumanTaskForm) async { await completeHumanTask(askId: askId.raw, form: form) }
    /// The notice a read-only card shows in place of its actions, with the ask's ref (gated whole when drawn).
    public func hiddenDetailsNotice(ref: CompanyText, kind: AskKind, isFileRequest: Bool = false) -> CompanyText {
        CompanyText(hiddenDetailsNotice(ref: ref.raw, kind: kind, isFileRequest: isFileRequest))
    }
    public func acknowledge(askId: EntityID) async -> Ask? { await acknowledge(askId: askId.raw) }
    public func declineHumanTask(askId: EntityID, note: String) async { await declineHumanTask(askId: askId.raw, note: note) }
}

extension AccessModel {
    public func deny(askId: EntityID, reason: String) async -> Bool { await deny(askId: askId.raw, reason: reason) }
    public func approve(askId: EntityID, scope: GrantScope, duration: GrantDuration, note: String = "") async -> Grant? {
        await approve(askId: askId.raw, scope: scope, duration: duration, note: note)
    }
    public func shownCardError(_ askId: EntityID, gate: DisplayGate) -> Shown? { shownCardError(askId.raw, gate: gate) }
}

extension AccessCard {
    /// Where "Open in Inbox" goes for this card's ask.
    public var openTarget: SelectTarget { .ask(id: idText) }
}

extension InboxRow {
    /// Whether this row is the ask with `askId` (a lookup by an engine id the view already holds; nothing is drawn).
    public func isAsk(_ askId: String) -> Bool { idText == askId }
    /// The drop context of this row's ask (a file request answered by a drop).
    public var dropContext: DropContext { .inbox(askId: idText) }
    /// Where "Open in Inbox" goes for this row's ask.
    public var openTarget: SelectTarget { .ask(id: idText) }
}

extension FileVouchSide {
    /// The file's id line (`id <canonical hash>`) as drawn.
    public func shownIdLine(_ gate: DisplayGate) -> Shown { gate.line("id " + idText) }
}

extension PreviewTab {
    /// Whether `selection` (`PreviewTabs.resolve`) names this tab.
    public func isSelected(_ selection: String?) -> Bool { idText == selection }
}
