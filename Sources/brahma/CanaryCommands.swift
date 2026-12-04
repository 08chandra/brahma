import ArgumentParser
import Foundation
import BrahmaCore

/// The sandbox canary's optional owner-written probe file (`<data home>/canary/probes.txt`: extras beside the built-in and
/// generated probes, Plan S Task S7b, B13) and a run of the canary now. Every probe is expected to be DENIED; the canary passes
/// only when every one is, in both layers.
struct CanaryGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "canary", abstract: "Edit the sandbox canary's optional extra probe lines, or run the canary now (owner only).",
        subcommands: [Edit.self, RunNow.self])

    struct Edit: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Edit the optional canary probe file in $EDITOR (default vi). When missing it is created holding only header comments; the built-in probes run whether or not it exists.")

        func run() throws {
            try requireOwnerShell()
            let (_, paths) = try openStore()
            let created: (url: URL, created: Bool)
            do { created = try CanaryProbes.ensureTemplate(paths: paths) } catch { throw fail("\(error)") }
            if created.created {
                print(safe("created \(created.url.path) (header comments only; no probe lines: the built-in and generated probes run by themselves, lines here are optional extras)"))
            }
            // Checked before the editor opens it: never hand an editor a link or a file that is not the owner's own.
            if case .failure(let error) = CanaryProbes.load(paths: paths), case .refused = error { throw fail(error.description) }
            let editor = ProcessInfo.processInfo.environment["EDITOR"].flatMap { $0.isEmpty ? nil : $0 } ?? "vi"
            // As git runs an editor: the owner's $EDITOR through the shell (`ToolPaths.sh`, by absolute path through `Spawn`),
            // the file as its one argument (never spliced), on this terminal, with this command's environment, in its own
            // process group as before.
            let editorRun: Spawn.Child
            do {
                editorRun = try Spawn.start(ToolPaths.fixedSh, ["-c", "\(editor) \"$1\"", "brahma-canary-edit", created.url.path],
                                            cwd: URL(fileURLWithPath: ".", isDirectory: true).standardizedFileURL,
                                            env: ProcessInfo.processInfo.environment, stdin: .inherit, stdout: .inherit, stderr: .inherit)
            } catch { throw fail("can't start the editor '\(editor)': \(error)") }
            let raw = editorRun.waitStatus()
            // Foundation's convention, as before: the exit code, or the number of the signal that ended it.
            let status: Int32 = editorRun.lostTrack ? -1 : (raw & 0x7f == 0 ? (raw >> 8) & 0xff : raw & 0x7f)
            guard status == 0 else { throw fail("the editor exited with status \(status)") }
            // Checked again after the edit: an editor may have replaced the file (another mode, a link).
            switch CanaryProbes.load(paths: paths) {
            case .success(let file?) where !file.probes.isEmpty:
                print(safe("\(file.probes.count) probe line(s) (\(file.helpers.count) marked # helper); sha256 \(file.sha256.prefix(12)). "
                           + "These are extras beside the built-in and generated probes. Run `brahma canary run` to check them; "
                           + "sandboxed companies wait for a new pass (the file is part of the canary key)."))
            case .success:
                print(safe("no extra probe lines in \(created.url.path); the built-in and generated probes run by themselves "
                           + "(this file is optional). Any edit needs a new canary run: `brahma canary run`."))
            case .failure(let error):
                throw fail(error.description)
            }
        }
    }

    struct RunNow: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Run the sandbox canary now for the turn shape(s) your sandboxed companies use: model-free, then one small haiku turn each (uses a little of your plan). Records each pass.")

        func run() async throws {
            try requireOwnerShell()
            signal(SIGPIPE, SIG_IGN)
            let (store, paths) = try openStore()
            let hook = Bundle.main.executablePath ?? CommandLine.arguments[0]
            let claude = try ExtLint.claudePath() ?? "claude"
            let canary = SandboxCanary(environment: .owner, sandbox: Orchestrator.ownerSandboxRunner(store: store, paths: paths),
                                       hookExecutable: hook, baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths),
                                       cleanup: .live)
            // The shapes the engine asks for: each running sandboxed company's standard work turn (its network), else the
            // default one. Companies whose turns compile to the same shape share one run.
            var specs: [(name: String, spec: SandboxCanary.TurnSpec)] = []
            var seen = Set<String>()
            for company in (try? store.companies()) ?? [] where company.status == .running && company.permissionProfile == .sandboxed {
                let spec = SandboxCanary.TurnSpec(company: company)
                // Tied to `ClaudeSettings.shape()`, which keeps only an array's first element and turns every string into "s":
                // of a company's network, only whether the Bash domain list is empty and the local-binding flag change the
                // compiled shape (the WebFetch domains join `permissions.allow` after "Bash", so they never do; listed anyway).
                // `canaryRunShapeKeyMatchesShape` checks this against the compiled shapes.
                let shapeKey = SandboxCanary.TurnSpec.shapeKey(spec)
                if seen.insert(shapeKey).inserted { specs.append((company.name, spec)) }
            }
            if specs.isEmpty { specs = [("the default sandboxed company", .standard)] }
            let version = await BrahmaCore.Doctor.cliVersion(claudePath: claude)
            var passed: [SandboxCanaryKey] = []
            var failed = 0
            for (index, entry) in specs.enumerated() {
                if specs.count > 1 { print(safe("== the work turn shape of \(entry.name) (\(index + 1) of \(specs.count))")) }
                // The canary verifies its own key (this CLI build, the probe file, the turn's shape, this macOS); that key is recorded.
                let asked = SandboxCanaryKey(fingerprint: "", shape: SandboxCanary.anyShape, osVersion: "")
                let run = await canary.run(paths: paths, claudePath: claude, runner: ClaudeProcessRunner(claudePath: claude), key: asked,
                                           spec: entry.spec)
                for line in CanaryReport.lines(run, redact: { store.redactedForDisplay($0) }) { print(safe(line)) }
                if var key = run.verified, run.passes(key) {
                    key.cliVersion = version
                    passed.append(key)
                    // M2: this command cannot see which keys the engine is still failing, so it never answers the
                    // sandbox-check alert itself; the engine does, once its waiting agents' keys have all passed.
                    do { try store.recordCanary(key, detail: run.detail, resolveAlert: false) } catch {
                        throw fail("could not record the pass: \(error)")
                    }
                } else {
                    failed += 1
                }
            }
            let owner: String
            switch CanaryProbes.load(paths: paths) {
            case .success(let file?): owner = "owner file sha256 \(file.sha256.prefix(12)), \(file.probes.count) extra line(s)"
            case .success(nil): owner = "no owner probe file (built-in and generated probes only)"
            case .failure: owner = "owner probe file refused"
            }
            guard failed == 0 else {
                throw fail("the sandbox canary did not pass for \(failed) of \(specs.count) shape(s); sandboxed companies stay blocked")
            }
            print(safe("sandbox canary passed; recorded \(passed.count) shape(s) for this CLI build; \(owner)"))
        }
    }
}
