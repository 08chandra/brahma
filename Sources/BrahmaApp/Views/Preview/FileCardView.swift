import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// A file the app does not render (Plan 4a Task 9a, A6): CAD, and models too large to read in process. A `Panel` with the
/// name, kind (`CAD`), size and who published it, and "Open in…", which hands the owner's default app a vetted copy of the
/// file through `OpenInHandoff` (Task 9c): the entry is opened without following links at click time, refused when it is a
/// link, a bundle, executable or of a launch-capable type, and otherwise copied from that descriptor into the engine-only
/// `<home>/run/open-in` folder; `NSWorkspace` only ever sees the copy. A refusal shows under the button, engine-written.
/// Plan G11: the name and the publisher are agent-controlled, drawn through the company's gate (`ShownFileCard`).
struct FileCardView: View {
    let name: String
    let kind: ArtifactKind
    let bytes: Int64
    let publishedBy: String
    let url: URL
    /// The company's gate (a refusal can name an extension or a reason the file system gave).
    var gate: DisplayGate = .unread
    /// Plan G9: the hand-off check (G6–G9 fix round 1: it also writes the copy from the bytes it scanned). Unwired, nothing
    /// is handed over.
    var handoffCheck: @MainActor (URL) async -> HandoffCheck = { _ in HandoffCheck(verdict: .refused(.engine("Not opened: this file can't be checked"))) }
    /// Removes a check's copy that was not handed over (`AppModel.discardHandoffCopy`).
    var discardCopy: @MainActor (HandoffCheck?) -> Void = { _ in }
    /// The check said the file holds a stored value: the owner is asked (Cancel is the default, and discards the copy).
    /// G re-review minors: the question, the view's presence and what was handed over (`HandoffQuestion`).
    @State private var question = HandoffQuestion()
    /// Why the last "Open in…" was refused (engine-written), or nil.
    @State private var refusal: Shown?
    @State private var opening = false

    var body: some View {
        Panel(title: "File") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                let card = ShownFileCard.make(name: name, kind: kind, bytes: bytes, publishedBy: publishedBy, gate: gate)
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Name", value: card.name, mono: true),
                    KeyValueRow(label: "Kind", value: card.kind, mono: true),
                    KeyValueRow(label: "Size", value: card.size, mono: true),
                    KeyValueRow(label: "Published by", value: card.publishedBy),
                ])
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(shown: card.accessibilityLabel)
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button { openInDefaultApp() } label: {
                        Label("Open in…", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.brahma)
                    .disabled(opening)
                    .help("Open a vetted copy with the default app for this file")
                    Text(verbatim: "Not rendered here")
                        .font(BrahmaTheme.monoTiny)
                        .foregroundStyle(BrahmaTheme.text2)
                    Spacer(minLength: 0)
                }
                if let refusal {
                    GatedText(refusal)
                        .font(BrahmaTheme.monoTiny)
                        .foregroundStyle(BrahmaTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(BrahmaTheme.spaceL)
        .frame(maxWidth: 420, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // G re-review minor: "Open anyway" carries the check the dialog presented (`presenting:`), so it never depends on
        // SwiftUI running the button before the binding's setter; the setter's discard waits a turn and skips a handed-over copy.
        .confirmationDialog("Open a file that holds a stored secret?",
                            isPresented: Binding(get: { question.asking != nil }, set: { if !$0 { dismissOpenQuestion() } }),
                            presenting: question.asking) { pending in
            Button("Open anyway", role: .destructive) {
                if let copy = question.openAnyway(pending) { open(copy) }
            }
            Button("Cancel", role: .cancel) {
                if question.cancel(pending) { discardCopy(pending) }
            }
                .keyboardShortcut(.defaultAction)
        } message: { pending in
            Text(shown: pending.verdict.holdsMessage)
        }
        .onAppear { question.appeared() }
        // Re-review minor: the copy is discarded whenever the question goes away unanswered (Cancel, Escape, the view leaving).
        .onDisappear { discardCopy(question.disappeared()) }
    }

    /// The copy is made off the main actor; `NSWorkspace` is given the copy on it. The data home is the process's
    /// (`BrahmaPaths.fromEnvironment()`, as the app's boot resolved it).
    private func openInDefaultApp() {
        guard !opening else { return }
        opening = true
        refusal = nil
        Task { @MainActor in
            let checked = await handoffCheck(url)
            opening = false
            // G re-review minor: a check completing after the card has gone discards its copy at once.
            switch question.completed(checked) {
            case .open(let copy): open(copy)
            case .ask, .nothing: break
            case .refused(let why): refusal = why
            case .discard(let gone): discardCopy(gone)
            }
        }
    }

    /// Re-review minor: the question went away unanswered (Cancel, Escape, the card leaving): its copy is discarded.
    /// G re-review minor: the discard waits a turn, so an "Open anyway" SwiftUI runs after this setter still hands it over.
    private func dismissOpenQuestion() {
        guard let pending = question.dismissed() else { return }
        Task { @MainActor in
            if question.shouldDiscard(pending) { discardCopy(pending) }
        }
    }

    /// The copy the check wrote (from the bytes it scanned) goes to the default app; the original never does.
    private func open(_ copy: URL) {
        if !NSWorkspace.shared.open(copy) { refusal = gate.line(OpenInHandoff.message(.noApp), max: 400) }
    }
}
