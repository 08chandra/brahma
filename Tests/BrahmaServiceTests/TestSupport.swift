import Foundation
import Testing
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore
@testable import BrahmaSafety

/// Ruling S-c1 (as the BrahmaAppModelTests twin): the engine's tools refuse until the process installed them; tests that run
/// engine git outside a service (creating a company) get one install from the process's PATH with no forbidden roots. A
/// service under test installs its own (`EngineServiceDeps.installEngineTools`), with its data home's roots.
let toolPathsInstalled: Bool = {
    ToolPaths.installProcessWide(forbiddenRoots: [])
    return true
}()

/// A directory for this test case under the process root (`TestScratch.swift`), removed when the case ends. This target
/// links BrahmaCore and the service, never `BrahmaKeychain` (`NoKeychainTests` scans it): every vault here is a `MemoryVault`.
func tempDir() throws -> URL {
    _ = toolPathsInstalled
    return try Scratch.dir()
}

/// Stub `TurnRunning` for engine tests (copied from `BrahmaAppModelTests`): either completes every turn at once or hangs
/// until cancelled.
final class StubRunner: TurnRunning, @unchecked Sendable {
    enum Mode { case succeed, hangUntilCancelled }

    private let mode: Mode
    private let lock = NSLock()
    private var _requestCount = 0

    init(mode: Mode) { self.mode = mode }

    var requestCount: Int { lock.withLock { _requestCount } }

    private var hanging: [(AsyncThrowingStream<StreamEvent, Error>.Continuation, String)] = []

    /// The turns this runner holds open. The engine counts a turn as running a moment before it gets here.
    var hangingCount: Int { lock.withLock { hanging.count } }

    /// Ends every hanging turn as a success, as if it had finished its work; how many there were.
    @discardableResult func finishHanging() -> Int {
        let turns = lock.withLock {
            defer { hanging = [] }
            return hanging
        }
        for (continuation, sid) in turns {
            continuation.yield(.initialized(sessionId: sid, model: "stub"))
            continuation.yield(.result(TurnResult(isError: false, subtype: "success", text: "ok", costUSD: 0,
                                                  apiErrorStatus: nil, sessionId: sid)))
            continuation.finish()
        }
        return turns.count
    }

    /// Nothing of an earlier turn is ever left over here (the protocol's default fails closed).
    func waitForTurnProcesses(agentId: String, records: URL) async throws -> TurnLeftovers { TurnLeftovers() }

    func run(_ request: TurnRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        lock.withLock { _requestCount += 1 }
        let sid = request.agent.sessionId
        let mode = self.mode
        return AsyncThrowingStream { continuation in
            switch mode {
            case .succeed:
                continuation.yield(.initialized(sessionId: sid, model: "stub"))
                continuation.yield(.result(TurnResult(isError: false, subtype: "success", text: "ok", costUSD: 0,
                                                      apiErrorStatus: nil, sessionId: sid)))
                continuation.finish()
            case .hangUntilCancelled:
                // Yields nothing; the stream ends when the consumer is cancelled, or at `finishHanging`.
                lock.withLock { hanging.append((continuation, sid)) }
            }
        }
    }

    func waitForChildren() async {}
}

let passingReport = DoctorReport(cliVersion: "2.1.306", items: [DoctorItem(name: "probe", status: .pass, detail: "ok")], checkedAt: Date())
let failingReport = DoctorReport(cliVersion: "2.1.306", items: [DoctorItem(name: "probe", status: .fail, detail: "no result line")],
                                 checkedAt: Date())

/// A peer reading the tests choose (`wrongUidRefused`): the real one, with the uid replaced.
struct FakePeer: PeerInspecting {
    var uid: uid_t
    func identity(fd: Int32) -> PeerIdentity? {
        SystemPeerInspector().identity(fd: fd).map { PeerIdentity(uid: uid, pid: $0.pid, pidVersion: $0.pidVersion) }
    }
}

