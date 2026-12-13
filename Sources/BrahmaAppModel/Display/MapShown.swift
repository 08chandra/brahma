import Foundation
import BrahmaCore

// Plan G7: the map's cards and chips as drawn. The map model cleans its text (`MapText.clean`); the views draw these, gated
// through the observed gate at every refresh (a value stored later is withheld within one refresh).

public struct ShownMapHoverCard: Equatable, Sendable {
    public var handle: Shown
    public var role: Shown
    public var stateLabel: Shown
    public var state: AgentState
    public var trust: ShownMapTrust?
    public var team: Shown
    public var manager: Shown
    public var reports: Shown
    public var item: Shown
    public var blocker: Shown
    public var hasBlocker: Bool
    public var meter: Shown?
    public var perks: Shown?
}

public struct ShownMapTrust: Equatable, Sendable {
    public var label: Shown
    public var title: Shown
    public var tier: Int
}

public struct ShownMapTeamCard: Equatable, Sendable {
    public struct Member: Equatable, Sendable, Identifiable {
        /// The agent's id (an action value: select it), never drawn.
        public var id: EntityID
        public var handle: Shown
        public var label: Shown
        /// The accessibility label (`handle, label`, gated whole).
        public var accessibility: Shown
        public var state: AgentState
    }
    public var title: Shown
    public var lead: Shown
    public var counts: StateCounts
    public var members: [Member]
    public var vacancies: Shown
    public var hasVacancies: Bool
}

public struct ShownMapChip: Equatable, Sendable {
    public var text: Shown
    public var isWarning: Bool
    public var dismissible: Bool
}

extension MapHoverCard {
    public func shown(gate: DisplayGate) -> ShownMapHoverCard {
        func text(_ s: String?) -> Shown { s.flatMap { $0.isEmpty ? nil : gate.line($0) } ?? .engine("—") }
        return ShownMapHoverCard(
            handle: gate.line(handle), role: gate.line(role), stateLabel: gate.line(stateLabel), state: state,
            trust: trust.map { ShownMapTrust(label: gate.line($0.label), title: gate.line($0.title, max: 400), tier: $0.tier) },
            team: text(team), manager: text(manager), reports: .engine("\(reports)"), item: text(item), blocker: text(blocker),
            hasBlocker: !blocker.isEmpty, meter: meter.map { gate.line($0.line) },
            perks: perks.isEmpty ? nil : gate.line(perks.joined(separator: ", "), max: 400))
    }
}

extension MapTeamCard {
    public func shown(gate: DisplayGate) -> ShownMapTeamCard {
        ShownMapTeamCard(
            title: gate.line(title), lead: gate.line(lead), counts: counts,
            members: members.map { m in
                ShownMapTeamCard.Member(id: m.id, handle: gate.line(m.handle), label: gate.line(m.label),
                                        accessibility: gate.line(m.handle + ", " + m.label), state: m.state)
            },
            vacancies: .engine("\(vacancies)"), hasVacancies: vacancies > 0)
    }
}

extension MapChip {
    public func shown(gate: DisplayGate) -> ShownMapChip {
        ShownMapChip(text: gate.line(text), isWarning: isWarning, dismissible: dismissible)
    }
}

// MARK: - G7b: the SpriteKit chart (Ruling G-R7b)

/// An agent card as the SpriteKit chart draws it: only `Shown` text (`MapModel.shownAgent`), so the scene can draw nothing
/// else. `id` is an action value, never drawn.
public struct ShownMapAgent: Equatable, Sendable {
    public struct Trust: Equatable, Sendable {
        public var label: Shown
        public var tier: Int
    }
    public var id: EntityID
    public var state: AgentState
    public var paused: Bool
    public var handle: Shown
    public var role: Shown
    public var item: Shown?
    public var trust: Trust?
    public var perks: [Shown]
    public var meterFraction: Double?
}

/// An open seat's card as the chart draws it.
public struct ShownMapVacancy: Equatable, Sendable {
    public var title: Shown
    public var note: Shown?
}

extension DisplayGate {
    /// G7b: a gate over no stored values: the synthetic demo company (`--map-demo`), which has none. Internal.
    static func noStoredValues() -> DisplayGate { DisplayGate(knownValues: []) }

    /// G7b: a map label: withheld when a raw source in `raw` (the text before `MapText.clean` cut or joined it) holds a value,
    /// else `line(drawn)`.
    public func mapLine(_ drawn: String, raw: [String?] = []) -> Shown {
        if raw.contains(where: { $0.map(holds) ?? false }) { return .withheldLine }
        return line(drawn)
    }
}

extension VisualEvent {
    /// G7b: what a hand-off particle prints (the item key), gated; nil for every other kind.
    public func shownLabel(gate: DisplayGate) -> Shown? {
        guard case .handoff = kind, let label, !label.isEmpty else { return nil }
        return gate.line(label)
    }
}
