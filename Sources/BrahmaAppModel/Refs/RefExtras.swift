import Foundation
import BrahmaCore

// Final wave B6, item 18 (C7a completeness): what a ref body carries besides its header and content — the owner's audit
// footer (SHARED / MENTIONED / READ BY), a Handbook page's revision picker, the MergeRow chips of an item's diff, and a show
// answer's note for the step shown. Every string is built as its final display string and then gated (Rulings 53–56).

/// One line of the footer: the gated text, and the message it opens in chat (an engine id, never a link), when there is one.
public struct RefFooterLine: Equatable, Sendable {
    public var text: String
    public var messageId: String?
    public init(text: String, messageId: String? = nil) { self.text = text; self.messageId = messageId }
}

/// The owner's audit footer of a ref: the messages that share or attach it, the messages that name it in their text, and who
/// read it (engine-recorded reads: owner tab, `open_ref`, `show`, export, …).
public struct RefFooter: Equatable, Sendable {
    public var shared: [RefFooterLine]
    public var mentioned: [RefFooterLine]
    public var readBy: [RefFooterLine]
    public init(shared: [RefFooterLine] = [], mentioned: [RefFooterLine] = [], readBy: [RefFooterLine] = []) {
        self.shared = shared; self.mentioned = mentioned; self.readBy = readBy
    }
    public var isEmpty: Bool { shared.isEmpty && mentioned.isEmpty && readBy.isEmpty }
}

/// One entry of a Handbook page's revision picker: its number and gated label (`REV 3 · +2 −1 · @eng-1 · 2026-12-04 10:12`).
public struct RefRevisionChoice: Equatable, Sendable, Identifiable {
    public var number: Int
    public var label: String
    public var id: Int { number }
    public init(number: Int, label: String) { self.number = number; self.label = label }
}

/// A MergeRow chip on an item's diff: the item's check (`CHECK PASSED`), its merge request's status (`M-3 · QUEUED`) and where it
/// stands (`2nd in queue`, `conflicts in a.swift`), in the merge queue's tones.
public struct RefMergeChip: Equatable, Sendable {
    var text: String
    /// Plan G12b: the chip as drawn (upper case, cased before the gate).
    public func shownText(_ gate: DisplayGate) -> Shown { gate.line(text.uppercased()) }
    public var tone: MergeTone
    public init(text: String, tone: MergeTone) { self.text = text; self.tone = tone }
}

/// What the Handbook revision picker shows for one revision of a page (the markdown gated as the current one is).
public struct RefKBRevision: Equatable, Sendable {
    public var markdown: String
    public var revision: Int
    public var hasHidden: Bool
}

extension RefBodies {
    /// The footer's line cap per section.
    public static let footerLines = 20

    /// The footer of `ref` for the owner (`Store.refFooterRows`): `#general · @devops-1 · 2026-12-04 10:12` per message,
    /// `@eng-1 · open_ref · 2026-12-04 10:12` per read (`· TAINTED` when what was read was). Each line is gated as its final
    /// string; a line that holds a value is withheld.
    static func footer(for ref: WorkRef, store: Store, companyId: String, ctx: RefRenderContext, gate: GlobalSearch.TextGate) throws -> RefFooter {
        let rows = try store.refFooterRows(companyId: companyId, ref: ref, limit: footerLines, owner: ctx.owner)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ctx.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        func shown(_ s: String) -> String { gate.final(s, max: SafeTitle.max) ?? withheldLine }
        func message(_ m: RefMention) -> RefFooterLine {
            RefFooterLine(text: shown("\(m.place) · \(m.sender) · \(f.string(from: m.at))"), messageId: m.messageId)
        }
        var footer = RefFooter()
        footer.shared = Array(rows.mentions.filter { !$0.inline }.prefix(footerLines).map(message))
        footer.mentioned = Array(rows.mentions.filter(\.inline).prefix(footerLines).map(message))
        footer.readBy = rows.reads.prefix(footerLines).map { r in
            let who: String
            switch r.readerKind {
            case "owner": who = "owner"
            case "concierge": who = "concierge"
            default: who = r.readerId.flatMap { ctx.handles[$0] }.map { "@" + $0 } ?? "an agent"
            }
            return RefFooterLine(text: shown("\(who) · \(r.via) · \(f.string(from: r.createdAt))" + (r.tainted ? " · TAINTED" : "")))
        }
        return footer
    }

    /// What a footer line that held a value shows.
    public static let withheldLine = "(withheld)"

    /// The revision picker of a Handbook page, newest first: `HandbookPresentation.revisionLabel` per revision, gated.
    static func kbRevisions(path: String, store: Store, companyId: String, ctx: RefRenderContext, gate: GlobalSearch.TextGate) throws -> [RefRevisionChoice] {
        try store.kbRevisions(companyId: companyId, path: path).reversed().map { r in
            RefRevisionChoice(number: r.number,
                              label: gate.final(HandbookPresentation.revisionLabel(r, handles: ctx.handles, timeZone: ctx.timeZone), max: SafeTitle.max)
                                  ?? "REV \(r.number) \(withheldLine)")
        }
    }

