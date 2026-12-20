import Foundation
import BrahmaCore
import BrahmaEngineClient

/// Plan R Task 16 (spec §6.4.7): `RestartForUpgrade`. It ends the update hold (R-R2: the restarted process starts with none)
/// and adds "upgrade pending"; running, the service drains (`draining`: nothing new starts) until `drainableWork() == 0` or
/// `EngineServiceConfig.drainTimeout` of awake time, then takes the shutdown path with exit 75, marked clean (launchd's
/// `KeepAlive {SuccessfulExit false}` restarts on any non-zero exit, from the plist's path, now the new build). Suspended,
/// it is answered `deferredUntilResume` and drains after the last `Resume`. With no engine running it exits at once.
extension ServiceCore {
    func restartForUpgrade(_ envelope: Envelope, _ connection: ServiceConnection, under allowance: RequestPolicy.Allowance?) async -> Envelope? {
        do { _ = try envelope.decodeStrict(RestartForUpgrade.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        await settle()
        if let dropped = dropped(envelope, .restartForUpgrade, connection) { return dropped }
        _ = allowance
        endUpdateHolds()
        switch machine.state {
        case .suspended:
            restartDeferred = true
            holds.set(.upgradePending, "upgrade pending")
            log.write("upgrade deferred until resume")
            return Self.answer(to: envelope, Accepted(deferredUntilResume: true))
        case .recovering:
            // A start (or a resume) finishing: it drains once running.
            restartDeferred = true
            holds.set(.upgradePending, "upgrade pending")
            return Self.answer(to: envelope, Accepted(deferredUntilResume: false))
        case .running:
            connection.send(Self.answer(to: envelope, Accepted(deferredUntilResume: false)))
            beginDrain()
            return nil
        case .draining, .stopping, .stopped:
            return Self.answer(to: envelope, Accepted(deferredUntilResume: false))
        case .starting, .doctoring, .failed, .crashLoop, .waitingForLock:
            // No engine runs: nothing to drain.
            connection.send(Self.answer(to: envelope, Accepted(deferredUntilResume: false)))
            log.write("upgrade restart")
            Task { await self.shutdown(exitCode: EngineServiceConfig.upgradeExitCode) }
            return nil
        }
    }

    func beginDrain() {
        guard drainTask == nil, !stopping else { return }
        holds.set(.upgradePending, "upgrade pending")
        move(.draining)
        log.write("upgrade drain")
        drainTask = Task { await self.drain() }
    }

    /// Waits (awake time) for the drainable work to finish, at most `config.drainTimeout`, then exits 75.
    func drain() async {
        await applyHold()
        let awake = deps.awake
        let deadline = awake.now + config.drainTimeout
        while let orchestrator, await orchestrator.drainableWork() > 0, awake.now < deadline {
            do { try await awake.sleep(until: min(deadline, awake.now + Self.drainPoll)) } catch { break }
        }
        if awake.now >= deadline { log.write("upgrade drain timed out") }
        await shutdown(exitCode: EngineServiceConfig.upgradeExitCode)
    }

    /// SVC-6 review 4: a restart deferred until the engine runs again, when the start (or the resume) ends without an engine
    /// instead (`failed`, `waitingForLock`): the restart happens now (exit 75), never lost. True when it began.
    @discardableResult
    func restartIfDeferred() -> Bool {
        guard restartDeferred, !stopping else { return false }
        restartDeferred = false
        log.write("upgrade restart")
        Task { await self.shutdown(exitCode: EngineServiceConfig.upgradeExitCode) }
        return true
    }

    static let drainPoll: Duration = .milliseconds(100)
}
