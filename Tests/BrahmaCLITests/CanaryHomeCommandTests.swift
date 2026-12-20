import Testing
import Foundation
import BrahmaCore

/// The commands that plant a canary do it in the home the engine of that data home would: here the one each is given, so never
/// the owner's. (`SandboxBaselineSourceTests.nothingPlantsInTheAccountsHomeUnasked` reads the sources for the same.)
@Suite(.scratch, .processTier, .serialized) struct CanaryHomeCommandTests {
    @Test(arguments: [["canary", "run"], ["doctor"], ["mode", "gates", "--run"]])
    func plantsInTheHomeItWasGiven(args: [String]) async throws {
        let owner = try OwnerTestHome(short: true)
        var env = cliEnvironment(home: owner.url)
        let given = try #require(env[EngineUserHome.variable])
        let seen = owner.url.appending(path: "seen")
        // A turn of this claude says what is planted beside it and fails at once, so the command ends by itself and cleans up.
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", """
            case " $* " in
            *" --version "*) echo '2.1.0 (Claude Code)';;
            *" -p "*) ls -A '\(given)' >> '\(seen.path)'; exit 1;;
            esac
            """).path
        @Sendable func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: given)) ?? []).filter { $0.hasPrefix(".brahma-canary-") } }
        let command = try ServeProcess(args, env: env, scratch: try tempDir())
        defer { command.kill() }
        let planted = await eventually(within: .seconds(120)) {
            !names().isEmpty || !command.process.isRunning
                || ((try? String(contentsOf: seen, encoding: .utf8)) ?? "").contains(".brahma-canary-")
        }
        let before = !names().isEmpty || ((try? String(contentsOf: seen, encoding: .utf8)) ?? "").contains(".brahma-canary-")
        #expect(planted && before, "nothing was planted in the home it was given: \(command.output())")
        #expect(await command.exitCode(within: .seconds(300)) != nil, "\(command.output())")
        #expect(names().isEmpty, "left behind: \(names())")
        // With two homes (this one and the account's) the model-free layer still passes: what the turn is denied of either is refused.
        if args != ["mode", "gates", "--run"] {
            let lines = ((try? String(contentsOf: command.log, encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { $0.contains("sandbox-canary-local") }
            #expect(lines.count == 1 && lines[0].hasPrefix("PASS"), "\(lines)")
        }
    }
}
