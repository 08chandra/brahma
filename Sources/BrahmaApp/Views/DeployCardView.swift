import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The Inbox card of a `deploy` ask: the release, main's health and the exact engine-composed commands the owner approves.
/// Approval goes through `AppModel.approveDeploy` (`ownerDecide`); the engine then runs exactly these commands once.
struct DeployCardView: View {
    let model: AppModel
    let card: DeployCard
    /// Rulings FW-B6-2/3: the gated copy (Inbox or ref body) withholds the commands: no Approve or Reject, only the notice.
    var readOnly = false
    @State private var note = ""
    @State private var showReject = false
    @State private var busy = false

    /// Plan G12a: the card's text through the company's observed gate.
    private var gate: DisplayGate { model.companyGate }
    private var mainRed: Bool { card.mainHealth.tone == .bad }

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line("DEPLOY · " + card.gatedRef)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                DangerChip(label: "High risk · reserved")
                Spacer(minLength: 0)
            }
            GatedText(model.companyGate.line(card.gatedTitle, max: 400)).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0).textSelection(.enabled)
            KeyValueGrid(rows: [
                KeyValueRow(label: "Version", value: gate.line(card.gatedVersion), mono: true),
                KeyValueRow(label: "Commit", value: gate.line(card.gatedCommit), mono: true),
                KeyValueRow(label: "Provider", value: gate.line(card.gatedProvider)),
                KeyValueRow(label: "Proposed by", value: gate.line(card.gatedProposer), mono: true),
            ])
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel("Main")
                StatusChip(label: model.companyGate.line(card.mainHealth.gatedTitle.uppercased()), color: PreviewPane<EmptyView>.toneColor(card.mainHealth.tone),
                           pulse: card.mainHealth.tone == .busy)
            }
            CapsLabel("Commands")
            MonoBlock(text: model.companyGate.show(card.gatedCommands), maxHeight: 180)
            Text(shown: gate.line("Smoke: " + card.gatedSmokeLine)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
            if readOnly {
                HiddenDetailsNotice(model: model, open: card.openTarget, ref: card.gatedRef, kind: .deploy)
            } else {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Approve & Deploy") { run { await model.approveDeploy(askId: card.askID) } }
                        .buttonStyle(.brahmaPrimary)
                        .disabled(busy || mainRed)
                        .help(shown: mainRed ? .engine("main is red") : .engine("The engine runs exactly these commands once"))
                    Button("Reject…") { showReject = true }
                        .buttonStyle(.brahma)
                        .disabled(busy)
                        .popover(isPresented: $showReject, arrowEdge: .bottom) { rejectPopover }
                    Spacer()
                }
                Text(verbatim: "The engine runs exactly these commands once. Your token stays in the Keychain.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
    }

    private var rejectPopover: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(model.companyGate.line("REJECT " + card.gatedRef))
            TextField("Why", text: $note, prompt: Text(verbatim: "Note for DevOps (optional)"), axis: .vertical).lineLimit(1...4).brahmaField()
            HStack {
                Spacer()
                Button("Cancel") { showReject = false }.buttonStyle(.brahma)
                Button("Reject") {
                    showReject = false
                    run { await model.rejectDeploy(askId: card.askID, note: note) }
                }
                .buttonStyle(.brahmaPrimary)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(width: 320)
        .background(BrahmaTheme.bg1)
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
