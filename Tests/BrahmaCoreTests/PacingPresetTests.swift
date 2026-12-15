import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 15: the pacing presets' pinned numbers, their effective values (they narrow, never widen; `standard` is today's
/// behaviour exactly) and the daily share (closes at its share, no catch-up, the owner's midnight).
@Suite(.scratch) struct PacingPresetTests {
    @Test func valuesPinned() {
        #expect(PacingPreset.conservative == PacingPreset(name: .conservative, concurrency: 2, fiveHourThreshold: 0.60, reserve: 0.50,
                                                          reserveIsMinimum: true, weeklyBurst: 0.15, dailyShare: true, dailyBurst: 0.05,
                                                          skipIdleRituals: true))
        #expect(PacingPreset.standard == PacingPreset(name: .standard, concurrency: nil, fiveHourThreshold: nil, reserve: 0.30,
                                                      reserveIsMinimum: false, weeklyBurst: 0.15, dailyShare: false, dailyBurst: 0,
                                                      skipIdleRituals: false))
        #expect(PacingPreset.full == PacingPreset(name: .full, concurrency: nil, fiveHourThreshold: 0.97, reserve: 0.10,
                                                  reserveIsMinimum: true, weeklyBurst: 0.15, dailyShare: false, dailyBurst: 0,
                                                  skipIdleRituals: false))
        for name in PacingPresetName.allCases { #expect(PacingPreset.named(name).name == name) }
        // The defaults today's gate uses are the standard preset's.
        #expect(UsageGate.burst == PacingPreset.standard.weeklyBurst)
        #expect(UsageGate.defaultReserve == PacingPreset.standard.reserve)
        #expect(PacingPreset.fullReminder
            == "Full pacing uses as much of your plan as Brahma can. Check Anthropic's usage policy: https://www.anthropic.com/legal/aup")
    }

    /// Ruling 92: a data home that predates Plan X1 (its owner settings already recorded) keeps today's pacing — `standard`, the
    /// pre-X1 limits exactly — when it upgrades; a new home starts `conservative`.
    @Test func upgradedHomeKeepsStandardNewHomeIsConservative() throws {
        let all = Migrations.migrator().migrations
        let x1 = try #require(all.firstIndex(of: "vX1-gateway"))
        for (seedSettings, expected) in [(true, PacingPresetName.standard), (false, .conservative)] {
            let path = try tempDir().appending(path: "pre-x1.sqlite").path
            do {
                let queue = try DatabaseQueue(path: path)
                try Migrations.migrator().migrate(queue, upTo: all[x1 - 1])
                try queue.write { db in
                    try db.execute(sql: """
                        INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt)
                        VALUES ('c1', 'Old Co', 'old-co', 'g', '/tmp/x', 'running', 'balanced', 1, '2026-01-01 00:00:00.000')
                        """)
                    if seedSettings { try db.execute(sql: "INSERT INTO ownerSettings (id, timeZone) VALUES (1, 'Asia/Kolkata')") }
                }
                try queue.close()
            }
            let store = try Store(path: path, migrations: .apply)
            #expect(try store.pacingPreset() == expected, "owner settings recorded before X1: \(seedSettings)")
        }
        let fresh = try Store.inMemory()
        #expect(try fresh.pacingPreset() == .conservative)
        _ = fresh.ownerTimeZone()   // writes the owner settings row, at the column's default
        #expect(try fresh.pacingPreset() == .conservative)
    }

    /// A seeded generator, so a failure replays.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    /// For random modes, hard caps, reserves, company overrides and usage snapshots: `standard` equals today's values and today's
    /// gate exactly; `conservative` and `full` are never more permissive than `standard` (every value, and the gate itself: where
    /// they admit, `standard` admits).
    @Test func narrowsNeverWidens() {
        var rng = Seeded(state: 0x5EED_1515)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<2_000 {
            let mode = UsageMode.allCases.randomElement(using: &rng)!
            let hardCap = Int.random(in: 1...32, using: &rng)
            let share = Double.random(in: 0.1...1, using: &rng)
            let override: Double? = Bool.random(using: &rng) ? Double.random(in: 0...0.9, using: &rng) : nil
            let today = override ?? (1 - share)
            let five = Double.random(in: 0...1, using: &rng)
            let week = Double.random(in: 0...1, using: &rng)
            // Fix round 1: every status, overage in use or allowed, hard limits with and without a reset, stale observations.
            let status = ["allowed", "allowed_warning", "rejected"].randomElement(using: &rng)!
            let resetsAt: Date? = Bool.random(using: &rng) ? now.addingTimeInterval(Double.random(in: -3600...18_000, using: &rng)) : nil
            let observed = now.addingTimeInterval(-Double.random(in: 0...3600, using: &rng))
            let info = RateLimitInfo(status: status, resetsAt: resetsAt,
                                     rateLimitType: ["five_hour", "seven_day", nil].randomElement(using: &rng)!,
                                     isUsingOverage: Int.random(in: 0..<5, using: &rng) == 0,
                                     fiveHourUtilization: Bool.random(using: &rng) ? five : nil, sevenDayUtilization: week, observedAt: observed,
                                     fiveHourResetsAt: Bool.random(using: &rng) ? now.addingTimeInterval(Double.random(in: -600...18_000, using: &rng)) : nil,
                                     sevenDayResetsAt: now.addingTimeInterval(Double.random(in: 3600...(7 * 86_400), using: &rng)),
                                     overageStatus: ["allowed", "rejected", nil].randomElement(using: &rng)!)
            func gate(_ p: PacingPreset) -> UsageGate.Evaluation {
                UsageGate.evaluateParts(info, mode: mode, now: now, reserve: p.reserve(today: today),
                                        threshold: p.fiveHourThreshold(mode), burst: p.weeklyBurst)
            }
            // standard is today's behaviour exactly.
            let s = PacingPreset.standard
            #expect(s.hardCap(hardCap) == hardCap)
            #expect(s.fiveHourThreshold(mode) == UsageGate.threshold(mode))
            #expect(s.reserve(today: today) == today)
            #expect(s.weeklyBurst == UsageGate.burst)
            #expect(s.dailyShare(reserve: today) == nil)
            #expect(gate(s) == UsageGate.evaluateParts(info, mode: mode, now: now, reserve: today))
            for p in [PacingPreset.conservative, .full] {
                #expect(p.hardCap(hardCap) <= s.hardCap(hardCap))
                #expect(p.fiveHourThreshold(mode) <= s.fiveHourThreshold(mode))
                #expect(p.reserve(today: today) >= s.reserve(today: today))
                #expect(p.weeklyBurst <= s.weeklyBurst)
                let (narrow, wide) = (gate(p), gate(s))
                if narrow.fiveHour == .open { #expect(wide.fiveHour == .open, "\(p.name) admits where standard does not") }
                if narrow.pace == .open { #expect(wide.pace == .open, "\(p.name) paces wider than standard") }
            }
        }
        #expect(PacingPreset.conservative.hardCap(16) == 2)
        #expect(PacingPreset.conservative.hardCap(1) == 1, "never above the engine's own cap")
        #expect(PacingPreset.conservative.fiveHourThreshold(.max) == 0.60)
        #expect(PacingPreset.conservative.reserve(today: 0.3) == 0.5)
        #expect(PacingPreset.conservative.reserve(today: 0.8) == 0.8, "a larger company or owner reserve wins")
    }

    /// Fix round 1: the gate cases of `SchedulerTests` (the usage-gate tests), each evaluated with `standard`'s parameters,
    /// give today's answers.
    @Test func existingGateCasesUnderStandard() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func std(_ i: RateLimitInfo?, _ mode: UsageMode, at: Date = now) -> UsageDecision {
            let s = PacingPreset.standard
            return UsageGate.evaluateParts(i, mode: mode, now: at, reserve: s.reserve(today: UsageGate.defaultReserve),
                                           threshold: s.fiveHourThreshold(mode), burst: s.weeklyBurst).combined
        }
        func info(status: String = "allowed", resetsAt: Date? = now.addingTimeInterval(3600), overage: Bool = false,
                  util: Double? = 0.1) -> RateLimitInfo {
            RateLimitInfo(status: status, resetsAt: resetsAt, rateLimitType: "five_hour", isUsingOverage: overage,
                          fiveHourUtilization: util, sevenDayUtilization: 0.2, observedAt: now)
        }
        let reset = now.addingTimeInterval(3600), fallback = now.addingTimeInterval(900)
        #expect(std(info(status: "rejected"), .max) == .closed(until: reset))
        #expect(std(info(overage: true), .max) == .closed(until: reset))
        #expect(std(info(util: 0.85), .low) == .closed(until: reset))
        #expect(std(info(util: 0.85), .max) == .open)
        #expect(std(info(util: 0.80), .low) == .closed(until: reset))
        #expect(std(info(status: "rejected", resetsAt: now.addingTimeInterval(-1)), .max) == .closed(until: fallback))
        #expect(std(info(resetsAt: now.addingTimeInterval(-1), overage: true), .max) == .closed(until: fallback))
        #expect(std(info(resetsAt: now.addingTimeInterval(-1), util: 0.99), .low) == .closed(until: fallback))
        #expect(std(nil, .low) == .open)
        #expect(std(info(status: "rejected", resetsAt: nil), .max) == .closed(until: fallback))
        #expect(std(info(resetsAt: nil, util: nil), .low) == .open)
        #expect(std(info(status: "rejected", resetsAt: now.addingTimeInterval(300)), .max, at: now.addingTimeInterval(300)) == .open)
        let warning = RateLimitInfo(status: "allowed_warning", resetsAt: now.addingTimeInterval(3 * 86400), rateLimitType: "seven_day",
                                    isUsingOverage: false, fiveHourUtilization: 0.3, sevenDayUtilization: 0.40, observedAt: now,
                                    fiveHourResetsAt: now.addingTimeInterval(7200), sevenDayResetsAt: now.addingTimeInterval(3 * 86400))
        for mode in UsageMode.allCases { #expect(std(warning, mode) == .open) }
        var hot = warning; hot.fiveHourUtilization = 0.85
        #expect(std(hot, .low) == .closed(until: now.addingTimeInterval(7200)))
        #expect(std(hot, .max) == .open)
        hot.fiveHourResetsAt = nil
        #expect(std(hot, .low) == .closed(until: now.addingTimeInterval(900)))
        let rejected = RateLimitInfo(status: "rejected", resetsAt: now.addingTimeInterval(5 * 3600), rateLimitType: "seven_day",
                                     isUsingOverage: false, fiveHourUtilization: 0.2, sevenDayUtilization: 1.0, observedAt: now,
                                     fiveHourResetsAt: now.addingTimeInterval(600), sevenDayResetsAt: now.addingTimeInterval(5 * 3600))
        for mode in UsageMode.allCases { #expect(std(rejected, mode) == .closed(until: now.addingTimeInterval(5 * 3600))) }
        let stale = RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                  fiveHourUtilization: 0.99, sevenDayUtilization: nil, observedAt: now)
        #expect(std(stale, .low, at: now.addingTimeInterval(60)) == .closed(until: now.addingTimeInterval(900)))
        #expect(std(stale, .low, at: now.addingTimeInterval(900)) == .open)
        var withReset = stale; withReset.fiveHourResetsAt = now.addingTimeInterval(4 * 3600)
        #expect(std(withReset, .low, at: now.addingTimeInterval(3600)) == .closed(until: now.addingTimeInterval(4 * 3600)))
    }

    @Test func fullReserveFloor() {
        let full = PacingPreset.full
        #expect(full.reserve(today: 0) == 0.10)
        #expect(full.reserve(today: 0.05) == 0.10)
        #expect(full.reserve(today: 0.3) == 0.3, "owner-set above the floor")
        #expect(full.hardCap(8) == 8)
        for mode in UsageMode.allCases { #expect(full.fiveHourThreshold(mode) == min(0.97, UsageGate.threshold(mode))) }
        #expect(full.dailyShare(reserve: 0.3) == nil)
    }

    @Test func dailyShareClosesAtShare() throws {
        let end = Date(timeIntervalSince1970: 1_800_086_400)
        // reserve 50%: the share is 0.5 / 7 + 0.05 ≈ 12.14% of the week.
        let share = 0.5 / 7 + 0.05
        #expect(PacingPreset.conservative.dailyShare(reserve: 0.5) == share)
        #expect(DailyShare.share(reserve: 0.5, burst: 0.05) == share)
        #expect(DailyShare.evaluate(util: share - 0.001, dayStartUtil: 0, reserve: 0.5, burst: 0.05, dayEnd: end) == .open)
        #expect(DailyShare.evaluate(util: share, dayStartUtil: 0, reserve: 0.5, burst: 0.05, dayEnd: end) == .closed(until: end),
                "closed at the share itself")
        #expect(DailyShare.evaluate(util: 0.30 + share - 0.001, dayStartUtil: 0.30, reserve: 0.5, burst: 0.05, dayEnd: end) == .open)
        #expect(DailyShare.evaluate(util: 0.30 + share + 1e-9, dayStartUtil: 0.30, reserve: 0.5, burst: 0.05, dayEnd: end) == .closed(until: end))
        #expect(DailyShare.evaluate(util: 0.9, dayStartUtil: 0.30, reserve: 0.5, burst: 0.05, dayEnd: end) == .closed(until: end))
        // A larger reserve narrows the share.
        #expect(DailyShare.evaluate(util: 0.40, dayStartUtil: 0.30, reserve: 0.8, burst: 0.05, dayEnd: end) == .closed(until: end))
    }

    private func snapshot(_ store: Store, week: Double, at: Date) throws {
        try store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                              fiveHourUtilization: nil, sevenDayUtilization: week, observedAt: at,
                                              sevenDayResetsAt: at.addingTimeInterval(5 * 86_400)))
    }

    /// The baseline is the first snapshot of each owner-calendar day: a day spent idle does not raise the next day's share.
    @Test func dailyShareNoCatchUp() throws {
        let store = try Store.inMemory()
        try store.setOwnerTimeZone("UTC")
        let zone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
        try snapshot(store, week: 0.10, at: day1)
        try snapshot(store, week: 0.11, at: day1.addingTimeInterval(3600))
        #expect(try store.dayStart() == Store.DayStart(util: 0.10, date: "2027-01-15"))
        // Day 2: the first snapshot is the new baseline; nothing of day 1's unused share is added.
        let day2 = day1.addingTimeInterval(86_400)
        try snapshot(store, week: 0.11, at: day2)
        let start = try #require(try store.dayStart())
        #expect(start == Store.DayStart(util: 0.11, date: "2027-01-16"))
        let share = DailyShare.share(reserve: 0.5, burst: 0.05)
        let end = DailyShare.nextMidnight(day2, timeZone: zone)
        #expect(DailyShare.evaluate(util: 0.11 + share - 0.001, dayStartUtil: start.util, reserve: 0.5, burst: 0.05, dayEnd: end) == .open)
        #expect(DailyShare.evaluate(util: 0.11 + share + 1e-9, dayStartUtil: start.util, reserve: 0.5, burst: 0.05, dayEnd: end) == .closed(until: end),
                "one day's share, never two")
        // A later snapshot of the same day never moves the baseline up; a weekly reset (a lower reading) moves it down.
        try snapshot(store, week: 0.20, at: day2.addingTimeInterval(600))
        #expect(try store.dayStart()?.util == 0.11)
        try snapshot(store, week: 0.02, at: day2.addingTimeInterval(1200))
        #expect(try store.dayStart() == Store.DayStart(util: 0.02, date: "2027-01-16"))
    }

    /// The day turns at the owner's midnight in the owner's stored zone, never the machine's or UTC's.
    @Test func dailyShareResetsAtOwnerMidnight() throws {
        let store = try Store.inMemory()
        try store.setOwnerTimeZone("Asia/Kolkata")
        let ist = try #require(TimeZone(identifier: "Asia/Kolkata"))
        // 2027-01-15 18:20 UTC = 23:50 IST; 18:40 UTC = 00:10 IST on the 16th (still the 15th in UTC).
        let before = Date(timeIntervalSince1970: 1_800_037_200)
        let after = before.addingTimeInterval(20 * 60)
        #expect(DailyShare.day(before, timeZone: ist) == "2027-01-15")
        #expect(DailyShare.day(after, timeZone: ist) == "2027-01-16")
        #expect(DailyShare.nextMidnight(before, timeZone: ist) == before.addingTimeInterval(10 * 60))
        #expect(DailyShare.midnight(after, timeZone: ist) == before.addingTimeInterval(10 * 60))
        try snapshot(store, week: 0.40, at: before)
        #expect(try store.dayStart() == Store.DayStart(util: 0.40, date: "2027-01-15"))
        try snapshot(store, week: 0.45, at: after)
        #expect(try store.dayStart() == Store.DayStart(util: 0.45, date: "2027-01-16"), "a new owner day: a new baseline")
    }
}
