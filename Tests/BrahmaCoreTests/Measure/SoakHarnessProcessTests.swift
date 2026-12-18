import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 7: the soak harness end to end against a real engine (`brahma run`, this tree's engine): checkpoint, SIGKILL
/// of the engine's own pid only, a second engine, verify. Settle is lowered through `BRAHMA_SOAK_SETTLE` (DEBUG builds only).
/// Not gated: it runs in about 2 s (a company with no agents, so no turn and no CLI). A live fake-claude turn at the kill is
/// left to the owner's 72-hour script: a turn needs a passed sandbox canary and the doctor, which this test skips (plan,
/// fix round 1).
@Suite(.scratch) struct SoakHarnessProcessTests {
    private func cli(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: home).merging(env) { $1 }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        TestReap.wait(p, limit: TestReap.runLimit)
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    /// `brahma run --skip-doctor`, returned once it holds the orchestrator lock as the engine.
    private func startEngine(home: URL) throws -> Process {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = ["run", "--skip-doctor"]
        p.environment = cliEnvironment(home: home)
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try p.run()
        let deadline = AwakeTime.uptime() + 30
        while AwakeTime.uptime() < deadline {
            if OrchestratorLock.holder(paths: ownerPaths(home)) == p.processIdentifier { return p }
            guard p.isRunning else { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); TestReap.wait(p) }
        throw MeasureError.invalid("the engine did not take the lock")
    }

    @Test func killNineThenRecover() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        let home = owner.url
        #expect(try cli(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: home).status == 0)
        let state = home.appending(path: "soak", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let file = state.appending(path: "checkpoint-1.json")

        let first = try startEngine(home: home)
        defer { if first.isRunning { kill(first.processIdentifier, SIGKILL); TestReap.wait(first) } }
        let taken = try cli(["measure", "Acme", "--soak-checkpoint", file.path], home: home)
        #expect(taken.status == 0, "\(taken.stderr)")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        let before = try SoakCheckpoint.decode(json: Data(contentsOf: file))
        #expect(before.engineStartedAt != nil)
        // Never overwritten.
        #expect(try cli(["measure", "Acme", "--soak-checkpoint", file.path], home: home).status != 0)

        // A crash: SIGKILL to that pid only.
        kill(first.processIdentifier, SIGKILL)
        TestReap.wait(first)
        #expect(first.terminationReason == .uncaughtSignal)
        let notRunning = try cli(["measure", "Acme", "--soak-verify", file.path], home: home, env: ["BRAHMA_SOAK_SETTLE": "0"])
        #expect(notRunning.status == 2, "\(notRunning.stdout)\(notRunning.stderr)")
        #expect(notRunning.stdout.contains("verdict: wait"))

        let second = try startEngine(home: home)
        defer { if second.isRunning { kill(second.processIdentifier, SIGTERM); TestReap.wait(second) } }
        let unsettled = try cli(["measure", "Acme", "--soak-verify", file.path], home: home)
        #expect(unsettled.status == 2); #expect(unsettled.stdout.contains("settled: wait"))
        let verified = try cli(["measure", "Acme", "--soak-verify", file.path], home: home, env: ["BRAHMA_SOAK_SETTLE": "0"])
        #expect(verified.status == 0, "\(verified.stdout)\(verified.stderr)")
        #expect(verified.stdout.contains("verdict: pass"))
    }
}
