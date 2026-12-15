import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// What is waiting for the owner (PENDING), what the policy approved and only needs a look (FYI), and what was decided in
/// the last 14 days and can still be rescinded (RECENTLY DECIDED).
struct InboxView: View {
    let model: AppModel
    /// Ruling FW-B6-3: the owner's stored values, read once per Inbox load; the live cards are drawn only as gated copies.
    @State private var gate: GlobalSearch.TextGate?
    @State private var gateRead = false

    var body: some View {
        let rows = model.inboxRows
        Panel(title: "Inbox", padded: false, accessory: {
            MonoChip(text: Shown.engine("\(model.inboxCount)"), color: .white, fill: model.inboxCount > 0 ? BrahmaTheme.accent : BrahmaTheme.bg4)
        }, content: {
            if rows.isEmpty {
                MonoEmptyState("Inbox is empty", detail: "Decisions and questions from your agents show up here.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                        section("Pending", .pending, rows)
                        section("FYI", .fyi, rows)
                        section("Recently decided", .recent, rows)
                    }
                    .padding(BrahmaTheme.spaceM)
                }
            }
        })
        .padding(BrahmaTheme.spaceS)
        .task(id: rows.map { "\($0.id):\($0.section)" }.joined(separator: ",")) {
            gate = await model.inboxCardGate()
            gateRead = true
        }
    }

    @ViewBuilder private func section(_ title: StaticString, _ section: InboxSection, _ rows: [InboxRow]) -> some View {
        let mine = rows.filter { $0.section == section }
        if !mine.isEmpty {
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel(title, font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
                MonoChip(text: Shown.engine("\(mine.count)"), color: BrahmaTheme.text1)
            }
            .padding(.top, BrahmaTheme.spaceXS)
            ForEach(mine) { row in card(row) }
        }
    }

    @ViewBuilder private func card(_ row: InboxRow) -> some View {
        // Rulings FW-B6-3/3b and re-review 2 I-A: every Inbox row is drawn only from its gated copy.
        InboxRowCard(model: model, row: row, gated: gate.map { model.gatedAskCard(row: row, gate: $0) }, gateRead: gateRead)
    }
}

/// One Inbox row's card (final wave B6, item 18: shared with an ask ref's body, which passes a gated row): a pending deploy or
/// human task gets its live card; without one (missing release record, unreadable payload) it gets the read-only fallback
/// (`LiveCardFallback`), never the generic card's Approve.
struct InboxRowCard: View {
    let model: AppModel
    let row: InboxRow
    /// Ruling FW-B6-3 (and B6 fix round 1, I-1): the gated card of this row (`AppModel.gatedAskCard`), in the Inbox and in an
    /// ask ref's body alike. A pending deploy, human task or access request is drawn only from it, never from an ungated card;
    /// nil while the stored values load or when they can't be read (the card then shows no agent text and no actions).
    let gated: RefAskCard?
    /// The stored values were read (nil `gated` then means they can't be: say so instead of "checking").
    var gateRead = true
    /// In an ask ref's body (the read-only notice offers Open in Inbox).
    var inRefBody = false

    var body: some View {
        let isFile = row.kind == .request && model.work.inbox.first(where: { row.isAsk($0.id) }).map(FileRequests.isFileRequest) == true
        // Rulings FW-B6-3/3b: the model picks the card (`InboxCardChoice`); a pending live kind never falls back to a decidable
        // card, and a withheld field makes the card read-only.
        switch InboxCardChoice.choose(row: row, gated: gated, isFileRequest: isFile) {
        case .unchecked:
            UncheckedLiveCard(row: row, checking: !gateRead)
        case .access(let card, let readOnly):
            AccessCardView(model: model, card: card, readOnly: readOnly).id(card.id).environment(\.askCardInRefBody, inRefBody)
        case .deploy(let card, let readOnly):
            DeployCardView(model: model, card: card, readOnly: readOnly).id(card.askID).environment(\.askCardInRefBody, inRefBody)
        case .humanTask(let card, let readOnly):
            HumanTaskCardView(model: model, card: card, readOnly: readOnly).id(card.askID).environment(\.askCardInRefBody, inRefBody)
        case .liveFallback(let fallback, let shown):
            LiveCardFallbackView(model: model, row: shown, fallback: fallback).id(row.id)
        case .accessUnavailable(let shown):
            UnavailableAccessCard(row: shown)
        case .fileRequest(let shown, let readOnly):
            // Plan C C7a: an agent's file request (`details.request == "file"`): the engine's gated card with a drop zone.
            FileRequestCardView(model: model, row: shown, readOnly: readOnly).id(row.id).environment(\.askCardInRefBody, inRefBody)
        case .secretRequest(let shown, let readOnly):
            SecretRequestCard(model: model, row: shown, readOnly: readOnly).environment(\.askCardInRefBody, inRefBody)
        case .generic(let shown, let readOnly) where shown.kind == .next && shown.section == .pending:
            // Plan O Task O14: a pending What next ask is answered by choosing an option, never Approve.
            NextOptionsCard(model: model, row: shown, readOnly: readOnly).id(row.id).environment(\.askCardInRefBody, inRefBody)
        case .generic(let shown, let readOnly):
            InboxCard(model: model, row: shown, readOnly: readOnly).environment(\.askCardInRefBody, inRefBody)
        }
    }
}

