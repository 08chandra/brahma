import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Adds a secret: the name, a `SecureField` for the value, and the `Test key` toggle. `save` returns why it was not stored (shown
/// here), or nil when it was; the value never leaves this sheet except to the vault.
struct SecretSheet: View {
    var title: Shown = .engine("Add a secret")
    var initialName = ""
    /// Plan G11: the company's gate, for the refusals (a store failure can quote a path).
    let gate: DisplayGate
    /// The store's refusal, gated by the caller, or nil when stored.
    let save: @MainActor (SecretsForm) async -> Shown?
    @Environment(\.dismiss) private var dismiss
    @State private var form = SecretsForm()
    @State private var busy = false
    @State private var problem: Shown?

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(title, font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                CapsLabel("Name")
                TextField("Name", text: $form.name, prompt: Text(verbatim: "STRIPE_TEST_KEY"))
                    .brahmaField()
                    .font(BrahmaTheme.mono)
                    .autocorrectionDisabled()
            }
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                CapsLabel("Value")
                SecureField("Value", text: $form.value, prompt: Text(verbatim: "Pasted here, stored in the vault"))
                    .brahmaField()
                    .font(BrahmaTheme.mono)
            }
            Toggle(isOn: $form.isTest) {
                Text(verbatim: "Test key").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
            }
            .toggleStyle(.switch)
            .tint(BrahmaTheme.accent)
            .controlSize(.small)
            Text(shown: EngineLabels.testKeyCaption)
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
            if form.isShort {
                // Final wave B4 item 7: the per-secret opt-in for a short value.
                Toggle(isOn: $form.protectShort) {
                    Text(verbatim: "Protect short value").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                }
                .toggleStyle(.switch)
                .tint(BrahmaTheme.accent)
                .controlSize(.small)
                GatedText(form.shortWarning.map { gate.line($0, max: 400) } ?? gate.line(SecretsForm.shortValueCaption, max: 400))
                    .font(BrahmaTheme.monoSmall).foregroundStyle(form.shortWarning == nil ? BrahmaTheme.text2 : BrahmaTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                GatedText(problem).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.brahma).keyboardShortcut(.cancelAction)
                Button("Store") {
                    if let why = form.validate() { problem = gate.line(why, max: 400); return }
                    busy = true
                    Task {
                        let failure = await save(form)
                        busy = false
                        if let failure { problem = failure } else { dismiss() }
                    }
                }
                .buttonStyle(.brahmaPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || form.name.isEmpty || form.value.isEmpty)
            }
        }
        .padding(BrahmaTheme.spaceL)
        .frame(width: 420)
        .background(BrahmaTheme.bg1)
        .onAppear { if form.name.isEmpty { form.name = initialName } }
    }
}
