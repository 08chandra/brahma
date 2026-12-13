import ArgumentParser
import Foundation
import BrahmaCore

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check the installed Claude Code CLI with real probe turns (uses a little of your plan).")

    @Option(name: .customLong("ack-client-config"),
            help: "Acknowledge the client config files (.mcp.json, .claude/, CLAUDE.md, AGENTS.md) in a company's main as reviewed.")
    var ackClientConfig: String?

    func run() async throws {
        let owner = try requireOwnerShell()
        signal(SIGPIPE, SIG_IGN)
        let (store, paths) = try openStore()
        // Plan O (spec M8): acknowledging is all this run does.
        if let slug = ackClientConfig {
            let company = try resolveCompany(store, slug)
            let git = GitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true))
            guard let head = company.mainCommit ?? (try? git.revParse("main")) ?? nil else { throw fail("\(slug) has no main yet") }
            try store.acknowledgeClientConfig(companyId: company.id, commit: head, owner: owner)
            print(safe("acknowledged the client config files in main of \(company.slug) at \(String(head.prefix(12)))"))
            return
        }
        let hook = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let sandbox = Orchestrator.ownerSandboxRunner(store: store, paths: paths)
        var report = await BrahmaCore.Doctor.run(claudePath: ExtLint.claudePath() ?? "claude", runner: ClaudeProcessRunner(),
                                                 hookExecutable: hook, sandbox: sandbox,
                                                 canary: SandboxCanary(environment: .owner, sandbox: sandbox, hookExecutable: hook,
                                                                       baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths)),
                                                 canaryPaths: paths)
        // Plan X1 Task 15: the pacing preset joins the report, so the saved probe carries it (a warning on full; never a failure).
        report.items.append(BrahmaCore.Doctor.pacingItem(store.activePacing(), ownerReserve: 1 - store.weeklyShare()))
        try? store.saveProbe(report)
        for item in report.items {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        if let item = BrahmaCore.Doctor.planTierItem(configured: store.planTier(), reported: report.reportedSubscription) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // F9 (Task 14u): why Ultra cannot run, per running company (informational; never fails the doctor).
        let fingerprint = try? CLIFingerprint.of(claudePath: ExtLint.claudePath() ?? "claude").key
        for company in (try? store.companies()) ?? [] where company.status == .running {
            let reasons = store.ultraStatus(companyId: company.id, fingerprint: fingerprint)
            if !reasons.isEmpty { print("INFO  ultra  \(safe(company.slug)): \(safe(reasons.joined(separator: "; ")))") }
        }
        for item in await BrahmaCore.Doctor.backupItems(store: store) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        if let item = await BrahmaCore.Doctor.npmItem(store: store) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // Plan X1 Task 17: the running engine's gateway and the models it lacks prices for. Printed, not saved with the probe: a
        // gateway that did not start holds only API and routed turns, never the subscription's (no engine hold, no re-probe).
        // T17 fix round 1: a read error here is a `warn` item, never an abort before the passing doctor clears the hold.
        func readItem(_ name: String, _ read: () throws -> DoctorItem) -> DoctorItem {
            do { return try read() } catch { return DoctorItem(name: name, status: .warn, detail: "could not be read: \(error)") }
        }
        let gatewayItems = [readItem("gateway") { try BrahmaCore.Doctor.gatewayItem(store: store, paths: paths) },
                            readItem("model-prices") { try BrahmaCore.Doctor.modelPricesItem(store: store, now: Date()) }]
        // Plan O (spec M3, M8): warn-only, printed only when they warn (never fail the doctor).
        for item in gatewayItems + [BrahmaCore.Doctor.ownerClientWeakProfileItem(store: store)].compactMap({ $0 })
            + BrahmaCore.Doctor.workspaceClientConfigItems(store: store) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        if !report.ok { throw ExitCode.failure }
        // A passing doctor is what ends an account or CLI hold (the running engine sees it on its next tick).
        try? store.clearHoldAfterDoctor(now: Date())
        if gatewayItems.contains(where: { $0.status == .fail }) { throw ExitCode.failure }
    }
}
