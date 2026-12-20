import Foundation
import Testing
@testable import BrahmaEngineClient
@testable import BrahmaService
import BrahmaCore
@testable import BrahmaSafety

/// The owner check of a request against the Store it acts in (`ServiceCore.handle`), while a suspend and its resume close that
/// Store and open another: the state is of the same kind before and after.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct VerdictTests {
    struct Unreadable: Error {}

    /// The turn leaders' read of one request, held until the test lets it go on.
    final class HeldRead: @unchecked Sendable {
        private let lock = NSLock()
        private var armed = false
        private let release = DispatchSemaphore(value: 0)
        let entered = Signal()
        /// The next read is the one to hold.
        func arm() { lock.withLock { armed = true } }
        func letGo() { release.signal() }
        /// Whether this read was the one, now let go (on the service's plain thread).
        func pass() {
            let mine: Bool = lock.withLock { defer { armed = false }; return armed }
            guard mine else { return }
            entered.fire()
            release.wait()
        }
    }

    /// Suspends and resumes the engine: another Store afterwards.
    static func swapStore(_ h: ServiceHarness, _ core: ServiceCore) async throws {
        let before = await core.store, c = ServiceSuspendTests.suspender(h)
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        await c.close()
        let after = await core.store
        #expect(before != nil && after != nil && before !== after)
    }

    /// The request's turns are read once its Store has been closed and replaced: that read fails, and says nothing about the
    /// engine that runs now. It is served, where it was refused ("can't read which agent turns are running").
    @Test func aCheckOfAClosedStoreIsTakenAgain() async throws {
        let h = try ServiceHarness(), read = HeldRead()
        var deps = h.deps()
        let leaders = deps.turnLeaders
        deps.turnLeaders = { paths, store in
            read.pass()
            return try leaders(paths, store)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let app = h.client(), key = h.ownerKey
        read.arm()
        let asked = Task { try await app.holdForUpgrade(ownerKey: key, holder: "app", timeout: .seconds(60)) }
        await read.entered.wait()
        try await Self.swapStore(h, h.service.core)
        read.letGo()
        #expect(try await asked.value.held)
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// The other way round: the old Store's turns allowed it, and a turn this client runs under is running in the new one.
    @Test func aVerdictOfOneStoreServesNoOther() async throws {
        let h = try ServiceHarness(), read = HeldRead(), first = Recorder<ObjectIdentifier>()
        var deps = h.deps()
        let leaders = deps.turnLeaders
        deps.turnLeaders = { paths, store in
            var found = try leaders(paths, store)
            if let store {
                if first.values.isEmpty { first.append(ObjectIdentifier(store)) }
                if ObjectIdentifier(store) != first.values[0] { found.insert(getpid()) }
            }
            read.pass()
            return found
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let app = h.client(), key = h.ownerKey, core = h.service.core
        let old = await core.store   // kept, so its identity is not another's
        read.arm()
        let asked = Task { try await app.holdForUpgrade(ownerKey: key, holder: "app", timeout: .seconds(60)) }
        await read.entered.wait()
        try await Self.swapStore(h, core)
        read.letGo()
        let refused = await #expect(throws: WireError.self) { _ = try await asked.value }
        #expect("\(String(describing: refused))".contains("turn"), "\(String(describing: refused))")
        #expect(await core.leases.isEmpty); #expect(await h.service.engineHold == nil)
        withExtendedLifetime(old) {}
        await app.close()
        await h.service.shutdown(exitCode: 0)
        #expect(await h.exitCode == 0)
    }

    /// While the Store closes, a failed read of its turns is taken again: served once it reads, else refused as a change of
    /// state. In an engine that is not closing it, it is refused at once, for what it is. Never allowed.
    @Test func aFailedReadWhileTheStoreCloses() async throws {
        let h = try ServiceHarness(), reads = Counter(), failures = Recorder<Int>()
        var deps = h.deps()
        let leaders = deps.turnLeaders
        deps.turnLeaders = { paths, store in
            if reads.next() <= failures.values.last ?? 0 { throw Unreadable() }
            return try leaders(paths, store)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let app = h.client(), core = h.service.core
        /// Asks for a hold whose next `n` reads fail; the refusal and how many reads it took.
        func ask(failing n: Int, closing: Bool) async throws -> (refusal: WireError?, reads: Int) {
            let before = reads.value
            failures.append(before + n)
            await core.setStoreClosing(closing)
            var refusal: WireError?
            do { _ = try await app.holdForUpgrade(ownerKey: h.ownerKey, holder: "app") } catch let error as WireError { refusal = error }
            await core.setStoreClosing(false)
            return (refusal, reads.value - before)
        }
        let open = try await ask(failing: 1, closing: false)
        #expect("\(String(describing: open.refusal))".contains("can't read which agent turns are running") && open.reads == 1)
        let never = try await ask(failing: 100, closing: true)
        #expect(never.refusal == ServiceCore.changingState && never.reads == ServiceCore.verdictAttempts)
        #expect(await core.leases.isEmpty)
        let soon = try await ask(failing: 1, closing: true)
        #expect(soon.refusal == nil && soon.reads == 2)
        await app.close()
        #expect(try await h.stop() == 0)
    }
}

private extension ServiceCore {
    func setStoreClosing(_ closing: Bool) { storeClosing = closing }
}
