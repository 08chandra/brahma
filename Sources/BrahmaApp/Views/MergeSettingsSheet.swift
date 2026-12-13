import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The owner's merge settings (Plan 4a Task 10) over `MergeSettingsForm`: the batch size `Stepper` (1–8), the strategy
/// `Picker`, the main check command and its timeout. The first rule broken shows in `danger`; Save goes through
/// `AppModel.saveMergeSettings` (the owner-only `Store.setMergeSettings`). A blank command clears the main check.
struct MergeSettingsSheet: View {
    let model: AppModel
    @State private var form: MergeSettingsForm
    /// Ruling G-R15: the form as it opened (redacted or locked where the stored settings hold a value).
    @State private var opened: MergeSettingsForm
    @State private var gateNotice: Shown?
    @State private var saving = false
    @FocusState private var focus: Field?

    private enum Field { case command, timeout }

    init(model: AppModel) {
        self.model = model
        let form = model.gatedMergeSettingsForm
        _form = State(initialValue: form)
        _opened = State(initialValue: form)
    }

    private var batchSize: Binding<Int> {
        Binding(get: { form.batchSizeValue }, set: { form.batchSizeValue = $0 })
    }

    var body: some View {
        let validation = form.validate()
        let refusal = form.saveRefusal(opened: opened, gate: model.companyGate)
        let paused = !model.companyGate.isRead
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "Merge settings")
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                HStack(spacing: BrahmaTheme.spaceM) {
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                        CapsLabel("Batch size")
                        Stepper(value: batchSize, in: MergeSettings.batchRange) {
                            Text(shown: model.companyGate.line(form.gatedBatchSize)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 20)
                        }
                        .accessibilityLabel("Batch size")
                    }
                    VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                        CapsLabel("Strategy")
                        Picker("Strategy", selection: $form.strategy) {
                            ForEach(MergeStrategy.allCases, id: \.self) { s in Text(shown: s.shownTitle).tag(s) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                    CapsLabel("Main check")
                    TextField("Main check", text: $form[.mainCheckCommand], prompt: Text(verbatim: "swift test  (blank: none)"))
                        .font(BrahmaTheme.mono)
                        .focused($focus, equals: .command)
                        .brahmaField(focused: focus == .command)
                        .disabled(paused || form.lockedFields.contains(.mainCheckCommand))
                    Text(verbatim: "Every merge candidate must pass it, in a fresh export, before it lands.")
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                    CapsLabel("Timeout (seconds)")
                    TextField("Timeout", text: $form[.timeoutSeconds], prompt: Text(verbatim: "600"))
                        .font(BrahmaTheme.mono)
                        .focused($focus, equals: .timeout)
                        .brahmaField(focused: focus == .timeout)
                        .frame(width: 120)
                        .disabled(paused || form.lockedFields.contains(.timeoutSeconds)
                                  || form[.mainCheckCommand].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let validation {
                    Text(shown: model.companyGate.line(validation, max: 400)).foregroundStyle(BrahmaTheme.danger).font(BrahmaTheme.monoSmall)
                }
                // Ruling G-R15: the engine's notices for a paused or re-gated form, and why Save is off.
                if let notice = paused ? EngineLabels.editingPaused : gateNotice {
                    Text(shown: notice).foregroundStyle(BrahmaTheme.warning).font(BrahmaTheme.monoSmall).fixedSize(horizontal: false, vertical: true)
                }
                if let refusal {
                    GatedText(refusal).foregroundStyle(BrahmaTheme.warning).font(BrahmaTheme.monoSmall).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(BrahmaTheme.spaceL)
            Hairline()
            HStack(spacing: BrahmaTheme.spaceS) {
                Spacer()
                Button("Cancel") { model.presentedSheet = nil }
                    .buttonStyle(.brahma)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.brahmaPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validation != nil || refusal != nil || paused || saving)
            }
            .padding(BrahmaTheme.spaceM)
            .background(BrahmaTheme.bg2)
        }
        .frame(width: 460)
        .background(BrahmaTheme.bg1)
        // Ruling G-R15, fix wave D6: a gate change keeps the owner's edits; only a field that holds a value now is redacted.
        // Final fix wave 2: an untouched form opens again through the new gate (one opened while the values were unread
        // unlocks once they read), as Settings › Hosting does.
        .onChange(of: model.companyGate.fingerprint) {
            let change = form.gateChanged(opened: opened, reopened: model.gatedMergeSettingsForm, gate: model.companyGate)
            form = change.form
            opened = change.opened
            if let notice = change.notice { gateNotice = notice }
        }
    }

    private func save() {
        saving = true
        Task {
            // On a refusal the sheet stays open with what was typed; the error shows in the window's alert.
            let saved = await model.saveMergeSettings(form)
            saving = false
            if saved { model.presentedSheet = nil }
        }
    }
}
