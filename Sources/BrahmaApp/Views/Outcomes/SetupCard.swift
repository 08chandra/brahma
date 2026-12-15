import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O16 (spec §6.7, E2): the setup card above Mission Control's split. Six derived stages, the next one marked;
/// each not-done stage opens where its move is made. Hidden once dismissed; when all are done, one "Setup complete" line for
/// seven days. Every text is a `Shown` from `SetupModel.rows(gate:)`.
struct SetupCardView: View {
    let model: AppModel
    @State private var setup: SetupModel?
    @State private var busy = false

    var body: some View {
        // A VStack, not a Group: an empty Group has no view for `.task` to run on, so the first read would never happen.
        VStack(spacing: 0) {
            if let setup, let rows = setup.rows(gate: model.companyGate) {
                switch rows.visibility {
                case .full: full(rows, setup: setup)
                case .completeLine: completeLine(setup)
                case .hidden: EmptyView()
                }
            }
        }
        // Reread on a company or Inbox change (a stage's ask decided) and every 30 s while shown.
        .task(id: SetupCardView.Key(company: model.selectedCompany?.id, inbox: NextModel.refreshKey(model))) {
            let m = setup ?? SetupModel(app: model)
            if setup == nil { setup = m }
            while !Task.isCancelled {
                await m.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private struct Key: Equatable {
        let company: EntityID?
        let inbox: NextModel.RefreshKey
    }

    private func full(_ rows: SetupRows, setup: SetupModel) -> some View {
        Panel(title: SetupModel.title, accessory: {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: Shown.engine("\(rows.doneCount) of \(rows.stages.count) done"))
                    .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                Button("Hide") { hide(setup) }.buttonStyle(.brahma).disabled(busy)
                    .accessibilityLabel("Hide the setup checklist")
            }
        }) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows.stages) { stage in row(stage) }
            }
        }
    }

    private func row(_ stage: SetupRow) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            Image(systemName: stage.isDone ? "checkmark.circle.fill" : stage.isNext ? "arrow.right.circle.fill" : "circle")
                .foregroundStyle(stage.isDone ? BrahmaTheme.success : stage.isNext ? BrahmaTheme.accent : BrahmaTheme.text2)
                .frame(width: 16)
                // Final review half B: the icon is the stage's state; VoiceOver reads it in words.
                .accessibilityLabel(shown: stage.isDone ? Shown.engine("Done") : stage.isNext ? Shown.engine("Next") : Shown.engine("Not done"))
            Text(shown: stage.tag).font(BrahmaTheme.monoTiny)
                .foregroundStyle(stage.isNext ? BrahmaTheme.accent : BrahmaTheme.text2).frame(width: 40, alignment: .leading)
            Text(shown: stage.title).font(BrahmaTheme.bodyStrong)
                .foregroundStyle(stage.isDone ? BrahmaTheme.text1 : BrahmaTheme.text0).frame(width: 110, alignment: .leading)
            StatusChip(label: stage.actor, color: stage.isDone ? BrahmaTheme.text2 : BrahmaTheme.ready)
            Text(shown: stage.detail).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                .fixedSize(horizontal: false, vertical: true)
            if let note = stage.note { WarningChip(label: note) }
            Spacer(minLength: 0)
            if !stage.isDone, let target = stage.target {
                Button("Open") { model.apply(target) }.buttonStyle(stage.isNext ? .brahmaPrimary : .brahma)
                    .accessibilityLabel("Open ", shown: stage.title)
            }
        }
        .padding(.vertical, 3)
    }

    private func completeLine(_ setup: SetupModel) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            Image(systemName: "checkmark.seal.fill").foregroundStyle(BrahmaTheme.success).accessibilityHidden(true)
            Text(shown: SetupModel.complete).font(BrahmaTheme.bodyStrong).foregroundStyle(BrahmaTheme.text0)
            Spacer(minLength: 0)
            Button("Hide") { hide(setup) }.buttonStyle(.brahma).disabled(busy)
                .accessibilityLabel("Hide the setup checklist")
        }
        .padding(BrahmaTheme.spaceS)
        .background(BrahmaTheme.bg1)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }

    private func hide(_ setup: SetupModel) {
        busy = true
        Task { await setup.dismiss(); busy = false }
    }
}

/// Plan O Task O16: Settings' toggle for the setup card (round 2: a real toggle, read from the card's state; turning it on
/// after the complete line expired shows that line again).
struct SetupRestorePanel: View {
    let model: AppModel
    @State private var setup: SetupModel?
    @State private var busy = false

    var body: some View {
        Panel(title: SetupModel.title) {
            HStack {
                Toggle(isOn: Binding(get: { setup?.isShown ?? false }, set: { on in
                    guard let setup else { return }
                    busy = true
                    Task { await setup.setShown(on); busy = false }
                })) { Text(shown: SetupModel.showChecklist) }
                .toggleStyle(.switch)
                .disabled(busy || setup?.isShown == nil)
                Spacer()
            }
        }
        .task(id: model.selectedCompany?.id) {
            let m = setup ?? SetupModel(app: model)
            if setup == nil { setup = m }
            await m.refresh()
        }
    }
}
