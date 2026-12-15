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

            --verify-landings reads main's whole first-parent history (up to 50000 commits) and exits 0 when every commit is
            explained, 1 when any is unverified, and 3 when it stopped at that bound with nothing unverified in what it read.
            --soak-verify exits 0 when every check passes, 1 when one fails and 2 while the engine has not run long enough
            since its start (or is not running): run it again later. --verify-landings, --mission, --soak-checkpoint and
            --soak-verify are used one at a time; --since applies to the report and --mission only, and --format json to the
            report, --mission and --verify-landings.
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

    func validate() throws {
        let modes = [verifyLandings ? "--verify-landings" : nil, mission ? "--mission" : nil,
                     soakCheckpoint == nil ? nil : "--soak-checkpoint", soakVerify == nil ? nil : "--soak-verify"].compactMap { $0 }
        if modes.count > 1 { throw ValidationError("\(modes.joined(separator: " and ")) can't be used together") }
        if since != nil, let mode = modes.first, mode != "--mission" {
            throw ValidationError("--since does not apply to \(mode)\(mode == "--verify-landings" ? " (it reads all of main: commit dates are whatever the committer wrote)" : "")")
        }
        if format == .json, let mode = modes.first, mode.hasPrefix("--soak") {
            throw ValidationError("--format json does not apply to \(mode)")
        }
    }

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
            } catch let e as MeasureError { throw fail(text: e.description) } catch { throw fail(CLIMessage(fixed: Measure.flat(CLITextGate.shown("the soak checkpoint failed: \(error)"), max: 600))) }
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
            } catch let e as MeasureError { throw fail(text: e.description) } catch { throw fail(CLIMessage(fixed: Measure.flat(CLITextGate.shown("the soak verify failed: \(error)"), max: 600))) }
            for line in verdict.lines { print(safe(line)) }
            if verdict.wait { throw ExitCode(2) }
            if !verdict.passed { throw ExitCode(1) }
            return
        }
        if verifyLandings {
            // The walk is bounded by commit count, never by date (`validate` refuses --since here).
            var result: LandingAuditResult
            do {
                result = try LandingAudit.run(store: store, companyId: c.id)
            } catch let e as MeasureError { throw fail(text: e.description) } catch {
                throw fail(CLIMessage(fixed: Measure.flat(CLITextGate.shown("the landing audit could not read main: \(error)"), max: 600)))
            }
            // `<sha12> <subject>`: a commit's subject is agent text, gated before either form is built.
            let gate = CLITextGate.of(store)
            result.unverified = result.unverified.map { commit in
                let parts = commit.split(separator: " ", maxSplits: 1).map(String.init)
                return parts.count == 2 ? "\(parts[0]) \(gate(parts[1]))" : commit
            }
            switch format {
            case .md: for line in result.summary { print(gate.line(line)) }
            case .json:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(result), as: UTF8.self))
            }
            if result.exitCode != 0 { throw ExitCode(result.exitCode) }
            return
        }
        var report: MeasureReport
        do {
            report = mission ? try MissionReport.make(store: store, companyId: c.id, window: window, now: now)
                : try Measure.report(store: store, companyId: c.id, window: window, now: now)
        } catch let e as MeasureError {
            throw fail(text: e.description)
        }
        let gate = CLITextGate.of(store)
        report.company = gate(report.company)
        switch format {
        case .md:
            for line in report.markdown().split(separator: "\n", omittingEmptySubsequences: false).dropLast() { print(gate.line(String(line))) }
        case .json:
            print(String(decoding: try report.json(), as: UTF8.self))
        }
    }
}
