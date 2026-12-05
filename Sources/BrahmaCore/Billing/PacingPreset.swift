import Foundation

/// The owner-wide pacing preset's numbers (Plan X1 Task 15, spec §8.2.4; `ownerSettings.pacingPreset`, `PacingPresetName`). A
/// preset paces SUBSCRIPTION usage (Ruling 75): the five-hour threshold, the weekly reserve and burst and the daily share apply to
/// the subscription's usage gate; gateway (provider-key) turns follow their dollar caps. The concurrency ceiling covers every
/// company and both auth routes together. A preset narrows today's values and never widens them; `standard` is exactly today's
/// behaviour.
public struct PacingPreset: Equatable, Sendable {
    public var name: PacingPresetName
    /// Concurrent turns across all companies and both routes; nil: the engine's hard cap (and each company's mode cap) as today.
    public var concurrency: Int?
    /// The five-hour threshold; nil: the company mode's (`UsageGate.threshold`). Never above the mode's.
    public var fiveHourThreshold: Double?
    /// The weekly owner reserve: a floor when `reserveIsMinimum`, otherwise today's default (shown, never applied).
    public var reserve: Double
    public var reserveIsMinimum: Bool
    /// The weekly pace's headroom above the straight line (`UsageGate.pace(burst:)`).
    public var weeklyBurst: Double
    /// Whether the daily share applies (`DailyShare`): `(1 − reserve) / 7 + dailyBurst` of the week per owner-calendar day.
    public var dailyShare: Bool
    public var dailyBurst: Double
    /// Audits and standups do nothing for a company with no landing since the owner's midnight.
    public var skipIdleRituals: Bool

    public init(name: PacingPresetName, concurrency: Int?, fiveHourThreshold: Double?, reserve: Double, reserveIsMinimum: Bool,
                weeklyBurst: Double, dailyShare: Bool, dailyBurst: Double, skipIdleRituals: Bool) {
        self.name = name
        self.concurrency = concurrency
        self.fiveHourThreshold = fiveHourThreshold
        self.reserve = reserve
        self.reserveIsMinimum = reserveIsMinimum
        self.weeklyBurst = weeklyBurst
        self.dailyShare = dailyShare
        self.dailyBurst = dailyBurst
        self.skipIdleRituals = skipIdleRituals
    }

    /// The default: 2 turns, 60% of the five-hour window, at least 50% of the week reserved, the daily share with 5% burst and no
    /// catch-up, and no audits or standups on days nothing landed. The weekly pace keeps today's burst (the daily share is the
    /// tighter guard).
    public static let conservative = PacingPreset(name: .conservative, concurrency: 2, fiveHourThreshold: 0.60, reserve: 0.50,
                                                  reserveIsMinimum: true, weeklyBurst: UsageGate.burst, dailyShare: true,
                                                  dailyBurst: 0.05, skipIdleRituals: true)
    /// Today's behaviour: each company mode's cap and threshold, the owner's reserve (30% by default), the weekly line + 15%.
    public static let standard = PacingPreset(name: .standard, concurrency: nil, fiveHourThreshold: nil, reserve: UsageGate.defaultReserve,
                                              reserveIsMinimum: false, weeklyBurst: UsageGate.burst, dailyShare: false, dailyBurst: 0,
                                              skipIdleRituals: false)
    /// The explicit opt-up: the hard cap, 97%, the owner's reserve with a 10% floor, the weekly line + 15%.
    public static let full = PacingPreset(name: .full, concurrency: nil, fiveHourThreshold: 0.97, reserve: 0.10, reserveIsMinimum: true,
                                          weeklyBurst: UsageGate.burst, dailyShare: false, dailyBurst: 0, skipIdleRituals: false)

    public static func named(_ name: PacingPresetName) -> PacingPreset {
        switch name {
        case .conservative: conservative
        case .standard: standard
        case .full: full
        }
    }

    /// The terms reminder `full` prints (CLI and doctor). A factual reference, not an endorsement (Rulings 7d, 75).
    public static let fullReminder = "Full pacing uses as much of your plan as Brahma can. Check Anthropic's usage policy: https://www.anthropic.com/legal/aup"

    // MARK: Effective values (they narrow, never widen)

    /// The engine's hard cap under this preset: `min(hardCap, concurrency)`.
    public func hardCap(_ hardCap: Int) -> Int { min(hardCap, concurrency ?? .max) }

    /// The five-hour threshold of a company in `mode`: `min(mode's, preset's)`.
    public func fiveHourThreshold(_ mode: UsageMode) -> Double { min(UsageGate.threshold(mode), fiveHourThreshold ?? 1) }

    /// The weekly reserve, given today's (`company.ownerReserve ?? 1 − weeklyShare`): the larger of the two under a floor,
    /// today's unchanged otherwise.
    public func reserve(today: Double) -> Double { reserveIsMinimum ? max(reserve, today) : today }

    /// The daily share of the week (`(1 − reserve) / 7 + dailyBurst`) at `reserve`, or nil when the preset has none.
    public func dailyShare(reserve: Double) -> Double? { dailyShare ? DailyShare.share(reserve: reserve, burst: dailyBurst) : nil }

    // MARK: Text

