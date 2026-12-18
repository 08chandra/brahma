import Foundation
import BrahmaFoundation
import BrahmaSafety

/// How long a suspension waits for the service (Plan R Task 16): the connection and its `Welcome`, the `Suspend`
/// acknowledgement (the engine's bounded quit runs first), and the `Resume` acknowledgement.
public struct SuspensionTimeouts: Equatable, Sendable {
    /// The connection and its `Welcome`.
    public var hello: Duration
    public var suspend: Duration
    public var resume: Duration

    public init(hello: Duration = .seconds(2), suspend: Duration = .seconds(20), resume: Duration = .seconds(5)) {
        self.hello = hello
        self.suspend = suspend
        self.resume = resume
    }

    public static let standard = SuspensionTimeouts()
}

public enum EngineSuspensionError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    /// The service did not answer in time (connect, `Suspend` or `Resume`). After a `Suspend` timeout the work never ran.
    case serviceUnresponsive(String)
    /// The service answered and refused (its own words: starting, draining, not the owner's proof, …).
    case refused(String)
    /// A service runs and no owner key could be read to ask it.
    case noOwnerKey
    /// The service stepped aside, then took the engine lock back before this command could (SVC-6 review 8).
    case serviceRetookLock
    /// This process already holds the engine lock through an outer suspension: a nested one cannot take it again (the
    /// SVC-6 fix-check nit: it said to quit the app, which holds nothing here).
    case heldByThisProcess
    /// `requireBuild` was given and the engine service is another build (review B1: a migration never runs under, or ahead
    /// of, a service that would resume onto a schema it does not know).
    case otherBuild(BuildStamp)

    public var description: String {
        switch self {
        case .serviceUnresponsive(let what): "the engine service did not answer: \(what); nothing was changed by this command if it had not started"
        case .refused(let why): "the engine service refused to pause the engine: \(why)"
        case .noOwnerKey: "the engine service is running and pausing it needs the owner key (owner.key): run 'brahma owner init'"
        case .serviceRetookLock: "the engine service restarted before this command could start; try again"
        case .heldByThisProcess: "this process already holds the engine lock for an earlier pause of the engine; finish that first"
        case .otherBuild(let engine): "the engine service is another build of Brahma (\(engine.version), \(engine.build)); nothing was changed"
        }
    }

    public var errorDescription: String? { description }
}

/// What holds the engine lock, as a probe sees it (`EngineSuspension.probe`).
public enum EngineLockProbe: Equatable, Sendable {
    /// Nobody: no engine runs.
    case free
    /// The resident service runs the engine: a suspension moves it out of the way.
    case service
    /// Someone a suspension does not move: `brahma run`, a suspending command, this very process, or a service that did
    /// not answer.
    case held
}

