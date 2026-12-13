import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Agent roster (dense table) with a right-hand inspector while an agent is selected.
struct AgentsView: View {
    @Bindable var model: AppModel
    @State private var sortKey: SortKey = .agent
    @State private var ascending = true

    enum SortKey { case agent, role, model, state, lastTurn }

    private var agents: [Agent] {
        let list = model.snapshot.agents
        let sorted = list.sorted { a, b in
            switch sortKey {
            case .agent: return a.name < b.name
            case .role: return (a.role, a.name) < (b.role, b.name)
            case .model: return (a.model, a.name) < (b.model, b.name)
            case .state: return (AgentBadge.label(a), a.name) < (AgentBadge.label(b), b.name)
            case .lastTurn:
                let ta = model.snapshot.lastTurns[a.id]?.startedAt ?? .distantPast
                let tb = model.snapshot.lastTurns[b.id]?.startedAt ?? .distantPast
                return (ta, a.name) < (tb, b.name)
            }
        }
        return ascending ? sorted : sorted.reversed()
    }

    /// While the inspector shows REPLAY, the roster keeps only its Agent, Role and State columns and the inspector takes
    /// the rest of the width.
    private var compact: Bool { model.selectedAgent.map { model.isReplaying(agent: $0) } ?? false }

    var body: some View {
        HStack(spacing: 0) {
            Panel(title: "Agents", padded: false, accessory: {
                Button { model.presentedSheet = .hire } label: { Label("Hire Agent", systemImage: "person.badge.plus") }
                    .buttonStyle(.brahma)
            }, content: { roster })
            .frame(width: compact ? 340 : nil)
            if let id = model.selectedAgent, let detail = model.detail(agent: id) {
                Hairline(axis: .vertical)
                AgentInspector(model: model, detail: detail)
                    .frame(minWidth: compact ? 420 : 300, maxWidth: compact ? .infinity : 300)
                    .frame(maxHeight: .infinity)
                    .background(BrahmaTheme.bg2)
            }
        }
        .padding(BrahmaTheme.spaceS)
    }

