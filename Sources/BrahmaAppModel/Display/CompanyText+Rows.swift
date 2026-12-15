import Foundation
import BrahmaCore

// Plan G12b (ruling G-R11): the rows' company text as views hold it. Each raw field stays internal to the model; a view gets a
// `CompanyText` (drawn only through a gate), an `EntityID` (identity and actions) or a `Bool` the model decides.

extension InboxRow {
    public var gatedRef: CompanyText { CompanyText(ref) }
    public var gatedKindTitle: CompanyText { CompanyText(kindTitle) }
    public var gatedCategoryLabel: CompanyText { CompanyText(categoryLabel) }
    public var gatedRiskLabel: CompanyText { CompanyText(riskLabel) }
    public var gatedTitle: CompanyText { CompanyText(title) }
    public var gatedSummary: CompanyText { CompanyText(summary) }
    public var gatedRequester: CompanyText { CompanyText(requester) }
    public var gatedClientLine: CompanyText? { clientLine.map(CompanyText.init) }
    public var gatedInternalLine: CompanyText { CompanyText(internalLine) }
    public var gatedQuestion: CompanyText? { question.map(CompanyText.init) }
    public var gatedDetails: CompanyText? { details.map(CompanyText.init) }
    public var gatedRecommendation: CompanyText? { recommendation.map(CompanyText.init) }
    public var gatedStakes: CompanyText? { stakes.map(CompanyText.init) }
    public var gatedReversibleLabel: CompanyText? { reversibleLabel.map(CompanyText.init) }
    public var gatedProposal: CompanyText? { proposal.map(CompanyText.init) }
    public var gatedDecidedLine: CompanyText { CompanyText(decidedLine) }
    /// The ask's risk is high (the chip's tone).
    public var isHighRisk: Bool { riskLabel.hasPrefix("High") }
    public var isMediumRisk: Bool { riskLabel.hasPrefix("Medium") }
    /// The proposer said it can't be undone (the reversible line's tone).
    public var isOneWay: Bool { reversibleLabel?.hasPrefix("One way") ?? false }
    /// The approve button's title (engine words).
    public var shownApproveLabel: Shown { mergesIntoMain ? .engine("Merge into main") : .engine("Approve") }
    /// How many restore epochs the row's vouch clears.
    public var restoreCount: Int { restoreEpochIds.count }
    /// What the row's document read depends on (its path and whether it changed), for the view's reload.
    public var documentKey: EntityID { EntityID("\(documentPath ?? "")|\(documentChanged)") }

    /// The secret name a secret request's title names (its first token that is a valid secret name: "secret STRIPE_KEY for
    /// INITE-2" → STRIPE_KEY), the sheet's default; empty when there is none or it holds a stored value (or the values can't be
    /// read).
    public func secretNameHint(_ gate: DisplayGate) -> String {
        let name = title.split(whereSeparator: \.isWhitespace).map(String.init).first { SecretName.isValid($0) } ?? ""
        guard !name.isEmpty, gate.isRead, !gate.holds(name) else { return "" }
        return name
    }
}

extension FileVouchSide {
    public var gatedShown: CompanyText { CompanyText(shown) }
    public var gatedSha256: CompanyText { CompanyText(sha256) }
}

extension DeployCard {
    public var askID: EntityID { EntityID(askId) }
    /// Where "Open in Inbox" goes for this card's ask.
    public var openTarget: SelectTarget { .ask(id: askId) }
    public var gatedRef: CompanyText { CompanyText(ref) }
    public var gatedTitle: CompanyText { CompanyText(title) }
    public var gatedVersion: CompanyText { CompanyText(version) }
    public var gatedCommit: CompanyText { CompanyText(commit) }
    public var gatedProvider: CompanyText { CompanyText(provider) }
    public var gatedProposer: CompanyText { CompanyText(proposer) }
    public var gatedCommands: CompanyText { CompanyText(commands) }
    public var gatedSmokeLine: CompanyText { CompanyText(smokeLine) }
}

