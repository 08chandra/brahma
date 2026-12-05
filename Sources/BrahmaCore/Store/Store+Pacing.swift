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

/// A company's daily-share closure (Plan X1 Task 15, Ruling 77): persisted, so a restarted engine and every reader see the
/// closure the engine made. It holds until `reopensAt` (the owner's midnight after `closedAt`), unless the day's baseline drops
/// below `baseline` (the weekly window reset); a reading without the weekly window never reopens it.
public struct DailyShareClosure: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "dailyShareClosure"
    public var companyId: String
    public var closedAt: Date
    public var reopensAt: Date
    /// The day's baseline the share was measured from, and that owner-calendar day (`Store.DayStart`).
    public var baseline: Double
    public var baselineDate: String
    public var reason: String

    public init(companyId: String, closedAt: Date, reopensAt: Date, baseline: Double, baselineDate: String, reason: String) {
        self.companyId = companyId; self.closedAt = closedAt; self.reopensAt = reopensAt; self.baseline = baseline
        self.baselineDate = baselineDate; self.reason = reason
    }

    /// Whether it still holds at `now` against the stored baseline `dayStart` (nil: unknown, so it holds). Only a lower baseline
    /// of the same day is a weekly reset: another day's (a restored snapshot's, say) never reopens it.
    public func holds(now: Date, dayStart: Store.DayStart?) -> Bool {
        guard reopensAt > now else { return false }
        guard let dayStart, dayStart.date == baselineDate else { return true }
        return dayStart.util >= baseline - 1e-12
    }
}

extension Store {
    /// The stored closure of `companyId`, whatever its state.
    public func dailyShareClosure(companyId: String) throws -> DailyShareClosure? {
        try writer.read { db in try DailyShareClosure.fetchOne(db, key: companyId) }
    }

    /// Records a closure (the engine's daily-share step). One already stored that reopens later is kept (the stricter wins).
    public func closeDailyShare(_ closure: DailyShareClosure) throws {
        try writer.write { db in
            if let held = try DailyShareClosure.fetchOne(db, key: closure.companyId), held.reopensAt >= closure.reopensAt { return }
            try closure.save(db)
        }
    }

    /// Removes the closure of `companyId` (reopened: the owner's midnight, a weekly reset, or a preset without the daily share).
    public func clearDailyShareClosure(companyId: String) throws {
        try writer.write { db in _ = try DailyShareClosure.deleteOne(db, key: companyId) }
    }

    /// The closure in force for `company` under `preset` at `now` — the one state the engine's step, `brahma why`, `brahma
    /// status`, the digest, the app, Ultra's gates and the mode policy read. Nil: none, expired, cleared by a weekly reset, or a
    /// preset without the daily share. A baseline that cannot be read keeps it in force.
    public func activeDailyShareClosure(companyId: String, preset: PacingPreset, now: Date) -> DailyShareClosure? {
        guard preset.dailyShare else { return nil }
        let held: DailyShareClosure?
        do { held = try dailyShareClosure(companyId: companyId) } catch { return nil }
        guard let held else { return nil }
        let start: DayStart?
        do { start = try dayStart() } catch { start = nil }
        return held.holds(now: now, dayStart: start) ? held : nil
    }

    /// The closure in force that holds `company`'s subscription turns (what `brahma why`, `brahma status`, the digest and the
    /// app show): none for an api-key company, or a fallback company running on its key, which the daily share never holds.
    public func dailyShareClosureInForce(_ company: Company, preset: PacingPreset, now: Date) -> DailyShareClosure? {
        guard company.billingMode != .apiKey else { return nil }
        if company.billingMode == .fallback {
            let onKey: Bool
            do { onKey = try fallbackOnKey(companyId: company.id, now: now) } catch { onKey = false }
            if onKey { return nil }
        }
        return activeDailyShareClosure(companyId: company.id, preset: preset, now: now)
    }
}
