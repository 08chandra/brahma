import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Budget › PACING (Plan X1 Task 18): the owner-wide preset (`brahma settings pacing`), its three choices side by side with
/// their effective numbers, the current one outlined; `full` shows the terms reminder. Owner-wide: it changes every company.
/// Plan G over X1: the cards' lines are drawn through the company's observed gate (`BillingModel.presets(_:)`).
struct PacingPanel: View {
    let billing: BillingModel
    let gate: DisplayGate

    var body: some View {
        Panel(title: BudgetModel.pacingPanel, accessory: {
            Segmented(options: PacingPresetName.allCases.map { ($0, $0.shownTitle) as (PacingPresetName, Shown) }, selection: billing.preset, label: "Pacing preset") { name in
                let billing = billing
                Task { await billing.setPreset(name) }
            }
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                HStack(alignment: .top, spacing: BrahmaTheme.spaceS) {
                    ForEach(billing.presets(gate)) { card in
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(card.lines.enumerated()), id: \.offset) { index, line in
                                GatedText(line)
                                    .font(index == 0 ? BrahmaTheme.mono.weight(.semibold) : BrahmaTheme.monoSmall)
                                    .foregroundStyle(index == 0 ? BrahmaTheme.text0 : BrahmaTheme.text1)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let reminder = card.reminder {
                                GatedText(reminder).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(BrahmaTheme.spaceS)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(card.current ? BrahmaTheme.bg4 : BrahmaTheme.bg2)
                        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius)
                            .strokeBorder(card.current ? BrahmaTheme.accent : BrahmaTheme.line, lineWidth: 1))
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(card.current ? .isSelected : [])
                    }
                }
                Text(verbatim: "Owner-wide: a preset narrows every company's usage mode and never widens it. The engine applies a change on its next tick.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                SettingsErrorLine(error: billing.shownError(.pacing, gate: gate))
            }
        })
    }
}

/// Budget › PROVIDER SPEND (Plan X1 Task 17's `BudgetModel.providerSpend`): per provider today's and this month's gateway
/// spend against its caps, and a reached cap's reason; mono numbers in a zebra table.
/// Plan G over X1: the rows as drawn through the company's observed gate (`BudgetModel.shownProviderSpend(_:)`).
struct ProviderSpendPanel: View {
    let rows: [ShownProviderSpendRow]

    var body: some View {
        Panel(title: BudgetModel.providerSpendPanel, padded: false) {
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    ColumnHeader("Provider").frame(width: 130, alignment: .leading)
                    ColumnHeader("Today").frame(width: 200, alignment: .leading)
                    ColumnHeader("This month").frame(width: 230, alignment: .leading)
                    ColumnHeader("State").frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.denseRowHeight)
                .background(BrahmaTheme.bg3)
                Hairline()
                if rows.isEmpty {
                    MonoEmptyState("No provider spend", detail: "Gateway turns' spend shows here per provider.").frame(height: 64)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(row.provider).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.middle).frame(width: 130, alignment: .leading)
                        GatedText(row.today).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 200, alignment: .leading)
                        GatedText(row.month).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 230, alignment: .leading)
                        GatedText(row.closed ?? .engine("open")).font(BrahmaTheme.monoSmall)
                            .foregroundStyle(row.closed == nil ? BrahmaTheme.text2 : BrahmaTheme.warning)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(shown: row.closed ?? .empty)
                    }
                    .tableRow(index: index)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