/// Plan R Task 16 (spec §6.4.6): the lock-taking owner commands (restore, `lab clear-taint`, repo trust-import, the hosting
/// probe, the dev scenarios, `workspaces repair-paths`) pause the resident service instead of telling the owner to quit
/// the app. With a service answering: `Suspend` (the engine quits as on Quit, closes its Store and releases `EngineLock`),
/// then the lock is taken here and handed to `body`, released, and `Resume` sent. With no service answering (no socket, or
/// the connection refused) the lock is taken directly, exactly as before. Nothing else in the sources takes the lock
/// (`ServiceSuspendTests.everyHoldingSiteWrapped`).
public enum EngineSuspension {
    /// How many engine locks `withEngineSuspended` holds in this process now, per data home: a nested suspension's busy
    /// lock is then this process's own (`EngineSuspensionError.heldByThisProcess`), not another engine's.
    private final class HeldHere: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        static func key(_ paths: BrahmaPaths) -> String { paths.home.standardizedFileURL.path }
        func add(_ n: Int, _ paths: BrahmaPaths) { lock.withLock { counts[Self.key(paths), default: 0] += n } }
        func any(_ paths: BrahmaPaths) -> Bool { lock.withLock { counts[Self.key(paths), default: 0] > 0 } }
    }
    private static let heldHere = HeldHere()

    /// Runs `body` with the engine lock held, the service (if any) suspended around it. `ownerKey` is asked only when a service
    /// answers (`OwnerProofKey.fromFile`). A busy lock throws `OrchestratorLockError.alreadyRunning`, as `EngineLock.acquire`
    /// does, so every caller keeps its own words for it. A `Suspend` the service does not acknowledge in time is
    /// `serviceUnresponsive` and `body` does not run; a `Resume` it does not acknowledge in time is `serviceUnresponsive` too
    /// (after `body` ran: the service resumes on its own once this process exits, `holderPid`).
    /// A `Resume` that fails after `body` succeeded does not turn the success into an error (SVC-6 review 1): the work is
    /// done and kept, `warn` is told, and the service resumes anyway when this suspend's connection closes (or this process
    /// exits).
    /// `requireBuild` (review B1): with the lock held, before `body`, the service is checked to be that build: the one this
    /// suspension paused (its `Welcome`), or one that started meanwhile and waits for the lock; another build (or a live one
    /// that does not answer) ends the suspension with `otherBuild` (`serviceUnresponsive`) and `body` never runs.
    public static func withEngineSuspended<T>(paths: BrahmaPaths, reason: String, ownerKey: () throws -> Data,
                                              timeouts: SuspensionTimeouts = .standard, warn: (String) -> Void = EngineSuspension.stderrWarning,
                                              requireBuild: BuildStamp? = nil,
                                              _ body: (EngineLock) throws -> T) throws -> T {
        let session = try Session.begin(paths: paths, reason: reason, ownerKey: ownerKey, timeouts: timeouts)
        var lock: EngineLock?
        do { lock = try EngineLock.acquire(paths: paths) } catch {
            session.endAfterFailure()
            throw session.lockError(error, paths: paths, heldHere: heldHere.any(paths))
        }
        if let requireBuild {
            do { try session.requireBuild(requireBuild, paths: paths, timeout: timeouts.hello) } catch {
                lock = nil
                session.endAfterFailure()
                throw error
            }
        }
        heldHere.add(1, paths)
        let result: Result<T, any Error>
        do { result = .success(try body(lock!)) } catch { result = .failure(error) }
        lock = nil   // released before the Resume: the service re-takes it
        heldHere.add(-1, paths)
        switch result {
        case .success(let value):
            do { try session.end() } catch { warn(Self.resumeWarning(error)) }
            return value
        case .failure(let error):
            session.endAfterFailure()
            throw error
        }
    }

    /// The same for async work (ruling 11): the blocking socket I/O runs on a thread of its own, never on a cooperative one.
    public static func withEngineSuspended<T>(paths: BrahmaPaths, reason: String, ownerKey: @escaping @Sendable () throws -> Data,
                                              timeouts: SuspensionTimeouts = .standard,
                                              warn: (String) -> Void = EngineSuspension.stderrWarning,
                                              requireBuild: BuildStamp? = nil,
                                              _ body: (EngineLock) async throws -> T) async throws -> T {
        let session = try await onOwnThread { try Session.begin(paths: paths, reason: reason, ownerKey: ownerKey, timeouts: timeouts) }
        var lock: EngineLock?
        do { lock = try EngineLock.acquire(paths: paths) } catch {
            await onThread { session.endAfterFailure() }
            throw session.lockError(error, paths: paths, heldHere: heldHere.any(paths))
        }
        if let requireBuild {
            let hello = timeouts.hello
            do { try await onOwnThread { try session.requireBuild(requireBuild, paths: paths, timeout: hello) } } catch {
                lock = nil
                await onThread { session.endAfterFailure() }
                throw error
            }
        }
        heldHere.add(1, paths)
        let result: Result<T, any Error>
        do { result = .success(try await body(lock!)) } catch { result = .failure(error) }
        lock = nil
        heldHere.add(-1, paths)
        switch result {
        case .success(let value):
            do { try await onOwnThread { try session.end() } } catch { warn(Self.resumeWarning(error)) }
            return value
        case .failure(let error):
            await onThread { session.endAfterFailure() }
            throw error
        }
    }

    /// What a `Resume` that failed after the work succeeded says (the work is kept).
    static func resumeWarning(_ error: any Error) -> String {
        "the work is done, but the engine service did not confirm it resumed (\(error)); it resumes on its own"
    }

    /// The default `warn`: a line on stderr, flattened for the terminal.
    public static let stderrWarning: @Sendable (String) -> Void = { line in
        FileHandle.standardError.write(Data("brahma: \(TerminalText.sanitize(line))\n".utf8))
    }

    /// Whether an engine holds the data home (`probe` is not `free`). Never suspends anything.
    public static func engineRunning(paths: BrahmaPaths, timeout: Duration = .seconds(2)) -> Bool {
        probe(paths: paths, timeout: timeout) != .free
    }

    /// Who holds the engine lock, without ever suspending anything (ruling 14):
    /// - this process holds it: `held`, with no socket round trip (the service's own doctor never asks itself);
    /// - a service answers `status`: running, recovering or draining is `service`; waiting for the lock or suspended means
    ///   another process holds it (`held`); a service that holds no engine (starting, checking the setup, failed, stopping)
    ///   leaves the answer to the lock itself;
    /// - no service (or no answer in `timeout`): today's take-and-drop of the lock.
    public static func probe(paths: BrahmaPaths, timeout: Duration = .seconds(2)) -> EngineLockProbe {
        probe(paths: paths, timeout: timeout, checkInProcess: true)
    }

    /// `probe`, with the in-process answer left out when `checkInProcess` is false (tests: a probe from inside the service's
    /// process that asks the service as another process would).
    package static func probe(paths: BrahmaPaths, timeout: Duration, checkInProcess: Bool) -> EngineLockProbe {
        if checkInProcess, EngineLock.isHeldInProcess(paths: paths) { return .held }
        let state: ServiceState
        do {
            let client = try SyncEngineClient(paths: paths, role: .suspender, build: nil, timeout: timeout)
            defer { client.close() }
            state = try client.send(StatusRequest(), timeout: timeout).state
        } catch {
            return takeAndDrop(paths)
        }
        switch state {
        case .running, .recovering, .draining: return .service
        case .waitingForLock, .suspended: return .held
        case .starting, .doctoring, .failed, .crashLoop, .stopping, .stopped: return takeAndDrop(paths)
        }
    }

    /// The lock taken and dropped at once (nothing is held after this); a lock that cannot be checked counts as held.
    private static func takeAndDrop(_ paths: BrahmaPaths) -> EngineLockProbe {
        do {
            _ = try EngineLock.acquire(paths: paths)
            return .free
        } catch {
            return .held
        }
    }

    /// `brahma stop`'s nudge (ruling 18): a `Nudge` so a running service notices the stop at once instead of at its next tick.
    /// Bounded by `timeout` (connect and `Welcome`), send-only: nothing is awaited after it. Best effort: whatever fails, the
    /// stop row already holds the engine. Returns whether the nudge went out.
    @discardableResult
    public static func nudge(paths: BrahmaPaths, build: BuildStamp, timeout: Duration = .milliseconds(500)) -> Bool {
        do {
            let client = try SyncEngineClient(paths: paths, role: .cli, build: build, timeout: timeout)
            defer { client.close() }
            try client.sendOnly(Nudge())
            return true
        } catch {
            return false
        }
    }

    /// `body` on a thread of its own, awaited.
    private static func onThread(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                body()
                continuation.resume()
            }
            thread.name = "brahma-engine-suspension"
            thread.start()
        }
    }

    /// One suspension's connection: nil when no service answered (the lock is taken directly).
    final class Session: @unchecked Sendable {
        private let client: SyncEngineClient?
        private let key: Data
        private let timeouts: SuspensionTimeouts

        private init(client: SyncEngineClient?, key: Data, timeouts: SuspensionTimeouts) {
            self.client = client
            self.key = key
            self.timeouts = timeouts
        }

        static func begin(paths: BrahmaPaths, reason: String, ownerKey: () throws -> Data, timeouts: SuspensionTimeouts) throws -> Session {
            // No process holds `service.lock` (on a machine that never ran the service there is no run directory at all):
            // no service runs, and the lock is taken directly.
            guard ServiceLockRecord.lockIsHeld(paths) else { return Session(client: nil, key: Data(), timeouts: timeouts) }
            let client: SyncEngineClient
            do {
                client = try SyncEngineClient(paths: paths, role: .suspender, build: nil, timeout: timeouts.hello)
            } catch EngineClientError.notListening {
                return Session(client: nil, key: Data(), timeouts: timeouts)
            } catch EngineClientError.notAccepting {
                return Session(client: nil, key: Data(), timeouts: timeouts)
            } catch EngineClientError.timedOut {
                throw EngineSuspensionError.serviceUnresponsive("no welcome within \(seconds(timeouts.hello))")
            } catch EngineClientError.closed {
                throw EngineSuspensionError.serviceUnresponsive("it closed the connection")
            } catch {
                throw EngineSuspensionError.refused(String(describing: error))
            }
            let key: Data
            do { key = try ownerKey() } catch {
                client.close()
                throw error
            }
            do {
                _ = try client.send(Suspend(reason: reason, holderPid: getpid()), ownerKey: key, timeout: timeouts.suspend)
            } catch {
                client.close()
                throw Self.mapped(error, what: "the suspend", within: timeouts.suspend)
            }
            return Session(client: client, key: key, timeouts: timeouts)
        }

        /// The build of the service this session paused (its `Welcome`), or nil when none answered.
        var serviceBuild: BuildStamp? { client?.welcome.build }

        /// Review B1: the service is `build`: the one paused here, or (none was) one that started since and waits for the lock.
        func requireBuild(_ build: BuildStamp, paths: BrahmaPaths, timeout: Duration) throws {
            if let paused = serviceBuild {
                if paused.mismatches(build) { throw EngineSuspensionError.otherBuild(paused) }
                return
            }
            guard ServiceLockRecord.live(paths) != nil else { return }
            let late: BuildStamp
            do {
                let probe = try SyncEngineClient(paths: paths, role: .suspender, build: nil, timeout: timeout)
                defer { probe.close() }
                late = probe.welcome.build
            } catch {
                throw EngineSuspensionError.serviceUnresponsive("a service started meanwhile and did not say its build (\(error))")
            }
            if late.mismatches(build) { throw EngineSuspensionError.otherBuild(late) }
        }

        /// `Resume`, acknowledged within `timeouts.resume`; the connection is closed either way.
        func end() throws {
            guard let client else { return }
            defer { client.close() }
            do {
                _ = try client.send(Resume(), ownerKey: key, timeout: timeouts.resume)
            } catch {
                throw Self.mapped(error, what: "the resume", within: timeouts.resume)
            }
        }

        /// The error for an engine lock this suspension could not take: when the service was asked and then holds the lock
        /// itself again (its pid is the lock's recorded holder), `serviceRetookLock` (SVC-6 review 8); otherwise `error`
        /// as it was (another engine, `brahma run`, holds it). A busy lock while this process holds one through an outer
        /// suspension (`heldHere`) is `heldByThisProcess`.
        func lockError(_ error: any Error, paths: BrahmaPaths, heldHere: Bool = false) -> any Error {
            if heldHere, case OrchestratorLockError.alreadyRunning = error { return EngineSuspensionError.heldByThisProcess }
            guard client != nil, case OrchestratorLockError.alreadyRunning = error,
                  let service = ServiceLockRecord.read(paths)?.pid, EngineLock.recordedHolder(paths: paths) == service else { return error }
            return EngineSuspensionError.serviceRetookLock
        }

        /// `Resume` after the work failed (or the lock was busy): the work's own error is what the caller throws, so a
        /// failed resume is not reported over it (the service resumes when this process exits).
        func endAfterFailure() {
            do { try end() } catch { client?.close() }
        }

        private static func mapped(_ error: any Error, what: String, within: Duration) -> EngineSuspensionError {
            switch error {
            case EngineClientError.timedOut: .serviceUnresponsive("\(what) was not acknowledged within \(seconds(within))")
            case let refusal as WireError: .refused(refusal.description)
            default: .serviceUnresponsive("\(what) failed: \(String(describing: error))")
            }
        }

        private static func seconds(_ d: Duration) -> String {
            let ms = d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000
            return ms % 1000 == 0 ? "\(ms / 1000) s" : "\(ms) ms"
        }
    }
}