    private func header(_ title: StaticString, _ key: SortKey) -> some View {
        ColumnHeader(title, sorted: sortKey == key ? ascending : nil) {
            if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = true }
        }
    }

    @ViewBuilder private var roster: some View {
        if model.snapshot.agents.isEmpty {
            MonoEmptyState("No agents yet", detail: "Hire the first agent to get started.")
        } else {
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    header("Agent", .agent).frame(width: 110, alignment: .leading)
                    header("Role", .role).frame(width: 90, alignment: .leading)
                    if !compact { header("Model", .model).frame(width: 70, alignment: .leading) }
                    header("State", .state).frame(width: 110, alignment: .leading)
                    if !compact {
                        ColumnHeader("Note").frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
                        header("Last turn", .lastTurn).frame(width: 90, alignment: .leading)
                    }
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.rowHeight)
                .background(BrahmaTheme.bg3)
                .overlay(alignment: .bottom) { Hairline() }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                            row(agent)
                                .tableRow(index: index, selected: agent.entityID == model.selectedAgent)
                                .onTapGesture { model.selectedAgent = agent.entityID }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func row(_ a: Agent) -> some View {
        let turn = model.snapshot.lastTurns[a.id]
        let killed = a.state == .killed
        // Plan G7: through the observed gate.
        let shown = ShownAgentRow.make(a, turn: turn, handles: model.handles, gate: model.companyGate,
                                       timeZone: model.ownerTimeZone)
        return HStack(spacing: BrahmaTheme.spaceS) {
            GatedText(shown.handle)
                .font(BrahmaTheme.monoSmall)
                .foregroundStyle(killed ? BrahmaTheme.text2 : BrahmaTheme.text0)
                .strikethrough(killed)
                .lineLimit(1)
                .frame(width: 110, alignment: .leading)
            GatedText(shown.role).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                .lineLimit(1).frame(width: 90, alignment: .leading)
            if !compact {
                GatedText(shown.model).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                    .lineLimit(1).frame(width: 70, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                StateTag(agent: a)
                if let chip = shown.modeChip {
                    GatedText(chip).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.running).lineLimit(1)
                }
            }
            .frame(width: 110, alignment: .leading)
            if !compact {
                GatedText(shown.blocker ?? .engine(""))
                    .font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    .lineLimit(1)
                    .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
                GatedText(shown.lastTurn)
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    .frame(width: 90, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Colored dot plus the `AgentBadge` label.
private struct StateTag: View {
    let agent: Agent

    var body: some View {
        let color = BrahmaTheme.statusColor(for: agent.state)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            GatedText(AgentBadge.shown(agent))
                .font(BrahmaTheme.monoSmall)
                .foregroundStyle(agent.state == .killed ? BrahmaTheme.text2 : color)
                .lineLimit(1)
        }
    }
}

private struct AgentInspector: View {
    let model: AppModel
    let detail: AgentDetail
    @State private var confirmKill = false

    var body: some View {
        let a = detail.agent
        let shown = detail.shown(gate: model.companyGate)
        let replaying = model.isReplaying(agentId: a.id)
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "Inspector") {
                // REPLAY: the agent's day (owner only), in place of the detail.
                Segmented(options: [(false, "Detail" as StaticString), (true, "Replay")], selection: replaying, label: "Inspector view") { on in
                    if on { model.openReplay(agentId: a.id) } else { model.closeReplay() }
                }
            }
            if replaying, let replay = model.replay {
                ReplayView(replay: replay)
            } else {
                details(a, shown)
            }
        }
        .task(id: a.id) {
            model.observeTurnStream(agentId: a.id)
            await model.billing.reload()
        }
        // X1-48: while shown, the tick rereads Billing (spend and probe results stay live).
        .onAppear { model.billing.appeared() }
        .onDisappear { model.billing.disappeared() }
        .onDisappear { model.stopObservingTurnStream() }
        .confirmationDialog(Text(shown: shown.killTitle), isPresented: $confirmKill, titleVisibility: .visible) {
            Button(role: .destructive) { Task { await model.kill(agentId: a.id) } } label: {
                Text(shown: shown.killButton)
            }
        } message: {
            Text(shown: shown.killMessage)
        }
    }

    private func details(_ a: Agent, _ shown: ShownAgentDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    MonogramAvatar(monogram: String(a.name.prefix(2)).uppercased(), color: BrahmaTheme.roleColor(a.role))
                    GatedText(shown.handle)
                        .font(BrahmaTheme.mono.weight(.semibold))
                        .foregroundStyle(BrahmaTheme.text0)
                        .strikethrough(a.state == .killed)
                        .lineLimit(1)
                    if let acting = shown.acting { WarningChip(label: acting) }
                    if let mode = shown.modeChip { StatusChip(label: mode, color: BrahmaTheme.running) }
                }
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Role", value: shown.role),
                    KeyValueRow(label: "Model", value: shown.model, mono: true),
                    KeyValueRow(label: "State", value: shown.state, mono: true,
                                valueColor: BrahmaTheme.statusColor(for: a.state)),
                    KeyValueRow(label: "Reports to", value: shown.managerHandle, mono: true),
                    KeyValueRow(label: "Team", value: shown.team),
                    KeyValueRow(label: "Reports", value: shown.reportCount, mono: true),
                ] + (shown.blocker.map { [KeyValueRow(label: "Blocker", value: $0)] } ?? []))
                ModelRouteRows(lines: model.billing.agentRoutes(a.id, gate: model.companyGate))
                Hairline()
                CapsLabel("Last turn")
                GatedText(shown.lastTurnLine).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                if let summary = shown.lastTurnSummary {
                    GatedText(summary)
                        .font(BrahmaTheme.body)
                        .foregroundStyle(BrahmaTheme.text0)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
                Hairline()
                TurnStreamView(stream: model.turnStream(agentId: a.id), gate: model.companyGate)
                    .frame(minHeight: 80, maxHeight: 220)
                Hairline()
                if a.state == .killed {
                    Text(shown: .engine("Killed — history kept.")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Message") { model.openDM(handle: a.name) }.buttonStyle(.brahmaPrimary)
                    Button("Pause") { Task { await model.setAgentPaused(a.id, true) } }
                        .buttonStyle(.brahma).disabled(!detail.canPause)
                    Button("Wake") { Task { await model.setAgentPaused(a.id, false) } }
                        .buttonStyle(.brahma).disabled(!detail.canWake)
                    Button("Kill…") { confirmKill = true }
                        .buttonStyle(.brahma).disabled(!detail.canKill)
                }
            }
            .padding(BrahmaTheme.spaceM)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The inspector's MODEL row (Plan X1 Task 18): per class the route that serves the agent, where it was found and its probe
/// level, or the runtime default. Plan G over X1: each line is `BillingModel`'s projection through the company's gate.
private struct ModelRouteRows: View {
    let lines: [BillingModel.AgentRouteLine]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                CapsLabel("Model routes")
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                            GatedText(line.modelClass).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                                .frame(width: 64, alignment: .leading)
                            GatedText(line.target).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0)
                                .lineLimit(1).truncationMode(.middle).help(shown: line.target)
                        }
                        if let scopeLine = line.scopeLine {
                            GatedText(scopeLine).font(BrahmaTheme.monoTiny)
                                .foregroundStyle(line.probedAgent ? BrahmaTheme.text2 : BrahmaTheme.warning)
                                .padding(.leading, 64 + BrahmaTheme.spaceS)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Model routes")
        }
    }
}
