import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › Settings › MODELS (Plan X1 Task 18): the route table (scope, class, provider/model) with a form that sets a route
/// as `brahma company models` / `brahma agent model` do (setting one queues its probe), and the probe results per model with
/// each step's score. Provider keys are entered only through the secret sheet (SECRETS, linked here); no key is ever shown.
/// Plan G over X1: every string drawn is one of `BillingModel`'s projections, through the company's observed gate.
struct ModelsPanel: View {
    let billing: BillingModel
    let gate: DisplayGate
    /// Scrolls Company › Settings to SECRETS.
    let showSecrets: () -> Void
    @State private var scope: RouteScope = .company
    /// X1-52: the role or agent picker's tag (the raw role or agent id, never drawn).
    @State private var subject: EntityID?
    @State private var modelClass: ModelClass = .deep
    @State private var target = ""

    var body: some View {
        let routeRows = billing.routeRows(gate)
        let probeRows = billing.probeRows(gate)
        Panel(title: "Models", padded: false, accessory: {
            Button { showSecrets() } label: { Label("Provider keys in Secrets", systemImage: "key") }.buttonStyle(.brahma)
        }, content: {
            VStack(alignment: .leading, spacing: 0) {
                routeHeader
                Hairline()
                if routeRows.isEmpty {
                    MonoEmptyState("No routes", detail: "Every class runs on the runtime default.").frame(height: 64)
                }
                ForEach(Array(routeRows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(row.scope).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                            .lineLimit(1).frame(width: 140, alignment: .leading).help(shown: row.scope)
                        GatedText(row.modelClass).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).frame(width: 80, alignment: .leading)
                        GatedText(row.target).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(shown: row.target)
                        Button("Remove") { Task { await billing.clearRoute(row) } }.buttonStyle(.brahma).frame(width: 64, alignment: .trailing)
                    }
                    .tableRow(index: index)
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Segmented(options: RouteScope.allCases.map { ($0, $0.shownTitle) as (RouteScope, Shown) }, selection: scope, label: "Route scope") {
                            scope = $0; subject = nil
                        }
                        if scope == .role {
                            Picker("Role", selection: $subject) {
                                Text(verbatim: "Role…").tag(EntityID?.none)
                                ForEach(billing.roleChoices(gate)) { Text(shown: $0.shown).tag(Optional($0.id)) }   // X1-52: the raw role, the gated label
                            }
                            .labelsHidden().frame(width: 140)
                        } else if scope == .agent {
                            Picker("Agent", selection: $subject) {
                                Text(verbatim: "Agent…").tag(EntityID?.none)
                                ForEach(billing.agentChoices(gate)) { Text(shown: $0.shown).tag(Optional($0.id)) }
                            }
                            .labelsHidden().frame(width: 140)
                        }
                        Segmented(options: ModelClass.allCases.map { ($0, $0.shownTitle) as (ModelClass, Shown) }, selection: modelClass, label: "Model class") { modelClass = $0 }
                    }
                    HStack(spacing: BrahmaTheme.spaceS) {
                        TextField("Provider and model", text: $target, prompt: Text(verbatim: "anthropic/claude-sonnet-5-5")).brahmaField().font(BrahmaTheme.mono)
                        Button("Set route") {
                            let (sc, su, c, t) = (scope, subject, modelClass, target)
                            Task {
                                await billing.setRoute(scope: sc, subject: su, modelClass: c, target: t)
                                if !billing.hasError(.models) { target = "" }
                            }
                        }
                        .buttonStyle(.brahmaPrimary)
                        .disabled(target.trimmingCharacters(in: .whitespaces).isEmpty || (scope != .company && subject == nil))
                    }
                    Text(verbatim: "An agent's route wins over its role's, which wins over the company's. The model must have a price; setting a route queues a capability probe.")
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                    SettingsErrorLine(error: billing.shownError(.models, gate: gate))
                }
                .padding(BrahmaTheme.panelPadding)
                Hairline()
                probeHeader
                Hairline()
                if probeRows.isEmpty {
                    MonoEmptyState("No probes yet").frame(height: 56)
                }
                ForEach(Array(probeRows.enumerated()), id: \.element.id) { index, row in
                    HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                        GatedText(row.target).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.middle).frame(width: 220, alignment: .leading).help(shown: row.target)
                        StatusChip(label: row.levelLabel, color: levelColor(row.level)).frame(width: 100, alignment: .leading)
                        HStack(spacing: BrahmaTheme.spaceXS) {
                            ForEach(Array(row.steps.enumerated()), id: \.offset) { _, step in
                                MonoChip(text: step.text, color: step.passed ? BrahmaTheme.text1 : BrahmaTheme.danger)
                                    .help(shown: step.detail)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        GatedText(row.date).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).frame(width: 90, alignment: .trailing)
                    }
                    .tableRow(index: index)
                }
            }
        })
    }

    private func levelColor(_ level: ModelProbeLevel) -> Color {
        switch level {
        case .agent: BrahmaTheme.ready
        case .textOnly: BrahmaTheme.warning
        case .unavailable: BrahmaTheme.danger
        }
    }

    private var routeHeader: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            ColumnHeader("Scope").frame(width: 140, alignment: .leading)
            ColumnHeader("Class").frame(width: 80, alignment: .leading)
            ColumnHeader("Provider/model").frame(maxWidth: .infinity, alignment: .leading)
            Spacer().frame(width: 64)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.denseRowHeight)
        .background(BrahmaTheme.bg3)
    }

    private var probeHeader: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            ColumnHeader("Probed model").frame(width: 220, alignment: .leading)
            ColumnHeader("Level").frame(width: 100, alignment: .leading)
            ColumnHeader("Steps").frame(maxWidth: .infinity, alignment: .leading)
            ColumnHeader("Probed").frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.denseRowHeight)
        .background(BrahmaTheme.bg3)
    }
}
