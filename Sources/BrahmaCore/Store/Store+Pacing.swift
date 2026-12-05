import Foundation
import GRDB

/// Plan X1 Task 15 (fix round 1): the pacing preset as every reader outside the tick sees it — Ultra's gates, the mode policy,
/// `brahma status`, `brahma why`, the digest and the app — so they show and judge what the usage step applies.
extension Store {
    /// The preset in force; unreadable: `conservative`, the strictest (as the engine).
    public func activePacing() -> PacingPreset {
        do { return PacingPreset.named(try pacingPreset()) } catch { return .conservative }
    }

    /// The weekly reserve of `company` under `preset`: today's (`company.ownerReserve ?? 1 − weeklyShare`) narrowed by it.
    public func pacedReserve(_ company: Company, preset: PacingPreset) -> Double {
        preset.reserve(today: company.ownerReserve ?? (1 - weeklyShare()))
    }

    /// The weekly pace of `company` under `preset` (its reserve and burst).
    public func pacedPace(_ company: Company, preset: PacingPreset, info: RateLimitInfo?, now: Date, pctPerDollar: Double? = nil) -> Pace? {
        UsageGate.pace(info, reserve: pacedReserve(company, preset: preset), now: now, pctPerDollar: pctPerDollar, burst: preset.weeklyBurst)
    }

    /// Today's daily share of `company` under `preset`, from the stored baseline and `info` (nil: none applies or no reading).
    /// The engine also keeps a closure until midnight when a later reading lacks the weekly window; this is the stored view.
    public func dailyShareReading(_ company: Company, preset: PacingPreset, info: RateLimitInfo?, now: Date) -> DailyShare.Reading? {
        guard preset.dailyShare else { return nil }
        let start: DayStart?
        do { start = try dayStart() } catch { return nil }
        return DailyShare.reading(preset, util: info?.sevenDayUtilization, dayStartUtil: start?.util, dayStartDate: start?.date,
                                  reserve: pacedReserve(company, preset: preset), timeZone: ownerTimeZone(), now: now)
    }
}
