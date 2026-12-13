import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › Settings › HOSTING: provider, project, account ID and the optional production URL. Validation is the core's
/// (`HostingForm.validate` → `HostingSettings.validate`, PR-39); the token itself is a secret (SECRETS panel), never typed here.
struct HostingPanel: View {
    let model: AppModel
    @State private var form: HostingForm
    /// Ruling G-R15: the form as it opened from the stored settings (redacted or locked where they hold a value).
    @State private var opened: HostingForm
    @State private var gateNotice: Shown?
    @State private var error: Shown?
    @State private var saved = false
    @State private var busy = false

    init(model: AppModel) {
        self.model = model
        let form = HostingForm(model.snapshot.releases.hosting, companySlug: model.selectedCompany?.company.slug ?? "", gate: model.companyGate)
        _form = State(initialValue: form)
        _opened = State(initialValue: form)
    }

    var body: some View {
        let readiness = model.snapshot.releases.readiness
        Panel(title: "Hosting", accessory: {
            if readiness.tokenPresent { StatusChip(label: "TOKEN PRESENT", color: BrahmaTheme.success) }
            else { StatusChip(label: "TOKEN MISSING", color: BrahmaTheme.danger) }
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                    CapsLabel("Provider")
                    Picker("Provider", selection: $form.provider) {
                        ForEach(HostingProviderID.allCases, id: \.self) { Text(shown: $0.shownTitle).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    if let note = form.shownProviderNote(gate: model.companyGate) {
                        GatedText(note).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    }
                }
                field("Project", .project, text: $form.project, prompt: .engine("initech-demo"), help: .engine("2–58 lowercase letters, digits and dashes"))
                field("Account ID", .accountId, text: $form.accountId,
                      prompt: form.provider == .vercel ? .engine("Vercel team or account ID") : .engine("Cloudflare account ID"),
                      help: form.provider == .vercel ? .engine("Optional for Vercel") : .engine("Required for Cloudflare Pages"))
                field("Production URL (optional)", .productionURL, text: $form.productionURL, prompt: .engine("https://…"),
                      help: .engine("The site's https:// URL; the LIVE preview tab and the smoke check use it"))
                Text(shown: form.provider == .vercel
                     ? .engine("The provider token is a secret: set VERCEL_TOKEN in SECRETS above. It stays in your Keychain and is passed to the provider CLI through the environment, never argv.")
                     : .engine("The provider token is a secret: set CLOUDFLARE_API_TOKEN in SECRETS above. It stays in your Keychain and is passed to the provider CLI through the environment, never argv."))
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                if let notice = model.companyGate.isRead ? gateNotice : EngineLabels.editingPaused {
                    Text(shown: notice).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                if let refusal = form.saveRefusal(opened: opened, gate: model.companyGate) {
                    GatedText(refusal).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                if let error {
                    GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Save") { save() }.buttonStyle(.brahmaPrimary)
                        .disabled(busy || !model.companyGate.isRead || form.saveRefusal(opened: opened, gate: model.companyGate) != nil)
                    if saved { StatusChip(label: "Saved", color: BrahmaTheme.success) }
                    Spacer()
                }
            }
        })
        .onChange(of: model.snapshot.releases.hosting) { _, hosting in
            // The engine's record is authoritative once saved (or when another window changes it). Ruling G-R15: through the gate.
            form = HostingForm(hosting, companySlug: model.selectedCompany?.company.slug ?? "", gate: model.companyGate)
            opened = form
            gateNotice = nil
        }
        // Fix wave (D6): a gate change keeps the owner's edits; only a field that holds a value now is redacted or locked.
        .onChange(of: model.companyGate.fingerprint) {
            let change = form.gateChanged(opened: opened, reopened: HostingForm(model.snapshot.releases.hosting,
                                          companySlug: model.selectedCompany?.company.slug ?? "", gate: model.companyGate),
                                          gate: model.companyGate)
            form = change.form
            opened = change.opened
            if let notice = change.notice { gateNotice = notice }
        }
    }

    private func field(_ label: StaticString, _ which: HostingForm.Field, text: Binding<String>, prompt: Shown, help: Shown) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            CapsLabel(label)
            TextField(text: text, prompt: Text(shown: prompt)) { Text(shown: Shown.engine(label)) }
                .font(BrahmaTheme.mono)
                .brahmaField()
                .frame(maxWidth: 420)
                .help(shown: help)
                .disabled(!model.companyGate.isRead || form.lockedFields.contains(which))
        }
    }

    private func save() {
        saved = false
        if let message = form.validate() {
            error = model.companyGate.line(message, max: 400)
            return
        }
        error = nil
        busy = true
        Task {
            let before = model.shownError
            await model.saveHosting(form)
            if model.shownError != before, let message = model.shownError { error = message } else { saved = true }
            busy = false
        }
    }
}
