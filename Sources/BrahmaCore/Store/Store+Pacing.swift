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

    /// Today's daily share of `company` under `preset`, from the stored baseline and `info` (nil: none applies or no reading):
    /// the room left today (Ultra's gate 5). Whether the share is closed is the persisted closure's (`activeDailyShareClosure`),
    /// never this reading's.
    public func dailyShareReading(_ company: Company, preset: PacingPreset, info: RateLimitInfo?, now: Date) -> DailyShare.Reading? {
        guard preset.dailyShare else { return nil }
        let start: DayStart?
        do { start = try dayStart() } catch { return nil }
        return DailyShare.reading(preset, util: info?.sevenDayUtilization, dayStartUtil: start?.util, dayStartDate: start?.date,
                                  reserve: pacedReserve(company, preset: preset), timeZone: ownerTimeZone(), now: now)
    }
}

/// What a display shows of a company's daily share (fix round 3): open, the closure in force, or unknown (unreadable).
public enum DailyShareDisplay: Equatable, Sendable {
    case open
    case closed(DailyShareClosure)
    case unknown

    /// The `brahma why` / status / digest line; nil when open.
    public func text(formatTime: (Date) -> String) -> String? {
        switch self {
        case .open: nil
        case .closed(let c): DailyShare.pausedText(resumes: formatTime(c.reopensAt))
        case .unknown: DailyShare.unknownText
        }
    }

    public var closure: DailyShareClosure? { if case .closed(let c) = self { c } else { nil } }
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
        try ProcessRole.refuseInAgentProcess()  // X1 final wave: the engine's write, never an agent process's
        try writer.write { db in
            if let held = try DailyShareClosure.fetchOne(db, key: closure.companyId), held.reopensAt >= closure.reopensAt { return }
            try closure.save(db)
        }
    }

    /// Removes the closure of `companyId` (the engine's daily-share step, once it no longer holds: the owner's midnight or a
    /// weekly reset; a preset without the daily share skips it, never removes it).
    public func clearDailyShareClosure(companyId: String) throws {
        try ProcessRole.refuseInAgentProcess()  // X1 final wave: as `closeDailyShare`
        try writer.write { db in _ = try DailyShareClosure.deleteOne(db, key: companyId) }
    }

    /// The closure in force for `companyId` under `preset` at `now` — the one state the engine's step, `brahma why`, `brahma
    /// status`, the digest, the app, Ultra's gates and the mode policy read. Nil: none, expired, cleared by a weekly reset, or a
    /// preset without the daily share. A closure that cannot be read throws: admission (Ultra, the mode policy) counts it as
    /// closed, displays as unknown (fix round 3). A baseline that cannot be read keeps it in force.
    public func activeDailyShareClosure(companyId: String, preset: PacingPreset, now: Date) throws -> DailyShareClosure? {
        guard preset.dailyShare, let held = try dailyShareClosure(companyId: companyId) else { return nil }
        let start: DayStart?
        do { start = try dayStart() } catch { start = nil }
        return held.holds(now: now, dayStart: start) ? held : nil
    }

    /// The closure in force that holds `company`'s subscription turns: none for an api-key company, or a fallback company running
    /// on its key, which the daily share never holds (its row stays until midnight or a weekly reset: back on the subscription
    /// the same day, it holds again). Throws as `activeDailyShareClosure`.
    public func dailyShareClosureInForce(_ company: Company, preset: PacingPreset, now: Date) throws -> DailyShareClosure? {
        guard company.billingMode != .apiKey else { return nil }
        if company.billingMode == .fallback {
            let onKey: Bool
            do { onKey = try fallbackOnKey(companyId: company.id, now: now) } catch { onKey = false }   // unknown: held (fail closed)
            if onKey { return nil }
        }
        return try activeDailyShareClosure(companyId: company.id, preset: preset, now: now)
    }

    /// What displays show (`brahma why`, `brahma status`, the digest, the app): the closure, or `unknown` when it cannot be read
    /// (never "open").
    public func dailyShareDisplay(_ company: Company, preset: PacingPreset, now: Date) -> DailyShareDisplay {
        do { return try dailyShareClosureInForce(company, preset: preset, now: now).map { .closed($0) } ?? .open } catch { return .unknown }
    }
}

/// Fix round 4 (Ruling 80): the unattended hold. A subscription company without the `--unattended` opt-in runs nothing on the
/// subscription while the owner is away; the engine records when it read the owner away, so `brahma why` and `brahma status`
/// name the hold.
extension Store {
    /// Since when the engine reads the owner as away; nil: present (or never read).
    public func ownerAwaySince() throws -> Date? {
        try writer.read { db in try Date.fetchOne(db, sql: "SELECT ownerAwaySince FROM ownerSettings WHERE id = 1") }
    }

    /// The engine's presence reading (nil: present).
    public func setOwnerAwaySince(_ since: Date?) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET ownerAwaySince = ? WHERE id = 1", arguments: [since])
        }
    }

    /// Whether the unattended rule refuses `company` the subscription given the owner's presence: subscription or fallback
    /// billing, no opt-in. A subscription company is then held; a fallback company is held only when its key is not open
    /// either (T15 follow-up, Ruling 81: `Orchestrator.billingStep` sends it to an open key first).
    public static func heldUnattended(_ company: Company, ownerAway: Bool) -> Bool {
        ownerAway && company.billingMode != .apiKey && !company.unattendedSubscription
    }

    /// `brahma why`/status's line for a company the unattended rule holds (nil: not held, or unreadable). A fallback company
    /// whose `anthropic` caps are open runs on its key and is not held.
    public func unattendedHoldText(_ company: Company, now: Date = Store.now()) -> String? {
        let away: Date?
        do { away = try ownerAwaySince() } catch { return nil }
        guard Store.heldUnattended(company, ownerAway: away != nil) else { return nil }
        if company.billingMode == .fallback {
            // Unreadable caps: the engine holds it (`billingStep`), so the line stands.
            let state: ProviderSpendState?
            do { state = try providerSpendState(companyId: company.id, provider: LaunchAuth.anthropic, now: now) } catch { state = nil }
            if state == .open { return nil }
        }
        return "paused: the owner is away; " + LaunchAuth.unattendedNudge(slug: company.slug)
    }
}
