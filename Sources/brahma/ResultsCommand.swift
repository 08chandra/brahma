import ArgumentParser
import Foundation
import BrahmaCore

/// Plan O Task O17 (spec §6.8, §8): `brahma results <company> [--json]`. The four Results numbers (shipped this week, live,
/// spend, approvals) and the turning points of the last 7 days, read from local tables. Company text (item titles, versions,
/// projects, URLs, preview names) is gated against the company's stored values; when any of them can't be read it prints
/// `(held)` instead (fail closed).
struct ResultsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "results",
        abstract: "Show what the company shipped this week, what is live, the week's spend, approvals, and recent turning points.")

    @Argument(help: "Company name or slug.") var company: String
    @Flag(help: "Print JSON.") var json = false

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let now = Store.now(), tz = store.ownerTimeZone()
        let summary: OutcomeSummary, timeline: OutcomeTimeline
        do {
            summary = try OutcomeSummary.compute(store: store, companyId: c.id, now: now, tz: tz)
            timeline = try OutcomeTimeline.compute(store: store, companyId: c.id, days: 7, now: now, tz: tz)
        } catch let e as WorkError { throw fail(text: e.message) }
        // Every stored value or no company text at all: one that can't be read holds it all, as the owner's MCP client refuses.
        let gate = CLITextGate.of(store).textGate
        if json {
            // The JSON carries the same gated text as the lines (never the stored text).
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            e.dateEncodingStrategy = .iso8601
            let gated = ResultsText.gated(summary, gate: gate)
            print(safe(String(decoding: try e.encode(ResultsText.JSON(summary: gated, turningPoints: timeline.turningPoints)), as: UTF8.self)))
            return
        }
        for line in ResultsText.lines(summary, timeline, tz: tz, gate: gate) { print(safe(line)) }
    }
}
