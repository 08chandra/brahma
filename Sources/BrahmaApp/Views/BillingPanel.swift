import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › Settings › BILLING (Plan X1 Task 18): the mode picker (with the caps api-key and fallback need first), the
/// provider policy, and per provider its key state ("set"/"not set", never a value), caps and today's and this month's spend
/// in a zebra table of mono numbers. Plan G over X1: every string drawn is one of `BillingModel`'s projections, through the
/// company's observed gate.
struct BillingPanel: View {
    let billing: BillingModel
    let gate: DisplayGate
    @State private var monthly = ""
    @State private var daily = ""
    /// X1-52: the caps picker's tag (the provider's raw id, never drawn).
    @State private var capsProvider: EntityID?
    @State private var capsMonthly = ""
    @State private var capsDaily = ""

    var body: some View {
        let capRows = billing.capRows(gate)
        Panel(title: "Billing", padded: false, accessory: {
            if billing.mode == .subscription { StatusChip(label: "Personal mode", color: BrahmaTheme.warning) }
        }, content: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    GatedText(billing.modeLine(gate)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    HStack(spacing: BrahmaTheme.spaceS) {
                        CapsLabel("Mode")
                        Segmented(options: BillingMode.allCases.map { ($0, $0.shownTitle) as (BillingMode, Shown) }, selection: billing.mode, label: "Billing mode") { mode in
                            let (m, d) = (Self.dollars(monthly), Self.dollars(daily))
                            Task { await billing.setMode(mode, monthlyCap: m, dailyCap: d) }
                        }
                        CapsLabel("Anthropic caps")
                        TextField("Monthly cap", text: $monthly, prompt: Text(verbatim: "monthly $")).brahmaField().font(BrahmaTheme.mono).frame(width: 90)
                        TextField("Daily cap", text: $daily, prompt: Text(verbatim: "daily $ (÷20)")).brahmaField().font(BrahmaTheme.mono).frame(width: 110)
                    }
                    Text(verbatim: "api-key and fallback need an anthropic monthly cap first; the daily cap defaults to a twentieth of it.")
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                    GatedText(BillingModel.onboarding)
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                    GatedText(billing.policyLine(gate)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                }
                .padding(BrahmaTheme.panelPadding)
                Hairline()
                header
                Hairline()
                ForEach(Array(capRows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(row.provider).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.middle).frame(width: 130, alignment: .leading).help(shown: row.provider)
                        StatusChip(label: row.key, color: row.keySet ? BrahmaTheme.ready : BrahmaTheme.text2)
                            .frame(width: 150, alignment: .leading)
                        GatedText(row.caps).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GatedText(row.today).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 80, alignment: .trailing)
                        GatedText(row.month).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 90, alignment: .trailing)
                    }
                    .tableRow(index: index)
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Picker("Provider", selection: $capsProvider) {
                            Text(verbatim: "Provider…").tag(EntityID?.none)
                            ForEach(capRows) { Text(shown: $0.provider).tag(Optional($0.id)) }   // X1-52: the raw id, the gated label
                        }
                        .labelsHidden().frame(width: 160)
                        TextField("Monthly cap", text: $capsMonthly, prompt: Text(verbatim: "monthly $")).brahmaField().font(BrahmaTheme.mono).frame(width: 90)
                        TextField("Daily cap", text: $capsDaily, prompt: Text(verbatim: "daily $ (÷20)")).brahmaField().font(BrahmaTheme.mono).frame(width: 110)
                        Button("Set caps") {
                            let (p, m, d) = (capsProvider, Self.dollars(capsMonthly), Self.dollars(capsDaily))
                            Task { if let p, let m { await billing.setCaps(provider: p, monthly: m, daily: d) } }
                        }
                        .buttonStyle(.brahma).disabled(capsProvider == nil || Self.dollars(capsMonthly) == nil)
                    }
                    SettingsErrorLine(error: billing.shownError(.billing, gate: gate))
                }
                .padding(BrahmaTheme.panelPadding)
            }
        })
    }

    private var header: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            ColumnHeader("Provider").frame(width: 130, alignment: .leading)
            ColumnHeader("Key").frame(width: 150, alignment: .leading)
            ColumnHeader("Caps").frame(maxWidth: .infinity, alignment: .leading)
            ColumnHeader("Today").frame(width: 80, alignment: .trailing)
            ColumnHeader("This month").frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.denseRowHeight)
        .background(BrahmaTheme.bg3)
    }

    /// A dollar amount typed in a cap field (`$` and spaces ignored); nil when empty or not a number (the store validates the rest).
    static func dollars(_ text: String) -> Double? {
        let t = text.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : Double(t)
    }
}

/// A `monoSmall` `danger` line for a panel's last refusal (drawn through the company's gate by its model).
struct SettingsErrorLine: View {
    let error: Shown?

    var body: some View {
        if let error {
            GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
