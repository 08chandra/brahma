import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// The ARTIFACTS tab (Plan 4a Task 9a): a header with the picker (`AR-<n> <title>`, the ref in mono), the kind chip, the
/// provenance chip (`BY @<handle>` or `BY YOU`) and "Reveal in Finder", then the artifact's body. Plan G4 (H4): the body is
/// the model's `AR-<n>` render (`AppModel.artifactBody`: the bytes through `Store.gatedBytes` into a per-open confined copy),
/// redone when the artifact or the company's gate changes; no workspace URL reaches this view. When the model says a pinned artifact was deleted (`artifactNotice`), that shows beside the picker,
/// with the list and picker still usable. Titles are agent-controlled (`Text(verbatim:)`).
///
/// "Reveal in Finder" (Task 9c fix round 1) reveals the vetted 0600 copy `OpenInHandoff` makes, through the same seam as the
/// file card's "Open in…" (`openCopy`, Finder as the opener, any artifact kind): Finder is never pointed at the agent's path. An
/// entry that fails the vetting (a link, a bundle, an execute bit, a launch-capable name) has the button disabled, with the
/// engine-written reason as its help and a chip beside it.
///
/// Scripts (final review C1): an agent's, an outside or a tainted HTML artifact runs without scripts until the owner presses
/// "Enable scripts for this artifact" here (`AppModel.setArtifactScripts`); a `SCRIPTS OFF`/`SCRIPTS ON` chip says which. The
/// body is made again when that changes.
struct ArtifactPreviewView: View {
    let artifact: Artifact
    let all: [Artifact]
    let model: AppModel
    /// Why the entry cannot be revealed right now (engine-written), or nil; re-vetted when the entry changes.
    @State private var revealRefusal: Shown?
    @State private var revealing = false
    /// G6–G9 fix round 1: the reveal check found a stored value; the owner is asked (Cancel discards the copy).
    /// G re-review minors: the reveal question, the view's presence and what was handed over (`HandoffQuestion`).
    @State private var revealQuestion = HandoffQuestion()
    /// The model's render of `AR-<n>`, and the key it was made for.
    @State private var rendered: (key: ArtifactBodyKey, body: RefBody)?

    private var key: ArtifactBodyKey { model.artifactBodyKey(artifact) }

    private var fileBody: FileBody? {
        guard let rendered, model.artifactBodyIsCurrent(rendered.key, for: artifact), case .file(let fb, _) = rendered.body.content else { return nil }
        return fb
    }

    /// "@eng-1" for an agent's artifact, "you" for the owner's.
    private var byHandle: String {
        switch artifact.provenance {
        case .owner: "you"
        case .engine: "engine"
        case .agent(let id): "@" + (model.handles[id] ?? id)
        case .external(let detail): detail
        }
    }

    private var provenanceChip: String { artifact.provenance == .owner ? "BY YOU" : "BY " + byHandle }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // G re-review minor: "Reveal anyway" carries the presented check (`presenting:`); see `FileCardView`.
        .confirmationDialog("Reveal a file that holds a stored secret?",
                            isPresented: Binding(get: { revealQuestion.asking != nil }, set: { if !$0 { dismissRevealQuestion() } }),
                            presenting: revealQuestion.asking) { pending in
            Button("Reveal anyway", role: .destructive) {
                if let copy = revealQuestion.openAnyway(pending) { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
            }
            Button("Cancel", role: .cancel) {
                if revealQuestion.cancel(pending) { model.discardHandoffCopy(pending) }
            }
                .keyboardShortcut(.defaultAction)
        } message: { pending in
            Text(shown: pending.verdict.holdsMessage)
        }
        .onAppear { revealQuestion.appeared() }
        // Re-review minor: the copy is discarded whenever the question goes away unanswered (Cancel, Escape, the view leaving).
        .onDisappear { model.discardHandoffCopy(revealQuestion.disappeared()) }
        .task(id: key) {
            let key = self.key
            let body = await model.artifactBody(artifact)
            if !Task.isCancelled { rendered = (key, body) }
        }
    }

