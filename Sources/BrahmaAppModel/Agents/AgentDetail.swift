import Foundation
import BrahmaCore

/// An agent's inspector, raw (Plan G7: its text is internal; a view draws `shown(gate:)`).
public struct AgentDetail: Equatable, Sendable {
    public var agent: Agent
    var stateLabel: String
    var blockerText: String
    var lastTurnLine: String
    var lastTurnSummary: String?
    public var canPause: Bool
    public var canWake: Bool
    public var canKill: Bool
    /// The handle of the agent's manager, nil for the root or when the manager left.
    var managerHandle: String? = nil
    var team: String? = nil
    /// Live agents that report to this one.
    public var reportCount = 0
    /// "ceo" while the agent stands in for a CEO who left.
    var actingRole: String? = nil
    /// What the running turn uses, e.g. "Deep R2 · high"; nil unless the agent is running a turn that recorded a mode.
    var modeChip: String? = nil

    /// Plan G7: the inspector as drawn through `gate` (the view's observed gate).
    public func shown(gate: DisplayGate) -> ShownAgentDetail {
        let handle = gate.line("@" + agent.name)
        let held = handle.isWithheld
        return ShownAgentDetail(
            handle: handle, role: gate.line(agent.role), model: gate.line(agent.model), state: AgentBadge.shown(agent),
            blocker: blockerText.isEmpty ? nil : gate.line(blockerText, max: 400), lastTurnLine: gate.line(lastTurnLine),
            lastTurnSummary: lastTurnSummary.flatMap { $0.isEmpty ? nil : gate.show($0) },
            managerHandle: managerHandle.map { gate.line("@" + $0) } ?? .engine("—"),
            team: team.map { gate.line($0) } ?? .engine("—"), reportCount: .engine("\(reportCount)"),
            acting: actingRole.map { gate.line("Acting " + $0) }, modeChip: modeChip.map { gate.line($0) },
            killTitle: held ? .engine("Kill this agent?") : gate.line("Kill @\(agent.name)?"),
            killButton: held ? .engine("Kill") : gate.line("Kill @\(agent.name)"),
            killMessage: held ? .engine("The agent stops for good. Its history is kept. This can't be undone.")
                              : gate.line("@\(agent.name) stops for good. Its history is kept. This can't be undone.", max: 400))
    }
}

/// Plan G7: an agent's inspector as drawn.
public struct ShownAgentDetail: Equatable, Sendable {
    public var handle: Shown
    public var role: Shown
    public var model: Shown
    public var state: Shown
    public var blocker: Shown?
    public var lastTurnLine: Shown
    public var lastTurnSummary: Shown?
    public var managerHandle: Shown
    public var team: Shown
    public var reportCount: Shown
    public var acting: Shown?
    public var modeChip: Shown?
    public var killTitle: Shown
    public var killButton: Shown
    public var killMessage: Shown
}

/// Plan G7: an agent's row (the Agents table, Mission Control's cards, the pickers) as drawn.
public struct ShownAgentRow: Equatable, Sendable {
    public var handle: Shown
    public var role: Shown
    public var model: Shown
    public var state: Shown
    public var blocker: Shown?
    public var modeChip: Shown?
    public var lastTurn: Shown

    /// Through `gate`: every field company text but the state (engine) and the time.
    public static func make(_ a: Agent, turn: Turn?, handles: [String: String], gate: DisplayGate, timeZone: TimeZone) -> ShownAgentRow {
        let blocker = BlockerText.describe(a.blocker, handles: handles, timeZone: timeZone)
        let time: Shown = turn.map { .engine("\($0.endedAt ?? $0.startedAt, pattern: "HH:mm", timeZone: timeZone)") } ?? .engine("—")
        return ShownAgentRow(handle: gate.line("@" + a.name), role: gate.line(a.role), model: gate.line(a.model),
                             state: AgentBadge.shown(a), blocker: blocker.isEmpty ? nil : gate.line(blocker, max: 400),
                             modeChip: a.state == .running ? ModeChipText.line(turn).map { gate.line($0) } : nil, lastTurn: time)
    }
}

