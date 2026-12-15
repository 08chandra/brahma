import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma milestones <company>` (Plan L Task 13): the path-to-live scorecard, read-only. One line per milestone with the
/// phase before it (`prd           +0:52   $3.10   2 touches`), then `total $14.80, 7 owner touches`. Engine-written text only.
struct MilestonesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "milestones",
        abstract: "The path to live: when the brief, first merge, first preview, live URL and launch post happened, what each stretch cost and how often you were needed.")
    @Argument(help: "Company name or slug.") var company: String

    func run() throws {
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let now = Date()
        let report = try CompanyMilestones.load(store: store, companyId: c.id, now: now)
        for line in report.lines(now: now) { print(line) }
    }
}

/// A company's releases (Plan L Task 8). `list` and `show` are read-only; `rollback` and `smoke` are owner-write commands.
/// Only the engine (`ReleaseExecutor`) ever runs a deploy, a rollback or a smoke run: these commands record the owner's
/// request. Every agent-controlled field (notes, failure reasons, output tails, smoke bodies and errors) prints through `safe()`.
struct ReleaseGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "release", abstract: "A company's releases: list them, show one, roll one back, or smoke-test main.",
        subcommands: [List.self, Show.self, Rollback.self, Smoke.self], defaultSubcommand: List.self)

    /// `R-<n>  <version>  <status>  <sha7>  <url|->  smoke <passed|failed|—>  by @<proposer>[  rollback <status>]`.
    /// `names` come gated.
    static func line(_ r: Release, names: [String: String], gate: CLITextGate) -> String {
        let url = gate(r.productionURL ?? r.deployURL) ?? "-"
        var parts = [r.ref, gate(r.version), r.status.rawValue, r.sha7, url, "smoke \(r.smokeStatus ?? "—")",
                     "by @\(names[r.proposedById] ?? "unknown")"]
        if let rollback = r.rollbackStatus { parts.append("rollback \(rollback.rawValue)") }
        return gate.line(parts.joined(separator: "  "))
    }

    /// The release's agent names by id (the proposer's handle), gated.
    static func names(_ store: Store, _ company: Company, _ gate: CLITextGate) throws -> [String: String] {
        Dictionary(try store.agents(companyId: company.id).map { ($0.id, gate($0.name)) }, uniquingKeysWith: { a, _ in a })
    }

    static func release(_ store: Store, _ company: Company, _ ref: String) throws -> Release {
        guard let r = try store.release(companyId: company.id, ref: ref) else { throw fail("no release \(ref)") }
        return r
    }

    /// Agent text as indented lines: gated whole, then each line through the gate's `safe()`.
    static func block(_ text: String, _ gate: CLITextGate) -> String {
        gate(text).split(separator: "\n", omittingEmptySubsequences: false).map { "    " + gate.line(String($0)) }.joined(separator: "\n")
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List a company's releases, newest first, then the smoke check's result on main.")
        @Argument(help: "Company name or slug.") var company: String

        func run() throws {
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            let gate = CLITextGate.of(store)
            let names = try ReleaseGroup.names(store, c, gate)
            let releases = try store.releases(companyId: c.id)
            if releases.isEmpty { print("(no releases)") }
            for r in releases { print(ReleaseGroup.line(r, names: names, gate: gate)) }
            let smoke: String
            if c.smokeCheck == nil {
                smoke = "no smoke check"
            } else if let main = c.mainCommit, let result = try store.latestResult(companyId: c.id, commit: main) {
                smoke = result.status.rawValue
            } else {
                smoke = "not run"
            }
            print("main \(c.mainCommit.map { String($0.prefix(7)) } ?? "-"): smoke \(smoke)")
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show one release: its exact deploy and rollback commands, smoke results and output.")
        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "The release, e.g. R-2.") var ref: String

        func run() throws {
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            let r = try ReleaseGroup.release(store, c, ref)
            let gate = CLITextGate.of(store)
            print(ReleaseGroup.line(r, names: try ReleaseGroup.names(store, c, gate), gate: gate))
            print("commit: \(r.commit)")
            print("provider: \(r.provider.title), project \(gate.line(gate(r.project)))")
            if let notes = r.notes { print("notes:\n\(ReleaseGroup.block(notes, gate))") }
            if let reason = r.failedReason { print("failed: \(gate.line(gate(reason)))") }
            if let url = r.deployURL { print("deploy URL: \(gate.line(gate(url)))") }
            print("build: \(gate.line(gate(r.build).map { HostingCommand.oneLine($0, max: 300) } ?? "none")) → \(gate.line(gate(r.outputDir) ?? "-"))")
            print("deploy (engine, token $\(r.plan.tokenSecret), in order):\n\(ReleaseGroup.block(r.plan.display, gate))")
            if r.rollbackPlan.steps.isEmpty {
                print("rollback (recorded): none; roll back from the provider dashboard")
            } else {
                print("rollback (recorded):\n\(ReleaseGroup.block(r.rollbackPlan.display, gate))")
            }
            var rollback = "rollback: \(r.rollbackStatus?.rawValue ?? "none")"
            if let at = r.rollbackRequestedAt { rollback += ", requested \(clock(at))" }
            if let at = r.rollbackStartedAt { rollback += ", started \(clock(at))" }
            if let at = r.rolledBackAt { rollback += ", rolled back \(clock(at))" }
            print(rollback)
            if !r.smokeResults.isEmpty {
                print("smoke results:")
                for s in r.smokeResults {
                    let outcome = s.ok ? "ok" : (gate(s.error) ?? "failed")
                    print("    " + gate.line("\(gate(s.method)) \(gate(s.url)) \(s.status.map(String.init) ?? "-") \(outcome)"))
                }
            }
            if let tail = r.outputTail, !tail.isEmpty { print("output (end):\n\(ReleaseGroup.block(tail, gate))") }
            if let tail = r.rollbackOutputTail, !tail.isEmpty { print("rollback output (end):\n\(ReleaseGroup.block(tail, gate))") }
        }
    }

    struct Rollback: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Roll the live release back (deployed, interrupted, or failed once deploying): the engine runs its recorded rollback commands (owner only).")
        @Argument(help: "Company name or slug.") var company: String
        @Argument(help: "The release, e.g. R-2.") var ref: String

        func run() throws {
            try requireOwnerShell()
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            let r: Release
            do { r = try store.requestRollback(companyId: c.id, releaseRef: ref, by: .owner) } catch let e as WorkError { throw fail(text: e.message) }
            print("Rolling back \(r.ref); the engine runs:")
            let gate = CLITextGate.of(store)
            for line in gate(r.rollbackPlan.display).split(separator: "\n") { print(gate.line(String(line))) }
        }
    }

    struct Smoke: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask the engine to run the smoke check on main now (owner only).")
        @Argument(help: "Company name or slug.") var company: String

        func run() throws {
            try requireOwnerShell()
            let (store, _) = try openStore()
            let c = try resolveCompany(store, company)
            let run: MainSmokeRun
            do { run = try store.requestManualSmoke(companyId: c.id, by: .owner) } catch let e as WorkError { throw fail(text: e.message) }
            print("Smoke run of main \(run.sha7) queued; the engine runs it.")
        }
    }
}
