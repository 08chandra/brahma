import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Budget › MEASURE (Plan X6a Task 8): `brahma measure` for the selected company, as a zebra table, one row per metric with its
/// `display` string (the denominator is always visible), detail rows expandable, a 7 / 28 days / all window picker.
/// "insufficient data" and "not applicable" are drawn in `text2`. Plan G over X6a: every field is a `ShownMeasureRow` line,
/// drawn through the company's observed gate (`MeasureModel.rows(_:)`), and the error through `shownError(_:)`.
struct MeasurePanel: View {
    let measure: MeasureModel
    /// The selected company's observed display gate.
    let gate: DisplayGate

    var body: some View {
        let rows = measure.rows(gate)
        Panel(title: MeasureModel.title, padded: false, accessory: {
            HStack(spacing: BrahmaTheme.spaceS) {
                if measure.isLoading { CapsLabel("Measuring…") }
                Segmented(options: MeasureModel.Range.allCases.map { ($0, $0.shownTitle) as (MeasureModel.Range, Shown) }, selection: measure.range, label: "Measure window") { range in
                    let measure = measure
                    Task { await measure.setRange(range) }
                }
            }
        }, content: {
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    ColumnHeader("Metric").frame(width: 260, alignment: .leading)
                    ColumnHeader("Value").frame(width: 320, alignment: .leading)
                    ColumnHeader("Basis").frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.denseRowHeight)
                .background(BrahmaTheme.bg3)
                Hairline()
                if let error = measure.shownError(gate) {
                    GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(BrahmaTheme.spaceS)
                } else if rows.isEmpty {
                    MonoEmptyState(measure.isLoading ? .engine("Measuring") : MeasureModel.noData).frame(height: 64)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        HStack(spacing: 4) {
                            if row.hasDetail {
                                Button { measure.toggle(row.metric) } label: {
                                    Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                                        .font(BrahmaTheme.monoTiny)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(shown: row.expanded ? .engine("Hide detail") : .engine("Show detail"))
                            }
                            GatedText(row.label).font(row.isDetail ? BrahmaTheme.monoSmall : BrahmaTheme.mono)
                                .foregroundStyle(row.isDetail ? BrahmaTheme.text1 : BrahmaTheme.text0)
                                .padding(.leading, row.isDetail ? BrahmaTheme.spaceL : 0)
                                .lineLimit(1)
                        }
                        .frame(width: 260, alignment: .leading)
                        GatedText(row.value).font(BrahmaTheme.mono)
                            .foregroundStyle(row.muted ? BrahmaTheme.text2 : BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.tail).help(shown: row.value)
                            .frame(width: 320, alignment: .leading)
                            .textSelection(.enabled)
                        GatedText(row.basis).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                            .lineLimit(1).truncationMode(.tail).help(shown: row.basis)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .tableRow(index: index)
                }
                Hairline()
                GatedText(MeasureModel.footer).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(BrahmaTheme.spaceS)
            }
        })
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { measure.appeared() }
        .onDisappear { measure.disappeared() }
    }
}
