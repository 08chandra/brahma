import Foundation

/// The engine's helper slots (Plan S Task S8, spec §6.4.5 step 1, §9.3): at most `capacity` helper calls run at once; the
/// rest wait first in, first out, and a waiter that gets no slot within `maxWait` (awake time) is refused `.busy`. One pool
/// for the engine's life (`Orchestrator.helper`).
public final class HelperPool: @unchecked Sendable {
    public static let capacity = 4
    public static let maxWait: Duration = .seconds(30)

    let capacity: Int
    let maxWait: Duration
    private let lock = NSLock()
    private var running = 0
    private var waiters: [(id: UInt64, resume: CheckedContinuation<Granted, Never>)] = []
    private var nextId: UInt64 = 0

    enum Granted: Sendable { case slot, timedOut, cancelled }

    public init(capacity: Int = HelperPool.capacity, maxWait: Duration = HelperPool.maxWait) {
        self.capacity = max(1, capacity); self.maxWait = maxWait
    }

    /// The calls holding a slot now (tests, the doctor).
    public var inUse: Int { lock.withLock { running } }

    /// Takes a slot, waiting in line for one. Throws `.busy` after `maxWait`, `.unavailable` when the caller is cancelled.
    public func acquire() async throws(HelperError) {
        let id: UInt64? = lock.withLock {
            if running < capacity, waiters.isEmpty { running += 1; return nil }
            nextId += 1
            return nextId
        }
        guard let id else { return }
        let wait = maxWait
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Granted, Never>) in
                // Decided again under the lock as the waiter joins the line: a slot released since the first look is taken
                // now (never a wait for a slot that is already free), and a caller cancelled meanwhile does not join.
                let now: Granted? = lock.withLock {
                    if Task.isCancelled { return .cancelled }
                    if running < capacity, waiters.isEmpty { running += 1; return .slot }
                    waiters.append((id, continuation))
                    return nil
                }
                if let now { continuation.resume(returning: now); return }
                // The timer: past the wait, a waiter still in line leaves it.
                Task.detached { [weak self] in
                    do { try await AwakeTime.sleep(for: wait) } catch { return }
                    self?.leave(id, as: .timedOut)
                }
            }
        } onCancel: {
            self.leave(id, as: .cancelled)
        }
        switch granted {
        case .slot: return
        case .timedOut: throw .busy
        case .cancelled: throw .unavailable("the call was cancelled while it waited for a helper slot")
        }
    }

    /// Gives a slot back: to the first waiter in line, if any.
    public func release() {
        let next: CheckedContinuation<Granted, Never>? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst().resume }
            running = max(0, running - 1)
            return nil
        }
        next?.resume(returning: .slot)
    }

    /// A waiter leaves the line (timed out or cancelled), unless it was served already.
    private func leave(_ id: UInt64, as outcome: Granted) {
        let waiter: CheckedContinuation<Granted, Never>? = lock.withLock {
            guard let i = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: i).resume
        }
        waiter?.resume(returning: outcome)
    }
}