    /// The markdown of revision `revision` of page `path` as the owner reads it in the OPENED tab: `kbRead` (the owner's view,
    /// filtered and redacted), cut, and withheld whole when it or its rendered projection holds a value (I4).
    public static func kbRevision(path: String, section: String?, revision: Int, store: Store, companyId: String,
                                  gate: GlobalSearch.TextGate) throws -> RefKBRevision? {
        guard let view = try store.kbRead(companyId: companyId, reader: .owner, path: path, section: section, revision: revision) else { return nil }
        let markdown = kbMarkdown(view.text, gate: gate)
        return RefKBRevision(markdown: markdown, revision: view.revision, hasHidden: InvisibleMarkers.holdsHidden(markdown))
    }

    /// A page's text as the OPENED tab shows it: cut at `maxTextBytes`, withheld whole when it (or its rendered projection) holds a value.
    static func kbMarkdown(_ text: String, gate: GlobalSearch.TextGate) -> String {
        let markdown = cut(text)
        return SafeMarkdown.holdsSecret(markdown, gate: gate) ? withheldText : markdown
    }

    /// The MergeRow chips of item `key`'s diff: its newest check (`CheckText.label`), its newest merge request's ref and status,
    /// and `MergeRows.detail`'s line for it — each gated as its final string (a conflict's file names are agent-written).
    static func mergeChips(itemKey key: String, store: Store, companyId: String, gate: GlobalSearch.TextGate) throws -> [RefMergeChip] {
        guard let item = try store.workItem(companyId: companyId, key: key) else { return [] }
        var chips: [RefMergeChip] = []
        func add(_ text: String, _ tone: MergeTone) {
            if let shown = gate.final(text, max: SafeTitle.max), !shown.isEmpty { chips.append(RefMergeChip(text: shown, tone: tone)) }
        }
        let run = try store.latestVerifications(companyId: companyId)[item.id]
        if item.checkSpec != nil || run != nil {
            let label = CheckText.label(status: run?.status, flaky: run?.flaky ?? false, mergeState: item.mergeState, hasCheck: item.checkSpec != nil)
            let tone: MergeTone
            switch run?.status {
            case .passed?: tone = .success
            case .failed?, .timedOut?, .error?: tone = .danger
            case .running?, .queued?: tone = .running
            default: tone = .muted
            }
            add(label.uppercased(), tone)
        }
        if let request = try store.latestMergeRequest(itemId: item.id), request.companyId == companyId {
            let position = request.status == .queued ? try store.mergePosition(of: request) : nil
            add("\(request.ref) · \(request.status.title.uppercased())", MergeTone(request.status))
            add(MergeRows.detail(request, position: position), MergeTone(request.status))
        }
        return chips
    }

    /// I2 (shared with `answerBody`): an answer's per-ref notes (agent-written), each gated as its final string, impersonation
    /// flagged, `ShowLimits.withheldNote` when it holds a value; nil where a ref has none.
    static func refNotes(_ refs: [WorkRef], senderId: String, gate: GlobalSearch.TextGate) -> [String?] {
        let sender = Sender.agent(senderId)
        return refs.map { ref in
            guard let raw = ref.params["note"], !raw.isEmpty else { return nil }
            guard let shown = gate.final(raw, max: ShowLimits.refNoteMax, inert: true) else { return ShowLimits.withheldNote }
            let flagged = OwnerImpersonation.flags(text: shown, sender: sender) ? OwnerImpersonation.digestPrefix + shown : shown
            return gate.holdsSecret(flagged) ? ShowLimits.withheldNote : flagged
        }
    }

    /// The note strip of step `index` of a show answer: that step's own note (`refNotes`), else the answer's note as one gated
    /// line (a value withholds it whole); nil when there is neither.
    public static func stepNote(answer: Message, refs: [WorkRef], index: Int?, gate: GlobalSearch.TextGate) -> String? {
        let notes = refNotes(refs, senderId: answer.senderId, gate: gate)
        if let index, notes.indices.contains(index), let note = notes[index] { return note }
        guard !answer.text.isEmpty else { return nil }
        if gate.holdsSecret(answer.text) { return ShowLimits.withheldNote }
        guard let line = gate.final(answer.text, max: ShowLimits.refNoteMax, inert: true), !line.isEmpty else { return ShowLimits.withheldNote }
        let flagged = OwnerImpersonation.flags(text: line, sender: .agent(answer.senderId)) ? OwnerImpersonation.digestPrefix + line : line
        return gate.holdsSecret(flagged) ? ShowLimits.withheldNote : flagged
    }
}