extension HumanTaskCard {
    public var askID: EntityID { EntityID(askId) }
    /// Where "Open in Inbox" goes for this card's ask.
    public var openTarget: SelectTarget { .ask(id: askId) }
    public var gatedRef: CompanyText { CompanyText(ref) }
    public var gatedTitle: CompanyText { CompanyText(title) }
    public var gatedRequester: CompanyText { CompanyText(requester) }
    public var gatedItemKey: CompanyText? { itemKey.map(CompanyText.init) }
    public var gatedReason: CompanyText { CompanyText(reason) }
    public var gatedSteps: [CompanyText] { steps.map(CompanyText.init) }
    public var gatedPostText: CompanyText? { postText.map(CompanyText.init) }
    public var gatedCaption: CompanyText? { caption.map(CompanyText.init) }
    /// A line of the launch post holds a hidden or bidi character (the editor warns before the owner copies it).
    public var postHasHidden: Bool {
        postText?.split(separator: "\n").contains { InvisibleMarkers.mark(String($0)).hasHidden } ?? false
    }

    /// The launch post as the editor opens it: redacted through `gate` (a stored value is never put in the editor), nil when
    /// the card has no post or the values can't be read.
    public func postDraft(_ gate: DisplayGate) -> RedactedDraft? { postText.flatMap { gate.redacted($0) } }
}

extension SafeMarkdownError {
    /// Why the document is not shown (engine words), drawn through the gate with its prefix.
    public var gatedMessage: CompanyText { CompanyText(message) }
}

extension AccessCard {
    public var gatedRef: CompanyText { CompanyText(ref) }
    public var gatedValue: CompanyText { CompanyText(value) }
    public var gatedRequester: CompanyText { CompanyText(requester) }
    public var gatedItemKey: CompanyText? { itemKey.map(CompanyText.init) }
    public var gatedReason: CompanyText { CompanyText(reason) }
    public var gatedRiskLabel: CompanyText { CompanyText(riskLabel) }
}

extension BoardRowView {
    public var gatedKey: CompanyText { CompanyText(key) }
    public var gatedTitle: CompanyText { CompanyText(title) }
    public var gatedAgent: CompanyText { CompanyText(agent) }
    public var gatedStats: CompanyText { CompanyText(stats) }
    public var gatedEdited: CompanyText { CompanyText(edited) }
    public var gatedCheck: CompanyText { CompanyText(check) }
    public var gatedReviewer: CompanyText? { reviewer.map(CompanyText.init) }
    /// The row's help: key, edit age and reviewer, joined and gated whole.
    public func shownHelp(_ gate: DisplayGate) -> Shown {
        gate.line([key, edited, reviewer.map { "reviewer " + $0 }].compactMap { $0 }.joined(separator: " · "), max: 4000)
    }
    /// The row's accessibility label, composed raw and gated whole.
    public func shownAccessibilityLabel(_ gate: DisplayGate) -> Shown {
        gate.line("\(key), \(title), \(agent), \(stats), \(edited), \(check)", max: 4000)
    }
}

extension ChangedFileRow {
    public var gatedPath: CompanyText { CompanyText(path) }
    public var gatedOldPath: CompanyText? { oldPath.map(CompanyText.init) }
    public var gatedStatus: CompanyText { CompanyText(status) }
    public var gatedStats: CompanyText { CompanyText(stats) }
    public var gatedSummary: CompanyText? { summary.map(CompanyText.init) }
    /// The engine's status letter: `A` added, `D` deleted, `R` renamed (else modified).
    public var isAdded: Bool { status == "A" }
    public var isDeleted: Bool { status == "D" }
    public var isRenamed: Bool { status == "R" }
}

extension DiffLine {
    public var gatedText: CompanyText { CompanyText(text) }
}

extension DiffHunk {
    public var gatedHeader: CompanyText { CompanyText(header) }
    /// The hunk header's `@@ … @@` range as drawn, nil when the header has none.
    public func shownHeaderRange(_ gate: DisplayGate) -> Shown? { DiffAnchoring.headerRange(header).map { gate.line($0) } }
}

extension DiffFile {
    public var gatedDisplayPath: CompanyText { CompanyText(displayPath) }
    public var gatedDisplayOldPath: CompanyText? { displayOldPath.map(CompanyText.init) }
}

extension DiffModel {
    public var gatedStatLine: CompanyText { CompanyText(statLine) }
}

