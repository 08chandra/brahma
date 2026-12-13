import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// The OPENED tab's (and chat's inspector's) body for a ref (collab design §1.3): the model's header (gated title and subtitle,
/// chips, actions) over one renderer per `RefContent` case, reusing the existing views — `FileBodyView` (files, resources and
/// artifacts: an artifact ref renders its entry file through the gate, C6 M10), `WebPreviewView` (with `PhoneFrame` for iPhone, inside the AGENT-BUILT strip), `ThreadView`, `AgentNowView`,
/// `FactCardView` — with the engine's words as a mono empty state when it is unavailable.
///
/// The view adds no rule of its own: every string is the model's, every action an `AppModel` method that holds the owner
/// principal (Ruling C6-3). Final wave B6 (item 18): under the header, an item diff's MergeRow chips and a show answer's step
/// note; at the foot, the owner's SHARED / MENTIONED / READ BY footer; item, ask, release and run bodies are the 3a item read
/// view, the Inbox card, L's release inspector and `TerminalPreviewView`, each over a gated copy of its row.
struct RefBodyView: View {
    let model: AppModel
    let refBody: RefBody
    /// The ref shown, and how it got here (nil while nothing is open).
    let opened: OpenedRef?
    /// Chat's inspector split (adds "Open in preview" and a close button).
    var inspector = false

