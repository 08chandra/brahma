import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// An agent's "now" (collab design §1.3): who it is (handle, role, state chip, the item it holds), its live diff, its turn
/// stream, its last 30 activity lines, today's usage share, the owner's open requests to it and the taint of its session, with
/// the actions DM, Request a file and Ask to explain. Every string is the model's gated final text, drawn verbatim.
struct AgentNowView: View {
    let model: AppModel
    let now: AgentNowModel
    @State private var requestingFile = false

    private var handle: String { now.actionHandle }

    var body: some View {
        // Plan G7: drawn through the observed gate at every render.
        let gate = model.displayGate(for: model.selectedCompanyId)
        let shown = now.shown(gate: gate)
        ScrollView {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                header(shown)
                if let tainted = shown.taintedBy {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(BrahmaTheme.warning)
                        GatedText(tainted).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    }
                }
                actions
                section("Live diff") {
                    // Fix round 1 (I-1): the model's verified diff with the model's chips; a refused diff shows the refusal.
                    if !now.liveChips.isEmpty { RefChipRow(chips: now.liveChips) }
                    if let refusal = shown.liveRefusal {
                        RefUnavailableView(caption: .engine("NOT SHOWN"), text: refusal).frame(height: 80)
                    } else if let diff = now.liveDiff {
                        DiffView(diff: diff, gate: model.companyGate, updatedText: "updated just now")
                            .frame(height: 260)
                            .overlay(Rectangle().strokeBorder(BrahmaTheme.line, lineWidth: 1))
                    } else {
                        Text(shown: shown.item == nil ? .engine("NO ITEM IN HAND") : .engine("NO CHANGES YET"))
                            .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    }
                }
                section("Turn") {
                    TurnStreamView(stream: now.stream, gate: gate)
                        .frame(height: 220)
                }
                section("Activity") {
                    if shown.activity.isEmpty {
                        Text(shown: .engine("NO ACTIVITY YET")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(shown.activity.enumerated()), id: \.offset) { i, line in
                                GatedText(line)
                                    .font(BrahmaTheme.monoSmall)
                                    .foregroundStyle(BrahmaTheme.text1)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .tableRow(index: i, height: BrahmaTheme.denseRowHeight)
                            }
                        }
                    }
                }
                section("Usage") {
                    GatedText(shown.usageShare).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                }
                section("Open requests") {
                    if shown.openRequests.isEmpty {
                        Text(shown: .engine("NONE")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    } else {
                        ForEach(Array(shown.openRequests.enumerated()), id: \.offset) { _, q in
                            GatedText(q).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0).lineLimit(2)
                        }
                    }
                }
            }
            .padding(BrahmaTheme.spaceM)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(BrahmaTheme.bg0)
        .sheet(isPresented: $requestingFile) {
            RequestFileSheet(model: model, handle: handle, item: now.actionItem)
                .background(BrahmaTheme.bg1)
                .preferredColorScheme(.dark)
        }
    }

    private func header(_ shown: ShownAgentNow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
            GatedText(shown.handle).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
            GatedText(shown.role).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
            StatusChip(label: shown.state, color: stateColor(shown), pulse: shown.running)
            if let item = shown.item {
                MonoChip(text: item, color: BrahmaTheme.text0, fill: BrahmaTheme.bg4).help("The item it holds")
            }
            Spacer(minLength: 0)
        }
    }

    private var actions: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            Button { model.select(.dm(handle: handle)) } label: { Label("DM", systemImage: "bubble.left") }
                .buttonStyle(.brahma)
            Button { requestingFile = true } label: { Label("Request a file", systemImage: "doc.badge.arrow.up") }
                .buttonStyle(.brahma)
            Button {
                RefActions.askToExplain(model: model, ref: WorkRef(kind: .agent, id: handle))
            } label: { Label("Ask to explain", systemImage: "questionmark.bubble") }
                .buttonStyle(.brahma)
            Spacer(minLength: 0)
        }
    }

    private func stateColor(_ shown: ShownAgentNow) -> Color {
        let s = shown.state.text.lowercased()
        if s.hasPrefix("running") { return BrahmaTheme.running }
        if s == "ready" { return BrahmaTheme.ready }
        if s == "blocked" { return BrahmaTheme.blocked }
        if s == "killed" { return BrahmaTheme.killed }
        return BrahmaTheme.sleeping
    }

    private func section<Content: View>(_ title: StaticString, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            CapsLabel(title, font: BrahmaTheme.panelTitle, color: BrahmaTheme.text1)
            content()
        }
    }
}
