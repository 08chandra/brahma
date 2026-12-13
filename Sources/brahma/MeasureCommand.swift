import ArgumentParser
import Foundation
import BrahmaCore

/// Plan X6a Task 1 (spec §8.6.2): `brahma measure <co> [--since <date|all>] [--format md|json]`. Read-only; refused inside an
/// agent turn, because it reads every agent's records (X1 Ruling 21: a read-only owner command needs no owner key).
struct MeasureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "measure",
        abstract: "Print a company's metrics with their denominators (read-only).",
        discussion: """
            Green-main, first-pass, review catch, escape and revert rates, queue health, usage, owner touches and safety, from \
            engine records only. A rate over fewer than 20 events prints "insufficient data (n=<n>)"; a metric whose source \
            does not exist yet prints "not applicable: <reason>". Definitions: docs/measure/metrics.md.

            EXAMPLES:
              brahma measure acme
              brahma measure acme --since 2026-11-01
              brahma measure acme --since all --format json
              brahma measure acme --verify-landings
            """)

    enum Format: String, ExpressibleByArgument, CaseIterable { case md, json }

    @Argument(help: "Company name or slug.") var company: String
    @Option(help: ArgumentHelp("Start of the window: YYYY-MM-DD (your time zone) or all. Default: the last 28 days.",
                               valueName: "date|all"))
    var since: String?
    @Option(help: "Output format: md or json.") var format: Format = .md
    @Flag(help: "Check that every commit on main was landed by the verified merge queue, accepted by you or imported; exit 1 if not.")
    var verifyLandings = false

    func run() throws {
        try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let now = Date()
        let window: MeasureWindow
        do { window = try MeasureWindow.parse(since, now: now, companyCreated: c.createdAt, tz: cliTimeZone) } catch {
            throw fail("\(error)")
        }
        if verifyLandings {
            // `--since` bounds the walk only when given; the default 28-day window does not apply to the audit.
            let result: LandingAuditResult
            do {
                result = try LandingAudit.run(store: store, companyId: c.id, since: since == nil ? nil : window.since)
            } catch let e as MeasureError { throw fail(e.description) } catch {
                throw fail("the landing audit could not read main: \(error)")
            }
            switch format {
            case .md: for line in result.summary { print(safe(line)) }
            case .json:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(result), as: UTF8.self))
            }
            if !result.passed { throw ExitCode(1) }
            return
        }
        let report: MeasureReport
        do { report = try Measure.report(store: store, companyId: c.id, window: window, now: now) } catch let e as MeasureError {
            throw fail(e.description)
        }
        switch format {
        case .md:
            for line in report.markdown().split(separator: "\n", omittingEmptySubsequences: false).dropLast() { print(safe(String(line))) }
        case .json:
            print(String(decoding: try report.json(), as: UTF8.self))
        }
    }
}