/// Ruling FW-B6-3b: a pending access request whose card can't be built: read-only, no Approve (never the generic card).
private struct UnavailableAccessCard: View {
    let row: InboxRow
    /// Plan G12a: the company's gate (from the window's root).
    @Environment(\.displayGate) private var gate

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            Text(shown: gate.line("ACCESS REQUEST · " + row.gatedRef)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
            Text(shown: gate.line("The details of this request are unavailable, so it can't be decided here. Open it again later, or check and decide it in Terminal (brahma inbox show <company> "
                 + row.gatedRef + ").", max: 400))
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }
}

/// Ruling FW-B6-3: a pending deploy, human task or access request whose gated copy isn't there yet (the stored values are
/// loading) or can't be built (they can't be read): no agent text, no actions.
private struct UncheckedLiveCard: View {
    let row: InboxRow
    let checking: Bool
    /// Plan G12a: the company's gate (from the window's root). The values may be unreadable here: the ref and the hint then
    /// draw withheld, and the engine's sentence alone says why.
    @Environment(\.displayGate) private var gate

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            Text(shown: gate.line(row.gatedRef)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
            Text(shown: checking ? .engine("Checking this card against your stored values…")
                 : gate.isRead ? gate.line("Your stored values can't be read, so this card is hidden. Read it with `brahma inbox show <company> " + row.gatedRef + "` in Terminal.", max: 400)
                 : .engine("Your stored values can't be read, so this card is hidden. Read it with `brahma inbox show` in Terminal."))
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }
}

private struct AskCardInRefBodyKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The live card is drawn in an ask ref's body (not the Inbox).
    var askCardInRefBody: Bool {
        get { self[AskCardInRefBodyKey.self] }
        set { self[AskCardInRefBodyKey.self] = newValue }
    }
}

/// Rulings FW-B6-2/3: what a read-only live card shows in place of its actions. A field the owner decides on holds one of
/// their stored values and is withheld, in the Inbox and a ref body alike, so the app doesn't decide it.
struct HiddenDetailsNotice: View {
    let model: AppModel
    let open: SelectTarget
    let ref: CompanyText
    let kind: AskKind
    var isFileRequest = false
    @Environment(\.askCardInRefBody) private var inRefBody

    var body: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            // Ruling FW-B6-5: the exact commands that show the ask in full and decide it.
            Text(shown: model.companyGate.line(model.hiddenDetailsNotice(ref: ref, kind: kind, isFileRequest: isFileRequest), max: 1000)).textSelection(.enabled)
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if inRefBody {
                Button("Open in Inbox") { model.apply(open) }.buttonStyle(.brahma)
            }
        }
    }
}