    var body: some View {
        VStack(spacing: 0) {
            RefHeaderView(model: model, header: refBody.header, opened: opened, inspector: inspector)
            Hairline()
            if !inspector, let opened, let chips = opened.stepChips {
                StepChips(chips: chips, current: opened.stepIndex, select: { i in Task { await model.step(to: i) } }, note: refBody.gatedStepNote,
                          from: opened.origin.gatedAnsweredBy)
                Hairline()
            }
            if !refBody.mergeChips.isEmpty {
                RefMergeChipsRow(chips: refBody.mergeChips)
                Hairline()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let footer = refBody.footer, !footer.isEmpty {
                Hairline()
                RefFooterView(footer: footer, gate: model.companyGate) { line in Task { await model.openInChat(line) } }
            }
        }
        .background(BrahmaTheme.bg0)
    }

    @ViewBuilder private var content: some View {
        switch refBody.content {
        case .code(let lines, let firstLine, let highlight, let hasHidden):
            CodeView(lines: lines, firstLine: firstLine, highlight: highlight, hasHidden: hasHidden)
                .refContextMenu(model: model, ref: opened?.ref, title: refBody.header.gatedTitle)
        case .diff(let diff, let live, let updated):
            // The header carries the model's chips (UNCOMMITTED, LIVE, TAINTED…); the diff draws none of its own.
            DiffView(diff: diff, gate: model.companyGate, updatedText: live ? updated : nil)
        case .changes(let key, let compare):
            LiveDiffBody(model: model, key: key, compare: compare, shownAt: opened?.ref.params["at"])
        case .file(let file, let provenance):
            FileBodyView(body: file, provenance: provenance, builtBy: Self.builtBy(provenance, handles: model.handles),
                         renderMarkdown: { await model.renderGatedMarkdown($0) }, gate: model.companyGate,
                         handoffCheck: { [canonical = opened?.ref.canonical ?? ""] in await model.handoffCheck(url: $0, canonical: canonical) },
                         discardCopy: { model.discardHandoffCopy($0) })
        case .item(let itemId):
            ItemRefBody(model: model, itemId: itemId)
        case .ask(let askId):
            AskRefBody(model: model, askId: askId)
        case .kb(let markdown, let revision, _):
            // Item 18: the messages that name the page are the footer's MENTIONED (no second list here).
            KBRefBody(model: model, markdown: markdown, revision: revision, revisions: refBody.revisions, path: opened?.ref.id,
                      section: opened?.ref.params["section"])
        case .preview(let surfaceId, let path, let viewport, let builtBy):
            PreviewRefBody(model: model, surfaceId: surfaceId, path: path, viewport: viewport, builtBy: builtBy)
        case .run(let lines, let footer):
            RunRefBody(lines: lines, footer: footer)
        case .release(let release):
            ReleaseRefBody(model: model, release: release)
        case .thread(let root, let replies):
            ThreadView(model: model, root: root, replies: replies)
        case .agentNow(let now):
            AgentNowView(model: model, now: now)
        case .fact(let answer):
            ScrollView {
                FactCardView(answer: answer, gate: model.companyGate, timeZone: model.ownerTimeZone) { ref in RefActions.openInPreview(model: model, ref: ref) }
                    .padding(BrahmaTheme.spaceS)
            }
        case .answer(_, let claims, let refs, let refNotes, let verified, let by, let concierge, let refLabels):
            ScrollView {
                // Ruling C7a-1: "Concierge" only from the model's flag, never from a name.
                AnswerClaimsView(claims: claims, gate: model.companyGate, refs: refs, refNotes: refNotes, refLabels: refLabels, verified: verified,
                                 by: RefBodies.authorLabel(by: by, concierge: concierge)) { ref in
                    Task { await model.openRef(ref, origin: opened?.origin ?? .owner) }
                }
                .padding(BrahmaTheme.spaceM)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .unavailable(let text):
            if text == "LOADING" {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RefUnavailableView(text: model.companyGate.line(text, max: 400))
            }
        }
    }

    /// The AGENT-BUILT strip's name for an agent's or an outside file ("@eng-1", the source's detail); empty for the owner's.
    static func builtBy(_ p: Provenance, handles: [String: String]) -> String {
        switch p {
        case .agent(let id): handles[id].map { "@" + $0 } ?? "an agent"
        case .external: "outside content"
        case .owner, .engine: ""
        }
    }
}

// MARK: - Header

/// The ref header: kind chip, the model's gated title and subtitle, its chips (UNCOMMITTED, LIVE, TAINTED · <reason>, REDACTED,
/// LEASED BY, AS SHARED · VIEW LATEST, HIDDEN CHARACTERS, UNVERIFIED), and the actions the model lists (icon buttons with help).
struct RefHeaderView: View {
    let model: AppModel
    let header: RefHeader
    let opened: OpenedRef?
    var inspector = false
    @State private var original: OriginalText?

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                if let opened { MonoChip(text: opened.ref.kind.shownChip, color: BrahmaTheme.accent, fill: BrahmaTheme.accent.opacity(0.15)) }
                Text(shown: model.companyGate.line(header.gatedTitle, max: 4000))
                    .font(BrahmaTheme.bodyStrong)
                    .foregroundStyle(BrahmaTheme.text0)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(shown: model.companyGate.line(header.gatedTitle, max: 4000))
                Spacer(minLength: BrahmaTheme.spaceS)
                actions
            }
            if !header.gatedSubtitle.isEmpty {
                Text(shown: model.companyGate.line(header.gatedSubtitle, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).lineLimit(1).truncationMode(.middle)
            }
            if !header.chips.isEmpty { RefChipRow(chips: header.chips) }
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .padding(.vertical, BrahmaTheme.spaceXS + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .refContextMenu(model: model, ref: opened?.ref, title: header.gatedTitle, messageId: Self.messageId(opened))
        .sheet(item: $original) { o in OriginalSheet(original: o) }
    }

    static func messageId(_ opened: OpenedRef?) -> String? {
        guard let ref = opened?.ref, ref.kind == .message || ref.kind == .thread else { return nil }
        return ref.id
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 2) {
            if let ref = opened?.ref {
                ForEach(Array(header.actions.enumerated()), id: \.offset) { _, action in button(action, ref: ref) }
            }
            if inspector {
                iconButton("rectangle.portrait.and.arrow.right", "Open in preview") { Task { await model.moveInspectorToPreview() } }
                iconButton("xmark", "Close") { model.closeInspector() }
            } else if opened != nil {
                iconButton("xmark", "Close this tab") { model.closeOpened() }
            }
        }
    }

    @ViewBuilder private func button(_ action: RefAction, ref: WorkRef) -> some View {
        switch action {
        case .copyRef:
            iconButton("doc.on.doc", "Copy ref") { RefActions.copyRef(model: model, ref: ref) }
        case .shareTo:
            iconButton("square.and.arrow.up", "Share to…") { RefSheets.shared.share = RefSheets.Share(refs: [ref]) }
        case .askToExplain:
            iconButton("questionmark.bubble", "Ask to explain") { RefActions.askToExplain(model: model, ref: ref) }
        case .saveAs:
            iconButton("arrow.down.doc", "Save As…") {
                RefActions.saveAs(model: model, ref: ref, suggested: RefActions.suggestedName(ref, title: header.gatedTitle))
            }
        case .openInChat:
            iconButton("bubble.left.and.bubble.right", "Open in chat") { Task { await model.openInChat(messageId: ref.id) } }
        case .viewOriginal:
            iconButton("eye", "View original") {
                Task {
                    guard let data = await model.viewOriginal(ref) else { return }
                    original = OriginalText(data: data)
                }
            }
        case .vouch:
            iconButton("checkmark.shield", "Vouch") { Task { await model.vouch(ref) } }
        case .purge:
            iconButton("trash", "Purge…", tint: BrahmaTheme.danger) { RefSheets.shared.purge = RefSheets.Purge(ref: ref, title: header.gatedTitle) }
        }
    }

    private func iconButton(_ symbol: String, _ help: StaticString, tint: Color = BrahmaTheme.text1, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg3))
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown: Shown.engine(help))
        .accessibilityLabel(shown: Shown.engine(help))
    }
}

