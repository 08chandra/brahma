import Foundation

// Plan X1 Task 15: the owner-wide pacing preset in the tick. The usage step (step "3." of `schedule`) narrows the hard cap, the
// five-hour threshold, the weekly reserve and burst with it, and under `conservative` adds the daily share; the audit and standup
// passes skip companies with no landing since the owner's midnight. Presets pace the subscription (Ruling 75): gateway turns are
// never held by them, except by the concurrency ceiling, which covers both routes.

extension Orchestrator {
    /// The owner-wide preset; unreadable: `conservative`, the strictest (fail closed).
    func pacingPreset() -> PacingPreset {
        do { return PacingPreset.named(try store.pacingPreset()) } catch {
            log("the pacing preset could not be read (\(error)); conservative pacing applies")
            return .conservative
        }
    }

    /// The daily share's decision for a company at `reserve`: open when the preset has none, there is no weekly reading, or the
    /// baseline is not of the owner's current day (no snapshot yet today); otherwise `DailyShare.evaluate`, closed until the
    /// owner's next midnight.
    func dailyShareDecision(_ preset: PacingPreset, info: RateLimitInfo?, reserve: Double, dayStart: Store.DayStart?,
                            timeZone: TimeZone, now: Date) -> UsageDecision {
        guard preset.dailyShare, let util = info?.sevenDayUtilization, let start = dayStart,
              start.date == DailyShare.day(now, timeZone: timeZone) else { return .open }
        return DailyShare.evaluate(util: util, dayStartUtil: start.util, reserve: reserve, burst: preset.dailyBurst,
                                   dayEnd: DailyShare.nextMidnight(now, timeZone: timeZone))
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

    /// A company's daily share closed: its subscription turns wait until `until` (the owner's midnight), the critical path
    /// included. One activity line per closure.
    func closeForDailyShare(company c: Company, until: Date, used: Double, share: Double, now: Date) {
        guard loggedDailyClosed.insert(c.id).inserted else { return }
        let text = "daily share used (\(PacingPreset.percent(used, places: 1)) of the week today, share \(PacingPreset.percent(share, places: 1)), "
            + "conservative pacing) until \(until.ISO8601Format()); subscription turns wait for the owner's midnight"
        attempt {
            try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage, text: text, createdAt: now))
        }
    }
}
