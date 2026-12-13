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
              brahma measure acme --mission
              brahma measure acme --soak-checkpoint ~/soak/checkpoint-1.json
              brahma measure acme --soak-verify ~/soak/checkpoint-1.json

            --soak-verify exits 0 when every check passes, 1 when one fails and 2 while the engine has not run long enough
            since its start (or is not running): run it again later.
            """)

    enum Format: String, ExpressibleByArgument, CaseIterable { case md, json }

    @Argument(help: "Company name or slug.") var company: String
    @Option(help: ArgumentHelp("Start of the window: YYYY-MM-DD (your time zone) or all. Default: the last 28 days.",
                               valueName: "date|all"))
    var since: String?
    @Option(help: "Output format: md or json.") var format: Format = .md
    @Flag(help: "Check that every commit on main was landed by the verified merge queue, accepted by you or imported; exit 1 if not.")
    var verifyLandings = false
    @Flag(help: "Print only the mission subset: items landed, owner touches, usage, green-main, rate-limit waste, reserve breaches, idle time.")
    var mission = false
    @Option(help: ArgumentHelp("Write a soak checkpoint (what must survive a crash) to a new file.", valueName: "file"))
    var soakCheckpoint: String?
    @Option(help: ArgumentHelp("Check a soak checkpoint after the engine restarted: nothing lost, stuck or run twice.", valueName: "file"))
    var soakVerify: String?

    func run() throws {
        try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
        let (store, paths) = try openStore()
        let c = try resolveCompany(store, company)
        let now = Date()
        let window: MeasureWindow
        do { window = try MeasureWindow.parse(since, now: now, companyCreated: c.createdAt, tz: cliTimeZone) } catch {
            throw fail("\(error)")
        }
        if let soakCheckpoint {
            let url = URL(fileURLWithPath: (soakCheckpoint as NSString).expandingTildeInPath)
            do {
                try SoakCheckpoint.take(store: store, companyId: c.id, now: now, engineStartedAt: OrchestratorLock.holderStart(paths: paths))
                    .write(to: url)
            } catch let e as MeasureError { throw fail(e.description) } catch { throw fail("the soak checkpoint failed: \(error)") }
            print(safe("soak checkpoint written: \(url.path)"))
            return
        }
        if let soakVerify {
            let url = URL(fileURLWithPath: (soakVerify as NSString).expandingTildeInPath)
            let verdict: SoakVerdict
            do {
                let before = try SoakCheckpoint.decode(json: try Data(contentsOf: url))
                verdict = try SoakVerify.run(before, store: store, companyId: c.id, now: now,
                                             engineStartedAt: OrchestratorLock.holderStart(paths: paths))
            } catch let e as MeasureError { throw fail(e.description) } catch { throw fail("the soak verify failed: \(error)") }
            for line in verdict.lines { print(safe(line)) }
            if verdict.wait { throw ExitCode(2) }
            if !verdict.passed { throw ExitCode(1) }
            return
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
        do {
            report = mission ? try MissionReport.make(store: store, companyId: c.id, window: window, now: now)
                : try Measure.report(store: store, companyId: c.id, window: window, now: now)
        } catch let e as MeasureError {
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