extension RefFooterLine {
    public var gatedText: CompanyText { CompanyText(text) }
    public var messageID: EntityID? { messageId.map(EntityID.init) }
}

extension RefRevisionChoice {
    public var gatedLabel: CompanyText { CompanyText(label) }
}

extension RefKBRevision {
    public var gatedMarkdown: CompanyText { CompanyText(markdown) }
}

extension RefHeader {
    public var gatedTitle: CompanyText { CompanyText(title) }
    public var gatedSubtitle: CompanyText { CompanyText(subtitle) }
}

extension RefBody {
    public var gatedStepNote: CompanyText? { stepNote.map(CompanyText.init) }
}

extension BoardRowView {
    /// The CHECK column's chip: `PASSED`, `FAILED`, `RUNNING`, or `NONE` for no check.
    public var gatedCheckChip: CompanyText {
        if check == "NO CHECK" { return CompanyText("NONE") }
        return CompanyText(PathBytes.dropping(check, prefix: "CHECK ") ?? check)
    }
}

extension DiffMarkerKey {
    /// The marker sits on the old side of the diff (else the new).
    public var isOld: Bool { side == "old" }
}

extension DiffLine {
    /// The line's characters as spans, every hidden or bidi character a marker (the highlighter's fallback).
    public var markedSpans: [CodeSpan] { InvisibleMarkers.mark(text).spans }
}

extension ChangesTabModel {
    public var hasSelection: Bool { selectedKey != nil }
    public var gatedSelectedKey: CompanyText? { selectedKey.map(CompanyText.init) }
    /// The board row of the selected item.
    public var selectedRow: BoardRowView? { rows.first { $0.key == selectedKey } }
    public func isSelected(_ row: BoardRowView) -> Bool { row.key == selectedKey }
    /// Whether the model shows `key` at `compare` (a ref body's diff, by the engine key its ref names).
    public func isShowing(key: String, compare: CompareMode) -> Bool { selectedKey == key && self.compare == compare }
    /// The selected item's ref at `mode` (the compare picker of an embedded diff).
    public func selectedRef(_ mode: CompareMode) -> WorkRef? { selectedKey.map { mode.ref(key: $0) } }
    /// Opens the board row `id`.
    public func select(row id: EntityID) { select(id.raw) }
    /// The engine's numbers of a board row.
    public func numbers(_ row: BoardRowView) -> BoardRow? { board.first { $0.key == row.key } }
    /// How many of a file's comments sit on lines no longer in the diff.
    public func outdatedCount(_ file: ChangedFileRow) -> Int { outdated[file.path] ?? 0 }
    public var gatedError: CompanyText? { error.map(CompanyText.init) }
    public var hasError: Bool { error != nil }
    /// The owner's review text as they typed it, for its own editor (owner input, never text read from the store).
    public func editedReviewText() -> String { review?.draft.text ?? "" }
    /// The review draft is empty or white space only.
    public var reviewIsBlank: Bool { review?.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
}

extension ChangesTabModel.ReviewSession {
    public var gatedError: CompanyText? { error.map(CompanyText.init) }
}

extension AppModel {
    /// The worktree the CHANGES tab's live compare streams (the nudger's target: engine ids and a path, never drawn), for a key
    /// the engine lists as a leased worktree of the selected company.
    public func changesNudgeTarget(_ changes: ChangesTabModel) -> (companyId: String, key: String, path: String)? {
        guard changes.isRunning, changes.compare.isLive, let key = changes.selectedKey, selectedCompanyId == changes.companyId,
              snapshot.preview.worktreeKeys.contains(key),
              let workspace = selectedCompany?.company.workspacePath, !workspace.isEmpty else { return nil }
        let path = GitWorkspace(root: URL(fileURLWithPath: workspace, isDirectory: true)).worktreePath(key: key).path
        return (changes.companyId, key, path)
    }
}

extension SafeMarkdown {
    /// `renderPrechecked(_:)` of a held text (a revision's Markdown): drawn only through `DisplayGate.markdown`.
    public static func renderPrechecked(_ markdown: CompanyText) -> AttributedString { renderPrechecked(markdown.raw) }
}
