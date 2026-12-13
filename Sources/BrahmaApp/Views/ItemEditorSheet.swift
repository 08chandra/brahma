import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The item fields shared by the New Item sheet and the backlog inspector. The owner can set anything here except
/// the engine-owned results (`inReview`, `done`, a check verdict).
struct ItemFormFields: View {
    @Binding var form: ItemForm
    /// Handles of the company's agents, for the assignee and reviewer pickers.
    /// Plan G6: each handle with its gated `@handle` (the handle is the picker's value; the `Shown` is drawn).
    let handles: [ShownHandleChoice]
    var isNew = false
    /// Non-nil while the spec has not been confirmed by a trusted role: shown beside the intensity picker.
    var unconfirmedNote: Shown?
    /// Plan G12a: the company's gate (from the window's root), for the pickers' titles.
    @Environment(\.displayGate) private var gate

    private static let types = [WorkItemType.epic, .story, .task, .bug, .spike].map(\.rawValue)

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            labeled("Title") {
                if form.lockedFields.contains(.title) { locked } else {
                    TextField("Title", text: $form.title, prompt: Text(verbatim: "What needs doing"))
                        .brahmaField()
                }
            }
            HStack(alignment: .top, spacing: BrahmaTheme.spaceM) {
                labeled("Type") { picker($form.type, options: Self.types) { gate.line($0) } }
                labeled("Priority") {
                    picker($form.priority, options: ItemForm.priorities) { Shown.engine("P\($0)") }
                }
                labeled("Tier") { picker($form.tier, options: EffortTier.allCases) { gate.line($0.label) } }
            }
            labeled("Intensity") {
                HStack(spacing: BrahmaTheme.spaceS) {
                    picker($form.intensity, options: WorkIntensity.allCases) { gate.line(IntensityText.title($0)) }
                    if unconfirmedNote != nil { WarningChip(label: "unconfirmed") }
                }
                if let unconfirmedNote {
                    GatedText(unconfirmedNote).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                }
            }
            labeled("Description") { if form.lockedFields.contains(.description) { locked } else { editor($form.description, height: 70) } }
            labeled("Acceptance criteria") {
                if form.lockedFields.contains(.acceptanceCriteria) { locked } else { editor($form.acceptanceCriteria, height: 54) }
            }
            labeled("Check command (run by the engine)") {
                if form.lockedFields.contains(.checkCommand) { locked } else {
                    TextField("Check", text: $form.checkCommand, prompt: Text(verbatim: "e.g. swift test"))
                        .font(BrahmaTheme.mono)
                        .brahmaField()
                }
            }
            if !form.checkCommand.trimmingCharacters(in: .whitespaces).isEmpty {
                labeled("Check timeout (seconds)") {
                    Stepper(value: $form.checkTimeoutSeconds, in: 1...3600, step: 60) {
                        Text(shown: Shown.engine("\(form.checkTimeoutSeconds)")).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                    }
                    .controlSize(.small)
                }
            }
            labeled("Paths it changes (one glob per line)") {
                if form.lockedFields.contains(.touchPaths) { locked } else { editor($form.touchPaths, height: 40, mono: true) }
            }
            HStack(alignment: .top, spacing: BrahmaTheme.spaceM) {
                labeled("Assignee") { handlePicker($form.assignee) }
                labeled("Reviewer") { handlePicker($form.reviewer) }
            }
            if isNew {
                labeled("Parent (item key)") {
                    TextField("Parent", text: $form.parentKey, prompt: Text(verbatim: "optional, e.g. ACME-3"))
                        .font(BrahmaTheme.mono)
                        .brahmaField()
                }
                Toggle(isOn: $form.startReady) {
                    Text(verbatim: "Start Ready (agents can claim it now)").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    /// Plan G10 (D6): a field that held a stored value the redactor couldn't take out: withheld and read-only (it is kept as
    /// stored when the item is saved).
    private var locked: some View {
        GatedText(.withheld).font(BrahmaTheme.body)
    }

    private func labeled<Content: View>(_ title: StaticString, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            CapsLabel(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func picker<T: Hashable>(_ selection: Binding<T>, options: [T], title: @escaping (T) -> Shown) -> some View {
        Picker("", selection: selection) {
            ForEach(options, id: \.self) { Text(shown: title($0)).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
    }

    private func handlePicker(_ selection: Binding<String>) -> some View {
        Picker("", selection: selection) {
            Text(verbatim: "Unassigned").tag("")
            ForEach(handles, id: \.handle) { GatedText($0.shown).tag($0.handle) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
    }

    private func editor(_ text: Binding<String>, height: CGFloat, mono: Bool = false) -> some View {
        TextEditor(text: text)
            .font(mono ? BrahmaTheme.monoSmall : BrahmaTheme.body)
            .foregroundStyle(BrahmaTheme.text0)
            .scrollContentBackground(.hidden)
            .padding(4)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg2))
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1))
    }
}

/// New Item: the owner creates an item; agents never see this form.
struct ItemEditorSheet: View {
    let model: AppModel
    @State private var form = ItemForm()
    @State private var submitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "New item")
            ScrollView {
                ItemFormFields(form: $form, handles: model.handleChoices,
                               isNew: true)
                    .padding(BrahmaTheme.spaceL)
            }
            if let message = form.validate(knownHandles: Set(model.snapshot.agents.map(\.name))), !form.title.isEmpty {
                Text(shown: model.companyGate.line(message, max: 400)).foregroundStyle(BrahmaTheme.danger).font(BrahmaTheme.monoSmall)
                    .padding(.horizontal, BrahmaTheme.spaceL)
            }
            Hairline()
            HStack(spacing: BrahmaTheme.spaceS) {
                Spacer()
                Button("Cancel") { model.presentedSheet = nil }
                    .buttonStyle(.brahma)
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    submitting = true
                    Task {
                        if await model.createItem(form) != nil { model.presentedSheet = nil }
                        submitting = false
                    }
                }
                .buttonStyle(.brahmaPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(form.validate(knownHandles: Set(model.snapshot.agents.map(\.name))) != nil || submitting)
            }
            .padding(BrahmaTheme.spaceM)
            .background(BrahmaTheme.bg2)
        }
        .frame(width: 520, height: 640)
        .background(BrahmaTheme.bg1)
    }
}
