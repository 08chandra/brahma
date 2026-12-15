import Foundation
import BrahmaCore

public enum InboxSection: String, Sendable { case pending, fyi, recent }

/// One card in the owner's Inbox. Every string that came from an agent is shown with `Text(verbatim:)` or `SafeMarkdown`.
public struct InboxRow: Equatable, Identifiable, Sendable {
    var idText: String
    public var id: EntityID { EntityID(idText) }
    /// "A-12".
    var ref: String
    public var kind: AskKind
    public var section: InboxSection
    /// "Idea / PRD", "Brief & architecture", "Mode boost", ...
    var kindTitle: String
    var categoryLabel: String
    /// A reserved category or kind: no autonomy setting ever approves it.
    public var isReserved: Bool
    /// "Low risk", "Medium risk", "High risk".
    var riskLabel: String
    var title: String
    var summary: String
    /// "@eng-1", "Brahma" for an engine-filed ask, or "your client <name>" for one the owner's MCP client filed.
    var requester: String
    /// Final review half B: a client-filed ask's line (`ClientLabel.line`): who filed it and whether the owner confirmed it,
    /// with the command that does. Nil for any other ask.
    var clientLine: String? = nil
    /// The client-filed ask is not confirmed by the owner yet (the line's tone).
    public var isClientUnconfirmed = false
    /// What the internal approver said ("Approved by @cto: looks fine"; on an ask that carries taint, "Reviewed by @cto (written
    /// after reading outside content): looks fine"), or empty.
    var internalLine: String
    var question: String?
    var documentPath: String?
    /// The document differs from the bytes proposed: approving needs an explicit acknowledgement.
    public var documentChanged: Bool
    var details: String?
    public var options: [AskOption]
    var recommendation: String?
    var stakes: String?
    /// "Can be undone", "One way: can't be undone" or nil when the proposer did not say.
    var reversibleLabel: String?
    var proposal: String?
    public var isFYI: Bool
    public var canRescind: Bool
    public var canDecide: Bool
    public var canAnswer: Bool
    public var canAcknowledge: Bool
    /// "Approved by owner", "Approved by policy: Auto", ... for FYIs and recent decisions.
    var decidedLine: String
    /// The approve button's title: "Merge into main" on Brahma's quarantine ask, whose approval is the owner's accept of
    /// exactly the recorded commit (`Store.ownerDecide`, A2).
    var mergesIntoMain: Bool = false
    var approveLabel: String { mergesIntoMain ? "Merge into main" : "Approve" }
    /// The restore alert of a company with a restore epoch the owner has not cleared (Plan C P2, Ruling 26): the owner can
    /// vouch for the commits the restore could not place (`AppModel.vouchRestoredCommits`).
    public var canVouchRestore: Bool = false
    /// Final wave B1, Ruling 28: the restore epochs this row shows (engine ids), the only ones its vouch clears
    /// (`AppModel.vouchRestoredCommits(askId:epochIds:)`); an epoch opened after the row was read stays open.
    var restoreEpochIds: [String] = []
    /// The alert about a file the secret gate refused for its structure (C2b fix round 5, Ruling 38): the owner can vouch
    /// for exactly those bytes (`AppModel.vouchFile`).
    public var canVouchFile: Bool = false
    /// C2b-carry (b): when this file's name collides with another refused file's, every file it could be taken for, this
    /// one first, shown side by side; the vouch then needs the owner's explicit confirmation (`AppModel.vouchFile(askId:
    /// acknowledgeAmbiguity:)`). Empty otherwise.
    public var fileVouchSides: [FileVouchSide] = []
    /// The vouch needs the owner's confirmation that this is the file they mean.
    public var fileVouchNeedsConfirmation: Bool { !fileVouchSides.isEmpty }
}

/// One of the refused files a colliding file vouch could be taken for, as the Inbox shows it (every field engine text:
/// the name as shown, already redacted, shown verbatim).
public struct FileVouchSide: Equatable, Sendable {
    var shown: String
    /// The file's id (its canonical name's hash).
    var idText: String
    public var id: EntityID { EntityID(idText) }
    var sha256: String
    public var refusedAt: Date
    public var vouched: Bool
    /// The file this alert is about.
    public var isThisAlert: Bool
}

public enum InboxRows {
    public static func riskLabel(_ r: AskRisk) -> String { "\(r.rawValue.capitalized) risk" }

