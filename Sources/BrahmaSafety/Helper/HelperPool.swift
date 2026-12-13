import Foundation

/// The engine's helper slots (Plan S Task S8, spec §6.4.5 step 1, §9.3): at most `capacity` helper calls run at once; the
/// rest wait first in, first out, and a waiter that gets no slot within `maxWait` (awake time) is refused `.busy`. One pool
/// for the engine's life (`Orchestrator.helper`).
public final class HelperPool: @unchecked Sendable {
    public static let capacity = 4
    public static let maxWait: Duration = .seconds(30)

    /// Plan S final minors (12): the most threads `HelperClient` runs off the cooperative pool at once (one per async call over
    /// a transport that `callsOffPool`, waiting for a slot or holding one). Past it a call is refused `.busy` at once, so a
    /// burst of async callers cannot grow the process's threads without bound (each would otherwise wait up to `maxWait`).
    public static let threadLimit = 64

    let capacity: Int
    let maxWait: Duration
    let threadLimit: Int
    private let lock = NSLock()
    private var running = 0
    private var threads = 0
    private var waiters: [(id: UInt64, resume: @Sendable (Granted) -> Void)] = []
    private var nextId: UInt64 = 0
    /// Tests only: runs on the waiting thread right after `acquireBlocking`'s look at the pool, before it waits (S10 fix
    /// round 1, MUST 2: a slot released there must reach this waiter).
    var afterFirstLook: (@Sendable () -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }
    private var hook: (@Sendable () -> Void)?
    /// Tests only: runs in `release` after it took a waiter off the line, before it hands it the slot.
    var afterDequeue: (@Sendable () -> Void)? {
        get { lock.withLock { dequeueHook } }
        set { lock.withLock { dequeueHook = newValue } }
    }
    private var dequeueHook: (@Sendable () -> Void)?

    enum Granted: Sendable { case slot, timedOut, cancelled }

    public init(capacity: Int = HelperPool.capacity, maxWait: Duration = HelperPool.maxWait, threadLimit: Int = HelperPool.threadLimit) {
        self.capacity = max(1, capacity); self.maxWait = maxWait; self.threadLimit = max(1, threadLimit)
    }

    /// An off-pool thread starts (`HelperClient.runOffPool`): false, and nothing counted, when `threadLimit` run already.
    func enterThread() -> Bool {
        lock.withLock {
            guard threads < threadLimit else { return false }
            threads += 1
            return true
        }
    }

    /// An off-pool thread is done.
    func exitThread() { lock.withLock { threads = max(0, threads - 1) } }

    /// The off-pool threads running now (tests).
    var offPoolThreads: Int { lock.withLock { threads } }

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
                    waiters.append((id, { continuation.resume(returning: $0) }))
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

    /// `acquire` for a synchronous caller (Plan S Task S10, `HelperClient.runBlocking`): this thread waits in the same line,
    /// at most `maxWait` (then `.busy`). It never needs the cooperative pool.
    /// `waiter` (Plan S combine, should-fix 6): a handle another thread may `cancel()` to take this caller out of line.
    public func acquireBlocking(_ waiter: Waiter? = nil) throws(HelperError) {
        if waiter?.isCancelled == true { throw .unavailable("the call was cancelled while it waited for a helper slot") }
        // One look, under one lock (S10 fix round 1, MUST 2): a free slot is taken now, otherwise this waiter joins the line
        // in the same critical section, so a `release` from here on hands it the slot (never one released into an empty line
        // while this thread was between two looks).
        let box = PoolGrant()
        let id: UInt64? = lock.withLock {
            if running < capacity, waiters.isEmpty { running += 1; return nil }
            nextId += 1
            let id = nextId
            waiters.append((id, { box.set($0) }))
            return id
        }
        guard let id else { return }
        // A cancel that came before the id was known leaves the line now; one that comes after does it itself.
        if let waiter, waiter.joined(id, pool: self) { leave(id, as: .cancelled) }
        afterFirstLook?()
        if !box.wait(timeout: maxWait), !leave(id, as: .timedOut) {
            // S10 fix round 2: `release` took this waiter off the line just as its time ran out, and is handing it the slot:
            // it takes that slot (never one granted to nobody, which would leak).
            box.waitForGrant()
        }
        switch box.value {
        case .slot: return
        case .timedOut, .none: throw .busy
        case .cancelled: throw .unavailable("the call was cancelled while it waited for a helper slot")
        }
    }

    /// Gives a slot back: to the first waiter in line, if any.
    public func release() {
        let next: (@Sendable (Granted) -> Void)? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst().resume }
            running = max(0, running - 1)
            return nil
        }
        if next != nil { afterDequeue?() }
        next?(.slot)
    }

    /// A waiter leaves the line (timed out or cancelled), unless it was served already; false when it was (its grant, a
    /// slot, is on its way).
    @discardableResult
    fileprivate func leave(_ id: UInt64, as outcome: Granted) -> Bool {
        let waiter: (@Sendable (Granted) -> Void)? = lock.withLock {
            guard let i = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: i).resume
        }
        waiter?(outcome)
        return waiter != nil
    }
}

extension HelperPool {
    /// A blocking waiter's handle (Plan S combine, should-fix 6): `cancel()`, from any thread, takes it out of line (its
    /// `acquireBlocking` throws `.unavailable`) unless it was served already.
    public final class Waiter: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var line: (id: UInt64, pool: HelperPool)?
        public init() {}
        var isCancelled: Bool { lock.withLock { cancelled } }
        /// Records the waiter's place in line; true when it was cancelled before (the caller leaves the line itself).
        func joined(_ id: UInt64, pool: HelperPool) -> Bool {
            lock.withLock { line = (id, pool); return cancelled }
        }
        public func cancel() {
            let place: (id: UInt64, pool: HelperPool)? = lock.withLock { cancelled = true; return line }
            if let place { place.pool.leave(place.id, as: .cancelled) }
        }
    }
}

/// `acquireBlocking`'s grant: set once, by `release` or `leave`.
final class PoolGrant: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var granted: HelperPool.Granted?
    func set(_ g: HelperPool.Granted) {
        let first: Bool = lock.withLock { if granted == nil { granted = g; return true }; return false }
        if first { done.signal() }
    }
    func wait(timeout: Duration) -> Bool { done.wait(timeout: .now() + Spawn.seconds(timeout)) == .success }
    /// Waits for a grant that is on its way (`release` took the waiter off the line).
    func waitForGrant() { done.wait() }
    var value: HelperPool.Granted? { lock.withLock { granted } }
}
