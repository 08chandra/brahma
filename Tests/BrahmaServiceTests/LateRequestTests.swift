import Foundation
import Testing
@testable import BrahmaEngineClient
@testable import BrahmaService
@testable import BrahmaCore
@testable import BrahmaSafety

/// What a request meets when it acts later than it was allowed: the service moved on while it waited.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct LateRequestTests {
    /// A vault whose next armed read waits for the test: crash recovery reads the secrets, so it stands still there.
    struct HeldVault: SecretVault {
        let inner: MemoryVault
        let read: VerdictTests.HeldRead
        func set(companyId: String, name: String, value: String) throws { try inner.set(companyId: companyId, name: name, value: value) }
        func value(companyId: String, name: String) throws -> String? {
            read.pass()
            return try inner.value(companyId: companyId, name: name)
        }
        func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
        func nonInteractive() -> any SecretVault { self }
    }

    /// A service standing still in crash recovery, its engine already built; `before`: while its doctor runs.
    static func inRecovery(_ h: ServiceHarness, _ read: VerdictTests.HeldRead, runner: StubRunner,
                           before: () async throws -> Void = {}) async throws {
        let (acme, _) = try ServiceLifecycleTests.seed(h), inner = MemoryVault()
        try h.store.setSecret(companyId: acme.id, name: "API_KEY", value: "sekret-value-1", isTest: true, vault: inner)
        let vault = HeldVault(inner: inner, read: read), paths = h.paths
        let (checked, check) = AsyncStream<Void>.makeStream()
        var deps = h.deps(runner: runner, doctor: { _ in
            for await _ in checked {}
            return passingReport
        })
        deps.makeOrchestrator = { store, tools, hold in
            Orchestrator(store: store, runner: runner, paths: paths, mcpExecutable: tools.mcpExecutable, claudePath: tools.claudePath,
                         vault: vault, ownerPresence: .present, initialServiceHold: hold)
        }
        read.arm()
        h.start(deps)
        try await h.waitFor { $0 == .doctoring }
        try await before()
        check.finish()
        await read.entered.wait()
        #expect(await h.service.state == .recovering)
    }

    /// The answer is true of the engine that then runs: it has the hold already while it recovers, and its first tick is held.
    @Test func aHoldTakenDuringCrashRecoveryHoldsTheEngine() async throws {
        let h = try ServiceHarness(), read = VerdictTests.HeldRead(), runner = StubRunner(mode: .hangUntilCancelled)
        try await Self.inRecovery(h, read, runner: runner)
        let app = h.client(), core = h.service.core
        let answer = try await app.holdForUpgrade(ownerKey: h.ownerKey, holder: "app", leaseSeconds: 600)
        #expect(answer.held && answer.drainable == 0)
        #expect(await core.recoveringEngine?.serviceHold == "update waiting", "in force before the engine runs")
        read.letGo()
        try await h.waitFor { $0 == .running }
        #expect(await h.service.engineHold == "update waiting")
        #expect(await core.recoveringEngine == nil)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(runner.requestCount == 0, "no turn starts under the hold")
        await app.close()
        #expect(try await h.stop() == 0)
    }

    @Test func aHoldReleasedDuringCrashRecoveryLeavesTheEngineFree() async throws {
        let h = try ServiceHarness(), read = VerdictTests.HeldRead(), runner = StubRunner(mode: .hangUntilCancelled)
        let app = h.client()
        try await Self.inRecovery(h, read, runner: runner) {
            let before = try await app.holdForUpgrade(ownerKey: h.ownerKey, holder: "app", leaseSeconds: 600)
            #expect(before.held)
        }
        #expect(try await app.send(ReleaseHold(holder: "app"), ownerKey: h.ownerKey).held == false)
        read.letGo()
        try await h.waitFor { $0 == .running }
        #expect(await h.service.engineHold == nil)
        try await eventually { runner.requestCount == 1 }
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// A restart asked for during crash recovery drains once the engine runs: no turn starts before it.
    @Test func aRestartDuringCrashRecoveryStartsNoTurn() async throws {
        let h = try ServiceHarness(), read = VerdictTests.HeldRead(), runner = StubRunner(mode: .hangUntilCancelled)
        try await Self.inRecovery(h, read, runner: runner)
        let app = h.client(), engine = try #require(await h.service.core.recoveringEngine)
        #expect(try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey) == Accepted(deferredUntilResume: false))
        read.letGo()
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode)
        #expect(await engine.serviceHold == "upgrade pending")
        #expect(runner.requestCount == 0)
        await app.close()
    }

    /// Two changes of the hold on their way to the engine at once: the older one, arriving last, changes nothing.
    @Test func theNewerOfTwoChangesOfTheHoldStands() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let app = h.client(), key = h.ownerKey, core = h.service.core
        let engine = try #require(await core.orchestrator)
        _ = try await app.holdForUpgrade(ownerKey: key, holder: "app", leaseSeconds: 600)
        let older = await core.holdChanges
        _ = try await app.send(ReleaseHold(holder: "app"), ownerKey: key)
        #expect(await core.holdChanges > older)
        await engine.setServiceHold("update waiting", change: older)
        #expect(await h.service.engineHold == nil, "the release stands")
        _ = try await app.holdForUpgrade(ownerKey: key, holder: "app", leaseSeconds: 600)
        #expect(await h.service.engineHold == "update waiting", "a newer one counts")
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// A resume is under way (nobody holds a suspend any more, the engine is not back): a new hold is told so.
    @Test func aHoldWhileTheEngineComesBackIsTold() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let app = h.client(), c = ServiceSuspendTests.suspender(h), core = h.service.core
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        await core.forgetSuspendOrder()
        await #expect(throws: ServiceCore.changingState) { _ = try await app.holdForUpgrade(ownerKey: h.ownerKey, holder: "app") }
        #expect(await core.leases.isEmpty)
        await c.close()
        try await h.waitFor { $0 == .running }
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// A process with two suspends: each `Resume` ends the one of its own connection, and one without a suspend ends none.
    @Test func aResumeEndsOnlyItsOwnConnectionsSuspend() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, holder = ServiceSuspendTests.suspender(h), other = ServiceSuspendTests.suspender(h)
        _ = try await holder.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: key)
        await #expect(throws: WireError.refused("only the connection that suspended the engine can resume it")) {
            _ = try await other.send(Resume(), ownerKey: key)
        }
        #expect(await ServiceSuspendTests.isSuspended(h.service.state))
        #expect(await h.service.core.suspenders.count == 1)
        _ = try await holder.send(Resume(), ownerKey: key)
        try await h.waitFor { $0 == .running }
        await holder.close()
        await other.close()
        #expect(try await h.stop() == 0)
    }

    /// A command's resume gives up behind a dialog, its connection closes (its suspend ends with it), and the same program
    /// suspends the engine again: the late resume must not end that one.
    @Test func aLateResumeEndsNoOtherSuspend() async throws {
        let h = try ServiceHarness(), read = VerdictTests.HeldRead()
        var deps = h.deps()
        let leaders = deps.turnLeaders
        deps.turnLeaders = { paths, store in
            read.pass()
            return try leaders(paths, store)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, first = ServiceSuspendTests.suspender(h), second = ServiceSuspendTests.suspender(h)
        _ = try await first.send(Suspend(reason: "first", holderPid: getpid()), ownerKey: key)
        read.arm()
        await #expect(throws: (any Error).self) { _ = try await first.send(Resume(), ownerKey: key, timeout: .milliseconds(300)) }
        await read.entered.wait()
        await first.close()
        try await h.waitFor { $0 == .running }
        _ = try await second.send(Suspend(reason: "second", holderPid: getpid()), ownerKey: key)
        #expect(await ServiceSuspendTests.isSuspended(h.service.state))
        #expect(h.logged("resumed") == 0)
        read.letGo()
        try await Task.sleep(for: .seconds(1))
        #expect(h.logged("resumed") == 0)
        #expect(await ServiceSuspendTests.isSuspended(h.service.state), "the second suspend stands")
        #expect(await h.service.core.suspenders.count == 1)
        await second.close()
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }
}

extension ServiceCore {
    /// As between the last holder's end and the engine's return.
    func forgetSuspendOrder() { suspendOrder = [] }
}
