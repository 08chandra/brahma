import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// A file the app does not render (Plan 4a Task 9a, A6): CAD, and models too large to read in process. A `Panel` with the
/// name, kind (`CAD`), size and who published it, and "Open in…", which hands the owner's default app a vetted copy of the
/// file through `OpenInHandoff` (Task 9c): the entry is opened without following links at click time, refused when it is a
/// link, a bundle, executable or of a launch-capable type, and otherwise copied from that descriptor into the engine-only
/// `<home>/run/open-in` folder; `NSWorkspace` only ever sees the copy. A refusal shows under the button, engine-written.
/// The name is agent-controlled (`Text(verbatim:)` through `KeyValueGrid`).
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
    @State private var asking: HandoffCheck?
    /// Why the last "Open in…" was refused (engine-written), or nil.
    @State private var refusal: Shown?
    @State private var opening = false

    var body: some View {
        Panel(title: "File") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Name", value: name, mono: true),
                    KeyValueRow(label: "Kind", value: kind.rawValue.uppercased(), mono: true),
                    KeyValueRow(label: "Size", value: ByteCount.string(bytes), mono: true),
                    KeyValueRow(label: "Published by", value: publishedBy.isEmpty ? "—" : publishedBy),
                ])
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
        .confirmationDialog("Open a file that holds a stored secret?",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { dismissOpenQuestion() } })) {
            Button("Open anyway", role: .destructive) {
                let copy = asking?.copy
                asking = nil
                if let copy { open(copy) }
            }
            Button("Cancel", role: .cancel) {
                dismissOpenQuestion()
            }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(shown: asking?.verdict.holdsMessage ?? .empty)
        }
        // Re-review minor: the copy is discarded whenever the question goes away unanswered (Cancel, Escape, the view leaving).
        .onDisappear { dismissOpenQuestion() }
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
            switch checked.verdict {
            case .clean: if let copy = checked.copy { open(copy) }
            case .holds: asking = checked
            case .refused(let why): refusal = why
            }
        }
    }

    /// Re-review minor: the question went away unanswered (Cancel, Escape, the card leaving): its copy is discarded.
    private func dismissOpenQuestion() {
        guard let pending = asking else { return }
        asking = nil
        discardCopy(pending)
    }

    /// The copy the check wrote (from the bytes it scanned) goes to the default app; the original never does.
    private func open(_ copy: URL) {
        if !NSWorkspace.shared.open(copy) { refusal = gate.line(OpenInHandoff.message(.noApp), max: 400) }
    }
}
