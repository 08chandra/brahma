import SwiftUI
import Charts
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O18 (spec §6.8, E1, E8): merges per day over the last 28 days (`BarMark`), with the turning points as
/// `RuleMark`s whose annotation is a gated text (a deploy, a rollback, a setting change, a stop). Theme colours only; the
/// axis values are engine numbers and dates.
struct OutcomeTimelineChart: View {
    let rows: ResultsRows

    var body: some View {
        let labelled = rows.labelled
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            Text(shown: ResultsModel.chartTitle).font(BrahmaTheme.label).tracking(BrahmaTheme.labelTracking)
                .foregroundStyle(BrahmaTheme.text2)
            Chart {
                ForEach(rows.bars) { bar in
                    BarMark(x: .value("Day", bar.day, unit: .day), y: .value("Merges", bar.merges))
                        .foregroundStyle(BrahmaTheme.accentDim)
                }
                ForEach(rows.marks.filter { $0.kind != .merge }) { mark in
                    RuleMark(x: .value("When", mark.at))
                        .foregroundStyle(Self.color(mark.kind))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: mark.kind == .setting ? [3, 2] : []))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            if let more = labelled[mark.id] {
                                HStack(spacing: BrahmaTheme.spaceXS) {
                                    Text(shown: mark.label).foregroundStyle(Self.color(mark.kind))
                                    if let more = ResultsRows.more(more) { Text(shown: more).foregroundStyle(BrahmaTheme.text2) }
                                }
                                .font(BrahmaTheme.monoTiny).lineLimit(1)
                            }
                        }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine().foregroundStyle(BrahmaTheme.line)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(BrahmaTheme.text2)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(BrahmaTheme.line)
                    AxisValueLabel().foregroundStyle(BrahmaTheme.text2)
                }
            }
            .overlay {
                if rows.isChartEmpty {
                    Text(shown: ResultsModel.chartEmpty).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                        // The card's own colour behind the words, so no gridline runs through them.
                        .padding(BrahmaTheme.spaceS).background(BrahmaTheme.bg2)
                }
            }
        }
        .padding(BrahmaTheme.spaceS)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }

    static func color(_ kind: OutcomeTimeline.Kind) -> Color {
        switch kind {
        case .merge: BrahmaTheme.accent
        case .deploy: BrahmaTheme.success
        case .rollback: BrahmaTheme.warning
        case .setting: BrahmaTheme.text1
        case .stop: BrahmaTheme.danger
        }
    }
}