/// A counter shared with `@Sendable` closures.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    @discardableResult func next() -> Int { lock.withLock { n += 1; return n } }
}

/// A data home for an in-process service (Plan R Task 15 tests): the home under the scratch's short home root (the socket
/// path stays within 103 bytes), the workspaces beside it, a database seeded by the test, an owner key whose hash an
/// in-memory store holds, and the service with a stub runner and a passing doctor unless the test passes others.
final class ServiceHarness: @unchecked Sendable {
    let paths: BrahmaPaths
    let keys = InMemoryOwnerKeyStore()
    let store: Store
    let build = BuildStamp(version: "0.2.0", build: "dev")
    private(set) var service: EngineService!
    private var running: Task<Int32, Never>?
    /// Holds a value once `run()` returned.
    private let ended = Recorder<Void>()

    init() throws {
        let home = try Scratch.homeDir()
        paths = BrahmaPaths(home: home, workspaces: try tempDir().appending(path: "workspaces", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        store = try Store(path: paths.database.path, migrations: .apply)
        try OwnerKey.create(paths: paths, store: keys)
    }

    var ownerKey: Data { OwnerProofKey.load(paths: paths, store: keys)! }

    /// The deps the tests start from: a stub runner, a passing doctor, fixed tools, this harness's key store.
    func deps(runner: StubRunner = StubRunner(mode: .succeed),
              doctor: @escaping @Sendable (String) async -> DoctorReport = { _ in passingReport }) -> EngineServiceDeps {
        let paths = self.paths
        return EngineServiceDeps(
            makeOrchestrator: { store, tools, hold in
                Orchestrator(store: store, runner: runner, paths: paths, mcpExecutable: tools.mcpExecutable, claudePath: tools.claudePath,
                             vault: MemoryVault(), ownerPresence: .present, initialServiceHold: hold)
            },
            doctor: doctor,
            tools: { .success(EngineTools(claudePath: "/usr/bin/true", mcpExecutable: "/tmp/brahma")) },
            // SVC-6 fix-check: the process's one seed install (`toolPathsInstalled`), not a fresh `git --version`/`xcrun` probe
            // per start: one probe failing under load made every later start in the process fail.
            installEngineTools: { _, _ in
                _ = toolPathsInstalled
                return ToolPaths.engine()
            },
            vault: MemoryVault(), ownerKeyStore: keys,
            ownerShellRefusal: { _ in nil })
    }

    static let fast = EngineServiceConfig(tickInterval: .milliseconds(20), lockRetryFirst: .milliseconds(50),
                                          lockRetryMax: .milliseconds(200), stopTimeout: .seconds(15))

    /// Starts `run()` in a task; `exitCode` awaits it.
    @discardableResult
    func start(_ deps: EngineServiceDeps? = nil, config: EngineServiceConfig = ServiceHarness.fast) -> EngineService {
        let service = EngineService(paths: paths, config: config, deps: deps ?? self.deps(), build: build)
        self.service = service
        let ended = self.ended
        running = Task {
            let code = await service.run()
            ended.append(())
            return code
        }
        return service
    }

    /// `run()`'s exit code. SVC-6 fix-check (H1): never past the test's own cancellation (its time limit): cancelled, the
    /// service is told to shut down and this returns -1 at once, whether or not `run()` has returned (an unstructured
    /// task's `value` ignores cancellation, so awaiting it alone could hang a test far past its limit).
    var exitCode: Int32 {
        get async {
            guard let running else { return -1 }
            let service = self.service
            let answer = OnceAnswer<Int32>()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    answer.wait(continuation)
                    Task { answer.give(await running.value) }
                }
            } onCancel: {
                if let service { Task { await service.shutdown(exitCode: 1) } }
                answer.give(-1)
            }
        }
    }

    struct StateWaitEnded: Error, CustomStringConvertible {
        let state: ServiceState
        var description: String { "the wait ended (the test's time limit, or run() returned) with the service \(state)" }
    }

