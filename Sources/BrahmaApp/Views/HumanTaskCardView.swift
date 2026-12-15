import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// The Inbox card of a `humanTask` ask: what an agent (or the engine) needs the owner to do by hand, with numbered steps,
/// links as their title and URL as text plus Copy link (never opened from Brahma; B6 fix round 1), the editable launch post, and paste-back fields. Secret fields are `SecureField`s whose values
/// go to the owner's Keychain through `AppModel.completeHumanTask`; everything agent-written is `Text(verbatim:)`.
struct HumanTaskCardView: View {
    let model: AppModel
    let card: HumanTaskCard
    /// Rulings FW-B6-2/3: the gated copy (Inbox or ref body) withholds the post text or a field prefix: the post is shown as
    /// text, the paste-back fields and Done / Can't do… are left out, and the card says to decide it with the CLI.
    var readOnly = false
    @State private var values: [String: String] = [:]
    @State private var editedPost = ""
    @State private var validation: String?
    @State private var showDecline = false
    @State private var declineNote = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            header
            if !card.gatedReason.isEmpty { verbatim(card.gatedReason, color: BrahmaTheme.text1) }
            if !card.gatedSteps.isEmpty { steps }
            if !card.links.isEmpty { links }
            if let postText = card.gatedPostText {
                if readOnly {
                    CapsLabel("Post text")
                    verbatim(postText, color: BrahmaTheme.text0)
                } else {
                    post
                }
            }
            if !card.fields.isEmpty, !readOnly { fields }
            if let caption = card.gatedCaption {
                GatedText(gate.line(caption, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if readOnly { HiddenDetailsNotice(model: model, open: card.openTarget, ref: card.gatedRef, kind: .humanTask) } else { controls }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
        .onAppear { if editedPost.isEmpty { editedPost = card.postDraft(gate)?.text ?? "" } }
    }

    /// G6–G9 fix round 1: the card's header and links draw through the company's observed gate.
    private var gate: DisplayGate { model.companyGate }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line("HUMAN TASK · " + card.gatedRef, max: 400)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                WarningChip(label: "Needs you")
                Spacer(minLength: 0)
            }
            Text(shown: gate.line(card.gatedTitle, max: 400)).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0).textSelection(.enabled)
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line("from " + card.gatedRequester, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                if let key = card.gatedItemKey {
                    Text(verbatim: "·").foregroundStyle(BrahmaTheme.text2)
                    Text(shown: gate.line(key, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                }
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 3) {
            CapsLabel("Steps")
            ForEach(Array(card.gatedSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                    Text(shown: Shown.engine("\(index + 1).")).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text2).frame(width: 22, alignment: .trailing)
                    verbatim(step, color: BrahmaTheme.text0)
                }
            }
        }
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 3) {
            CapsLabel("Links")
            ForEach(Array(card.links.enumerated()), id: \.offset) { _, link in
                HStack(spacing: BrahmaTheme.spaceS) {
                    Text(shown: gate.line(link.title, max: 400)).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).lineLimit(1)
                    // B6 fix round 1: an agent-supplied link is inert text, never opened from Brahma; the owner copies it and decides.
                    Text(shown: gate.line(link.url, max: 4000)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 0)
                    if !link.url.isEmpty {
                        Button("Copy link") {
                            // Plan G9 (D8): a link holding a value copies nothing (and beeps). G6–G9 fix round 1: so does one
                            // the gate would cut or alter (hidden characters, odd white space): it is copied exactly or not at all.
                            let shown = gate.exact(link.url, max: 4000)
                            Task { await Pasteboard.copy(shown, model: model) }
                        }
                        .buttonStyle(.brahma)
                        .help(shown: gate.line(link.url, max: 4000))
                    }
                }
            }
        }
    }

    private var post: some View {
        VStack(alignment: .leading, spacing: 3) {
            CapsLabel("Post text")
            // Re-review 2, I-D: an editor can't show markers, so a post holding hidden or bidi characters is also shown marked.
            if card.postHasHidden, let postText = card.gatedPostText {
                Text(verbatim: "This post holds hidden characters, shown here as markers:").font(BrahmaTheme.monoSmall)
                    .foregroundStyle(BrahmaTheme.warning)
                verbatim(postText, color: BrahmaTheme.text1)
            }
            TextEditor(text: $editedPost)
                .font(BrahmaTheme.body)
                .foregroundStyle(BrahmaTheme.text0)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 60, maxHeight: 160)
                .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg0))
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1))
            Text(verbatim: "You post this from your own account; the engine never sends it.")
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            ForEach(Array(card.fields.enumerated()), id: \.offset) { _, field in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: BrahmaTheme.spaceXS) {
                        CapsLabel(gate.line((field.label + (field.required ? "" : " (optional)")).uppercased()))
                        if let prefix = field.prefix {
                            Text(shown: gate.line("· starts with " + prefix)).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                        }
                    }
                    if field.isSecret {
                        SecureField(shown: card.shownLabel(field, gate: gate), text: binding(field.name), prompt: Text(shown: field.prefix.map { gate.line($0 + "…") } ?? .engine("Paste the key")))
                            .brahmaField()
                        Text(verbatim: "Saved to your Keychain. Test keys are given to agents; other keys stay with the engine.")
                            .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    } else {
                        TextField(shown: card.shownLabel(field, gate: gate), text: binding(field.name), prompt: Text(shown: field.kind == .url ? .engine("https://…") : .engine("Paste the value")))
                            .font(BrahmaTheme.mono)
                            .brahmaField()
                    }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if let validation {
            GatedText(gate.line(validation, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: BrahmaTheme.spaceS) {
            Button("Done") { done() }.buttonStyle(.brahmaPrimary).disabled(busy)
            Button("Can't do…") { showDecline = true }.buttonStyle(.brahma).disabled(busy)
                .popover(isPresented: $showDecline, arrowEdge: .bottom) { declinePopover }
            Spacer()
        }
    }

    private var declinePopover: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(gate.line("CAN'T DO " + card.gatedRef))
            Text(verbatim: "The requester is told the task was declined, with your note.")
                .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).fixedSize(horizontal: false, vertical: true)
            TextField("Why", text: $declineNote, prompt: Text(verbatim: "Note (required)")).brahmaField()
            HStack {
                Spacer()
                Button("Cancel") { showDecline = false }.buttonStyle(.brahma)
                Button("Decline") {
                    showDecline = false
                    run { await model.declineHumanTask(askId: card.askID, note: declineNote) }
                }
                .buttonStyle(.brahmaPrimary)
                .disabled(declineNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(width: 320)
        .background(BrahmaTheme.bg1)
    }

    private func done() {
        // Secret entries leave `values` here, whether the form validates or not (not kept in view state).
        let form = HumanTaskForm.make(card, values: &values, editedPost: editedPost)
        if let message = form.validate(card) {
            validation = message
            return
        }
        validation = nil
        run { await model.completeHumanTask(askId: card.askID, form: form) }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }

    /// Re-review 2, I-D: agent text verbatim with every hidden or bidi character a visible marker (`RefStyle.marked`).
    private func verbatim(_ s: CompanyText, color: Color) -> some View {
        RefStyle.marked(gate.show(s), color: color).font(BrahmaTheme.body).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
