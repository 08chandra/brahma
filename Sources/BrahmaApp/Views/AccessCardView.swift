import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The Inbox card of a `grant` ask: `ACCESS REQUEST · A-<n>`, a risk chip, the KIND / VALUE / REQUESTED BY / ITEM / REASON
/// grid, the SCOPE and DURATION segments (defaults from the agent's proposal) and `Approve` / `Deny…`. This is THE approve
/// path for an access ask: the owner picks the scope and duration, and `Store.approveAccess` writes the grant.
struct AccessCardView: View {
    let model: AppModel
    let card: AccessCard
    /// Rulings FW-B6-2/3: the gated copy (Inbox or ref body) withholds the value or role: no Approve or Deny, only the notice.
    let readOnly: Bool
    @State private var scope: GrantScope
    @State private var duration: GrantDuration
    @State private var note = ""
    @State private var reason = ""
    @State private var showDeny = false
    @State private var busy = false

    init(model: AppModel, card: AccessCard, readOnly: Bool = false) {
        self.model = model
        self.card = card
        self.readOnly = readOnly
        _scope = State(initialValue: card.scope)
        _duration = State(initialValue: card.duration)
    }

    private var riskColor: Color {
        switch card.risk {
        case .low: BrahmaTheme.success
        case .medium: BrahmaTheme.warning
        case .high: BrahmaTheme.danger
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel(model.companyGate.line("ACCESS REQUEST · " + card.ref), font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
                StatusChip(label: model.companyGate.line(card.riskLabel.uppercased()), color: riskColor)
                if card.isWildcard { WarningChip(label: "Wildcard: every subdomain") }
                Spacer(minLength: 0)
            }
            KeyValueGrid(rows: rows)
            // Re-review 2, I-D: the agent's reason as a block, hidden and bidi characters as markers.
            HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                CapsLabel("Reason")
                if card.reason.isEmpty {
                    Text(verbatim: "—").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text2)
                } else {
                    RefStyle.marked(model.companyGate.show(card.reason)).font(BrahmaTheme.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Hairline()
            HStack(spacing: BrahmaTheme.spaceL) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Scope")
                    Segmented(options: card.availableScopes.map { ($0, $0.segmentTitle) }, selection: scope, label: "Scope") { scope = $0 }
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Duration")
                    Segmented(options: GrantDuration.allCases.map { ($0, $0.segmentTitle) }, selection: duration, label: "Duration") { duration = $0 }
                }
                Spacer(minLength: 0)
            }
            GatedText(model.displayGate(for: model.selectedCompanyId).show(card.sentence(scope: scope, duration: duration)))
                .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.access.shownCardError(card.id, gate: model.displayGate(for: model.selectedCompanyId)) {
                GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger).textSelection(.enabled)
            }
            if readOnly {
                HiddenDetailsNotice(model: model, askId: card.id, ref: card.ref, kind: .grant)
            } else {
                TextField("Note", text: $note, prompt: Text(verbatim: "Add a note (optional)")).brahmaField()
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Approve") { run { await model.access.approve(askId: card.id, scope: scope, duration: duration, note: note) } }
                        .buttonStyle(.brahmaPrimary).disabled(busy)
                    Button("Deny…") { showDeny = true }.buttonStyle(.brahma).disabled(busy)
                        .popover(isPresented: $showDeny, arrowEdge: .bottom) { denyPopover }
                    Spacer()
                }
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.accent).frame(width: 2) }
    }

    private var rows: [KeyValueRow] {
        let gate = model.companyGate
        var rows = [KeyValueRow(label: "Kind", value: gate.line(card.kind.rawValue), mono: true),
                    KeyValueRow(label: "Value", value: gate.line(card.value), mono: true),
                    KeyValueRow(label: "Requested by", value: gate.line(card.requester), mono: true)]
        if let item = card.itemKey { rows.append(KeyValueRow(label: "Item", value: gate.line(item), mono: true)) }
        return rows
    }

    private var denyPopover: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(model.companyGate.line("DENY " + card.ref))
            Text(verbatim: "The agent reads your reason and keeps working without the access.")
                .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).fixedSize(horizontal: false, vertical: true)
            TextField("Why", text: $reason, prompt: Text(verbatim: "Reason (required)")).brahmaField()
            HStack {
                Spacer()
                Button("Cancel") { showDeny = false }.buttonStyle(.brahma)
                Button("Deny") {
                    showDeny = false
                    run { await model.access.deny(askId: card.id, reason: reason) }
                }
                .buttonStyle(.brahmaPrimary)
                .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

/// The Inbox card of a secret `request` ask (Task 4-wire's `request_secret`): the ask as the agent wrote it and `Provide…`,
/// which opens the secret sheet; the value goes to the vault through `AppModel.provideSecret`.
struct SecretRequestCard: View {
    let model: AppModel
    let row: InboxRow
    /// Re-review 2, I-C: a field of the gated row is withheld: no Provide… or Deny…, only the notice.
    var readOnly = false
    @State private var showSheet = false
    @State private var reason = ""
    @State private var showDeny = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            HStack(spacing: BrahmaTheme.spaceS) {
                CapsLabel(model.companyGate.line("SECRET REQUEST · " + row.ref), font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
                StatusChip(label: model.companyGate.line(row.riskLabel.uppercased()), color: riskColor)
                WarningChip(label: "reserved")
                Spacer(minLength: 0)
            }
            GatedText(model.displayGate(for: model.selectedCompanyId).line(row.title, max: 400)).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0).textSelection(.enabled)
            GatedText(model.displayGate(for: model.selectedCompanyId).line("from " + row.requester, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
            if !row.summary.isEmpty {
                RefStyle.marked(model.companyGate.show(row.summary)).font(BrahmaTheme.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let details = row.details, !details.isEmpty {
                RefStyle.marked(model.companyGate.show(details), color: BrahmaTheme.text1).font(BrahmaTheme.body).textSelection(.enabled)
            }
            Text(verbatim: "The value goes to Brahma's vault, never to the agent's chat. Test keys reach the agent's environment on its next turn; other keys stay with the engine.")
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
            if readOnly {
                HiddenDetailsNotice(model: model, askId: row.id, ref: row.ref, kind: row.kind)
            } else {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Provide…") { showSheet = true }.buttonStyle(.brahmaPrimary).disabled(busy)
                    Button("Deny…") { showDeny = true }.buttonStyle(.brahma).disabled(busy)
                        .popover(isPresented: $showDeny, arrowEdge: .bottom) { denyPopover }
                    Spacer()
                }
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
        .sheet(isPresented: $showSheet) {
            SecretSheet(title: model.displayGate(for: model.selectedCompanyId).line("Provide the secret for \(row.ref)"),
                        initialName: Self.secretName(in: row.title), gate: model.displayGate(for: model.selectedCompanyId)) { form in
                await model.provideSecret(askId: row.id, form: form).map { model.displayGate(for: model.selectedCompanyId).show($0) }
            }
            .background(BrahmaTheme.bg1)
            .preferredColorScheme(.dark)
        }
    }

    /// `success` low, `warning` medium, `danger` high, from the ask's risk.
    private var riskColor: Color {
        if row.riskLabel.hasPrefix("High") { return BrahmaTheme.danger }
        if row.riskLabel.hasPrefix("Medium") { return BrahmaTheme.warning }
        return BrahmaTheme.success
    }

    /// The first token of the title that is a valid secret name ("secret STRIPE_KEY for INITE-2" → STRIPE_KEY).
    static func secretName(in title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).map(String.init).first { SecretName.isValid($0) } ?? ""
    }

    private var denyPopover: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
            CapsLabel(model.companyGate.line("DENY " + row.ref))
            TextField("Why", text: $reason, prompt: Text(verbatim: "Reason (required)")).brahmaField()
            HStack {
                Spacer()
                Button("Cancel") { showDeny = false }.buttonStyle(.brahma)
                Button("Deny") {
                    showDeny = false
                    busy = true
                    Task { _ = await model.decide(askId: row.id, approve: false, note: reason); busy = false }
                }
                .buttonStyle(.brahmaPrimary)
                .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(width: 320)
        .background(BrahmaTheme.bg1)
    }
}
