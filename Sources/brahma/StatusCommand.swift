import ArgumentParser
import Foundation
import BrahmaCore

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show every company's agents and the latest usage.")

    func run() throws {
        let (store, _) = try openStore()
        // The owner's stop comes first (Task 7c).
        if let stop = try store.engineStopped() {
            print(EmergencyStop.statusLine(stop, timeZone: store.ownerTimeZone()))
        }
        // Plan X1 Task 15: every pace below is the pacing preset's (its reserve and burst).
        let preset = store.activePacing()
        for c in try store.companies() {
            let agents = try store.agents(companyId: c.id)
            let names = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.name) })
            var header = "\(c.name) [\(c.slug)]  \(c.status.rawValue)  \(c.usageMode.rawValue) mode  weight \(c.priorityWeight)"
            // A company with its own reserve is paced against that, not the owner-wide share.
            if c.ownerReserve != nil, let pace = store.pacedPace(c, preset: preset, info: try store.latestRateLimit(), now: Date()) {
                header += "  7D \(pace.text) (reserve \(Int((store.pacedReserve(c, preset: preset) * 100).rounded()))%)"
            }
            // Ruling 77: the persisted daily-share closure, as the engine holds it and `brahma why` names it.
            if let text = store.dailyShareDisplay(c, preset: preset, now: Date()).text(formatTime: { store.formatTime($0) }) {
                header += "  " + text
            }
            if let text = store.unattendedHoldText(c) { header += "  " + text }   // Ruling 80
            print(safe(header))
            print("  inbox: \(try store.ownerWaitingCount(companyId: c.id)) waiting")
            print("  merge queue: \(try store.mergeRequests(companyId: c.id, statuses: [.queued, .running, .landing], limit: 1000).count) open")
            if !agents.contains(where: { $0.state == .running }) {
                let report = try store.stallReport(companyId: c.id)
                if let first = report.reasons.first { print(safe("  0 running: \(first)")) }
            }
            for a in agents {
                var parts = ["  @\(a.name)", a.state.rawValue]
                if a.paused { parts.append("paused") }
                let blocker = describe(a.blocker, names: names)
                if !blocker.isEmpty { parts.append(blocker) }
                if let t = try store.lastTurn(agentId: a.id) {
                    parts.append("last turn: \(t.outcome.rawValue) \(clock(t.startedAt))")
                } else {
                    parts.append("no turns yet")
                }
                print(safe(parts.joined(separator: "  ")))
            }
        }
        let info = try store.latestRateLimit()
        print(usageLine(info, store: store, preset: preset))
        // Ruling 91: the usage line is main's; the preset is a line of its own after it, once there is usage data.
        if info != nil { print("pacing \(preset.name.rawValue)") }
        if let hold = try store.engineHold() {
            print(safe("engine paused: \(hold.reason.rawValue) — \(hold.detail)"))
        }
    }

    func usageLine(_ info: RateLimitInfo?, store: Store, preset: PacingPreset) -> String {
        guard let info else { return "usage: no data yet" }
        func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a" }
        var line = "usage: 5h \(pct(info.fiveHourUtilization)) · 7d \(pct(info.sevenDayUtilization))"
        if let resets = info.resetsAt { line += " · resets \(clock(resets))" }
        if let pace = UsageGate.pace(info, reserve: preset.reserve(today: 1 - store.weeklyShare()), now: Date(), burst: preset.weeklyBurst) {
            line += " · 7D \(pace.text)"
        }
        if let perDollar = (try? store.usageCalibration())?.pctPerDollar {
            let today = perDollar * 100 * store.costToday(now: Date())
            line += " · ≈\(String(format: today < 10 ? "%.1f" : "%.0f", today))% of week today"
        }
        return line
    }
}
