import Testing
import Foundation
import BrahmaModel
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan R Task 16 (rulings 17, 18): `brahma stop` with a resident service. The stop is what it was (the row first, then the
/// recorded groups signalled), plus a bounded send-only nudge; the service is never signalled while the database opens, and
/// stays up, holding. `StopCommand.run` is these steps (`stop` below); its output is frozen by `CLIOutputFreezeTests`, and
/// the CLI-level checks with a wedged socket are `ServiceKillSwitchCLITests` (BrahmaCoreTests).
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct ServiceKillSwitchTests {
    /// `brahma stop`'s steps with the database open: the row, the groups, the nudge. Returns whether the nudge went out.
    @discardableResult
    static func stop(_ h: ServiceHarness, store: Store) throws -> Bool {
        _ = try store.emergencyStop(note: "drill", by: "cli", now: Date())
        _ = EmergencyStop.signalEngineGroups(store: store, paths: h.paths)
        return EngineSuspension.nudge(paths: h.paths, build: h.build)
    }

    /// Database open: the service is not signalled. It stays up (`running`), and its engine interrupts the running turn and
    /// starts nothing until `brahma resume`.
    @Test func stopLeavesServiceUpAndHolding() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        h.start(h.deps(runner: StubRunner(mode: .hangUntilCancelled)))
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let store = h.store
        #expect(try await onOwnThread { try Self.stop(h, store: store) }, "the nudge reached the service")
        try await eventually { try h.store.lastTurn(agentId: ceo.id)?.outcome == .interrupted }
        #expect(await h.service.state == .running, "the service stays up")
        #expect(try h.store.engineStopped() != nil, "and holds: the stop row stands")
        #expect(try await h.stop() == 0)
    }

    /// A wedged service (it accepts and never answers): the stop still records and signals, and the nudge gives up within
    /// its bound (≈ 0.5 s): `brahma stop` returns promptly.
    @Test func stopWorksWithServiceWedged() async throws {
        let h = try ServiceHarness()
        let wedged = try WedgedListener(paths: h.paths)
        defer { wedged.close() }
        let store = h.store
        let began = AwakeTime.now
        let nudged = try await onOwnThread { try Self.stop(h, store: store) }
        #expect(!nudged)
        #expect(AwakeTime.now - began < .seconds(1), "returned within a second")
        #expect(try h.store.engineStopped()?.note == "drill")
    }

    /// The stop during an upgrade drain: the running turn is interrupted, the drain ends, the service exits 75, and the stop
    /// row is still there for the restarted engine.
    @Test func stopDuringUpgradeDrainHolds() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        var config = ServiceHarness.fast
        config.drainTimeout = .seconds(120)
        h.start(h.deps(runner: StubRunner(mode: .hangUntilCancelled)), config: config)
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let app = h.client()
        _ = try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .draining }
        let store = h.store
        _ = try await onOwnThread { try Self.stop(h, store: store) }
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode, "the drain ended once the stop interrupted the turn")
        #expect(try h.store.lastTurn(agentId: ceo.id)?.outcome == .interrupted)
        #expect(try h.store.engineStopped() != nil)
        await app.close()
    }

    /// The stop and the update hold are independent reasons: releasing the hold leaves the stop holding.
    @Test func stopDuringUpgradeHoldHolds() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        h.start(h.deps(runner: StubRunner(mode: .hangUntilCancelled)))
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let app = h.client()
        _ = try await app.holdForUpgrade(ownerKey: h.ownerKey, holder: "app")
        let store = h.store
        _ = try await onOwnThread { try Self.stop(h, store: store) }
        try await eventually { try h.store.lastTurn(agentId: ceo.id)?.outcome == .interrupted }
        _ = try await app.releaseHold(ownerKey: h.ownerKey, holder: "app")
        #expect(await h.service.engineHold == nil)
        #expect(try h.store.engineStopped() != nil, "the stop still holds")
        // Nothing starts again while stopped: the agent's message waits.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try h.store.agent(id: ceo.id)?.state != .running)
        await app.close()
        #expect(try await h.stop() == 0)
    }
}
