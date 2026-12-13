import Foundation
import BrahmaCore

/// One line of an agent's turn, embeddable beside a preview or in the agent inspector (L-3). `text` is verbatim agent data.
/// A turn-stream line, raw (Plan G7: its text is internal; a view draws `TurnStream.shown`).
public struct TurnStreamLine: Equatable, Identifiable, Sendable {
    public var id: Int64
    /// HH:mm:ss.
    var time: String
    public var kind: ActivityKind
    var text: String
}

/// Plan G7: a turn-stream line as drawn.
public struct ShownTurnLine: Equatable, Identifiable, Sendable {
    public var id: Int64
    public var time: Shown
    public var kind: ActivityKind
    public var text: Shown
}

public enum TurnStream {
    public static let maxLines = 200

    /// Plan G7: the lines as drawn through `gate` (the view's observed gate), as one stream (`DisplayGate.lines`: a value
    /// split across lines is withheld on each).
    public static func shown(_ lines: [TurnStreamLine], gate: DisplayGate) -> [ShownTurnLine] {
        let texts = gate.lines(lines.map(\.text))
        return zip(lines, texts).map { line, text in
            ShownTurnLine(id: line.id, time: gate.line(line.time), kind: line.kind, text: text)
        }
    }

    /// Plan G7: the header's `HH:mm` of the last line (its time's first five characters, gated).
    public static func lastTime(_ lines: [TurnStreamLine], gate: DisplayGate) -> Shown? {
        lines.last.map { gate.line(String($0.time.prefix(5))) }
    }
    static let kinds: Set<ActivityKind> = [.toolUse, .message, .turnStarted, .turnFinished, .error, .usage]

    /// That agent's events of that turn (the stream kinds only), oldest first, the last 200.
    public static func lines(events: [ActivityEvent], agentId: String, turnId: String?, timeZone: TimeZone = .current) -> [TurnStreamLine] {
        guard let turnId else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm:ss"
        let mine = events.filter { $0.agentId == agentId && $0.turnId == turnId && kinds.contains($0.kind) && $0.id != nil }
            .sorted { $0.id! < $1.id! }
            .suffix(maxLines)
        return mine.map { TurnStreamLine(id: $0.id!, time: f.string(from: $0.createdAt), kind: $0.kind, text: $0.text) }
    }
}