/// View original's bytes (owner only, through `gatedBytes`: a vouched PDF is its flattened copy): text verbatim with markers,
/// capped; anything else as its size.
struct OriginalText: Identifiable {
    let id = UUID()
    let data: Data
    static let maxShown = 200_000
}

private struct OriginalSheet: View {
    let original: OriginalText
    @Environment(\.dismiss) private var dismiss
    /// Plan G12a: the company's gate (from the window's root).
    @Environment(\.displayGate) private var gate

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            HStack {
                CapsLabel("Original", font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
                Text(shown: Shown.engine("\(EngineToken.byteCount(Int64(original.data.count)))"))
                    .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.brahma)
            }
            if original.data.prefix(8192).contains(0) {
                RefUnavailableView(caption: .engine("BINARY"), text: .engine("Save it with Save As… to open it in another app."))
            } else {
                ScrollView {
                    RefStyle.marked(gate.show(String(decoding: original.data.prefix(OriginalText.maxShown), as: UTF8.self)))
                        .font(BrahmaTheme.monoSmall)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(BrahmaTheme.spaceS)
                }
                .background(BrahmaTheme.bg0)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(width: 620, height: 460)
        .background(BrahmaTheme.bg1)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Bodies

/// A live item diff in the OPENED tab: the CHANGES model's latest verified yield (`AppModel.changes`) through `ChangesDiffView`
/// (embedded: the header above carries the title and the model's chips; a compare change opens that compare's ref), or its
/// refusal. LIVE is drawn only over a diff the model verified.
private struct LiveDiffBody: View {
    let model: AppModel
    let key: String
    let compare: CompareMode
    /// The patch hash a show answer showed it at (`params["at"]`).
    let shownAt: String?

    var body: some View {
        if let changes = model.changes, changes.isShowing(key: key, compare: compare) {
            ChangesDiffView(model: changes, app: model, embedded: true)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                // C7c: the CHANGES tab may have moved the shared model to another item or compare meanwhile: show this one again.
                .task(id: "\(key)|\(compare)") {
                    guard let changes = model.changes, !changes.isShowing(key: key, compare: compare) else { return }
                    changes.show(key: key, compare: compare, shownAt: shownAt)
                }
        }
    }
}

/// An item ref: the 3a item sheet's read view (`ItemReadView`, its last events and "Open in backlog" to edit), over the model's
/// gated copy of the item (`AppModel.refItemCard`); the engine's words while it loads or when it can't be read.
private struct ItemRefBody: View {
    let model: AppModel
    let itemId: String
    @State private var card: RefItemCard?
    @State private var loaded = false

    var body: some View {
        Group {
            if let raw = card {
                // Plan G6: projected through the observed gate at every render, so a value stored later redraws it withheld.
                let card = raw.shown(gate: model.companyGate, timeZone: model.ownerTimeZone)
                ScrollView {
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                        ItemReadView(card: card)
                        if let events = card.detail?.events, !events.isEmpty {
                            Hairline()
                            ItemEventsView(events: events)
                        }
                        HStack {
                            Spacer()
                            Button("Open in backlog") { model.apply(raw.openTarget) }.buttonStyle(.brahma)
                        }
                    }
                    .padding(BrahmaTheme.spaceM)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if loaded {
                RefUnavailableView(text: RefBodies.shownUnavailableText)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(itemId)|\(model.work.items.first { $0.id == itemId }?.updatedAt.timeIntervalSince1970 ?? 0)") {
            card = await model.refItemCard(itemId: itemId)
            loaded = true
        }
    }
}

/// An ask ref: its Inbox card (`InboxRowCard`: the live deploy / human-task / access card, a file request's card with its drop
/// zone, or the decision card with its actions), over the model's gated row (`AppModel.refAskRow`); an ask that left the Inbox
/// says so, with "Open in Inbox".
private struct AskRefBody: View {
    let model: AppModel
    let askId: String
    @State private var card: RefAskCard?
    @State private var loaded = false

    var body: some View {
        Group {
            if let card {
                ScrollView {
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                        InboxRowCard(model: model, row: card.row, gated: card, inRefBody: true)
                        HStack {
                            Spacer()
                            Button("Open in Inbox") { model.apply(.ask(id: askId)) }.buttonStyle(.brahma)
                        }
                    }
                    .padding(BrahmaTheme.spaceS)
                }
            } else if loaded {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                    Text(verbatim: "DECIDED OR CLOSED").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    HStack {
                        Spacer()
                        Button("Open in Inbox") { model.apply(.ask(id: askId)) }.buttonStyle(.brahma)
                    }
                    Spacer(minLength: 0)
                }
                .padding(BrahmaTheme.spaceM)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(askId)|\(model.inboxRows.first { $0.isAsk(askId) }.map { "\($0.section)" } ?? "-")") {
            card = await model.refAskRow(askId: askId)
            loaded = true
        }
    }
}

/// A handbook page: the gated Markdown through `SafeMarkdown` (links inert, images never fetched), with the Handbook's revision
/// picker (item 18: the model's gated labels, newest first; a pick shows that revision here, read as the current one is) and
/// "Open in Handbook" for edits and rollbacks.
private struct KBRefBody: View {
    let model: AppModel
    let markdown: String
    let revision: String
    let revisions: [RefRevisionChoice]
    let path: String?
    let section: String?
    @State private var picked: RefKBRevision?
    @State private var refused = false

    var body: some View {
        let current = Int(revision)
        let shownNumber = picked?.revision ?? current
        VStack(spacing: 0) {
            HStack(spacing: BrahmaTheme.spaceS) {
                if revisions.isEmpty {
                    MonoChip(text: model.companyGate.line("REV " + revision), color: BrahmaTheme.text1, fill: BrahmaTheme.bg4)
                } else {
                    Menu {
                        ForEach(revisions) { r in
                            Button { pick(r.number, current: current) } label: {
                                Text(shown: model.companyGate.line(r.number == shownNumber ? r.gatedLabel + "  \u{2713}" : r.gatedLabel))
                            }
                        }
                    } label: {
                        Text(shown: model.companyGate.line("REV \(shownNumber.map(String.init) ?? revision) of \(revision)")).font(BrahmaTheme.monoSmall)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Revisions, newest first, with what each changed")
                    .accessibilityLabel("Revision")
                }
                if picked != nil {
                    StatusChip(label: model.companyGate.line("OLD REVISION · CURRENT " + revision), color: BrahmaTheme.text1).fixedSize()
                }
                if refused { WarningChip(label: "That revision can't be shown") }
                Spacer()
                if let path { Button("Open in Handbook") { model.apply(.kb(path: path)) }.buttonStyle(.brahma) }
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(height: BrahmaTheme.rowHeight + 4)
            .background(BrahmaTheme.bg2)
            Hairline()
            ScrollView {
                Text(shown: model.companyGate.markdown(picked.map { SafeMarkdown.renderPrechecked($0.gatedMarkdown) } ?? SafeMarkdown.renderPrechecked(markdown)))
                    .font(BrahmaTheme.bodyLarge)
                    .foregroundStyle(BrahmaTheme.text0)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(BrahmaTheme.spaceM)
            }
        }
        .onChange(of: markdown) { picked = nil; refused = false }
    }

    private func pick(_ number: Int, current: Int?) {
        refused = false
        guard number != current else { picked = nil; return }
        guard let path else { return }
        Task {
            let r = await model.refKBRevision(path: path, section: section, number: number)
            picked = r
            refused = r == nil
        }
    }
}

/// A preview ref (`preview:web/checkout@iphone`): the surface's page at the ref's path and viewport, inside the AGENT-BUILT strip
/// (`WebPreviewView` draws it, with `PhoneFrame` for iPhone); the surface's status while it is not serving.
private struct PreviewRefBody: View {
    let model: AppModel
    let surfaceId: String
    let path: String
    let viewport: PreviewViewport
    let builtBy: String

    var body: some View {
        switch model.previewBody(forTab: PreviewTabID.surface(surfaceId)) {
        case .web(let url, let origin, _):
            WebPreviewView(url: url, origin: origin, path: path, viewport: viewport, builtBy: model.companyGate.line(builtBy, max: 200),
                           reloadKey: model.snapshot.preview.states[surfaceId]?.commit ?? "",
                           recordWithheld: { reason in Task { try? await model.recordWebPreviewWithheld(reason) } })
        case .status(let title, let detail, _):
            // Upper-cased before the gate (the component upper-cases engine literals only).
            MonoEmptyState(model.companyGate.line(title.uppercased()), detail: detail.map { model.companyGate.line($0, max: 400) })
        default:
            MonoEmptyState("PREVIEW NOT RUNNING", detail: "Start the preview to see this page.")
        }
    }
}

/// A run's log: `TerminalPreviewView` over the lines the model parsed and gated (never re-parsed here), under the engine's footer.
private struct RunRefBody: View {
    let lines: [[AnsiSpan]]
    let footer: String

    var body: some View {
        TerminalPreviewView(lines: [], footer: footer, spans: lines)
    }
}

/// A release ref: L's release inspector (`ReleaseInspector`: Roll Back… asks first and goes through `AppModel.rollback`) over the
/// model's gated row (`AppModel.refReleaseRow`: no Open, nothing agent-written becomes a link), with "Open in Releases".
private struct ReleaseRefBody: View {
    let model: AppModel
    let release: Release

    var body: some View {
        let ref = "R-\(release.number)"
        VStack(spacing: 0) {
            // Plan G6: the gated row is computed at render through the observed gate (no Open).
            if let row = model.refReleaseRow(ref: ref) {
                ReleaseInspector(model: model, row: row)
            } else {
                RefUnavailableView(text: RefBodies.shownUnavailableText)
            }
            Hairline()
            HStack {
                Spacer()
                Button("Open in Releases") { model.apply(.release(ref: ref)) }.buttonStyle(.brahma).controlSize(.small)
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(height: BrahmaTheme.denseRowHeight + 6)
            .background(BrahmaTheme.bg2)
        }
    }
}

// MARK: - Footer and merge chips (item 18)

/// The owner's audit footer of a ref: SHARED (the messages that share or attach it), MENTIONED (that name it in their text) and
/// READ BY (recorded reads). One row of counts (it never takes the body's room); a click lists the lines, full width. Lines are
/// the model's gated strings; a message line's MESSAGE chip opens it in chat (an engine id, never a link).
struct RefFooterView: View {
    let footer: RefFooter
    /// Plan G12a: the company's gate (the footer's lines are gated final strings, drawn as `Shown`).
    let gate: DisplayGate
    let open: (RefFooterLine) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold)).foregroundStyle(BrahmaTheme.text2).frame(width: 10)
                    count("Shared", footer.shared.count)
                    count("Mentioned", footer.mentioned.count)
                    count("Read by", footer.readBy.count)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.denseRowHeight + 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(shown: expanded ? .engine("Hide who shared, mentioned and read this") : .engine("Show who shared, mentioned and read this"))
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                        section("Shared", footer.shared)
                        section("Mentioned", footer.mentioned)
                        section("Read by", footer.readBy)
                    }
                    .padding(.horizontal, BrahmaTheme.spaceS)
                    .padding(.bottom, BrahmaTheme.spaceXS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }
        }
        .background(BrahmaTheme.bg2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shared, mentioned and read by")
    }

    private func count(_ title: StaticString, _ n: Int) -> some View {
        HStack(spacing: BrahmaTheme.spaceXS) {
            CapsLabel(title)
            MonoChip(text: Shown.engine("\(n)"), color: n > 0 ? BrahmaTheme.text1 : BrahmaTheme.text2, fill: BrahmaTheme.bg3)
        }
    }

    @ViewBuilder private func section(_ title: StaticString, _ lines: [RefFooterLine]) -> some View {
        if !lines.isEmpty {
            CapsLabel(title).padding(.top, 2)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: BrahmaTheme.spaceXS) {
                    Text(shown: gate.line(line.gatedText, max: 1000)).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text1).lineLimit(1).truncationMode(.middle)
                        .help(shown: gate.line(line.gatedText, max: 1000))
                    Spacer(minLength: BrahmaTheme.spaceXS)
                    if line.messageID != nil { RefLinkChip(label: .engine("MESSAGE")) { open(line) } }
                }
            }
        }
    }
}

/// An item diff's MergeRow chips (its check, its merge request, where it stands), in the merge queue's tones.
struct RefMergeChipsRow: View {
    let chips: [RefMergeChip]
    /// Plan G12a: the company's gate (from the window's root).
    @Environment(\.displayGate) private var gate

    var body: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            CapsLabel("Merge")
            ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                StatusChip(label: chip.shownText(gate), color: MergeQueueView.toneColor(chip.tone), pulse: chip.tone == .running)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.denseRowHeight + 4)
        .background(BrahmaTheme.bg1)
    }
}