public enum ModeChipText {
    /// "Deep R2 · high", from the turn's recorded mode, rung and effort.
    public static func line(_ turn: Turn?) -> String? {
        guard let turn, turn.outcome == .inProgress, let raw = turn.mode, let mode = WorkMode(rawValue: raw) else { return nil }
        var parts = mode.title
        if let rung = turn.rung { parts += " R\(rung)" }
        if let effort = turn.effort { parts += " · \(effort)" }
        return parts
    }
}

extension AppModel {
    public func hire(_ form: HireForm) async throws -> Agent {
        let existing = Set(snapshot.agents.map { $0.name.lowercased() })
        if let message = form.validate(existingHandles: existing) { throw FormError.invalid(message) }
        guard let companyId = selectedCompanyId else { throw FormError.invalid("Select a company first") }
        let handle = form.normalizedHandle, role = form.trimmedRole, model = form.model.rawValue
        let store = self.store
        let agent: Agent
        do {
            agent = try await Task.detached { try store.hire(companyId: companyId, name: handle, role: role, model: model) }.value
        } catch StoreError.duplicateName {
            throw FormError.invalid("@\(handle) already exists")
        } catch StoreError.invalidName {
            throw FormError.invalid(HireForm.formatMessage)
        }
        await tick(forceSnapshot: true)
        selectedAgentId = agent.id
        return agent
    }

    public func setAgentPaused(_ agentId: String, _ paused: Bool) async {
        let store = self.store
        do {
            _ = try await Task.detached { try store.setPaused(agentId: agentId, paused) }.value
            await tick(forceSnapshot: true)
        } catch {
            errorMessage = "Couldn't \(paused ? "pause" : "wake") the agent: \(error)"
        }
    }

    public func kill(agentId: String) async {
        let store = self.store
        let handle = snapshot.agents.first { $0.id == agentId }?.name ?? agentId
        do {
            _ = try await Task.detached { try store.transition(agentId: agentId, to: .killed) }.value
            await tick(forceSnapshot: true)
        } catch is LifecycleError {
            errorMessage = "@\(handle) is already killed"
            await tick(forceSnapshot: true)
        } catch {
            errorMessage = "Couldn't kill @\(handle): \(error)"
        }
    }

    public func openDM(handle: String) { select(.dm(handle: handle)) }

    public func detail(agentId: String, timeZone: TimeZone? = nil) -> AgentDetail? {
        guard let a = snapshot.agents.first(where: { $0.id == agentId }) else { return nil }
        let timeZone = timeZone ?? ownerTimeZone
        let turn = snapshot.lastTurns[agentId]
        let line: String
        if let turn {
            if turn.outcome == .inProgress {
                line = "in progress since \(TimeText.hm(turn.startedAt, timeZone: timeZone))"
            } else {
                line = "\(turn.outcome.rawValue) at \(TimeText.hm(turn.endedAt ?? turn.startedAt, timeZone: timeZone))"
            }
        } else {
            line = "No turns yet"
        }
        let alive = a.state != .killed
        return AgentDetail(
            agent: a, stateLabel: AgentBadge.label(a),
            blockerText: BlockerText.describe(a.blocker, handles: handles, timeZone: timeZone),
            lastTurnLine: line, lastTurnSummary: turn?.summary,
            canPause: alive && !a.paused,
            canWake: alive && (a.paused || a.state == .sleeping || a.state == .blocked),
            canKill: alive,
            managerHandle: a.managerId.flatMap { id in snapshot.agents.first { $0.id == id }?.name },
            team: a.team, reportCount: snapshot.agents.filter { $0.managerId == a.id && $0.state != .killed }.count,
            actingRole: a.actingRole, modeChip: a.state == .running ? ModeChipText.line(turn) : nil)
    }
}
