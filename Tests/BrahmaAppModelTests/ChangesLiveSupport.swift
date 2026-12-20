import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Final wave B5 (item 14, C6b-3): the live-changes engine of the CHANGES tests with nothing on a wall clock. The loop's cadence
/// runs on `loopClock` and the model's board loop and retries on `modelClock` (both move only when a test says); the loop's
/// readings come from `source`, which a test fills from real git — off the main actor, under no budget (`RefHooks.gitTimeout`
/// lifted) — or with a failure. A yield then carries exactly what the test published, and comes exactly when it ticks.
final class LiveHarness: @unchecked Sendable {
    /// Both cadences of the engine under test (the loop sleeps this long on `loopClock` between readings).
    static let cadence: Duration = .seconds(2)
    /// What `refGit` calls run under in these tests, in place of the pinned 10 s (`SafeGit.timeout`): a loaded machine takes as
    /// long as it takes, and never turns one slow walk into an ended stream.
    static let gitTimeout: Duration = .seconds(600)

    let loopClock = ManualClock()
    let modelClock = ManualClock()
    let source = ScriptedChanges()
    let engine: LiveChanges

    init(store: Store) {
        store.refHooks.setGitTimeout(Self.gitTimeout)
        let source = self.source
        source.useLive { try store.changesRaw(companyId: $0, key: $1, compare: $2, caller: .owner) }
        // The board's reload reads the same scripted readings (no git of its own under a loaded machine).
        store.refHooks.setBoardRaw { try source.read(companyId: $0, key: $1, compare: $2, counted: false) }
        engine = LiveChanges(store: store, interval: Self.cadence, idle: Self.cadence, clock: loopClock,
                             source: { companyId, key, compare, _ in try source.read(companyId: companyId, key: key, compare: compare) })
        // A model a test leaves behind may still read: its git would make the data home's `tmp` again after the test's end.
        ScratchScope.current?.atEnd { await source.close() }
    }

    /// The model's sleeps: on `modelClock`.
    var modelSleep: @Sendable (Duration) async throws -> Void {
        let clock = modelClock
        return { try await clock.sleep(for: $0) }
    }

    /// One reading of the live loop: once it sleeps on `loopClock`, time moves by the cadence and it recomputes.
    func tick() async {
        await loopClock.waitForSleepers(1)
        loopClock.advance(by: Self.cadence)
    }
}