private struct InboxCard: View {
    let model: AppModel
    let row: InboxRow
    /// Ruling FW-B6-3b (b): a field of the gated row is withheld: no decide, answer, acknowledge, vouch or rescind actions, only
    /// the notice.
    var readOnly = false
    @State private var note = ""
    @State private var answer = ""
    @State private var redirect = ""
    @State private var showRedirect = false
    @State private var confirmChanged = false
    /// C2b-carry (b): the owner confirms which of the colliding files this alert's vouch is for.
    @State private var confirmFileVouch = false
    @State private var showRescind = false
    @State private var rescindNote = ""
    @State private var busy = false
    @State private var document: Result<AttributedString, SafeMarkdownError>?
    /// Re-review 2, I-A: the proposal document holds a stored value (or the values can't be read): not shown, read-only.
    @State private var documentWithheld = false
    /// A pending question from an agent takes dropped files as (part of) the answer.
    @State private var drops: ResourceDropModel?
    /// Plan G12a: the company's observed gate, for the row's text.
    private var gate: DisplayGate { model.companyGate }

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            header
            if !row.gatedSummary.isEmpty { verbatim(row.gatedSummary, color: BrahmaTheme.text0) }
            if let question = row.gatedQuestion, !question.isEmpty {
                label("Question")
                verbatim(question, color: BrahmaTheme.text0)
            }
            brief
            documentView
            fileVouchSides
            if readOnly || documentWithheld { HiddenDetailsNotice(model: model, open: row.openTarget, ref: row.gatedRef, kind: row.kind) } else { controls }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(accent).frame(width: 2) }
        .task(id: row.documentKey) {
            // Re-review 2, I-A: the document is read through the stored values; one holding a value is withheld, read-only.
            if row.section == .recent { document = nil; documentWithheld = false; return }
            let gated = await model.gatedDocument(for: row)
            document = gated.result
            documentWithheld = gated.withheld
        }
        .task(id: row.canAnswer) {
            drops = row.canAnswer ? ResourceDropModel(app: model, context: row.dropContext, defaults: model.dropDefaults) : nil
        }
        .resourceDrops(drops, enabled: row.canAnswer && !readOnly && !documentWithheld) { sendAnswer() }
        .alert("The document changed after it was proposed. Approve the current version?", isPresented: $confirmChanged) {
            Button("Approve") { decide(true, acknowledgeChange: true) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Vouch for the file marked THIS ALERT, not the other one?", isPresented: $confirmFileVouch) {
            Button("Vouch for this file") { run { await model.vouchFile(askId: row.id, acknowledgeAmbiguity: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(shown: .engine("Their names show the same. Only the file this alert is about (its id and sha256 above) is vouched. If it is a PDF, Brahma shares only a flattened re-render of its visible pages."))
        }
    }

    // MARK: Colliding file vouch (C2b-carry (b))

    /// The files this alert's vouch could be taken for, side by side: name as shown, id, sha256, refused at.
    @ViewBuilder private var fileVouchSides: some View {
        if row.canVouchFile && row.fileVouchNeedsConfirmation {
            label("Files whose names show the same")
            HStack(alignment: .top, spacing: BrahmaTheme.spaceS) {
                ForEach(Array(row.fileVouchSides.enumerated()), id: \.offset) { _, side in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: BrahmaTheme.spaceXS) {
                            if side.isThisAlert { StatusChip(label: "This alert", color: BrahmaTheme.accent) }
                            if side.vouched { StatusChip(label: "Vouched", color: BrahmaTheme.text2) }
                        }
                        Text(shown: gate.line(side.gatedShown, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0).textSelection(.enabled)
                        Text(shown: side.shownIdLine(gate)).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text1).textSelection(.enabled)
                        Text(shown: gate.line("sha256 " + side.gatedSha256)).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text1).textSelection(.enabled)
                        Text(shown: Shown.engine("refused \(side.refusedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))"))
                            .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                    }
                    .padding(BrahmaTheme.spaceS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(side.isThisAlert ? BrahmaTheme.bg4 : BrahmaTheme.bg1)
                    .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
                    .overlay(alignment: .leading) { if side.isThisAlert { Rectangle().fill(BrahmaTheme.accent).frame(width: 2) } }
                }
            }
        }
    }

    private var accent: Color {
        row.isReserved ? BrahmaTheme.warning : (row.section == .pending ? BrahmaTheme.accent : BrahmaTheme.line)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line(row.gatedRef)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                StatusChip(label: gate.line(row.gatedKindTitle.uppercased()), color: BrahmaTheme.ready)
                if !row.gatedCategoryLabel.isEmpty {
                    if row.isReserved { StatusChip(label: gate.line((row.gatedCategoryLabel + " · reserved").uppercased()), color: BrahmaTheme.warning) }
                    else { StatusChip(label: gate.line(row.gatedCategoryLabel.uppercased()), color: BrahmaTheme.text2) }
                } else if row.isReserved {
                    WarningChip(label: "reserved")
                }
                StatusChip(label: gate.line(row.gatedRiskLabel.uppercased()), color: row.isHighRisk ? BrahmaTheme.danger : BrahmaTheme.text2)
                if row.documentChanged { WarningChip(label: "Changed since proposed") }
                Spacer(minLength: 0)
            }
            Text(shown: gate.line(row.gatedTitle, max: 400)).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                .textSelection(.enabled)
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line("from " + row.gatedRequester)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                if !row.gatedInternalLine.isEmpty {
                    Text(verbatim: "·").foregroundStyle(BrahmaTheme.text2)
                    Text(shown: gate.line(row.gatedInternalLine, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.success)
                        .lineLimit(2)
                }
                if !row.gatedDecidedLine.isEmpty {
                    Text(verbatim: "·").foregroundStyle(BrahmaTheme.text2)
                    Text(shown: gate.line(row.gatedDecidedLine, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                }
            }
            // Final review half B: what the owner's MCP client filed says so, with the command that confirms it.
            if let client = row.gatedClientLine {
                Text(shown: gate.line(client, max: 400)).font(BrahmaTheme.monoSmall)
                    .foregroundStyle(row.isClientUnconfirmed ? BrahmaTheme.warning : BrahmaTheme.text1)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Decision brief

    @ViewBuilder private var brief: some View {
        if let details = row.gatedDetails, !details.isEmpty {
            if row.kind == .engineAlert { MonoBlock(text: gate.show(details), maxHeight: 140) } else { verbatim(details, color: BrahmaTheme.text1) }
        }
        if !row.options.isEmpty {
            label("Options")
            ForEach(Array(row.options.enumerated()), id: \.offset) { _, option in
                VStack(alignment: .leading, spacing: 2) {
                    Text(shown: gate.line(option.label, max: 400)).font(BrahmaTheme.bodyStrong).foregroundStyle(BrahmaTheme.text0)
                    if !option.pros.isEmpty { prose("+ " + option.pros, BrahmaTheme.success) }
                    if !option.cons.isEmpty { prose("− " + option.cons, BrahmaTheme.danger) }
                    if !option.effort.isEmpty || !option.risk.isEmpty {
                        prose([option.effort.isEmpty ? nil : "effort: " + option.effort, option.risk.isEmpty ? nil : "risk: " + option.risk]
                            .compactMap { $0 }.joined(separator: " · "), BrahmaTheme.text2)
                    }
                }
                .padding(.leading, BrahmaTheme.spaceS)
            }
        }
        if let recommendation = row.gatedRecommendation, !recommendation.isEmpty {
            label("Recommendation"); verbatim(recommendation, color: BrahmaTheme.text0)
        }
        if let stakes = row.gatedStakes, !stakes.isEmpty { label("Stakes"); verbatim(stakes, color: BrahmaTheme.text1) }
        if let reversible = row.gatedReversibleLabel {
            Text(shown: gate.line(reversible, max: 400)).font(BrahmaTheme.monoSmall)
                .foregroundStyle(row.isOneWay ? BrahmaTheme.warning : BrahmaTheme.text1)
        }
        if let proposal = row.gatedProposal, !proposal.isEmpty { label("Proposal"); verbatim(proposal, color: BrahmaTheme.text1) }
    }

    // MARK: Document

    @ViewBuilder private var documentView: some View {
        if documentWithheld {
            label("Document")
            Text(verbatim: "(withheld: the document holds one of your stored values, or they can't be read)")
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
        } else if let document {
            label("Document")
            switch document {
            case .success(let text):
                ScrollView {
                    Text(shown: gate.markdown(text))
                        .font(BrahmaTheme.body)
                        .foregroundStyle(BrahmaTheme.text0)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(BrahmaTheme.spaceM)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: false)
                .background(BrahmaTheme.bg0)
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
            case .failure(let error):
                Text(shown: gate.line("Document not shown: " + error.gatedMessage, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
            }
        }
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        if row.canDecide {
            TextField("Note", text: $note, prompt: Text(verbatim: "Add a note (optional)")).brahmaField()
            if showRedirect {
                TextField("New direction", text: $redirect, prompt: Text(verbatim: "What should they do instead?"), axis: .vertical)
                    .lineLimit(1...4).brahmaField()
            }
            HStack(spacing: BrahmaTheme.spaceS) {
                Button(shown: row.shownApproveLabel) { if row.documentChanged { confirmChanged = true } else { decide(true) } }
                    .buttonStyle(.brahmaPrimary).disabled(busy)
                Button("Reject") { decide(false) }.buttonStyle(.brahma).disabled(busy)
                Spacer()
                if showRedirect {
                    Button("Send back") {
                        run { _ = await model.replan(askId: row.id, text: redirect) }
                    }
                    .buttonStyle(.brahma).disabled(busy || redirect.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Send back with a new direction…") { showRedirect = true }.buttonStyle(.brahma)
                }
            }
        }
        if row.canAnswer {
            let hasDrops = drops.map { !$0.pending.isEmpty } ?? false
            if let drops, hasDrops { PendingDropChips(model: drops) }
            TextField("Answer", text: $answer, prompt: Text(verbatim: "Your answer"), axis: .vertical).lineLimit(1...5).brahmaField()
            HStack {
                Button("Send answer") { sendAnswer() }
                    .buttonStyle(.brahmaPrimary)
                    .disabled(busy || (!hasDrops && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                if drops != nil {
                    Text(shown: gate.line(ResourceDropModel.inboxHint.uppercased(), max: 400))
                        .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                }
                Spacer()
            }
        }
        if row.canAcknowledge || row.canRescind {
            HStack(spacing: BrahmaTheme.spaceS) {
                if row.canAcknowledge {
                    Button("Acknowledge") { run { _ = await model.acknowledge(askId: row.id) } }.buttonStyle(.brahmaPrimary).disabled(busy)
                }
                if row.canVouchRestore {
                    // Plan C P2 (Ruling 26): the owner vouches for the commits the restore could not place.
                    // Ruling 28: the vouch binds to the epochs this row shows.
                    Button(shown: Shown.engine("Vouch for restored commits (\(row.restoreCount) restore(s))")) {
                        run { await model.vouchRestoredCommits(row) }
                    }
                        .buttonStyle(.brahma).disabled(busy)
                }
                if row.canVouchFile {
                    // C2b fix round 5 (Ruling 38): the owner vouches for exactly the bytes the secret gate refused for
                    // their structure.
                    // C2b-carry (b): a file whose name collides with another refused file's vouches only after the owner
                    // confirms which file it is (the files are shown side by side above).
                    Button(shown: row.fileVouchNeedsConfirmation ? .engine("Vouch for this file…") : .engine("Vouch for this file")) {
                        if row.fileVouchNeedsConfirmation { confirmFileVouch = true } else { run { await model.vouchFile(askId: row.id) } }
                    }
                    .buttonStyle(.brahma).disabled(busy)
                    .help("If it is a PDF, Brahma shares only a flattened re-render of its visible pages.")
                }
                if row.canRescind {
                    Button("Rescind…") { showRescind = true }.buttonStyle(.brahma)
                        .popover(isPresented: $showRescind, arrowEdge: .bottom) { rescindPopover }
                }
                Spacer()
            }
        }
    }

    private var rescindPopover: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(gate.line("RESCIND " + row.gatedRef))
            Text(verbatim: "Rescinding reverses what this ask started (for a sprint plan: cancels the sprint). Continue?")
                .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).fixedSize(horizontal: false, vertical: true)
            TextField("Why", text: $rescindNote, prompt: Text(verbatim: "Note (required)")).brahmaField()
            HStack {
                Spacer()
                Button("Cancel") { showRescind = false }.buttonStyle(.brahma)
                Button("Rescind") {
                    showRescind = false
                    run { _ = await model.rescind(askId: row.id, note: rescindNote) }
                }
                .buttonStyle(.brahmaPrimary)
                .disabled(rescindNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(width: 320)
        .background(BrahmaTheme.bg1)
    }

    /// With dropped files, the answer is the owner's words above the engine's file lines (`ResourceDropModel.commit`);
    /// otherwise it is the words alone.
    private func sendAnswer() {
        let text = answer
        if let drops, !drops.pending.isEmpty {
            run { if await drops.commit(message: text) { answer = "" } }
        } else {
            run { _ = await model.answer(askId: row.id, text: text) }
        }
    }

    private func decide(_ approve: Bool, acknowledgeChange: Bool = false) {
        run { _ = await model.decide(askId: row.id, approve: approve, note: note, acknowledgeChange: acknowledgeChange) }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }

    // MARK: Text helpers (agent text is never interpreted)

    private func label(_ s: StaticString) -> some View { CapsLabel(s).padding(.top, 2) }

    /// Re-review 2, I-D: agent text verbatim with every hidden or bidi character a visible marker (`RefStyle.marked`).
    private func verbatim(_ s: CompanyText, color: Color) -> some View {
        RefStyle.marked(gate.show(s), color: color).font(BrahmaTheme.body).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func prose(_ s: String, _ color: Color) -> some View {
        RefStyle.marked(gate.show(s), color: color).font(BrahmaTheme.body)
    }
}
