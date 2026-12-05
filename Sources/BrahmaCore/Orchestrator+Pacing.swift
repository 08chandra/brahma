import Foundation

// Plan X1 Task 15: the owner-wide pacing preset in the tick. The usage step (step "3." of `schedule`) narrows the five-hour
// threshold, the weekly reserve and burst with it, and under `conservative` adds the daily share; admission and dispatch keep
// model turns under the preset's ceiling (`SchedulerConfig.turnCeiling`); the audit and standup passes skip companies with no
// landing since the owner's midnight. Presets pace the subscription (Ruling 75): gateway turns are never held by them, except
// by the turn ceiling, which covers both routes. Engine work (checks, merges, smoke, releases) is never held by the ceiling.

/// The daily-share closures in force, per company (fix round 1, Important 2): once closed, a company stays closed until the
/// owner's midnight, whatever later readings say (a snapshot without the weekly window, or the engine's own nil reading on a
/// 429, never reopens it), unless the weekly window resets (the day's baseline drops). Shared with the mode inputs, which are
/// read off the actor.
final class DailyClosures: @unchecked Sendable {
    struct Closure: Equatable {
        var until: Date
        /// The baseline the share was measured from: a lower one means the weekly window reset.
        var baseline: Double
    }

    private let lock = NSLock()
    private var byCompany: [String: Closure] = [:]

    func closure(_ companyId: String) -> Closure? { lock.withLock { byCompany[companyId] } }
    func set(_ companyId: String, _ closure: Closure?) { lock.withLock { byCompany[companyId] = closure } }
}

extension Orchestrator {
    /// The owner-wide preset; unreadable: `conservative`, the strictest (fail closed).
    nonisolated func pacingPreset() -> PacingPreset {
        do { return PacingPreset.named(try store.pacingPreset()) } catch {
            log("the pacing preset could not be read (\(error)); conservative pacing applies")
            return .conservative
        }
    }

    /// The day's baseline; unreadable: none (the tick goes on; a closure already in force stays).
    func dayStartForTick() -> Store.DayStart? {
        do { return try store.dayStart() } catch {
            log("the daily share's baseline could not be read (\(error)); closures in force stay until midnight")
            return nil
        }
    }

    /// The daily share's decision for a company at `reserve`: a closure in force holds until the owner's midnight (or a weekly
    /// reset); otherwise today's reading (`DailyShare.reading`) closes it when the share is used, with one activity line.
    func dailyShareStep(company c: Company, preset: PacingPreset, info: RateLimitInfo?, reserve: Double,
                        dayStart: Store.DayStart?, timeZone: TimeZone, now: Date) -> UsageDecision {
        guard preset.dailyShare else {
            dailyClosures.set(c.id, nil)
            loggedDailyClosed.remove(c.id)
            return .open
        }
        if let held = dailyClosures.closure(c.id) {
            let weeklyReset = dayStart.map { $0.util < held.baseline - 1e-12 } ?? false
            if held.until > now, !weeklyReset { return .closed(until: held.until) }
            dailyClosures.set(c.id, nil)
        }
        guard let start = dayStart,
              let reading = DailyShare.reading(preset, util: info?.sevenDayUtilization, dayStartUtil: start.util, dayStartDate: start.date,
                                               reserve: reserve, timeZone: timeZone, now: now),
              case .closed(let until) = reading.decision else {
            loggedDailyClosed.remove(c.id)
            return .open
        }
        dailyClosures.set(c.id, DailyClosures.Closure(until: until, baseline: start.util))
        if loggedDailyClosed.insert(c.id).inserted {
            let text = "daily share used (\(PacingPreset.percent(reading.used, places: 1)) of the week today, share "
                + "\(PacingPreset.percent(reading.share, places: 1)), conservative pacing) until \(until.ISO8601Format()); "
                + "subscription turns wait for the owner's midnight"
            attempt {
                try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage, text: text, createdAt: now))
            }
        }
        return .closed(until: until)
    }

    /// Whether the company's daily share is closed now (the mode inputs read it off the actor).
    nonisolated func dailyShareClosed(companyId: String, now: Date) -> Bool {
        dailyClosures.closure(companyId).map { $0.until > now } ?? false
    }

    /// The companies whose audits and standups wait this tick: under a preset that skips idle rituals, those with no landing
    /// since the owner's midnight (`Store.landedCount`). A count that cannot be read: skipped too (the rituals cost turns; the
    /// next tick asks again).
    func idleRitualCompanies(_ preset: PacingPreset, companies: [Company], timeZone: TimeZone, now: Date) -> Set<String> {
        guard preset.skipIdleRituals else { return [] }
        let since = DailyShare.midnight(now, timeZone: timeZone)
        var idle = Set<String>()
        for c in companies {
            do {
                if try store.landedCount(companyId: c.id, since: since) == 0 { idle.insert(c.id) }
            } catch {
                log("the landings of \(c.id) could not be read (\(error)); its audits and standups wait")
                idle.insert(c.id)
            }
        }
        return idle
    }
}