/// A clock that moves only when told to; `sleep` on it waits for `advance` (or the sleeping task's cancellation).
final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol, Hashable {
        typealias Duration = Swift.Duration
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
    }
    private struct Sleeper { let id: UUID, deadline: Instant, continuation: CheckedContinuation<Void, any Error> }
    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var waiting: [Sleeper] = []
    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }
    /// Tasks asleep on this clock now.
    var sleepers: Int { lock.withLock { waiting.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                // Final wave B6 (B5 re-review I-2): a task cancelled before its sleep registers has already run `onCancel` (which
                // found nothing to end), so it is checked here under the lock, as BrahmaCoreTests' ManualClock does.
                let (due, cancelled): (Bool, Bool) = lock.withLock {
                    if Task.isCancelled { return (true, true) }
                    if deadline <= current { return (true, false) }
                    waiting.append(Sleeper(id: id, deadline: deadline, continuation: c))
                    return (false, false)
                }
                if due { cancelled ? c.resume(throwing: CancellationError()) : c.resume() }
            }
        } onCancel: {
            // Only the cancelled task's sleep ends (another task's sleep on the same clock is its own).
            let mine: CheckedContinuation<Void, any Error>? = lock.withLock {
                guard let i = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting.remove(at: i).continuation
            }
            mine?.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due: [CheckedContinuation<Void, any Error>] = lock.withLock {
            current = current.advanced(by: duration)
            let fired = waiting.filter { $0.deadline <= current }.map(\.continuation)
            waiting.removeAll { $0.deadline <= current }
            return fired
        }
        due.forEach { $0.resume() }
    }

    /// Waits (real time, bounded at a minute) until at least `n` tasks sleep on this clock.
    func waitForSleepers(_ n: Int = 1) async {
        for _ in 0..<12000 where sleepers < n { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// The loop's readings, scripted per (key, compare): what a test published last, or the failures it queued; a compare nothing
/// was published for reads as the engine does (`Store.changesRaw`), so a test that forgets to publish still sees real changes.
final class ScriptedChanges: @unchecked Sendable {
    private struct Slot { var raw: RawChanges?; var failures: [any Error] = [] }
    private let lock = NSLock()
    private var slots: [String: Slot] = [:]
    private var live: ((String, String, CompareMode) throws -> RawChanges)?
    private var count = 0
    private var closed = false, reading = 0, ended: CheckedContinuation<Void, Never>?

    /// Readings so far (every call of the source, failures included).
    var reads: Int { lock.withLock { count } }

    func set(_ raw: RawChanges) { lock.withLock { slots[Self.id(raw.key, raw.compare), default: Slot()].raw = raw } }

    /// The next `times` readings of (key, compare) throw `error`; the published reading, if any, follows.
    func fail(key: String, compare: CompareMode, times: Int = 1, _ error: any Error = WorkError.notFound(Store.refUnavailable)) {
        lock.withLock { slots[Self.id(key, compare), default: Slot()].failures += Array(repeating: error, count: times) }
    }

    func useLive(_ body: @escaping (String, String, CompareMode) throws -> RawChanges) { lock.withLock { live = body } }

    /// One reading. The live loop's (`counted`) take queued failures and count in `reads`; the board's see only what was
    /// published (a queued failure is the live loop's to take).
    func read(companyId: String, key: String, compare: CompareMode, counted: Bool = true) throws -> RawChanges {
        let (scripted, fallback): (Result<RawChanges, any Error>?, ((String, String, CompareMode) throws -> RawChanges)?) = lock.withLock {
            if counted { count += 1 }
            let id = Self.id(key, compare)
            guard var slot = slots[id] else { return (nil, live) }
            if counted, !slot.failures.isEmpty {
                let e = slot.failures.removeFirst()
                slots[id] = slot
                return (.failure(e), nil)
            }
            return (slot.raw.map { .success($0) }, live)
        }
        if let scripted { return try scripted.get() }
        guard let fallback, lock.withLock({ if !closed { reading += 1 }; return !closed }) else { throw WorkError.notFound(Store.refUnavailable) }
        defer {
            lock.withLock { () -> CheckedContinuation<Void, Never>? in
                reading -= 1
                guard reading == 0 else { return nil }
                defer { ended = nil }
                return ended
            }?.resume()
        }
        return try fallback(companyId, key, compare)
    }

    /// The test is over: no real reading starts any more, and the ones at work have ended.
    func close() async {
        await withCheckedContinuation { c in
            let over = lock.withLock {
                closed = true
                if reading > 0 { ended = c }
                return reading == 0
            }
            if over { c.resume() }
        }
    }

    private static func id(_ key: String, _ compare: CompareMode) -> String { "\(key)|\(compare)" }
}

/// Final wave B5 (item 14): a world is built with dozens of git processes; built in a test's main-actor body they block every
/// main-actor test of the suite (the full-suite starvation of C6b-3). `make()` builds it off the main actor, in the same task
/// (a nonisolated async function: the test's scratch scope comes along), and hands it back. Final wave B6 (B5 re-review I-1):
/// B5's `make()` inherited the type's main-actor isolation and so still ran on the main thread; `make()`, `ChangesWorld.init`
/// and `RefWorld.init` (with its git helpers) are now `nonisolated`, and `worldIsBuiltOffTheMainThread` pins it.
extension ChangesWorld: @unchecked Sendable {
    nonisolated static func make() async throws -> ChangesWorld {
        builtOnMainThread.set(pthread_main_np() != 0)
        return try ChangesWorld()
    }
    /// Whether the last `make()` ran on the main thread (B6: the test of I-1's fix).
    nonisolated static let builtOnMainThread = MainThreadProbe()
}

/// What thread `ChangesWorld.make()` last ran on.
final class MainThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?
    func set(_ v: Bool) { lock.withLock { value = v } }
    var last: Bool? { lock.withLock { value } }
}

extension ChangesWorld {
    /// The worktree's changes in `compare` now, read through real git off the main actor (under no budget), published as the
    /// loop's next reading of it. Call it before the first `select` of a compare, and after every edit a test wants yielded.
    @discardableResult
    func publish(compare: CompareMode = .main) async throws -> RawChanges {
        let (store, companyId, key) = (w.store, w.company.id, key)
        let raw = try await Task.detached { try store.changesRaw(companyId: companyId, key: key, compare: compare, caller: .owner) }.value  // scope-escape: git off the main actor; makes no scratch dirs (captures under the store's data home)
        live.source.set(raw)
        return raw
    }

    /// The loop's next reading(s) of `compare` fail (the worktree gone, a walk refused, a git call killed at its budget).
    func fail(compare: CompareMode = .main, times: Int = 1) { live.source.fail(key: key, compare: compare, times: times) }

    /// One reading of the live loop (`LiveHarness.tick`).
    func tick() async { await live.tick() }

    /// An edit the loop reads on its next tick: publish, then tick.
    func yield(compare: CompareMode = .main) async throws {
        try await publish(compare: compare)
        await tick()
    }
}
