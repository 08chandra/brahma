import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 15: `brahma settings pacing [conservative|standard|full]` shows the preset with its effective numbers and sets
/// it (owner shell); `full` prints the terms reminder; both forms refuse inside an agent turn (Ruling 21). The doctor's `pacing`
/// item says the same.
@Suite(.scratch) struct PacingCommandTests {
    @Test func showsEffectiveNumbers() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        let fresh = try runBrahma(["settings", "pacing"], home: home)
        #expect(fresh.status == 0, "\(fresh.stderr)")
        #expect(fresh.stdout.contains("pacing: conservative (default)\n"), "\(fresh.stdout)")
        #expect(fresh.stdout.contains("  concurrent turns: 2, across all companies (subscription and API-key turns together)\n"), "\(fresh.stdout)")
        #expect(fresh.stdout.contains("  five-hour threshold: 60%, or the company mode's if lower (low 60%, balanced 60%, max 60%)\n"), "\(fresh.stdout)")
        #expect(fresh.stdout.contains("  weekly reserve: 50% (the larger of 50% and yours; a company reserve counts the same way)\n"), "\(fresh.stdout)")
        #expect(fresh.stdout.contains("  daily share: 12.1% of the week per day ((1 − reserve) ÷ 7 + 5% burst), no catch-up"), "\(fresh.stdout)")
        #expect(fresh.stdout.contains("  audits and standups: skipped on days with no landed work\n"), "\(fresh.stdout)")
        #expect(!fresh.stdout.contains("usage policy"), "the reminder is full's")