    /// The preset with its effective numbers, one fact per line (`brahma settings pacing`). `ownerReserve`: `1 − weeklyShare`.
    public func lines(ownerReserve: Double, planTier: PlanTier, timeZone: TimeZone) -> [String] {
        let reserve = self.reserve(today: ownerReserve)
        let modes = UsageMode.allCases
        var out = ["pacing: \(name.rawValue)\(name == .conservative ? " (default)" : "")"]
        if let concurrency {
            out.append("  concurrent turns: \(concurrency), across all companies (subscription and API-key turns together)")
        } else {
            let caps = modes.map { "\($0.rawValue) \(planTier.modeCap($0))" }.joined(separator: ", ")
            out.append("  concurrent turns: the hard cap and each company's mode cap (\(planTier.rawValue): \(caps))")
        }
        let modeThresholds = modes.map { "\($0.rawValue) \(Self.percent(UsageGate.threshold($0)))" }.joined(separator: ", ")
        if let fiveHourThreshold {
            let effective = modes.map { "\($0.rawValue) \(Self.percent(self.fiveHourThreshold($0)))" }.joined(separator: ", ")
            out.append("  five-hour threshold: \(Self.percent(fiveHourThreshold)), or the company mode's if lower (\(effective))")
        } else {
            out.append("  five-hour threshold: the company mode's (\(modeThresholds))")
        }
        let reserveRule = reserveIsMinimum ? "the larger of \(Self.percent(self.reserve)) and yours" : "yours"
        out.append("  weekly reserve: \(Self.percent(reserve)) (\(reserveRule); a company reserve counts the same way)")
        out.append("  weekly pace: the straight line + \(Self.percent(weeklyBurst)) burst; work others wait on still runs")
        if let share = dailyShare(reserve: reserve) {
            out.append("  daily share: \(Self.percent(share, places: 1)) of the week per day ((1 − reserve) ÷ 7 + \(Self.percent(dailyBurst)) burst), "
                       + "no catch-up; it resets at midnight \(timeZone.identifier)")
        } else {
            out.append("  daily share: none")
        }
        out.append(skipIdleRituals ? "  audits and standups: skipped on days with no landed work" : "  audits and standups: always")
        out.append("  companies on an API key follow their dollar caps; the concurrency ceiling covers them too")
        return out
    }

    /// One line for the doctor's `pacing` item.
    public func summary(ownerReserve: Double) -> String {
        let reserve = self.reserve(today: ownerReserve)
        var parts = [concurrency.map { "\($0) concurrent turns" } ?? "mode caps",
                     fiveHourThreshold.map { "five-hour \(Self.percent($0))" } ?? "mode thresholds",
                     "reserve \(Self.percent(reserve))",
                     "weekly burst \(Self.percent(weeklyBurst))"]
        if let share = dailyShare(reserve: reserve) { parts.append("daily share \(Self.percent(share, places: 1))") }
        if skipIdleRituals { parts.append("idle audits and standups skipped") }
        return "\(name.rawValue): " + parts.joined(separator: " · ")
    }

    static func percent(_ fraction: Double, places: Int = 0) -> String {
        places == 0 ? "\(Int((fraction * 100).rounded()))%" : String(format: "%.\(places)f%%", fraction * 100)
    }
}

/// The daily share (Plan X1 Task 15): under `conservative`, at most `(1 − reserve) / 7 + burst` of the week per owner-calendar
/// day, measured from the weekly utilization at the day's first snapshot (`Store.dayStart`). Unused share never carries over:
/// each day starts again from its own baseline. It is the short-window guard (the only one for weekly-only accounts), so it
/// closes every subscription turn, the critical path included, until the owner's next midnight.
public enum DailyShare {
    public static func share(reserve: Double, burst: Double) -> Double { (1 - reserve) / 7 + burst }

    /// Closed until `dayEnd` when `util − dayStartUtil ≥ (1 − reserve) / 7 + burst`.
    public static func evaluate(util: Double, dayStartUtil: Double, reserve: Double, burst: Double, dayEnd: Date) -> UsageDecision {
        util - dayStartUtil >= share(reserve: reserve, burst: burst) ? .closed(until: dayEnd) : .open
    }

    /// Where today's share stands, from the weekly reading and the day's baseline (`dayStartUtil` recorded on `dayStartDate`).
    public struct Reading: Equatable, Sendable {
        /// Of the week, since the day's baseline.
        public var used: Double
        /// The day's share of the week (`(1 − reserve) / 7 + burst`).
        public var share: Double
        /// When the share reopens: the owner's next midnight.
        public var dayEnd: Date
        public var left: Double { share - used }
        public var decision: UsageDecision { used >= share ? .closed(until: dayEnd) : .open }
    }

    /// Today's reading under `preset`: nil when the preset has no daily share, there is no weekly reading, or the baseline is
    /// not of the owner's current day (no snapshot yet today).
    public static func reading(_ preset: PacingPreset, util: Double?, dayStartUtil: Double?, dayStartDate: String?, reserve: Double,
                               timeZone: TimeZone, now: Date) -> Reading? {
        guard let share = preset.dailyShare(reserve: reserve), let util, let start = dayStartUtil,
              dayStartDate == day(now, timeZone: timeZone) else { return nil }
        return Reading(used: util - start, share: share, dayEnd: nextMidnight(now, timeZone: timeZone))
    }

    /// `brahma why`'s line for a closed share: "paused: today's share of the weekly limit is used; resumes <time>".
    public static func pausedText(resumes: String) -> String { "paused: today's share of the weekly limit is used; resumes \(resumes)" }

    /// The line when the closure cannot be read: never shown as open.
    public static let unknownText = "today's share of the weekly limit: unknown (its state could not be read; turns wait)"

    /// The owner-calendar day of `date` in `timeZone`, as `yyyy-MM-dd` (the stored `dayStartDate`).
    public static func day(_ date: Date, timeZone: TimeZone) -> String {
        let parts = calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The owner's midnight that starts the day of `date`.
    public static func midnight(_ date: Date, timeZone: TimeZone) -> Date { calendar(timeZone).startOfDay(for: date) }

    /// The owner's next midnight after `date` (when a closed daily share reopens).
    public static func nextMidnight(_ date: Date, timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        let start = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }
}
