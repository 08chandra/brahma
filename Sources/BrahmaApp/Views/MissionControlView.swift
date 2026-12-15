import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Layout B: PREVIEW and AGENT MAP side by side over ACTIVITY, with draggable 1 px dividers.
struct MissionControlView: View {
    let model: AppModel
    @State private var topHeight: CGFloat = 300
    @State private var previewWidth: CGFloat = 460

    var body: some View {
        GeometryReader { geo in
            let maxTop = max(240, geo.size.height - 140)
            let maxPreview = max(200, geo.size.width - 300)
            VStack(spacing: 0) {
                // Plan O Task O16: the setup card above the split while it is shown.
                SetupCardView(model: model).padding([.horizontal, .top], BrahmaTheme.spaceXS)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(2)
                // Plan O Task O18 (E1): the Results strip and its collapsible timeline; nothing below changes.
                // The view's bottom edge in the window is the window's height: its own leaves out the top bar and any banner.
                ResultsStrip(model: model, windowHeight: geo.frame(in: .global).maxY).padding([.horizontal, .top], BrahmaTheme.spaceXS)
                    .layoutPriority(2)
                HStack(spacing: 0) {
                    // Plan C C7a: the Show bar and the OPENED strip sit above the tab strip.
                    PreviewPane(model: model) { ShowBar(model: model) }
                        .frame(width: min(previewWidth, maxPreview))
                    SplitDivider(width: $previewWidth, range: 200...maxPreview, axis: .vertical)
                    AgentMapPlaceholder(model: model)
                        .frame(maxWidth: .infinity)
                }
                .padding(BrahmaTheme.spaceXS)
                // At the height it was dragged to, or less: what is above it never pushes the activity feed out of the window.
                .frame(minHeight: 200, maxHeight: min(topHeight, maxTop))
                .layoutPriority(1)
                SplitDivider(width: $topHeight, range: 240...maxTop, axis: .horizontal)
                ActivityFeedView(model: model, compact: true)
                    .frame(minHeight: 96, maxHeight: .infinity)
            }
        }
        .background(BrahmaTheme.bg0)
    }
}

struct AgentMapPlaceholder: View {
    let model: AppModel

    var body: some View {
        Panel(title: "Agent map", padded: false, accessory: {
            MonoChip(text: "MAP VIEW COMING SOON", color: BrahmaTheme.text1, fill: BrahmaTheme.bg4)
        }, content: {
            ZStack {
                GridBackground()
                if model.snapshot.agents.isEmpty {
                    VStack(spacing: BrahmaTheme.spaceM) {
                        MonoEmptyState("No agents yet.").fixedSize()
                        Button("Hire Agent") { model.presentedSheet = .hire }
                            .buttonStyle(.brahma)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: BrahmaTheme.spaceS)],
                                  alignment: .leading, spacing: BrahmaTheme.spaceS) {
                            ForEach(model.snapshot.agents, id: \.id) { agent in
                                AgentNode(agent: agent, shown: ShownAgentRow.make(agent, turn: nil, handles: model.handles,
                                                                  gate: model.companyGate, timeZone: model.ownerTimeZone)) {
                                    model.select(.agents)
                                    model.selectedAgent = agent.entityID
                                }
                            }
                        }
                        .padding(BrahmaTheme.spaceM)
                    }
                }
            }
        })
    }
}

private struct AgentNode: View {
    let agent: Agent
    /// Plan G7: the card as drawn (through the observed gate).
    let shown: ShownAgentRow
    let onTap: () -> Void

    private var color: Color {
        agent.paused && agent.state != .killed ? BrahmaTheme.sleeping : BrahmaTheme.statusColor(for: agent.state)
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().strokeBorder(color, lineWidth: 2).frame(width: 9, height: 9)
                    GatedText(shown.handle)
                        .font(BrahmaTheme.bodyStrong)
                        .foregroundStyle(BrahmaTheme.text0)
                        .lineLimit(1)
                }
                GatedText(shown.role)
                    .font(BrahmaTheme.body)
                    .foregroundStyle(BrahmaTheme.text1)
                    .lineLimit(1)
                StatusChip(label: shown.state, color: color)
                if let blocker = shown.blocker {
                    GatedText(blocker)
                        .font(BrahmaTheme.monoSmall)
                        .foregroundStyle(BrahmaTheme.text2)
                        .lineLimit(1)
                }
            }
            .padding(BrahmaTheme.spaceS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg2))
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(color.opacity(0.7), lineWidth: 1))
            .opacity(agent.state == .killed ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
