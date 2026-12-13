import Foundation
import BrahmaCore

public enum ActivityFilter: String, CaseIterable, Sendable {
    case all, messages, turns, states, work, problems
    /// Plan C: shares, access decisions and refusals, exports and show requests (design §4.7).
    case sharing

    /// Plan G7: the filter's name as drawn (engine text).
    public var shownTitle: Shown {
        switch self {
        case .all: .engine("All")
        case .messages: .engine("Messages")
        case .turns: .engine("Turns")
        case .states: .engine("State changes")
        case .work: .engine("Work")
        case .problems: .engine("Problems")
        case .sharing: .engine("Sharing")
        }
    }

    var title: String {
        switch self {
        case .all: "All"
        case .messages: "Messages"
        case .turns: "Turns"
        case .states: "State changes"
        case .work: "Work"
        case .problems: "Problems"
        case .sharing: "Sharing"
        }
    }

    public func includes(_ k: ActivityKind) -> Bool {
        switch self {
        case .all: true
        case .messages: k == .message
        case .turns: k == .turnStarted || k == .turnFinished || k == .toolUse
        case .states: k == .stateChanged
        case .work: k == .work || k == .approval || k == .preview || k == .release || k == .resource || k == .merge
        case .problems: k == .usage || k == .error
        case .sharing: k == .share || k == .access || k == .export || k == .show
        }
    }
}

public enum ActivityText {
    /// Plan G7: an activity line as drawn: the whole line (handle and text) gated as one, through the observed gate.
    public static func shown(_ e: ActivityEvent, handles: [String: String], gate: DisplayGate) -> Shown {
        gate.line(line(e, handles: handles), max: 400)
    }

    /// Plan G7: an event's `HH:mm:ss` (engine text).
    public static func time(_ e: ActivityEvent, timeZone: TimeZone) -> Shown {
        .engine("\(e.createdAt, pattern: "HH:mm:ss", timeZone: timeZone)")
    }

    public static func line(_ e: ActivityEvent, handles: [String: String]) -> String {
        guard e.kind == .stateChanged, let id = e.agentId else { return e.text }
        return "@\(handles[id] ?? id) " + e.text.replacingOccurrences(of: " -> ", with: " → ")
    }
}

public enum AgentBadge {
    /// Plan G7: the badge as drawn (engine text: the state's own words).
    public static func shown(_ a: Agent) -> Shown {
        if a.state == .killed { return .engine("killed") }
        if a.state == .running && a.paused { return .engine("running (pausing)") }
        if a.paused { return .engine("paused") }
        switch a.state {
        case .ready: return .engine("ready")
        case .running: return .engine("running")
        case .blocked: return .engine("blocked")
        case .sleeping: return .engine("sleeping")
        case .killed: return .engine("killed")
        }
    }

    public static func label(_ a: Agent) -> String {
        if a.state == .killed { return "killed" }
        if a.state == .running && a.paused { return "running (pausing)" }
        if a.paused { return "paused" }
        return a.state.rawValue
    }
}
