import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S combine (final review, should-fix 6): synchronous helper callers (`runBlocking`: the ref resolution, the changes
/// snapshot, `isDirty`) park in `HelperPool.acquireBlocking` on cooperative-pool threads. An async `run` that holds a slot
/// must give it back without a pool thread, or every such caller waits out `maxWait` and is refused `.busy`.
/// Plan P: real threads and wall-clock delays: the process tier (unit siblings: the `HelperPool` tests in `HelperClientTests`).
@Suite(.scratch, .serialized, .processTier) struct HelperPoolStarvationTests {
    @Test func asyncSlotsAreReleasedWhileSyncCallersHoldEveryPoolThread() async throws {
        let home = try HelperClientTests.home()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.offPool = true
        transport.blockingDelay = .milliseconds(150)
        let pool = HelperPool(capacity: 1, maxWait: .seconds(30))
        let client = HelperClientTests.client(transport, home: home, pool: pool)
        // Async callers first: one holds the only slot, the others queue for it.
        let asyncCalls = (0..<3).map { _ in
            Task { () -> HelperError? in
                do throws(HelperError) { try await HelperClientTests.selftest(client).finish(); return nil } catch { return error }
            }
        }
        // Then more synchronous callers than the cooperative pool has threads, each parked in `acquireBlocking`.
        let width = ProcessInfo.processInfo.activeProcessorCount + 4
        let syncCalls = (0..<width).map { _ in
            Task.detached { () -> HelperError? in   // scope-escape: makes no scratch dir; awaited below
                do throws(HelperError) {
                    let reply: HelperReply<SelftestResult> = try client.runBlocking(.selftest, args: SelftestArgs(probes: []),
                                                                                     principals: HelperClientTests.engineSet,
                                                                                     places: HelperTargets(), network: .none)
                    reply.finish()
                    return nil
                } catch {
                    return error
                }
            }
        }
        var errors: [HelperError?] = []
        for call in asyncCalls { errors.append(await call.value) }
        for call in syncCalls { errors.append(await call.value) }
        // A release that needs a pool thread waits for the parked callers, so each of them is refused after `maxWait`: the
        // pool's own clock says it. How long all of it took says only how busy the machine is (41 to 400 s in full runs in
        // which no call was refused), so it is not asked.
        #expect(errors.allSatisfy { $0 == nil }, "a call was refused (a spurious .busy is a starved release): \(errors)")
        #expect(pool.inUse == 0)
    }

    /// Plan S final minors (12): the off-pool threads are capped (`HelperPool.threadLimit`): a call past the cap is refused
    /// `.busy` at once, without a thread; the calls under it are served, and the count goes back to zero.
    @Test func offPoolThreadsAreCapped() async throws {
        let home = try HelperClientTests.home()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.offPool = true
        // The first call stays in the helper until the second was answered.
        let inside = Signal(), letGo = DispatchSemaphore(value: 0)
        transport.onCall = { _ in inside.fire(); letGo.wait(); letGo.signal() }
        defer { letGo.signal() }
        let wait: Duration = .seconds(120)
        let pool = HelperPool(capacity: 1, maxWait: wait, threadLimit: 1)
        let client = HelperClientTests.client(transport, home: home, pool: pool)
        let first = Task { () -> HelperError? in
            do throws(HelperError) { try await HelperClientTests.selftest(client).finish(); return nil } catch { return error }
        }
        await waitFor(inside)
        #expect(pool.offPoolThreads == 1)
        let asked = AwakeTime.now
        var second: HelperError?
        do throws(HelperError) { try await HelperClientTests.selftest(client).finish() } catch { second = error }
        #expect(second == .busy, "\(String(describing: second))")
        #expect(AwakeTime.now - asked < wait, "the call past the cap stood in line")
        letGo.signal()
        #expect(await first.value == nil)
        #expect(pool.offPoolThreads == 0 && pool.inUse == 0)
        var third: HelperError?
        do throws(HelperError) { try await HelperClientTests.selftest(client).finish() } catch { third = error }
        #expect(third == nil, "\(String(describing: third))")
    }

    /// A cancelled async caller waiting off the pool leaves the line: it is refused, and the slot is never given to nobody.
    @Test func cancelledOffPoolWaiterLeavesTheLine() async throws {
        let home = try HelperClientTests.home()
        var transport = InProcessHelperTransport(helperDirectory: home)
        transport.offPool = true
        let pool = HelperPool(capacity: 1, maxWait: .seconds(20))
        let client = HelperClientTests.client(transport, home: home, pool: pool)
        try pool.acquireBlocking()
        let waiting = Task { () -> HelperError? in
            do throws(HelperError) { try await HelperClientTests.selftest(client).finish(); return nil } catch { return error }
        }
        try await Task.sleep(for: .milliseconds(200))
        let cancelledAt = AwakeTime.uptime()
        waiting.cancel()
        let error = await waiting.value
        #expect(AwakeTime.uptime() - cancelledAt < 5, "the cancel did not take the waiter out of line")
        guard case .unavailable = error else { Issue.record("expected unavailable, got \(String(describing: error))"); return }
        pool.release()
        #expect(pool.inUse == 0)
    }
}
