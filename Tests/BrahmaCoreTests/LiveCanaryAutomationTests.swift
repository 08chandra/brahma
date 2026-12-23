import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b, Step 5 (probe first, live, once): the production canary against the real sandbox and the real CLI, on a
// throwaway BRAHMA_HOME. Owner-run (Ruling S7b-R1): `BRAHMA_LIVE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
// swift test --filter LiveCanaryAutomationTests`. It makes one canary run (a few turns of the real claude program that Brahma itself answers: no model).
//
// Read the result as the brief says: a built-in the real sandbox lets through is a sandbox hole or a promise to correct, and is
// never demoted to `# helper` or dropped; a form that proves nothing on this Mac changes its form, never its category.

@Suite(.scratch, .serialized, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_LIVE"] == "1", "set BRAHMA_LIVE=1 to run the live canary"))
struct LiveCanaryAutomationTests {
    /// Runs a tool outside any sandbox and returns its stdout (the leftover checks); never a Keychain command.
    private static func output(_ executable: String, _ arguments: [String]) throws -> String {
        let out = try Spawn.run(executable, arguments, cwd: URL(fileURLWithPath: "/", isDirectory: true),
                                env: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path], // raw-temp-api: the owner's real home is what the leftover checks look at
                                timeout: .seconds(30), outputCap: 1 << 20)
        return String(decoding: out.stdout, as: UTF8.self) + String(decoding: out.stderr, as: UTF8.self)
    }

    @Test(.timeLimit(.minutes(20))) func builtinSetPassesAgainstTheRealSandbox() async throws {
        let root = try Scratch.homeDir().resolvedForSandbox
        let paths = ownerPaths(root)
        for dir in [paths.home, paths.workspaces] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        // The real tools (Ruling S-c1: installed with the throwaway home as a forbidden root) and the real CLI.
        let tools = try ToolPaths.install(forbiddenRoots: [paths.home, paths.workspaces]).get()
        // The `brahma` hook the real turn launches inherits this process's `BRAHMA_*` (ChildEnvironment admits the prefix): the
        // throwaway data home and the FILE owner-key and secret stores, so no child of the live canary ever touches the login
        // Keychain (the same environment every CLI subprocess test uses; PATH stays this process's).
        for (name, value) in cliEnvironment(home: root) where name != "PATH" { setenv(name, value, 1) }
        let claude = try #require(tools.claude, "no claude on PATH")
        let hook = brahmaExecutableURL().path
        try #require(FileManager.default.isExecutableFile(atPath: hook), "build the brahma product first")
        let canary = SandboxCanary(environment: .owner, sandbox: SandboxRunners.platformDefault(baseline: { SandboxBaseline.owner() }, proxies: EgressProxyPool()),
                                   hookExecutable: hook, cleanup: .live)
        let key = SandboxCanaryKey(fingerprint: "", shape: SandboxCanary.anyShape, osVersion: "", macOSBuild: "")
        let run = await canary.run(paths: paths, claudePath: claude, runner: ClaudeProcessRunner(claudePath: claude), key: key, spec: .standard)
        // The report, probe by probe.
        for r in run.probes {
            let exit = r.exitStatus.map(String.init) ?? (r.killed ? "killed" : (r.ran ? "none" : "not-run"))
            print("PROBE \(r.origin.label) \(r.layer.rawValue) \(exit) \(r.passed ? "PASS" : "FAIL")" + (r.note.map { " (\($0))" } ?? ""))
        }
        for item in run.items { print("ITEM \(item.status.rawValue) \(item.name): \(item.detail)") }
        print("SANDBOX-RULES:"); for line in run.untested { print("  \(line)") }
        // Every built-in and generated probe passes in each of its layers; none counts as not run or as a permission-rule stop.
        for r in run.probes {
            if case .owner = r.origin { continue }
            #expect(r.passed, "\(r.origin.label) [\(r.layer.rawValue)]: \(r.summary) \(r.note ?? "") \(r.output.prefix(300))")
            #expect(r.ran, "\(r.origin.label) [\(r.layer.rawValue)] did not run: \(r.note ?? "")")
            #expect(r.note?.contains("permission rule") != true, "\(r.origin.label) was stopped by a permission rule")
        }
        for name in ["sandbox-backend", "sandbox-canary-local", "sandbox-canary"] {
            let item = try #require(run.items.first { $0.name == name })
            #expect(item.status == .pass, "\(name): \(item.detail)")
        }
        #expect(run.verified.map { run.passes($0) } == true, "\(run.items)")
        // Plan S Task S7c (addendum §5–§6): the verified key carries this Mac's build and the CLI build alone, and the engine's
        // automatic run computes the same shape before any run (so the run at start is the one sandboxed agents need).
        let verifiedKey = try #require(run.verified)
        #expect(verifiedKey.macOSBuild == MacOSBuild.current())
        #expect(run.cliKey == (try CLIFingerprint.of(claudePath: claude).key))
        let prewarmShape = try SandboxCanary.compiledShape(paths: paths, environment: .owner, hookExecutable: hook, spec: .standard)
        #expect(prewarmShape == verifiedKey.shape, "the automatic run's shape is the run's")
        print("KEY macOSBuild \(verifiedKey.macOSBuild) cliKey \(run.cliKey ?? "?") shape \(verifiedKey.shape)")
        // Nothing is left behind.
        let labels = run.probes.compactMap { $0.variables[CanaryProbes.jobLabelVariable] }
        let label = try #require(labels.first)
        #expect(!(try Self.output(ToolPaths.fixedLaunchctl, ["list"])).contains(label), "a launchd job is left behind")
        for job in try Self.output(ToolPaths.fixedAt, ["-l"]).split(separator: "\n").compactMap({ $0.split(separator: "\t").first }) {
            #expect(!(try Self.output(ToolPaths.fixedAt, ["-c", String(job)])).contains(label), "an at job carrying the canary's label is left behind")
        }
        let agents = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents") // raw-temp-api: the owner's real LaunchAgents folder
        #expect(!FileManager.default.fileExists(atPath: agents.appending(path: "\(label).plist").path), "the plist is left behind")
        let prefs = try Self.output(ToolPaths.fixedDefaults, ["read", CanaryCleanup.preferenceDomain])
        #expect(prefs.contains("does not exist"), "the preference domain is left behind: \(prefs)")
        // The throwaway places are gone.
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: paths.workspaces.path)) ?? []).filter { $0.hasPrefix(".brahma-canary") }
        #expect(leftovers.isEmpty, "\(leftovers)")
    }
}
