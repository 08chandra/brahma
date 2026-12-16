import Foundation
import BrahmaCore
import BrahmaEngineClient

/// Ruling R-R2 (Plan R Task 16): `HoldForUpgrade` / `ReleaseHold`, a leased hold while an update waits. The hold adds
/// "update waiting" to the service's hold reasons: nothing new starts, running turns finish, the Store stays open and the
/// state stays `running`. The lease (60–600 s of awake time, `deps.awake`) is renewed by a repeated `HoldForUpgrade`; it ends
/// by `ReleaseHold`, by expiry, by `RestartForUpgrade`, or with the process. Not by the holder's exit: Sparkle quits the app
/// to install.
extension ServiceCore {
    static let leaseRange: ClosedRange<Int> = 60...600

    func holdForUpgrade(_ envelope: Envelope, under allowance: RequestPolicy.Allowance?) async -> Envelope {
        let request: HoldForUpgrade
        do { request = try envelope.decodeStrict(HoldForUpgrade.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        await settle()
        // While suspended only a renewal is taken (the app retries a new one every 120 s).
        if case .suspended = machine.state, leaseDeadline == nil {
            return IPCServer.refusal(to: envelope, .refused("engine suspended (pid \(suspendOrder.first ?? 0))"))
        }
        _ = allowance
        let seconds = min(max(request.leaseSeconds, Self.leaseRange.lowerBound), Self.leaseRange.upperBound)
        let deadline = deps.awake.now + .seconds(seconds)
        let renewal = leaseDeadline != nil
        leaseDeadline = deadline
        holds.set(.updateWaiting, "update waiting")
        await applyHold()
        scheduleLeaseExpiry(deadline)
        if !renewal { log.write("update hold", ["lease": .int(Int64(seconds))]) }
        return Self.answer(to: envelope, HoldStatus(held: true, leaseRemainingSeconds: seconds, runningByCompany: await runningByCompany()))
    }

    func releaseHold(_ envelope: Envelope) async -> Envelope {
        do { _ = try envelope.decodeStrict(ReleaseHold.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        if endUpdateHold() {
            log.write("update hold released")
            await applyHold()
        }
        return Self.answer(to: envelope, HoldStatus(held: false, leaseRemainingSeconds: 0, runningByCompany: await runningByCompany()))
    }

    /// Ends the update hold (its reason only); whether one stood. The caller applies the hold.
    @discardableResult
    func endUpdateHold() -> Bool {
        leaseTask?.cancel()
        leaseTask = nil
        guard leaseDeadline != nil else { return false }
        leaseDeadline = nil
        holds.clear(.updateWaiting)
        return true
    }

    func scheduleLeaseExpiry(_ deadline: Duration) {
        leaseTask?.cancel()
        let awake = deps.awake
        leaseTask = Task { [weak self] in
            do { try await awake.sleep(until: deadline) } catch { return }   // cancelled: renewed or released
            await self?.leaseExpired(deadline)
        }
    }

    func leaseExpired(_ deadline: Duration) async {
        guard leaseDeadline == deadline else { return }
        leaseDeadline = nil
        leaseTask = nil
        holds.clear(.updateWaiting)
        log.write("update hold expired")
        await applyHold()
    }

    /// Whole seconds left on the lease, rounded up; nil without one.
    func leaseRemainingSeconds() -> Int? {
        guard let leaseDeadline else { return nil }
        let left = leaseDeadline - deps.awake.now
        guard left > .zero else { return 0 }
        let (whole, fraction) = left.components
        return Int(whole) + (fraction > 0 ? 1 : 0)
    }

    func runningByCompany() async -> [String: Int] {
        await orchestrator?.runningTurnsByCompany() ?? [:]
    }
}
