import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Final review F1, as the built `brahma`: the service asks the shell `BRAHMA_LOGIN_SHELL` names (a stand-in here;
/// the account's own without it), says in `engine status` where its `PATH` is from, and keeps the answer in its run
/// directory. Every other test's service asks nobody (`cliEnvironment`).
extension EngineServeCommandTests {
    @Test func theServiceTakesThePathOfTheShellTheEnvironmentNames() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        #expect(env[LoginPath.environmentKey] == "none", "a test's service never runs the owner's own login shell")
        let loginBin = try FakeTools.bin(["node": "exit 0"])
        env[LoginPath.environmentKey] = try FakeTools.script("loginshell", "printf '__BRAHMA_PATH__\(loginBin.path):/usr/bin:/bin__END__'").path
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let running = await eventually(within: .seconds(60)) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
        try #require(running, "the service never ran: \(serve.output())")
        let report = try #require(await serviceStatus(paths, within: .seconds(5)))
        #expect(report.toolPath == ToolPathLine(source: "loginShell", detail: "from the login shell", warning: nil))
        let status = try runBrahma(["engine", "status"], env: env)
        #expect(status.stdout.contains("tools PATH: from the login shell"), "\(status.stdout)")
        let saved = try String(contentsOf: paths.runDir.appending(path: LoginPath.fileName), encoding: .utf8)
        #expect(saved == "\(loginBin.path):/usr/bin:/bin")
        let stopped = try runBrahma(["engine", "stop"], env: env)
        #expect(stopped.status == 0, "\(stopped.stderr)")
    }

    /// A service told to ask nobody (every test's) says so in its status.
    @Test func aServiceThatAsksNobodySaysSo() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        let serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
        defer { serve.kill() }
        let running = await eventually(within: .seconds(60)) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
        try #require(running, "the service never ran: \(serve.output())")
        let status = try runBrahma(["engine", "status"], env: env)
        #expect(status.stdout.contains("tools PATH: not asked (BRAHMA_LOGIN_SHELL=none)"), "\(status.stdout)")
        #expect(!FileManager.default.fileExists(atPath: paths.runDir.appending(path: LoginPath.fileName).path))
        _ = try runBrahma(["engine", "stop"], env: env)
    }
}
