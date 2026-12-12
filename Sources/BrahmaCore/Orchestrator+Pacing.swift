import Foundation

// Plan X1 Task 15: the owner-wide pacing preset in the tick. The usage step (step "3." of `schedule`) narrows the five-hour
// threshold, the weekly reserve and burst with it, and under `conservative` adds the daily share; admission and dispatch keep
// model turns under the preset's ceiling (`SchedulerConfig.turnCeiling`); the audit and standup passes skip companies with no
// landing since the owner's midnight. Presets pace the subscription (Ruling 75): gateway turns are never held by them, except
// by the turn ceiling, which covers both routes. Engine work (checks, merges, smoke, releases) is never held by the ceiling.

extension Orchestrator {
    /// The owner-wide preset; unreadable: `conservative`, the strictest (fail closed).
    nonisolated func pacingPreset() -> PacingPreset {
        do { return PacingPreset.named(try store.pacingPreset()) } catch {
            log("the pacing preset could not be read (\(error)); conservative pacing applies")
            return .conservative
        }
    }

    /// The day's baseline; unreadable: none (the tick goes on; a stored closure stays in force).
    func dayStartForTick() -> Store.DayStart? {
        do { return try store.dayStart() } catch {
            log("the daily share's baseline could not be read (\(error)); closures in force stay until midnight")
            return nil
        }
    }

    /// The daily share's decision for a company at `reserve`, on the ONE persisted closure (Ruling 77): a stored closure holds
    /// until the owner's midnight or a weekly reset, across engine restarts and whatever later readings say; otherwise today's
    /// reading (`DailyShare.reading`) closes it when the share is used — stored, with one activity line. A closure that cannot
    /// be read or written keeps the company closed for a short retry (fail closed).
    func dailyShareStep(company c: Company, preset: PacingPreset, info: RateLimitInfo?, reserve: Double,
                        dayStart: Store.DayStart?, timeZone: TimeZone, now: Date) -> UsageDecision {
        let retry = UsageDecision.closed(until: now.addingTimeInterval(Self.usageRetry))
        let held: DailyShareClosure?
        do { held = try store.dailyShareClosure(companyId: c.id) } catch {
            log("the daily-share closure of \(c.id) could not be read (\(error)); its subscription turns wait")
            return preset.dailyShare ? retry : .open
        }
        if let held {
            // Deleted only at its midnight or on a weekly reset (fix round 3); a preset without the daily share skips it.
            if !held.holds(now: now, dayStart: dayStart) {
                attempt { try store.clearDailyShareClosure(companyId: c.id) }
            } else if preset.dailyShare {
                return .closed(until: held.reopensAt)
            } else {
                return .open
            }
        }
        guard preset.dailyShare, let start = dayStart,
              let reading = DailyShare.reading(preset, util: info?.sevenDayUtilization, dayStartUtil: start.util, dayStartDate: start.date,
                                               reserve: reserve, timeZone: timeZone, now: now),
              case .closed(let until) = reading.decision else { return .open }
        let reason = "daily share used (\(PacingPreset.percent(reading.used, places: 1)) of the week today, share "
            + "\(PacingPreset.percent(reading.share, places: 1)), \(preset.name.rawValue) pacing)"
        do {
            try store.closeDailyShare(DailyShareClosure(companyId: c.id, closedAt: now, reopensAt: until, baseline: start.util,
                                                        baselineDate: start.date, reason: reason))
        } catch {
            log("the daily-share closure of \(c.id) could not be stored (\(error)); retried next tick")
            return retry
        }
        attempt {
            try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage,
                                                text: reason + " until \(until.ISO8601Format()); subscription turns wait for the owner's midnight",
                                                createdAt: now))
        }
        return .closed(until: until)
    }

    /// Whether the company's daily share holds its subscription turns now (the persisted state, as every reader sees it; the
    /// mode inputs read it off the actor). Unreadable: closed (fail closed, fix round 3).
    nonisolated func dailyShareClosed(company: Company, now: Date) -> Bool {
        do { return try store.dailyShareClosureInForce(company, preset: pacingPreset(), now: now) != nil } catch {
            log("the daily-share closure of \(company.id) could not be read (\(error)); the mode policy treats it as closed")
            return true
        }
    }

    /// Ruling 80: whether the owner is away now (`ownerPresence`), recorded in the store when it changes (`ownerAwaySince`), so
    /// `brahma why` and `brahma status` name the unattended hold the usage step applies.
    func readOwnerPresence(now: Date) -> Bool {
        let away = ownerPresence.isAway()
        if recordedOwnerAway != away {
            do {
                try store.setOwnerAwaySince(away ? now : nil)
                recordedOwnerAway = away
            } catch {
                log("the owner's presence could not be recorded (\(error)); retried next tick")
            }
        }
        return away
    }

    /// T15 follow-up (Ruling 81): forgets the presence reading (engine start and shutdown), so `ownerAwaySince` never outlives
    /// the engine that read it; an engine that died without its shutdown leaves it until the next engine's start clears it.
    func clearOwnerPresence() {
        recordedOwnerAway = nil
        do { try store.setOwnerAwaySince(nil) } catch { log("the owner's presence reading could not be cleared (\(error))") }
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
