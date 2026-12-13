import SwiftUI
import BrahmaAppModel

/// Work › Budget (Plan ML, ruling h): WEEKLY (the 7-day pace), BY MODE (where this week's spend went) and STORAGE, then Plan
/// X1's PROVIDER SPEND and PACING, then Plan X6a's MEASURE. The top bar's "Budget by mode" popover stays as it is.
struct BudgetView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            if let budget = model.budget {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    HStack(alignment: .top, spacing: BrahmaTheme.spaceS) {
                        Panel(title: BudgetModel.panels[0]) {
                            Text(verbatim: budget.paceLine.uppercased())
                                .font(BrahmaTheme.mono)
                                .foregroundStyle(paceColor(budget))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        Panel(title: BudgetModel.panels[1]) {
                            Text(verbatim: budget.byModeText)
                                .font(BrahmaTheme.monoSmall)
                                .foregroundStyle(budget.modeBreakdownLine == nil ? BrahmaTheme.text2 : BrahmaTheme.text1)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    // Plan C C7a: what the owner's show requests cost (design §2.4), one line.
                    Panel(title: "Owner requests") {
                        Text(verbatim: model.ownerRequestsBudgetLine)
                            .font(BrahmaTheme.mono)
                            .foregroundStyle(BrahmaTheme.text0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    StoragePanel(storage: budget.storage, timeZone: model.ownerTimeZone)
                    // Plan X1 Task 18: the company's gateway spend per provider, and the owner-wide pacing preset.
                    ProviderSpendPanel(rows: budget.providerSpend)
                    PacingPanel(billing: model.billing)
                    // Plan X6a Task 8: the company's measure report (spec §5 places it under Insights, which does not exist yet).
                    if let measure = model.measure { MeasurePanel(measure: measure) }
                }
                .padding(BrahmaTheme.spaceS)
            } else {
                MonoEmptyState("No company selected").frame(height: 200)
            }
        }
        .background(BrahmaTheme.bg0)
        .task(id: model.selectedCompanyId) {
            model.ensureStorage()
            model.ensureMeasure()
            await model.billing.reload()
        }
        // X1-48: while shown, the tick rereads Billing (spend and probe results stay live).
        .onAppear { model.billing.appeared() }
        .onDisappear { model.billing.disappeared() }
    }

    private func paceColor(_ budget: BudgetModel) -> Color {
        let ahead = model.work.pace.map { $0.state == .ahead || $0.state == .closed } ?? false
        if budget.paceLine == BudgetModel.noPace { return BrahmaTheme.text2 }
        return ahead ? BrahmaTheme.warning : BrahmaTheme.text0
    }
}
