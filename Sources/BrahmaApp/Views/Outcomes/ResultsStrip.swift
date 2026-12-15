import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O18 (spec §6.8, E1): the Results strip over Mission Control's split. Four tiles (shipped this week, live,
/// spend, approvals), each opening its screen; the What next button sits in its header; the timeline below is collapsible,
/// collapsed by default on a window under 900 pt. Every text is a `Shown` from `ResultsModel.rows(gate:)`.
struct ResultsStrip: View {
    let model: AppModel
    /// The window's height, for the chart's default (nil: not known yet).
    let windowHeight: CGFloat?
    @State private var results: ResultsModel?
    @State private var chartOpen: Bool?

    var body: some View {
        // A VStack, not a Group: `.task` needs a view even before the first read.
        VStack(spacing: BrahmaTheme.spaceXS) {
            if let results, let rows = results.rows(gate: model.companyGate) {
                header
                HStack(alignment: .top, spacing: BrahmaTheme.spaceXS) {
                    ForEach(rows.tiles) { tile in ResultsTile(tile: tile, open: { model.apply(tile.target) }, export: { model.presentedSheet = $0 }) }
                }
                // The tiles share the tallest one's height, and a short window never squeezes a line out of its tile.
                .fixedSize(horizontal: false, vertical: true)
                if isChartOpen {
                    OutcomeTimelineChart(rows: rows).frame(height: 128)
                }
            }
        }
        // Refreshed when a poll found a change in what the Results read (ResultsModel's key). The 5-minute
        // wake moves the "now"-relative numbers when nothing else changed.
        .task(id: ResultsModel.refreshKey(model)) {
            let m = results ?? ResultsModel(app: model)
            if results == nil { results = m }
            await m.refresh()
        }
        .task(id: model.selectedCompany?.id) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                await results?.refresh()
            }
        }
    }

    private var isChartOpen: Bool {
        chartOpen ?? !ResultsModel.chartCollapsedByDefault(windowHeight: windowHeight.map(Double.init))
    }

    private var header: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            Text(shown: Shown.engine("RESULTS")).font(BrahmaTheme.panelTitle).tracking(BrahmaTheme.labelTracking)
                .foregroundStyle(BrahmaTheme.text1)
            Spacer(minLength: 0)
            // Plan O Task O18: What next moved here from beside the Show bar.
            WhatNextButton(model: model)
            Button(shown: isChartOpen ? ResultsModel.hideChart : ResultsModel.showChart) {
                withAnimation(BrahmaTheme.fast) { chartOpen = !isChartOpen }
            }
            .buttonStyle(.brahma)
        }
    }
}

/// One Results tile: its title, the headline value, up to three lines; the whole tile opens its screen. Shipped also has an
/// Export replay… button in its corner (O10's sheet, for this week).
private struct ResultsTile: View {
    let tile: ResultsRows.Tile
    let open: () -> Void
    let export: (AppSheet) -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shown: tile.title).font(BrahmaTheme.label).tracking(BrahmaTheme.labelTracking).foregroundStyle(BrahmaTheme.text2)
                Text(shown: tile.value).font(BrahmaTheme.bodyStrong)
                    .foregroundStyle(tile.warn ? BrahmaTheme.warning : BrahmaTheme.text0)
                ForEach(Array(tile.lines.prefix(3).enumerated()), id: \.offset) { _, line in
                    Text(shown: line).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text1).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .padding(BrahmaTheme.spaceS)
            .background(BrahmaTheme.bg2)
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(tile.warn ? BrahmaTheme.warning : BrahmaTheme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(shown: tile.title))
        .overlay(alignment: .topTrailing) {
            if let sheet = tile.export {
                Button { export(sheet) } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(BrahmaTheme.text1)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(BrahmaTheme.spaceXS)
                .help("Export this week's replay…")
                .accessibilityLabel("Export this week's replay")
            }
        }
    }
}