    @ViewBuilder private var content: some View {
        // G fix round 1 (S3): the whole key (the gate's token included) must be the current one; a body made before a value
        // was stored is never drawn, the tab shows progress while it renders again.
        if let rendered, model.artifactBodyIsCurrent(rendered.key, for: artifact) {
            switch rendered.body.content {
            case .file(let fb, _):
                FileBodyView(body: fb, provenance: artifact.provenance, builtBy: byHandle, publishedBy: byHandle,
                             phoneFrameOverride: model.phoneFrameOverride[artifact.id],
                             onPhoneFrame: { model.setPhoneFrame($0, artifactId: artifact.id) },
                             scripts: model.artifactScriptsEnabled(artifact),
                             renderMarkdown: { await model.renderGatedMarkdown($0) },
                             gate: model.displayGate(for: artifact.companyId),
                             handoffCheck: { [canonical = artifact.ref] in await model.handoffCheck(url: $0, canonical: canonical) },
                             discardCopy: { model.discardHandoffCopy($0) })
                    .id(fb.url)
            case .code(let lines, let firstLine, let highlight, let hasHidden):
                CodeView(lines: lines, firstLine: firstLine, highlight: highlight, hasHidden: hasHidden)
            case .unavailable(let text):
                // The engine's words, already through the gate (`RefBodies`).
                RefUnavailableView(text: model.displayGate(for: artifact.companyId).line(text, max: 400))
            default:
                RefUnavailableView(text: RefBodies.shownUnavailableText)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    /// The full row when it fits the pane, else one without the chips' captions and the Finder button's title.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(compact: false)
            headerRow(compact: true)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .padding(.vertical, BrahmaTheme.spaceXS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
    }

    private func headerRow(compact: Bool) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            picker(compact: compact)
            StatusChip(themeLabel: ThemeText(engine: "\(EngineToken.artifactKind(artifact.kind))"), color: BrahmaTheme.text2)
            StatusChip(label: model.displayGate(for: artifact.companyId).line(provenanceChip), color: artifact.provenance == .owner ? BrahmaTheme.accent : BrahmaTheme.text1)
            if let notice = model.artifactNotice {
                WarningChip(label: "ARTIFACT DELETED")
                if !compact {
                    Text(shown: model.displayGate(for: artifact.companyId).line(notice, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if model.artifactScriptsNeedOwner(artifact) { scriptsToggle(compact: compact) }
            if let url = fileBody?.url {
                if let revealRefusal, !compact {
                    GatedText(revealRefusal).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.warning).lineLimit(1)
                }
                Button { reveal(url) } label: {
                    Label("Reveal in Finder", systemImage: "folder").labelStyle(compact ? AnyLabelStyle.iconOnly : .titleAndIcon)
                }
                .buttonStyle(.brahma)
                .fixedSize()
                .disabled(revealRefusal != nil || revealing)
                .help(shown: revealRefusal ?? .engine("Reveal a vetted copy in Finder"))
                .task(id: url) {
                    let gate = model.displayGate(for: artifact.companyId)
                    revealRefusal = OpenInHandoff.vet(url, kinds: nil).map { gate.line(OpenInHandoff.message($0), max: 400) }
                }
            }
        }
    }

    /// The owner's per-artifact scripts switch: a chip with the state, then a small bordered button that flips it; its help
    /// says what turning scripts on means (engine-written). In the compact row only the button shows (its outlined or filled
    /// icon is the state), so the kind and provenance chips keep their room.
    @ViewBuilder private func scriptsToggle(compact: Bool) -> some View {
        let on = model.artifactScriptsEnabled(artifact)
        if !compact {
            StatusChip(label: on ? ArtifactScripts.shownOnChip : ArtifactScripts.shownOffChip, color: on ? BrahmaTheme.warning : BrahmaTheme.text2)
        }
        let title = on ? ArtifactScripts.shownDisableTitle : ArtifactScripts.shownEnableTitle
        Button { model.setArtifactScripts(!on, artifact: artifact) } label: {
            Label(title, systemImage: on ? "curlybraces.square.fill" : "curlybraces.square")
                .labelStyle(compact ? AnyLabelStyle.iconOnly : .titleAndIcon)
        }
        .buttonStyle(.brahma)
        .fixedSize()
        .help(shown: on ? title : ArtifactScripts.shownWarning)
        .accessibilityLabel(shown: title)
    }

    /// G6–G9 fix round 1: the reveal goes through the hand-off check (`AppModel.handoffCheck`, any artifact kind): the copy is
    /// written from the bytes the gate scanned, Finder is pointed at that copy (never the agent's path), and a file holding a
    /// stored value asks first (Cancel the default).
    private func reveal(_ url: URL) {
        guard !revealing else { return }
        revealing = true
        Task { @MainActor in
            let checked = await model.handoffCheck(url: url, canonical: artifact.ref, kinds: nil)
            revealing = false
            // G re-review minor: a check completing after the view has gone discards its copy at once.
            switch revealQuestion.completed(checked) {
            case .open(let copy): NSWorkspace.shared.activateFileViewerSelecting([copy])
            case .ask, .nothing: break
            case .refused(let why): revealRefusal = why
            case .discard(let gone): model.discardHandoffCopy(gone)
            }
        }
    }

    /// Re-review minor: the question went away unanswered (Cancel, Escape, the view leaving): its copy is discarded.
    /// G re-review minor: the discard waits a turn, so a "Reveal anyway" SwiftUI runs after this setter still hands it over.
    private func dismissRevealQuestion() {
        guard let pending = revealQuestion.dismissed() else { return }
        Task { @MainActor in
            if revealQuestion.shouldDiscard(pending) { model.discardHandoffCopy(pending) }
        }
    }

    /// The artifact list, newest first: `AR-<n>` in mono, then the title. A pick goes through `AppModel.selectArtifact`.
    private func picker(compact: Bool) -> some View {
        Menu {
            ForEach(all) { a in
                Button { model.selectArtifact(a) } label: {
                    HStack(spacing: BrahmaTheme.spaceS) {
                        if a.id == artifact.id { Image(systemName: "checkmark") }
                        Text(shown: model.displayGate(for: a.companyId).line(a.ref)).font(BrahmaTheme.mono) + Text(shown: model.displayGate(for: a.companyId).line("  " + a.title, max: 400))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(shown: model.displayGate(for: artifact.companyId).line(artifact.ref)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                if !compact {
                    Text(shown: model.displayGate(for: artifact.companyId).line(artifact.title, max: 400)).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: 260, alignment: .leading)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(BrahmaTheme.text2)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: BrahmaTheme.chipHeight)
            .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg4))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(shown: model.companyGate.line("\(artifact.ref) · \(artifact.title)", max: 400))
        .accessibilityLabel(shown: model.companyGate.line("Artifact \(artifact.ref), \(artifact.title)", max: 400))
    }
}