    public static func make(_ work: WorkSnapshot, handles: [String: String]) -> [InboxRow] {
        func handle(_ id: String) -> String {
            if id == "system" { return "Brahma" }
            if let client = ClientLabel.clientId(actor: id) { return ClientLabel.who(work.clientNames[client]) }
            if id == "owner" { return "you" }
            return "@" + (handles[id] ?? "?")
        }
        func row(_ a: Ask, _ section: InboxSection) -> InboxRow {
            let reserved = a.kind.isReservedKind || ReservedMatters.isReserved(a.category, extra: work.reservedCategories)
            var internalLine = ""
            if let approver = a.internalApproverId, a.internalDecidedAt != nil {
                let note = (a.internalNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // The marker (engine words) goes before the note, so a line cut to its shown length keeps it. An ask that carries
                // taint waits for the owner whatever its approver said (owner ruling 2026-12-15): the approver reviewed it, its
                // recommendation is in the owner's approval-needed line.
                let marker = a.marksInternalNote ? " " + Ask.noteAfterOutsideContent : ""
                internalLine = "\(a.carriesTaint ? "Reviewed" : "Approved") by \(handle(approver))\(marker)" + (note.isEmpty ? "" : ": \(note)")
            } else if let approver = a.internalApproverId, a.status == .pendingInternal {
                internalLine = "Waiting for \(handle(approver))"
            }
            var decided = ""
            if section != .pending {
                var by = a.decidedBy ?? "owner"
                if by.hasPrefix("@") { by = "@" + (handles[String(by.dropFirst())] ?? String(by.dropFirst())) }
                // Final wave B1 (Ruling C6-4 addition): a preset's decision reads "decided by preset <id>", never the owner's.
                if let preset = PathBytes.dropping(by, prefix: "preset:") { by = "preset " + preset }
                decided = a.fyi ? "Approved by \(by) (FYI)" : "Approved by \(by)"
            }
            let pending = section == .pending
            let quarantine = Store.quarantineRef(of: a) != nil
            let clientLine = a.viaClientId.map {
                ClientLabel.line(ref: a.ref, companySlug: work.companySlug, name: work.clientNames[$0], confirmed: a.clientConfirmedAt != nil)
            }
            let requester = a.viaClientId.map { ClientLabel.who(work.clientNames[$0]) } ?? handle(a.requesterId)
            var row = InboxRow(
                idText: a.id, ref: a.ref, kind: a.kind, section: section,
                kindTitle: work.displayTitles[a.id] ?? a.kind.title,
                categoryLabel: (a.category ?? "").capitalized, isReserved: reserved, riskLabel: riskLabel(a.risk),
                // Final wave B4, item 6: the owner-shown title (gated), never the stored text.
                title: work.shownTitles[a.id] ?? Store.titleHeldText, summary: a.summary, requester: requester, internalLine: internalLine,
                question: a.payload?.question, documentPath: a.payload?.documentPath,
                documentChanged: pending && work.changedDocuments.contains(a.id),
                details: a.payload?.details, options: a.payload?.options ?? [], recommendation: a.payload?.recommendation,
                stakes: a.payload?.stakes,
                reversibleLabel: a.payload?.reversible.map { $0 == .oneWay ? "One way: can't be undone" : "Can be undone" },
                proposal: a.payload?.proposal, isFYI: section == .fyi,
                // A merged quarantine is not taken back by rescinding its ask: main has moved.
                canRescind: a.status == .approved && !quarantine,
                canDecide: pending && a.kind.isDecision,
                canAnswer: pending && a.kind == .info,
                canAcknowledge: (pending && a.kind == .engineAlert) || section == .fyi,
                decidedLine: decided,
                mergesIntoMain: quarantine,
                canVouchRestore: pending && a.kind == .engineAlert && a.subjectId == Store.restoreAlertSubject && work.restoreVouchOpen,
                restoreEpochIds: pending && a.kind == .engineAlert && a.subjectId == Store.restoreAlertSubject ? work.restoreEpochIds : [],
                canVouchFile: pending && Store.isFileVouchAlert(a),
                fileVouchSides: pending ? (work.fileVouchChoices[a.id] ?? []).enumerated().map { k, f in
                    FileVouchSide(shown: f.shown, idText: f.canonicalHash, sha256: f.sha256, refusedAt: f.refusedAt, vouched: f.vouchedAt != nil,
                                  isThisAlert: k == 0)
                } : [])
            row.clientLine = clientLine
            row.isClientUnconfirmed = a.viaClientId != nil && a.clientConfirmedAt == nil
            return row
        }
        return work.inbox.map { row($0, .pending) } + work.fyi.map { row($0, .fyi) } + work.recentDecided.map { row($0, .recent) }
    }
}