    /// Waits for a state `predicate` accepts (event-driven: `EngineService.awaitState`). A wait for a state that never comes
    /// ends at the suite's time limit (or when `run()` returns): the service is then shut down (no engine left ticking) and
    /// the wait throws.
    func waitFor(_ predicate: @escaping @Sendable (ServiceState) -> Bool) async throws {
        let state = await service.awaitState(where: predicate)
        guard predicate(state) else {
            await service.shutdown(exitCode: 1)
            throw StateWaitEnded(state: state)
        }
    }

    /// A test that ends without `stop()` (a failed expectation, a throw) leaves no engine running behind it.
    deinit {
        guard let service, ended.values.isEmpty else { return }
        Task { await service.shutdown(exitCode: 0) }
    }

    func client(role: ClientRole = .app, build: BuildStamp? = nil) -> EngineClient {
        EngineClient(paths: paths, role: role, build: build ?? self.build)
    }

    /// `Shutdown(now)` with the owner's proof, then the exit code.
    func stop() async throws -> Int32 {
        let client = client()
        _ = try await client.send(Shutdown(mode: .now), ownerKey: ownerKey)
        await client.close()
        return await exitCode
    }

    /// How many lines of the service's log hold `text`.
    func logged(_ text: String) -> Int {
        do {
            return try String(contentsOf: paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
                .split(separator: "\n").filter { $0.contains(text) }.count
        } catch { return 0 }   // not written yet
    }

    /// Returns once the service has seen every client close.
    func waitForNoConnections() async throws {
        try await eventuallyAsync { await self.service.core.server?.openConnections == 0 }
    }

    /// The entries of `service-starts`, or none.
    var starts: [CrashLoopGuard.Entry] {
        get throws { FileManager.default.fileExists(atPath: paths.serviceStarts.path) ? try CrashLoopGuard.read(paths.serviceStarts) : [] }
    }
}


/// Values appended from `@Sendable` closures.
final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    var values: [T] { lock.withLock { items } }
    func append(_ value: T) { lock.withLock { items.append(value) } }
}

/// A Keychain dialog's lock (SVC-5 review fix 3): while it is held, `DialogKeyStore` reads wait for it, as Keychain reads
/// wait behind an interactive vault dialog.
final class DialogLock: @unchecked Sendable {
    private let condition = NSCondition()
    private var held = false
    private var waiting = 0
    private var waiterArrived: [CheckedContinuation<Void, Never>] = []

    func hold() { condition.withLock { held = true } }
    func letGo() { condition.withLock { held = false; condition.broadcast() } }

    /// Blocks (a plain thread: the service reads the key off its actor) while the dialog is up.
    func pass() {
        let arrived: [CheckedContinuation<Void, Never>] = condition.withLock {
            guard held else { return [] }
            waiting += 1
            defer { waiterArrived = [] }
            return waiterArrived
        }
        arrived.forEach { $0.resume() }
        condition.withLock {
            while held { condition.wait() }
            if waiting > 0 { waiting -= 1 }
        }
    }

