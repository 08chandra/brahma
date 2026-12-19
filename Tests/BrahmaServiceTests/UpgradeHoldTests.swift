import Testing
import Foundation
import BrahmaModel
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
@testable import BrahmaSafety

/// Ruling R-R2 (Plan R Task 16): `HoldForUpgrade` / `ReleaseHold`, a leased hold while an update waits. The lease is awake
/// time (`deps.awake`, a manual clock here), so the tests move it by hand.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct UpgradeHoldTests {
    /// A harness whose service runs on `clock`'s awake time.
    static func start(_ h: ServiceHarness, clock: ManualAwakeClock? = nil, runner: StubRunner = StubRunner(mode: .succeed),
                      config: EngineServiceConfig = ServiceHarness.fast) async throws {
        var deps = h.deps(runner: runner)
        if let clock { deps.awake = clock }
        h.start(deps, config: config)
        try await h.waitFor { $0 == .running }
    }

    static func holdKinds(_ h: ServiceHarness) async throws -> [String] {
        let c = h.client()
        defer { Task { await c.close() } }
        return try await c.status().holds.map(\.kind)
    }

    @Test func holdStopsNewWorkAndReportsRunning() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        try await Self.start(h, runner: StubRunner(mode: .hangUntilCancelled))
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let app = h.client()
        let status = try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 600)
        #expect(status.held && status.leaseRemainingSeconds == 600)
        #expect(status.runningByCompany.values.reduce(0, +) == 1, "the running turn is reported: \(status.runningByCompany)")
        #expect(await h.service.state == .running, "the Store stays open, the state running")
        #expect(await h.service.engineHold == "update waiting", "nothing new starts")
        #expect(try await Self.holdKinds(h) == ["update"])
        await app.close()
        #expect(try await h.stop() == 0)
    }

    @Test func renewExtendsLease() async throws {
        let h = try ServiceHarness(), clock = ManualAwakeClock()
        try await Self.start(h, clock: clock)
        let app = h.client()
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 600)
        clock.advance(by: .seconds(500))
        let renewed = try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 600)
        #expect(renewed.leaseRemainingSeconds == 600)
        clock.advance(by: .seconds(500))   // past the first lease, within the renewed one
        try await Task.sleep(for: .milliseconds(200))
        #expect(await h.service.engineHold == "update waiting")
        clock.advance(by: .seconds(101))
        try await eventuallyAsync { await h.service.engineHold == nil }
        await app.close()
        #expect(try await h.stop() == 0)
    }

    @Test func leaseExpiresWithoutRenewal() async throws {
        let h = try ServiceHarness(), clock = ManualAwakeClock()
        try await Self.start(h, clock: clock)
        let app = h.client()
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 60)
        clock.advance(by: .seconds(59))
        try await Task.sleep(for: .milliseconds(200))
        #expect(await h.service.engineHold == "update waiting")
        clock.advance(by: .seconds(1))
        try await eventuallyAsync { await h.service.engineHold == nil }
        #expect(try await Self.holdKinds(h) == [])
        let log = try String(contentsOf: h.paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
        #expect(log.contains("update hold expired"))
        await app.close()
        #expect(try await h.stop() == 0)
    }

    @Test func leaseClamped() async throws {
        let h = try ServiceHarness(), clock = ManualAwakeClock()
        try await Self.start(h, clock: clock)
        let app = h.client()
        #expect(try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 5).leaseRemainingSeconds == 60)
        #expect(try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: 10_000).leaseRemainingSeconds == 600)
        #expect(try await app.holdForUpgrade(ownerKey: h.ownerKey, leaseSeconds: -1).leaseRemainingSeconds == 60)
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// `ReleaseHold` clears only the update hold: a suspend standing beside it stays.
    @Test func releaseHoldClearsOnlyItsReason() async throws {
        let h = try ServiceHarness()
        try await Self.start(h)
        let app = h.client(), suspender = ServiceSuspendTests.suspender(h)
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey)
        _ = try await suspender.send(Suspend(reason: "restore", holderPid: getpid()), ownerKey: h.ownerKey)
        #expect(Set(try await Self.holdKinds(h)) == ["update", "suspend"])
        let released = try await app.releaseHold(ownerKey: h.ownerKey)
        #expect(!released.held)
        #expect(try await Self.holdKinds(h) == ["suspend"])
        #expect(ServiceSuspendTests.isSuspended(await h.service.state))
        _ = try await app.releaseHold(ownerKey: h.ownerKey)   // idempotent
        _ = try await suspender.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        #expect(await h.service.engineHold == nil, "the resumed engine is not held")
        await app.close()
        await suspender.close()
        #expect(try await h.stop() == 0)
    }

    @Test func holdWithoutProofRefused() async throws {
        let h = try ServiceHarness()
        try await Self.start(h)
        let app = h.client()
        await #expect(throws: WireError.ownerProofRequired) { _ = try await app.send(HoldForUpgrade(leaseSeconds: 600)) }
        await #expect(throws: WireError.ownerProofRequired) { _ = try await app.send(ReleaseHold()) }
        #expect(await h.service.engineHold == nil)
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// Not a pid watch: the hold outlives the client that set it (Sparkle quits the app to install).
    @Test func holdSurvivesClientDisconnect() async throws {
        let h = try ServiceHarness()
        try await Self.start(h)
        let app = h.client()
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey)
        await app.close()
        #expect(try await Self.holdKinds(h) == ["update"])
        #expect(await h.service.engineHold == "update waiting")
        #expect(try await h.stop() == 0)
    }

    /// R-R2 (5): an updating app's stamp differs from the engine's, and the hold requests are still answered.
    @Test func holdAllowedUnderBuildMismatch() async throws {
        let h = try ServiceHarness()
        try await Self.start(h)
        let app = h.client(build: BuildStamp(version: "0.3.0", build: "next"))
        #expect(try await app.holdForUpgrade(ownerKey: h.ownerKey).held)
        #expect(try await app.status().holds.map(\.kind) == ["update"])
        #expect(!(try await app.releaseHold(ownerKey: h.ownerKey).held))
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// `RestartForUpgrade` ends the update hold (the restarted process starts with none) and adds "upgrade pending".
    @Test func restartForUpgradeEndsHold() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        var config = ServiceHarness.fast
        config.drainTimeout = .seconds(120)
        try await Self.start(h, runner: StubRunner(mode: .hangUntilCancelled), config: config)
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let app = h.client()
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey)
        #expect(try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey) == Accepted(deferredUntilResume: false))
        try await h.waitFor { $0 == .draining }
        #expect(try await Self.holdKinds(h) == ["upgrade"])
        #expect(await h.service.engineHold == "upgrade pending")
        await app.close()
        #expect(try await h.stop() == 0, "a stop during the drain takes the stop's exit")
    }

    /// Fix-check after the SVC-9 review: `EngineDrain` (the boot's repoint, `brahma engine install`) over a live service: the
    /// engine is held while turns run and nothing is installed; a cancelled wait and one past its limit install nothing and
    /// release the hold; an install that fails releases it too; once none runs, the install goes ahead under the hold.
    @Test func drainWaitsForTurnsBeforeASwitch() async throws {
        struct Refused: Error {}
        let h = try ServiceHarness(), runner = StubRunner(mode: .hangUntilCancelled)
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        try await Self.start(h, runner: runner)
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let paths = h.paths, service: EngineService = h.service
        // The agent's row says running just before the engine counts the turn.
        try await eventuallyAsync { await Task.detached { EngineDrain.running(paths: paths) }.value == .count(1) }

        func drain(limit: Duration = .seconds(600), cancelled: Bool = false, install: @escaping @Sendable () throws -> Void = {}) async throws
            -> (outcome: EngineDrain.Outcome, seen: [Int], installed: Bool) {
            let seen = Recorder<Int>(), ran = Recorder<Bool>()
            let outcome = try await Task.detached {
                try EngineDrain.switchProgram(paths: paths, build: nil, waitForTurns: true, limit: limit, cancelled: { cancelled },
                                              progress: { seen.append($0) }, install: { ran.append(true); try install() })
            }.value
            return (outcome, seen.values, !ran.values.isEmpty)
        }
        let dropped = try await drain(cancelled: true)
        #expect(dropped.outcome == .cancelled && dropped.seen == [1] && !dropped.installed)
        #expect(await service.engineHold == nil, "the hold was released")
        let late = try await drain(limit: .zero)
        #expect(late.outcome == .unfinished && late.seen == [1] && !late.installed)
        #expect(await service.engineHold == nil)

        let waiting = Task { try await drain() }
        try await eventuallyAsync { await service.engineHold == "update waiting" }
        runner.finishHanging()
        let done = try await waiting.value
        #expect(done.outcome == .done && done.installed)
        #expect(done.seen.first == 1 && done.seen.last == 0)
        #expect(await service.engineHold == "update waiting", "held through the switch")

        await #expect(throws: EngineSwitchError.self) { _ = try await drain(install: { throw Refused() }) }
        #expect(await service.engineHold == nil, "a failed install lets the engine go on")
        #expect(try await h.stop() == 0)

        // No service: nothing to wait for.
        let none = try await drain()
        #expect(none.outcome == .done && none.installed && none.seen.isEmpty)
        #expect(EngineDrain.running(paths: paths) == .count(0))
    }
}
