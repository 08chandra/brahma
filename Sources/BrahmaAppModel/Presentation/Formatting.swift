import Foundation
import BrahmaCore

public struct StateCounts: Equatable, Sendable {
    public var running = 0, ready = 0, blocked = 0, sleeping = 0, killed = 0

    public init(_ agents: [Agent]) {
        for a in agents {
            switch a.state {
            case .running: running += 1
            case .ready: ready += 1
            case .blocked: blocked += 1
            case .sleeping: sleeping += 1
            case .killed: killed += 1
            }
        }
    }

    public var total: Int { running + ready + blocked + sleeping + killed }

    var line: String { "\(running) running · \(ready) ready · \(blocked) blocked · \(sleeping) sleeping" }
    /// Plan G12a: the same line as engine text (counts and engine words only).
    public var shownLine: Shown { .engine("\(running) running · \(ready) ready · \(blocked) blocked · \(sleeping) sleeping") }
}

public enum ChannelTitle {
    public static func title(_ c: Channel) -> String {
        switch c.kind {
        case .channel:
            return "#" + c.name
        case .dm:
            let parts = c.name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let handles = parts.first == "dm" ? Array(parts.dropFirst()) : parts
            let others = handles.filter { $0 != "owner" }
            // The engine's own conversation reads "system", not "@system": it is not an agent.
            return (others.isEmpty ? handles : others).map { $0 == "system" ? $0 : "@" + $0 }.joined(separator: " · ")
        }
    }
}

public enum TimeText {
    private static func format(_ d: Date, _ pattern: String, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = pattern
        return f.string(from: d)
    }

    public static func hm(_ d: Date, timeZone: TimeZone = .current) -> String { format(d, "HH:mm", timeZone) }
    public static func hms(_ d: Date, timeZone: TimeZone = .current) -> String { format(d, "HH:mm:ss", timeZone) }
}

public enum UsageText {
    public static func line(_ info: RateLimitInfo?, now: Date, timeZone: TimeZone = .current) -> String {
        guard let info else { return "Usage: no data yet" }
        func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a" }
        var s = "5h \(pct(info.fiveHourUtilization)) · 7d \(pct(info.sevenDayUtilization))"
        if let reset = info.resetsAt, reset > now { s += " · resets \(TimeText.hm(reset, timeZone: timeZone))" }
        return s
    }

    /// The 7-day pace line: "7D on pace" or "7D ahead by 12%". Nil until a usage reading exists.
    public static func pace(_ pace: Pace?) -> String? {
        pace.map { "7D \($0.text)" }
    }

    /// `preset`, `reserve` and `dailyShareReopens` (the persisted closure's reopening): the pacing preset's view (Plan X1 Task
    /// 15); the defaults are today's gate.
    public static func gateLine(_ info: RateLimitInfo?, mode: UsageMode, now: Date, timeZone: TimeZone = .current,
                                preset: PacingPreset = .standard, reserve: Double = UsageGate.defaultReserve,
                                dailyShareReopens: Date? = nil, dailyShareUnknown: Bool = false) -> String? {
        if dailyShareUnknown { return "Today's share of the weekly limit: unknown — new turns may wait" }
        if let until = dailyShareReopens, until > now {
            return "Today's share of the weekly limit is used — new turns resume at \(TimeText.hm(until, timeZone: timeZone))"
        }
        let gate = UsageGate.evaluateParts(info, mode: mode, now: now, reserve: reserve, threshold: preset.fiveHourThreshold(mode),
                                           burst: preset.weeklyBurst).combined
        guard case .closed(let until) = gate else { return nil }
        return "Usage limit — new turns resume at \(TimeText.hm(until, timeZone: timeZone))"
    }
}

public enum BlockerText {
    public static func describe(_ b: Blocker?, handles: [String: String], timeZone: TimeZone = .current) -> String {
        switch b {
        case nil: return ""
        case .agent(let id): return "Waiting on @\(handles[id] ?? id)"
        case .owner(let reason, _): return "Waiting on you: \(reason)"
        case .workItem(_, let key): return "Waiting on \(key)"
        case .usageLimit(let until): return "Usage limit until \(TimeText.hm(until, timeZone: timeZone))"
        case .turnBudget(let until): return "Turn budget until \(TimeText.hm(until, timeZone: timeZone))"
        case .retry(let until, let failures):
            return "Retrying after failure \(failures) at \(TimeText.hm(until, timeZone: timeZone))"
        }
    }
}

public enum CompanyInitials {
    public static func of(_ name: String) -> String {
        let letters = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap { $0.first }
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }
}
