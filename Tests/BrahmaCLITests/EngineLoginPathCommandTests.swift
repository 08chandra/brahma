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

    /// Final review F4: a secret or owner-key store that does not open ends `engine serve` with exit 0, and the reason is
    /// left for the app that started it (when the run directory is there: nothing is made for the record).
    @Test func aStoreThatDoesNotOpenIsRecordedAsTheRefusal() async throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        var env = cliEnvironment(home: owner.url)
        env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 0").path
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's mode, as an earlier run left it
        // Refused outside in-process tests, so the vault does not open (no Keychain is involved; `runBrahma` insists on
        // the file store, so this one run is started directly).
        env["BRAHMA_SECRET_STORE"] = "memory"
        // Inside a turn the same start is refused for the turn, before any store is opened, and leaves the app nothing to read.
        var turn = env
        turn["BRAHMA_TURN_MARK"] = "a-turn"
        let inside = try run(brahmaExecutableURL().path, ["engine", "serve", "--unmanaged", "--skip-doctor"], env: turn)
        #expect(inside.status == 0 && inside.stderr.contains("inside an agent turn") && !inside.stderr.contains("did not open"), "\(inside.stderr)")
        #expect(ServiceRefusal.latest(paths) == nil, "a turn writes no refusal")
        let served = try run(brahmaExecutableURL().path, ["engine", "serve", "--unmanaged", "--skip-doctor"], env: env)
        #expect(served.status == 0, "a refusal, not a crash: \(served.stderr)")
        #expect(served.stderr.contains("did not open"), "\(served.stderr)")
        let record = try #require(ServiceRefusal.latest(paths))
        #expect(record.text.hasPrefix("the secret or owner-key store did not open ("), "\(record.text)")
        #expect(abs(record.at.timeIntervalSinceNow) < 120)
        #expect(ServiceLockRecord.live(paths) == nil)
    }
}
