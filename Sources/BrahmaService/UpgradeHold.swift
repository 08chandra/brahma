import Foundation
import BrahmaCore
import BrahmaEngineClient

/// Ruling R-R2 (Plan R Task 16): `HoldForUpgrade` / `ReleaseHold`, a leased hold while an update waits. The hold adds
/// "update waiting" to the service's hold reasons: nothing new starts, running turns finish, the Store stays open and the
/// state stays `running`. Each holder (a token the client mints per hold) has its own lease (60–600 s of awake time,
/// `deps.awake`), renewed by a repeated `HoldForUpgrade` (which never shortens it); it ends by that holder's `ReleaseHold`, by
/// expiry, by `RestartForUpgrade`, or with the process. Not by the holder's exit: Sparkle quits the app to install. The
/// engine is held until the last lease ends.
extension ServiceCore {
    static let leaseRange: ClosedRange<Int> = 60...600

    func holdForUpgrade(_ envelope: Envelope, _ connection: ServiceConnection, from role: ClientRole, under allowance: RequestPolicy.Allowance?) async -> Envelope {
        let request: HoldForUpgrade
        do { request = try envelope.decodeStrict(HoldForUpgrade.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        guard Self.holderLength.contains(request.holder.count) else { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        await settle()
        if let dropped = dropped(envelope, .holdForUpgrade, connection) { return dropped }
        let standing = leases[request.holder]
        // While suspended only a renewal is taken (the app retries a new one every 120 s).
        if case .suspended = machine.state, standing == nil {
            // The last suspend has ended and the engine is coming back: nobody to name.
            guard let holder = suspendOrder.first else { return IPCServer.refusal(to: envelope, Self.changingState) }
            return IPCServer.refusal(to: envelope, .refused("engine suspended (pid \(holder))"))
        }
        _ = allowance
        let seconds = min(max(request.leaseSeconds, Self.leaseRange.lowerBound), Self.leaseRange.upperBound)
        leases[request.holder] = max(deps.awake.now + .seconds(seconds), standing ?? .zero)
        holds.set(.updateWaiting, "update waiting")
        await applyHold()
        scheduleLeaseExpiry()
        if standing == nil { log.write("update hold", ["lease": .int(Int64(seconds)), "by": .role(role)]) }
        return Self.answer(to: envelope, await holdStatus())
    }

    func releaseHold(_ envelope: Envelope) async -> Envelope {
        let request: ReleaseHold
        do { request = try envelope.decodeStrict(ReleaseHold.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        if leases.removeValue(forKey: request.holder) != nil {
            log.write("update hold released", ["others": .int(Int64(leases.count))])
            if leases.isEmpty { endUpdateHolds() } else { scheduleLeaseExpiry() }
            await applyHold()
        }
        return Self.answer(to: envelope, await holdStatus())
    }

    static let holderLength = 1...64

    /// Ends every holder's update hold (that reason only). The caller applies the hold.
    func endUpdateHolds() {
        leaseTask?.cancel()
        leaseTask = nil
        leases = [:]
        holds.clear(.updateWaiting)
    }

    /// Wakes when the first lease ends.
    func scheduleLeaseExpiry() {
        leaseTask?.cancel()
        leaseTask = nil
        guard let deadline = leases.values.min() else { return }
        let awake = deps.awake
        leaseTask = Task { [weak self] in
            do { try await awake.sleep(until: deadline) } catch { return }   // cancelled: renewed or released
            await self?.leasesExpired(by: deadline)
        }
    }

    func leasesExpired(by deadline: Duration) async {
        let before = leases.count
        leases = leases.filter { $0.value > deadline }
        guard leases.count < before else { return }
        log.write("update hold expired", ["others": .int(Int64(leases.count))])
        if leases.isEmpty { endUpdateHolds() } else { scheduleLeaseExpiry() }
        await applyHold()
    }

    /// Whole seconds left on the longest lease, rounded up; nil without one.
    func leaseRemainingSeconds() -> Int? {
        guard let last = leases.values.max() else { return nil }
        let left = last - deps.awake.now
        guard left > .zero else { return 0 }
        let (whole, fraction) = left.components
        return Int(whole) + (fraction > 0 ? 1 : 0)
    }

    /// What the hold requests answer: whether a hold stands, the longest lease's rest, and the work still in flight (asked of
    /// the engine itself, after the hold reached it).
    func holdStatus() async -> HoldStatus {
        let engine = orchestrator ?? recoveringEngine
        let running = await engine?.runningTurnsByCompany() ?? [:], drainable = await engine?.drainableWork() ?? 0
        return HoldStatus(held: !leases.isEmpty, leaseRemainingSeconds: leaseRemainingSeconds() ?? 0, runningByCompany: running,
                          drainable: drainable)
    }
}
