import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Budget › MEASURE (Plan X6a Task 8): `brahma measure` for the selected company, as a zebra table, one row per metric with its
/// `display` string verbatim (the denominator is always visible), detail rows expandable, a 7 / 28 days / all window picker.
/// "insufficient data" and "not applicable" are drawn in `text2`.
struct MeasurePanel: View {
    /// The window picker's labels (engine text).
    static let windows: [(MeasureModel.Range, Shown)] = [(.days7, .engine("7 DAYS")), (.days28, .engine("28 DAYS")), (.all, .engine("ALL"))]
    let measure: MeasureModel

    var body: some View {
        Panel(title: "MEASURE", padded: false, accessory: {
            HStack(spacing: BrahmaTheme.spaceS) {
                if measure.isLoading { CapsLabel("Measuring…") }
                Segmented(options: Self.windows, selection: measure.range, label: "Measure window") { range in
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
                if let error = measure.errorMessage {
                    Text(verbatim: error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(BrahmaTheme.spaceS)
                } else if measure.rows.isEmpty {
                    MonoEmptyState(measure.isLoading ? .engine("Measuring") : .engine("No report yet.")).frame(height: 64)
                }
                ForEach(Array(measure.rows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        HStack(spacing: 4) {
                            if row.hasDetail {
                                Button { measure.toggle(row.id) } label: {
                                    Image(systemName: measure.expanded.contains(MetricId(row.id)) ? "chevron.down" : "chevron.right")
                                        .font(BrahmaTheme.monoTiny)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(measure.expanded.contains(MetricId(row.id)) ? "Hide detail" : "Show detail")
                            }
                            Text(verbatim: row.label).font(row.isDetail ? BrahmaTheme.monoSmall : BrahmaTheme.mono)
                                .foregroundStyle(row.isDetail ? BrahmaTheme.text1 : BrahmaTheme.text0)
                                .padding(.leading, row.isDetail ? BrahmaTheme.spaceL : 0)
                                .lineLimit(1)
                        }
                        .frame(width: 260, alignment: .leading)
                        Text(verbatim: row.value).font(BrahmaTheme.mono)
                            .foregroundStyle(row.muted ? BrahmaTheme.text2 : BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.tail).help(row.value)
                            .frame(width: 320, alignment: .leading)
                            .textSelection(.enabled)
                        Text(verbatim: row.basis).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                            .lineLimit(1).truncationMode(.tail).help(row.basis)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .tableRow(index: index)
                }
                Hairline()
                Text(verbatim: MeasureModel.footer).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(BrahmaTheme.spaceS)
            }
        })
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { measure.appeared() }
        .onDisappear { measure.disappeared() }
    }
}
