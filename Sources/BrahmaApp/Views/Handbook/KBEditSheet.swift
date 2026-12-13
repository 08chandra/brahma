import SwiftUI
import BrahmaAppModel

/// The owner's page editor: the whole page in a mono `TextEditor`, saved on the revision it was opened at. A conflict (the
/// page changed meanwhile) or any refusal shows the Store's text, exactly, and the sheet stays open with the edit. On a
/// tainted page the save is an explicit vouch (the owner's whole-page write clears the taint): a `warning` chip says so and
/// the button reads `Save and vouch`.
struct KBEditSheet: View {
    let handbook: HandbookModel
    let path: String
    let baseRevision: Int
    let close: () -> Void
    @State private var text: String
    @State private var saving = false
    /// Plan G10: the page opened redacted (it held a stored value): the notice line shows. Fix round 1 (minor): by the gate
    /// (`RedactedDraft.heldValue`), not by placeholders the engine wrote at write time.
    @State private var redacted: Bool
    /// Final fix wave (MUST 2, D6): the gate is unread (paused) or the text holds a value it can't redact (locked): the draft
    /// stays in this view, hidden behind the engine's notice, and Save is off. Nil: editing.
    @State private var hold: HandbookModel.EditorGate?

    /// Plan G10 (D6): `initial` is `HandbookModel.editDraft`: the page, or the page with each stored value as
    /// `[redacted NAME]`. The stored value never enters this view's state.
    init(handbook: HandbookModel, path: String, baseRevision: Int, initial: RedactedDraft, close: @escaping () -> Void) {
        self.handbook = handbook
        self.path = path
        self.baseRevision = baseRevision
        self.close = close
        _redacted = State(initialValue: initial.heldValue)
        _text = State(initialValue: initial.text)
    }

    /// Plan G10: Save is disabled while a placeholder is left (the model refuses it too), and says why.
    private var placeholdersLeft: [String] { RedactedDraft.remaining(in: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel("Edit page")
                GatedText(handbook.shownText("kb:\(path) · REV \(baseRevision)")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                    .lineLimit(1).truncationMode(.middle)
            }
            if handbook.editVouches {
                // A `warning` chip with the text as written (StatusChip would upper-case it).
                Text(shown: HandbookModel.shownEditVouchNotice)
                    .font(BrahmaTheme.label)
                    .foregroundStyle(BrahmaTheme.warning)
                    .padding(.horizontal, 6)
                    .frame(height: BrahmaTheme.chipHeight)
                    .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.warning.opacity(0.15)))
                    .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.warning, lineWidth: 1))
                    .fixedSize()
            }
            if redacted {
                Text(shown: .engine("This page holds a stored secret's value, shown as [redacted NAME]. Remove or replace each placeholder to save: the value is never put back."))
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = hold?.notice {
                Text(shown: notice)
                    .font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 360, alignment: .topLeading)
                    .padding(BrahmaTheme.spaceXS)
                    .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg2))
            } else {
                TextEditor(text: $text)
                    .font(BrahmaTheme.mono)
                    .foregroundStyle(BrahmaTheme.text0)
                    .scrollContentBackground(.hidden)
                    .padding(BrahmaTheme.spaceXS)
                    .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg2))
                    .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1))
                    .frame(minHeight: 360)
            }
            if hold == nil, !placeholdersLeft.isEmpty {
                GatedText(handbook.shownText(RedactedDraft.refusal(placeholdersLeft)))
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = handbook.shownError {
                GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(shown: .engine("Sections marked [restricted] stay restricted. Secrets are refused."))
                    .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                Spacer()
                Button("Cancel", role: .cancel) {
                    handbook.dismissError()
                    close()
                }
                .buttonStyle(.brahma)
                .keyboardShortcut(.cancelAction)
                Button(shown: handbook.shownSaveTitle) {
                    saving = true
                    Task {
                        let ok = await handbook.save(edit: text, baseRevision: baseRevision)
                        saving = false
                        if ok { close() }
                    }
                }
                .buttonStyle(.brahmaPrimary)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(saving || handbook.isWorking || hold != nil || !placeholdersLeft.isEmpty)
            }
        }
        .padding(BrahmaTheme.spaceL)
        .frame(width: 720, height: 520)
        .background(BrahmaTheme.bg1)
        .onAppear { handbook.dismissError() }
        // Fix round 1 (MUST 2): a value stored while the editor is open: the text is redacted again through the new gate.
        // Final fix wave (D6): it never closes on its own. Unread values pause it (the draft kept, hidden); a value it can't
        // redact locks it; it resumes when the gate reads and redacts again.
        .onChange(of: handbook.gateToken) { _, _ in
            switch handbook.editorGate(text) {
            case .editable(let draft):
                if draft.text != text { text = draft.text }
                if draft.heldValue { redacted = true }
                hold = nil
            case let other:
                hold = other
            }
        }
    }
}
