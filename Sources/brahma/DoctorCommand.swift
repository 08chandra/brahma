import ArgumentParser
import Foundation
import BrahmaCore

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check the installed Claude Code CLI with real probe turns (uses a little of your plan).")

    func run() async throws {
        try requireOwnerShell()
        signal(SIGPIPE, SIG_IGN)
        let (store, paths) = try openStore()
        let hook = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let sandbox = Orchestrator.ownerSandboxRunner(store: store, paths: paths)
        // N2: with no claude the doctor reports it missing and runs nothing by a bare name (no `plugin-details-inert` against
        // a name resolved in the current directory).
        let claude = try ExtLint.claudePath()
        // Plan S Task S7c (B17): every `claude` the doctor starts carries the owner's hold on claude updates.
        let held = store.holdClaudeUpdatesForSpawn()
        let report: DoctorReport
        if let claude {
            report = await BrahmaCore.Doctor.run(claudePath: claude, runner: ClaudeProcessRunner(),
                                                 exec: BrahmaCore.Doctor.exec(holdClaudeUpdates: held),
                                                 hookExecutable: hook, sandbox: sandbox,
                                                 canary: SandboxCanary(environment: .owner, sandbox: sandbox, hookExecutable: hook,
                                                                       baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths),
                                                                       cleanup: .live, holdClaudeUpdates: { held }),
                                                 canaryPaths: paths, holdClaudeUpdates: held)
        } else {
            let override = ProcessInfo.processInfo.environment["BRAHMA_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 }
            let why = override.map { "BRAHMA_CLAUDE (\($0)) is not an executable file" } ?? "\(ToolPathsError.claudeMissing)"
            report = DoctorReport(cliVersion: nil, items: [DoctorItem(name: "version", status: .fail, detail: "claude was not found: \(why)")],
                                  checkedAt: .now)
        }
        try? store.saveProbe(report)
        for item in report.items {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // B9: the engine's tools by absolute path (resolved when the store was opened, as the engine does at its start).
        let tools = BrahmaCore.Doctor.toolPathsItem()
        print("\(tools.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(tools.name)  \(safe(tools.detail))")
        // Plan S Task S8 (B4): the sandboxed helper beside this executable, verified as the engine verifies it at start.
        let helperVerdict: Decision<URL>
        do {
            let workspaces = try store.companies().map { URL(fileURLWithPath: $0.workspacePath, isDirectory: true) }
            helperVerdict = HelperBinary.verifySibling(of: hook, forbiddenRoots: [paths.home, paths.workspaces] + workspaces,
                                                       protected: Orchestrator.ownerSandboxBaseline(store: store, paths: paths)().protected)
        } catch {
            helperVerdict = .deny("the company list could not be read, so the helper's place cannot be checked (\(error))")
        }
        let helper = BrahmaCore.Doctor.helperItem(helperVerdict)
        print("\(helper.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(helper.name)  \(safe(helper.detail))")
        // Plan S step 0 fix round 1: checkouts below the workspaces folder that no company uses (warn-only; never touched).
        do {
            for warning in SourceTreeGuard.warnings(workspaces: paths.workspaces, managed: try store.companies().map(\.workspacePath)) {
                print("WARN  workspaces  \(safe(warning))")
            }
        } catch {
            print("WARN  workspaces  the company list could not be read (\(safe("\(error)")))")
        }
        // B16/B17: the tested claude build (the newest canary pass) against the installed one; warn-only.
        let build = BrahmaCore.Doctor.claudeBuildItem(store: store, claudePath: claude, installedVersion: report.cliVersion)
        print("\(build.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(build.name)  \(safe(build.detail))")
        if let item = BrahmaCore.Doctor.planTierItem(configured: store.planTier(), reported: report.reportedSubscription) {
            print("\(item.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \(item.name)  \(safe(item.detail))")
        }
        // F9 (Task 14u): why Ultra cannot run, per running company (informational; never fails the doctor).
        let fingerprint = claude.flatMap { try? CLIFingerprint.of(claudePath: $0).key }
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
        // The helper item keeps no hold (spec §6.4.2: an unverified helper is not an engine hold; only helper-backed features
        // stop, each saying "unavailable (helper: …)"), but its printed FAIL fails the exit code (S8 fix round 1, M3).
        let outcome = BrahmaCore.Doctor.outcome(reportOK: report.ok, tools: tools, helper: helper)
        // A passing doctor is what ends an account or CLI hold (the running engine sees it on its next tick).
        if outcome.clearHold { try? store.clearHoldAfterDoctor(now: Date()) }
        if outcome.exitFailure { throw ExitCode.failure }
    }
}
