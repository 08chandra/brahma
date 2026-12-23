import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaService
import BrahmaEngineClient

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
            print(shownLine("acknowledged the client config files in main of \(company.slug) at \(String(head.prefix(12)))"))
            return
        }
        let hook = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let sandbox = Orchestrator.ownerSandboxRunner(store: store, paths: paths)
        // N2: with no claude the doctor reports it missing and runs nothing by a bare name (no `plugin-details-inert` against
        // a name resolved in the current directory).
        let claude = try ExtLint.claudePath()
        // Plan S Task S7c (B17): every `claude` the doctor starts carries the owner's hold on claude updates.
        let held = store.holdClaudeUpdatesForSpawn()
        var report: DoctorReport
        if let claude {
            report = await BrahmaCore.Doctor.run(claudePath: claude, runner: ClaudeProcessRunner(),
                                                 exec: BrahmaCore.Doctor.exec(holdClaudeUpdates: held),
                                                 hookExecutable: hook, sandbox: sandbox,
                                                 canary: SandboxCanary(environment: SandboxEnvironment.engine(paths: paths), sandbox: sandbox, hookExecutable: hook,
                                                                       baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths),
                                                                       cleanup: .live, holdClaudeUpdates: { held },
                                                                       redact: { store.redactedForDisplay($0, cutAtStart: $1) }),
                                                 canaryPaths: paths, holdClaudeUpdates: held)
        } else {
            // The frozen version line stays as it was (CLI output is additive only); why claude was not found is a line of its
            // own after it (Plan S combine, item 3).
            let override = ProcessInfo.processInfo.environment["BRAHMA_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 }
            let why = override.map { "BRAHMA_CLAUDE (\($0)) is not an executable file" } ?? "\(ToolPathsError.claudeMissing)"
            report = DoctorReport(cliVersion: nil, items: [
                DoctorItem(name: "version", status: .fail, detail: "can't run 'claude --version'; is Claude Code installed?"),
                DoctorItem(name: "claude-path", status: .fail, detail: "claude was not found: \(why)")], checkedAt: .now)
        }
        // Plan X1 Task 15: the pacing preset joins the report, so the saved probe carries it (a warning on full; never a failure).
        report.items.append(BrahmaCore.Doctor.pacingItem(store.activePacing(), ownerReserve: 1 - store.weeklyShare()))
        report = report.redacted { store.redactedForDisplay($0) }
        try? store.saveProbe(report)
        for item in report.items {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // B9: the engine's tools by absolute path (resolved when the store was opened, as the engine does at its start).
        let tools = BrahmaCore.Doctor.toolPathsItem()
        print("\(tools.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(tools.name)  \(safe(tools.detail))")
        // Final review F1: the engine service's own PATH (this shell's is not it): where it is from, a warning when it is
        // launchd's only. Printed when a service answers; never a failure of the doctor.
        if ServiceLockRecord.live(paths) != nil, case .success(let service) = await EngineCLI.status(paths: paths),
           let toolPath = service.toolPath {
            let status: DoctorItem.Status = toolPath.warning == nil ? .pass : .warn
            print("\(status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  engine-path  \(safe(toolPath.warning ?? toolPath.detail))")
        }
        // Plan S Task S8 (B4): the sandboxed helper beside this executable, verified as the engine verifies it at start.
        let helperVerdict: Decision<URL>
        do {
            let workspaces = try store.companies().map { URL(fileURLWithPath: $0.workspacePath, isDirectory: true) }
            helperVerdict = HelperBinary.verifySibling(of: hook, forbiddenRoots: [paths.home, paths.workspaces] + workspaces,
                                                       protected: Orchestrator.ownerSandboxBaseline(store: store, paths: paths)().protected)
        } catch {
            helperVerdict = .deny("the company list could not be read, so the helper's place cannot be checked (\(CLITextGate.shown("\(error)")))")
        }
        let helper = BrahmaCore.Doctor.helperItem(helperVerdict)
        print("\(helper.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(helper.name)  \(safe(helper.detail))")
        // Plan S step 0 fix round 1: checkouts below the workspaces folder that no company uses (warn-only; never touched).
        do {
            for warning in SourceTreeGuard.warnings(workspaces: paths.workspaces, managed: try store.companies().map(\.workspacePath)) {
                print("WARN  workspaces  \(safe(warning))")
            }
        } catch {
            print("WARN  workspaces  the company list could not be read (\(shownLine("\(error)")))")
        }
        // B16/B17: the tested claude build (the newest canary pass) against the installed one; warn-only.
        let build = BrahmaCore.Doctor.claudeBuildItem(store: store, claudePath: claude, installedVersion: report.cliVersion)
        print("\(build.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(build.name)  \(safe(build.detail))")
        if let item = BrahmaCore.Doctor.planTierItem(configured: store.planTier(), reported: report.reportedSubscription) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // F9 (Task 14u): why Ultra cannot run, per running company (informational; never fails the doctor).
        let fingerprint = claude.flatMap { try? CLIFingerprint.of(claudePath: $0).key }
        let listed = (try? store.companies()) ?? []
        for company in listed where company.status == .running {
            let reasons = store.ultraStatus(companyId: company.id, fingerprint: fingerprint)
            if !reasons.isEmpty { print(shownLine("INFO  ultra  \(company.slug): \(fixed: reasons.joined(separator: "; "))")) }
        }
        // Ruling S15-R6: stored workspace paths through a link (warn-only).
        for item in BrahmaCore.Doctor.workspaceLinkItems(companies: listed) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(shownLine(CLIMessage(item.detail)))")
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
            do { return try read() } catch { return DoctorItem(name: name, status: .warn, detail: "could not be read: \(CLITextGate.shown("\(error)"))") }
        }
        let gatewayItems = [readItem("gateway") { try BrahmaCore.Doctor.gatewayItem(store: store, paths: paths) },
                            readItem("model-prices") { try BrahmaCore.Doctor.modelPricesItem(store: store, now: Date()) }]
        // Plan O (spec M3, M8): warn-only, printed only when they warn (never fail the doctor).
        for item in gatewayItems + [BrahmaCore.Doctor.ownerClientWeakProfileItem(store: store)].compactMap({ $0 })
            + BrahmaCore.Doctor.workspaceClientConfigItems(store: store) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // A passing doctor is what ends an account or CLI hold (the running engine sees it on its next tick).
        // The helper item keeps no hold (spec §6.4.2: an unverified helper is not an engine hold; only helper-backed features
        // stop, each saying "unavailable (helper: …)"), but its printed FAIL fails the exit code (S8 fix round 1, M3).
        let outcome = BrahmaCore.Doctor.outcome(reportOK: report.ok, tools: tools, helper: helper)
        if outcome.clearHold { try? store.clearHoldAfterDoctor(now: Date()) }
        if outcome.exitFailure || gatewayItems.contains(where: { $0.status == .fail }) { throw ExitCode.failure }
    }
}