        // The effective numbers follow the owner's own reserve (weekly share 60%: reserve 40%).
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        try store.setWeeklyShare(0.6)
        #expect(try runBrahma(["settings", "pacing"], home: home).stdout.contains("  weekly reserve: 50% (the larger of 50% and yours"),
                "conservative keeps its floor")
        let standard = try runBrahma(["settings", "pacing", "standard"], home: home)
        #expect(standard.status == 0, "\(standard.stderr)")
        #expect(standard.stdout.hasPrefix("pacing: standard\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  concurrent turns: the hard cap and each company's mode cap (max5x: low 1, balanced 3, max 8)\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  five-hour threshold: the company mode's (low 80%, balanced 90%, max 97%)\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  weekly reserve: 40% (yours; a company reserve counts the same way)\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  weekly pace: the straight line + 15% burst; work others wait on still runs\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  daily share: none\n"), "\(standard.stdout)")
        #expect(standard.stdout.contains("  audits and standups: always\n"), "\(standard.stdout)")
        #expect(try store.pacingPreset() == .standard)
        // The owner's time zone names the daily share's midnight.
        try store.setOwnerTimeZone("Asia/Kolkata")
        let back = try runBrahma(["settings", "pacing", "conservative"], home: home)
        #expect(back.stdout.contains("it resets at midnight Asia/Kolkata\n"), "\(back.stdout)")
        #expect(try store.pacingPreset() == .conservative)

        let bogus = try runBrahma(["settings", "pacing", "turbo"], home: home)
        #expect(bogus.status != 0)
        #expect(bogus.stderr.contains("unknown pacing preset 'turbo': conservative, standard or full"), "\(bogus.stderr)")
        #expect(try store.pacingPreset() == .conservative)

        let help = try runBrahma(["settings", "pacing", "--help"], home: home)
        #expect(help.stdout.contains("EXAMPLES:"), "\(help.stdout)")
        #expect(help.stdout.contains("brahma settings pacing standard"), "\(help.stdout)")
    }

    @Test func fullPrintsReminder() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        try store.setWeeklyShare(0.95)
        let full = try runBrahma(["settings", "pacing", "full"], home: home)
        #expect(full.status == 0, "\(full.stderr)")
        #expect(full.stdout.hasPrefix("pacing: full\n"), "\(full.stdout)")
        #expect(full.stdout.contains("  five-hour threshold: 97%, or the company mode's if lower (low 80%, balanced 90%, max 97%)\n"), "\(full.stdout)")
        #expect(full.stdout.contains("  weekly reserve: 10% (the larger of 10% and yours"), "the floor under the owner's 5%: \(full.stdout)")
        #expect(full.stdout.hasSuffix(PacingPreset.fullReminder + "\n"), "\(full.stdout)")
        #expect(try runBrahma(["settings", "pacing"], home: home).stdout.contains(PacingPreset.fullReminder), "showing full reminds too")
        #expect(try store.pacingPreset() == .full)

        // The doctor's item: pass with the numbers; warn on full, with the same reminder.
        let warn = Doctor.pacingItem(.full, ownerReserve: 0.05)
        #expect(warn == DoctorItem(name: "pacing", status: .warn,
                                   detail: "full: mode caps · five-hour 97% · reserve 10% · weekly burst 15%. " + PacingPreset.fullReminder))
        #expect(Doctor.pacingItem(.conservative, ownerReserve: 0.3) == DoctorItem(
            name: "pacing", status: .pass,
            detail: "conservative: 2 concurrent turns · five-hour 60% · reserve 50% · weekly burst 15% · daily share 12.1% · idle audits and standups skipped"))
        #expect(Doctor.pacingItem(.standard, ownerReserve: 0.3)
            == DoctorItem(name: "pacing", status: .pass, detail: "standard: mode caps · mode thresholds · reserve 30% · weekly burst 15%"))
    }

    @Test func refusedInsideAgentTurn() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        // The refusal comes first, in both forms: a bad name still says "agent turn".
        for args in [["settings", "pacing"], ["settings", "pacing", "full"], ["settings", "pacing", "turbo"]] {
            let r = try runBrahma(args, home: home, extra: ["BRAHMA_AGENT_ID": "a1"])
            #expect(r.status == 1, "\(args)")
            #expect(r.stdout.isEmpty, "\(args): \(r.stdout)")
            #expect(r.stderr.contains("owner commands can't run inside an agent turn"), "\(args): \(r.stderr)")
        }
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        #expect(try store.pacingPreset() == .conservative, "nothing was written")
        // Setting needs the owner key; showing does not.
        let nokey = try OwnerTestHome(initOwner: false)
        let r = try runBrahma(["settings", "pacing", "full"], home: nokey.url)
        #expect(r.status == 1); #expect(r.stderr.contains("owner key missing or invalid"), "\(r.stderr)")
        #expect(try runBrahma(["settings", "pacing"], home: nokey.url).status == 0)
    }

    /// Fix round 2 (Ruling 77): `brahma status` and `brahma why` show the one persisted closure the engine holds.
    @Test func statusAndWhyShowThePersistedClosure() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        #expect(try runBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: home).status == 0)
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        let id = try #require(try store.companies().first?.id)
        let now = Date()
        let reopens = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + 3 * 3600).rounded(.down))
        try store.closeDailyShare(DailyShareClosure(companyId: id, closedAt: now, reopensAt: reopens, baseline: 0.2,
                                                    baselineDate: DailyShare.day(now, timeZone: store.ownerTimeZone()), reason: "daily share used"))
        let text = "paused: today's share of the weekly limit is used; resumes \(store.formatTime(reopens))"
        let status = try runBrahma(["status"], home: home)
        #expect(status.status == 0, "\(status.stderr)")
        #expect(status.stdout.contains("Acme [acme]") && status.stdout.contains(text), "\(status.stdout)")
        // Ruling 91: the usage line is main's ("no data yet" alone); the preset gets its own line once there is usage data.
        #expect(status.stdout.contains("\nusage: no data yet\n") && !status.stdout.contains("pacing"), "\(status.stdout)")
        try store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: nil, isUsingOverage: false,
                                              fiveHourUtilization: 0.1, sevenDayUtilization: 0.2, observedAt: now,
                                              sevenDayResetsAt: nil))
        let withData = try runBrahma(["status"], home: home).stdout
        let usage = try #require(withData.components(separatedBy: "\n").firstIndex { $0.hasPrefix("usage: 5h ") }, "\(withData)")
        let lines = withData.components(separatedBy: "\n")
        #expect(!lines[usage].contains("pacing") && lines[usage + 1] == "pacing conservative", "\(withData)")
        let why = try runBrahma(["why", "acme"], home: home)
        #expect(why.stdout.contains(text), "\(why.stdout) \(why.stderr)")
        #expect(why.stdout.contains("\npacing conservative\n"), "why always names the preset: \(why.stdout)")
        // Under standard there is no daily share: neither shows it.
        try store.setPacingPreset(.standard)
        #expect(!(try runBrahma(["status"], home: home).stdout.contains("today's share")))
    }

    /// Round-1 re-review: the saved doctor report's `pacing` item follows `brahma settings pacing`.
    @Test func savedDoctorItemFollowsTheChange() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        try store.saveProbe(DoctorReport(cliVersion: "2.1.312", items: [DoctorItem(name: "version", status: .pass, detail: "2.1.312"),
                                                                        Doctor.pacingItem(.conservative, ownerReserve: 0.3)],
                                         checkedAt: Date()))
        #expect(try runBrahma(["settings", "pacing", "full"], home: home).status == 0)
        let items = try #require(try store.latestProbe()).items
        #expect(items.first { $0.name == "pacing" } == Doctor.pacingItem(.full, ownerReserve: 0.3))
        #expect(items.first { $0.name == "version" }?.status == .pass, "the rest of the report is kept")
    }
}
