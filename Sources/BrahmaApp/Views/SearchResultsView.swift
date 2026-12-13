import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Search hits as dense zebra tables: MESSAGES (mono `channel · sender · HH:mm` meta line, then the text on two lines), then
/// the memory-wide groups ITEMS, ASKS, HANDBOOK, RESOURCES and MEMORY (at most five each, owner scope; mono `ref · @author ·
/// date` meta line, then the title and snippet). A tainted hit carries neither title nor snippet, only its ref and a TAINTED
/// chip. Everything shown is rendered verbatim.
struct SearchResultsView: View {
    let model: AppModel

    var body: some View {
        let query = model.search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits = model.search.hits
        let groups = model.search.groups
        let total = hits.count + groups.reduce(0) { $0 + $1.hits.count }
        Panel(title: "Search results", padded: false, accessory: {
            CapsLabel(model.search.isSearching ? .engine("SEARCHING…") : Shown.engine("\(total) HITS"), font: BrahmaTheme.monoTiny)
        }) {
            // Plan G5 (Plan C carry): while the values can't be read the memory groups are hidden; that is said here, inline, for
            // as long as it holds (the model clears it on a run that reads them, and on a company switch).
            if model.search.notice != nil {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(BrahmaTheme.warning)
                    Text(shown: SearchModel.memoryNeedsValuesText).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(minHeight: BrahmaTheme.denseRowHeight)
                .background(BrahmaTheme.bg2)
                .overlay(alignment: .bottom) { Hairline() }
            }
            if total == 0 && groups.isEmpty && model.search.withheldMessages == 0 {
                if model.search.isSearching {
                    Color.clear
                } else {
                    VStack {
                        Text(shown: model.displayGate(for: model.selectedCompanyId).line("Nothing matches “" + query + "”.", max: 400))
                            .font(BrahmaTheme.monoSmall.weight(.medium))
                            .foregroundStyle(BrahmaTheme.text2)
                            .multilineTextAlignment(.center)
                            .padding(BrahmaTheme.spaceL)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !hits.isEmpty || model.search.withheldMessages > 0 {
                            groupHeader(.engine("MESSAGES"), count: hits.count)
                            ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                                Button { Task { await model.open(hit) } } label: { row(hit) }
                                    .buttonStyle(.plain)
                                    .tableRow(index: index, height: 46)
                                    .accessibilityElement(children: .combine)
                            }
                            if model.search.withheldMessages > 0 {
                                // Plan G7: message hits holding a stored value: one withheld row, never drawn.
                                Text(shown: SearchModel.withheldHitsText(model.search.withheldMessages))
                                    .font(BrahmaTheme.monoSmall).italic().foregroundStyle(BrahmaTheme.text2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .tableRow(index: hits.count, height: BrahmaTheme.denseRowHeight)
                            }
                        }
                        ForEach(groups) { group in
                            groupHeader(model.companyGate.line(group.title.uppercased()), count: group.hits.count)
                            ForEach(Array(group.hits.enumerated()), id: \.element.docId) { index, hit in
                                Button { Task { await model.open(memoryHit: hit) } } label: { row(hit) }
                                    .buttonStyle(.plain)
                                    .tableRow(index: index, height: 46)
                                    .accessibilityElement(children: .combine)
                            }
                            if group.withheld > 0 {
                                // Plan G5 (Plan C carry): a hit that can't be drawn is one withheld row, never silently gone.
                                Text(shown: SearchModel.withheldHitsText(group.withheld))
                                    .font(BrahmaTheme.monoSmall).italic().foregroundStyle(BrahmaTheme.text2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .tableRow(index: group.hits.count, height: BrahmaTheme.denseRowHeight)
                            }
                        }
                    }
                }
            }
        }
        .padding(BrahmaTheme.spaceXS)
        .background(BrahmaTheme.bg0)
    }

    private func groupHeader(_ title: Shown, count: Int) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            CapsLabel(title)
            MonoChip(text: Shown.engine("\(count)"))
            Spacer()
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.denseRowHeight)
        .frame(maxWidth: .infinity)
        .background(BrahmaTheme.bg3)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityAddTraits(.isHeader)
    }

    /// Plan G7: drawn through the observed gate at render (`SearchModel.shown`).
    private func row(_ hit: SearchHit) -> some View {
        let shown = SearchModel.shown(hit, gate: model.displayGate(for: model.selectedCompanyId), timeZone: model.ownerTimeZone)
        return VStack(alignment: .leading, spacing: 2) {
            GatedText(shown.header)
                .font(BrahmaTheme.monoTiny)
                .foregroundStyle(BrahmaTheme.text2)
                .lineLimit(1)
            GatedText(shown.text)
                .font(BrahmaTheme.body)
                .foregroundStyle(BrahmaTheme.text0)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ hit: MemoryHit) -> some View {
        // G6–G9 fix round 1: the hit's text (gated when searched) is drawn through the observed gate again, as `Shown`.
        let gate = model.displayGate(for: model.selectedCompanyId)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: BrahmaTheme.spaceXS) {
                Text(shown: gate.line("\(hit.ref) · \(author(hit)) · \(HandbookPresentation.timestamp(hit.updatedAt, model.ownerTimeZone))", max: 400))
                    .font(BrahmaTheme.monoTiny)
                    .foregroundStyle(BrahmaTheme.text2)
                    .lineLimit(1).truncationMode(.middle)
                if hit.tainted { HandbookChip(label: "TAINTED").help(shown: gate.line(hit.taintReason ?? "outside content", max: 400)) }
            }
            Text(shown: gate.show(hit.snippet.map { hit.title + " — " + $0 } ?? hit.title))
                .font(BrahmaTheme.body)
                .foregroundStyle(hit.tainted ? BrahmaTheme.text2 : BrahmaTheme.text0)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func author(_ hit: MemoryHit) -> String {
        guard let id = hit.authorId else { return "engine" }
        if id == "owner" { return "You" }
        if id == "system" { return "engine" }
        return "@" + (model.handles[id] ?? "unknown")
    }
}
