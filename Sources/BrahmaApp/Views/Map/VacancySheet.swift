import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Agent text shown in a sheet: Store and map errors can carry agent text (a handle, a note), so it is cleaned.
func mapErrorText(_ error: Error) -> String { MapText.errorText(error) }

/// The owner's add-an-open-seat sheet: role, manager, team and note. `VacancyForm.validate` says what is wrong before
/// anything is written; the Store checks again, and what it or the controller throws is shown here.
struct VacancySheet: View {
    let model: AppModel
    @State private var form: VacancyForm
    @State private var submitError: String?
    @State private var submitting = false
    @FocusState private var focus: Field?

    private enum Field { case team, note }

    /// `managerHandle` is the raw handle from the context menu (a lookup key); nil is the Board.
    init(model: AppModel, managerHandle: String?) {
        self.model = model
        _form = State(initialValue: VacancyForm(managerHandle: managerHandle))
    }

    private var company: Company? { model.selectedCompany?.company }
    private var pack: IndustryPack? { company.flatMap { model.store.catalog.pack($0.packId) } }

    private var validation: String? {
        if let message = form.validate(pack: pack, packId: company?.packId ?? "") { return message }
        return form.managerProblem(agents: model.snapshot.agents)
    }

    /// A replay is open on the map this sheet writes through: adding waits for LIVE (the controller refuses it too).
    private var replaying: Bool { model.mapController?.isReplaying == true }

    /// An empty role is not an error yet: the button stays off and nothing is shown until a role is picked.
    private var shownError: String? {
        if let submitError { return submitError }
        if replaying { return MapText.errorText(MapControllerError.replaying) }
        guard let validation else { return nil }
        return form.role.isEmpty && pack != nil ? nil : MapText.clean(validation, max: 160)
    }

    /// Plan G7: role titles, handles and errors through the observed gate.
    private var gate: DisplayGate { model.companyGate }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "Add vacancy")
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                field("Role") {
                    Picker("Role", selection: $form.role) {
                        Text(shown: .engine("Pick a role")).tag("")
                        ForEach(pack?.roles ?? [], id: \.id) { role in
                            // Pack text: packs load from the user-writable packs directory.
                            Text(shown: gate.line(MapText.clean(role.title, max: 40))).tag(role.id)
                        }
                    }
                    .labelsHidden()
                }
                field("Manager") {
                    Picker("Manager", selection: $form.manager) {
                        Text(shown: .engine("Board")).tag(EntityID?.none)
                        // Living agents, by handle; the Board is the nil choice.
                        ForEach(VacancyForm.managerChoices(agents: model.snapshot.agents, gate: gate)) { choice in
                            Text(shown: choice.shown).tag(EntityID?.some(choice.id))
                        }
                    }
                    .labelsHidden()
                }
                field("Team") {
                    TextField("Team", text: $form.team, prompt: Text(shown: .engine("optional, e.g. core")))
                        .focused($focus, equals: .team)
                        .brahmaField(focused: focus == .team)
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                    HStack {
                        CapsLabel("Note")
                        Spacer()
                        Text(shown: Shown.engine("\(form.note.count)/\(Store.vacancyNoteLimit)"))
                            .font(BrahmaTheme.monoSmall)
                            .foregroundStyle(form.note.count > Store.vacancyNoteLimit ? BrahmaTheme.danger : BrahmaTheme.text2)
                    }
                    TextField("Note", text: $form.note, prompt: Text(shown: .engine("What this seat is for (optional)")), axis: .vertical)
                        .lineLimit(3...5)
                        .focused($focus, equals: .note)
                        .brahmaField(focused: focus == .note)
                }
                if let message = shownError {
                    GatedText(gate.line(message, max: 400)).foregroundStyle(BrahmaTheme.danger).font(BrahmaTheme.monoSmall)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(BrahmaTheme.spaceL)
            Hairline()
            HStack(spacing: BrahmaTheme.spaceS) {
                Spacer()
                Button("Cancel") { model.presentedSheet = nil }
                    .buttonStyle(.brahma)
                    .keyboardShortcut(.cancelAction)
                Button("Add") { add() }
                    .buttonStyle(.brahmaPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validation != nil || submitting || replaying)
            }
            .padding(BrahmaTheme.spaceM)
            .background(BrahmaTheme.bg2)
        }
        .frame(width: 440)
        .background(BrahmaTheme.bg1)
        .onChange(of: form) { submitError = nil }
    }

    private func field<Content: View>(_ label: StaticString, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            CapsLabel(label)
            content()
        }
    }

    private func add() {
        guard validation == nil, !submitting else { return }
        submitting = true
        let form = self.form
        Task {
            defer { submitting = false }
            // The map that opened this sheet; a sheet never builds one (it would never be framed, and only queue).
            guard let controller = model.mapController else {
                submitError = "The map is not available for this company"
                return
            }
            do {
                let team = form.team.trimmingCharacters(in: .whitespacesAndNewlines)
                try await controller.addVacancy(role: form.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                                                manager: form.manager, team: team.isEmpty ? nil : team,
                                                note: form.note)
                model.presentedSheet = nil
            } catch {
                submitError = mapErrorText(error)
            }
        }
    }
}