    /// Returns once some read waits behind the dialog.
    func waitForWaiter() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now: Bool = condition.withLock {
                if waiting > 0 { return true }
                waiterArrived.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

/// An owner key store that waits behind `DialogLock` on every read.
struct DialogKeyStore: OwnerKeyStore {
    let inner: InMemoryOwnerKeyStore
    let dialog: DialogLock
    func hash(for paths: BrahmaPaths) -> String? {
        dialog.pass()
        return inner.hash(for: paths)
    }
    func setHash(_ hash: String, for paths: BrahmaPaths) throws { try inner.setHash(hash, for: paths) }
    func removeHash(for paths: BrahmaPaths) { inner.removeHash(for: paths) }
}

/// A socket at the service's name that a connection reaches and nothing ever answers: listening, never accepting (the
/// connection waits in the backlog), as a wedged service looks from a client.
final class WedgedListener: @unchecked Sendable {
    private let fd: Int32
    private let paths: BrahmaPaths
    private var lock: ServiceLock?

    /// Holds `service.lock` as a service does (a client then knows a service is there), and listens at its socket.
    init(paths: BrahmaPaths) throws {
        self.paths = paths
        guard case .held(let held) = try ServiceLock.acquire(paths: paths) else {
            struct Busy: Error {}
            throw Busy()
        }
        lock = held
        fd = try LocalSocket.listen(runDir: paths.runDir.path, name: paths.serviceSocket.lastPathComponent)
    }

    func close() {
        _ = Darwin.close(fd)
        _ = Darwin.unlink(paths.serviceSocket.path)
        lock = nil
    }
}

/// An awake clock the test advances by hand; sleepers wake when it passes their deadline (or throw when cancelled). The
/// `BrahmaCoreTests` one, for the service's lease (`UpgradeHoldTests`).
final class ManualAwakeClock: AwakeClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Duration = .seconds(1000)
    private var nextId: UInt64 = 0
    private var sleepers: [UInt64: (deadline: Duration, c: CheckedContinuation<Void, Error>)] = [:]
    private var cancelled: Set<UInt64> = []

    var now: Duration { lock.withLock { current } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func advance(by d: Duration) {
        let ready: [CheckedContinuation<Void, Error>] = lock.withLock {
            current += d
            let due = sleepers.filter { $0.value.deadline <= current }
            due.keys.forEach { sleepers[$0] = nil }
            return due.values.map(\.c)
        }
        ready.forEach { $0.resume() }
    }

    func sleep(until deadline: Duration) async throws {
        let id: UInt64 = lock.withLock { nextId += 1; return nextId }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                enum Now { case wake, cancel, wait }
                let now: Now = lock.withLock {
                    if cancelled.remove(id) != nil { return .cancel }
                    if current >= deadline { return .wake }
                    sleepers[id] = (deadline, c)
                    return .wait
                }
                switch now {
                case .wake: c.resume()
                case .cancel: c.resume(throwing: CancellationError())
                case .wait: break
                }
            }
        } onCancel: {
            let c: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let entry = sleepers.removeValue(forKey: id) else {
                    cancelled.insert(id)
                    return nil
                }
                return entry.c
            }
            c?.resume(throwing: CancellationError())
        }
    }
}

/// A continuation resumed by the first answer only (`ServiceHarness.exitCode`: `run()`'s code or the cancellation's -1); an
/// answer given before the continuation is there is kept for it.
final class OnceAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var early: T?
    private var done = false

    func wait(_ c: CheckedContinuation<T, Never>) {
        let ready: T? = lock.withLock {
            if let early, !done { done = true; return early }
            continuation = c
            return nil
        }
        if let ready { c.resume(returning: ready) }
    }

    func give(_ value: T) {
        let waiting: CheckedContinuation<T, Never>? = lock.withLock {
            guard !done else { return nil }
            guard let c = continuation else {
                if early == nil { early = value }
                return nil
            }
            done = true
            continuation = nil
            return c
        }
        waiting?.resume(returning: value)
    }
}

/// A live service by its lock (this process holds it) whose socket refuses every connection, as one with a full listen backlog
/// does: the entry is bound and nobody listens.
final class RefusingService {
    private let fds: [Int32]

    init(_ paths: BrahmaPaths) throws {
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        let start = try #require(ProcessTable.entry(getpid())?.start)
        try ServiceLockRecord(pid: getpid(), startTime: start).encoded().write(to: paths.serviceLock)
        let held = open(paths.serviceLock.path, O_RDONLY | O_CLOEXEC)
        try #require(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        let listener = try LocalSocket.listen(runDir: paths.runDir.path, name: paths.serviceSocket.lastPathComponent)
        Darwin.close(listener)   // the entry stays; a connect to it is refused
        fds = [held]
    }

    func close() { fds.forEach { _ = Darwin.close($0) } }
}
