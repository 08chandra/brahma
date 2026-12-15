import Foundation
import Observation
import BrahmaCore

/// One stage of the setup card as drawn: the tag, title and actor are engine text; the detail and a waiting note (which may
/// name an ask, a key or the company) are gated lines.
public struct SetupRow: Equatable, Sendable, Identifiable {
    public let id: SetupStageID
    public let tag: Shown
    public let title: Shown
    public let actor: Shown
    public let detail: Shown
    public let note: Shown?
    public let isDone: Bool
    public let isNext: Bool
    public let target: SelectTarget?
}

public struct SetupRows: Equatable, Sendable {
    public let visibility: SetupCard.Visibility
    public let stages: [SetupRow]
    public var doneCount: Int { stages.filter(\.isDone).count }
}

/// Plan O Task O16 (spec §6.7, E2): the setup card on Mission Control. The stages are `Store.setupCard` (derived on every
/// read); a view draws only `rows(gate:)`. Dismissing and restoring go through the owner's path (`AppModel.ownerAct`).
@MainActor @Observable
public final class SetupModel {
    public nonisolated static let title: Shown = .engine("SETUP")
    public nonisolated static let complete: Shown = .engine("Setup complete")
    public nonisolated static let showChecklist: Shown = .engine("Show setup checklist")

    @ObservationIgnored private let app: AppModel
    private(set) var companyId: String?
    private(set) var card: SetupCard?
    @ObservationIgnored private var generation = 0

    public init(app: AppModel) { self.app = app }

    public func refresh() async {
        let companyId = app.selectedCompanyId
        if self.companyId != companyId { card = nil }
        self.companyId = companyId
        guard let companyId else { return }
        generation += 1
        let mine = generation
        let store = app.store
        let read = await Task.detached { try? store.setupCard(companyId: companyId) }.value
        guard mine == generation, self.companyId == companyId else { return }
        card = read
    }

    public func dismiss() async {
        guard let companyId = app.selectedCompanyId else { return }
        _ = await app.ownerAct("hide the setup checklist") { store, owner in try store.dismissSetup(companyId: companyId, owner: owner) }
        await refresh()
    }

    public func restore() async {
        guard let companyId = app.selectedCompanyId else { return }
        _ = await app.ownerAct("show the setup checklist") { store, owner in try store.restoreSetup(companyId: companyId, owner: owner) }
        await refresh()
    }

    /// Whether the card shows on Mission Control (Settings' toggle); nil before the first read.
    public var isShown: Bool? { card.map { $0.visibility != .hidden } }

    /// Settings' toggle: off hides the card, on restores it (a finished checklist shows its complete line again).
    public func setShown(_ on: Bool) async {
        if on { await restore() } else { await dismiss() }
    }

    /// The card as drawn through `gate`; nil before the first read (or when it can't be read: the card is not shown).
    public func rows(gate: DisplayGate) -> SetupRows? {
        guard let card else { return nil }
        return SetupRows(visibility: card.visibility, stages: card.stages.map { s in
            var note: Shown?
            if case .waiting(let reason) = s.state { note = gate.line(reason, max: 200) }
            return SetupRow(id: s.id, tag: Self.tag(s.state), title: Self.title(s.id), actor: Self.actor(s.actor),
                            detail: gate.line(s.detail, max: 200), note: note, isDone: s.state == .done, isNext: s.state == .next,
                            target: s.action.map { Self.target($0, app: app) })
        })
    }

    /// Where a stage's action goes. An ask in the Inbox opens it; one that isn't (decided meanwhile) opens the Inbox.
    public static func target(_ action: SetupAction, app: AppModel) -> SelectTarget {
        switch action {
        case .settings: .companySettings
        case .releases: .releases
        case .agents: .agents
        case .backlog: .backlog
        case .preview: .missionControl
        case .ask(let ref): app.work.inbox.first { $0.ref == ref }.map { .ask(id: $0.id) } ?? .inbox
        }
    }

    nonisolated static func title(_ id: SetupStageID) -> Shown {
        switch id {
        case .goal: .engine("Goal")
        case .repo: .engine("Repo")
        case .team: .engine("Team")
        case .firstCheck: .engine("First check")
        case .firstPreview: .engine("First preview")
        case .firstDeploy: .engine("First deploy")
        }
    }

    nonisolated static func actor(_ actor: SetupActor) -> Shown {
        switch actor {
        case .you: .engine("You")
        case .agents: .engine("Agents")
        case .yourApproval: .engine("Needs your approval")
        }
    }

    nonisolated static func tag(_ state: SetupState) -> Shown {
        switch state {
        case .done: .engine("DONE")
        case .next: .engine("NEXT")
        case .waiting: .engine("WAIT")
        case .later: .engine("LATER")
        }
    }
}
