import Foundation
import Observation
import BrahmaCore
import BrahmaService
import BrahmaEngineClient

/// The boot's store open (review B2): the window shows at once, `phase` says what the open waits for, and the open itself
/// runs off the main actor (`ClientStore.openForBoot`: the service probe, the LaunchAgent check, the upgrade wait and a
/// migration under the engine's suspension can all take long). When the LaunchAgent names another `brahma` (review B1), or
/// a service of a build whose order cannot be told runs, the open stops and the owner chooses here; nothing is asked of
/// the service, and nothing migrated, before they do.
@MainActor @Observable
public final class StoreBoot {
    public enum Phase: Equatable, Sendable {
        case starting
        /// An older engine service finishes its running work, then restarts on this version.
        case updating
        /// The database is migrated for this version (the engine paused).
        case migrating
        /// The owner's choice (`choose`).
        case choice(BootChoice)
        /// Done: `outcome` is set.
        case finished
    }

    /// The owner's answer to a `BootChoice`.
    public enum Answer: Equatable, Sendable {
        /// Not now: the boot ends with why.
        case decline
        /// Take the offer; with running work, after it finishes (the engine held meanwhile: nothing new starts).
        case accept
        /// Take the offer now, interrupting the running work.
        case acceptInterrupting
    }

    public private(set) var phase: Phase = .starting
    /// The store, or why there is none; nil until the open ends.
    public private(set) var outcome: Result<Store, BootError>?
    /// Fix-check: the window has said "Updating" for `slowAfter` (awake time): it offers Retry, Quit and the engine's state.
    public private(set) var slow = false
    public static let slowAfter: Duration = .seconds(30)
    /// The live engine as last read (`refreshEngine`), for the window's engine line; nil when none answered.
    public private(set) var engine: EngineDrain.Info?
    /// A switch waits for this much running work to finish (nil: no such wait).
    public private(set) var waitingForWork: Int?
    /// That wait as drawn.
    public var waitingForWorkShown: Shown? {
        waitingForWork.map {
            $0 == 1 ? .engine("Waiting for 1 turn or other work to finish before the engine switches to this version of Brahma…")
                : .engine("Waiting for \($0) turns or other work to finish before the engine switches to this version of Brahma…")
        }
    }

    /// Why the last engine action from the window did nothing.
    public enum Problem: Equatable, Sendable {
        /// The running work did not finish in time; the owner chooses again.
        case workUnfinished
        /// The engine did not take the request (the hold, the stop).
        case notTaken

        public var shown: Shown {
            switch self {
            case .workUnfinished: .engine("The running turns or other work did not finish within 10 minutes, so nothing was switched.")
            case .notTaken: .engine("The engine did not take that. Try again, or quit and run brahma engine status in Terminal.")
            }
        }
    }
    public private(set) var problem: Problem?

    /// The open (`ClientStore.openForBoot` with this boot's paths), called off the main actor; `progress` may be called on
    /// any thread, `cancelled` is polled by the open's wait.
    @ObservationIgnored let open: @Sendable (_ progress: @escaping @Sendable (ClientStore.Progress) -> Void,
                                             _ cancelled: @escaping @Sendable () -> Bool) throws -> ClientStore.Outcome
    /// Re-points the LaunchAgent at this app's `brahma` (`ServiceInstaller.install`), off the main actor; with
    /// `waitForWork`, after the running work finishes (`EngineDrain.switchProgram`: its count to `progress`, `cancelled`
    /// polled by the wait). Throws `EngineSwitchError`.
    @ObservationIgnored let repoint: Repoint
    public typealias Repoint = @Sendable (_ waitForWork: Bool, _ progress: @escaping @Sendable (Int) -> Void,
                                          _ cancelled: @escaping @Sendable () -> Bool) throws -> EngineDrain.Outcome
    /// Asks the live service to restart on this version (`RestartForUpgrade`), off the main actor.
    @ObservationIgnored let restartOnThisVersion: @Sendable () -> Void
    /// The live engine's state and running work (`EngineDrain.info`), off the main actor.
    @ObservationIgnored let engineInfo: @Sendable () -> EngineDrain.Info?
    /// Stops the live engine now (`EngineDrain.stopNow`), off the main actor.
    @ObservationIgnored let stopEngine: @Sendable () throws -> Void
    @ObservationIgnored let databasePath: String
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Ends the open or the wait that runs now; each has its own.
    @ObservationIgnored private var cancel = CancelFlag()
    /// The open that runs now: never a second one beside it.
    @ObservationIgnored private var current: Task<Void, Never>?
    @ObservationIgnored private var slowTimer: Task<Void, Never>?
    /// `choose` switches the engine's program, waits for its work, or prepares the choice after a wait that ended.
    @ObservationIgnored private var switching = false
    /// The switch's wait itself runs: its counts are shown.
    @ObservationIgnored private var waitOpen = false
    @ObservationIgnored private var retrying = false
    /// Awake time; tests pass their own.
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void

    public init(databasePath: String,
                open: @escaping @Sendable (_ progress: @escaping @Sendable (ClientStore.Progress) -> Void,
                                           _ cancelled: @escaping @Sendable () -> Bool) throws -> ClientStore.Outcome,
                repoint: @escaping Repoint,
                restartOnThisVersion: @escaping @Sendable () -> Void,
                engineInfo: @escaping @Sendable () -> EngineDrain.Info? = { nil },
                stopEngine: @escaping @Sendable () throws -> Void = {},
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }) {
        self.databasePath = databasePath
        self.open = open
        self.repoint = repoint
        self.restartOnThisVersion = restartOnThisVersion
        self.engineInfo = engineInfo
        self.stopEngine = stopEngine
        self.sleep = sleep
    }

    /// Opens the store (again after a choice or a Retry) until it opens, fails, or waits on the owner. While an open runs, this
    /// waits for that one: two never run at once. Nothing once the boot ended.
    public func run() async {
        if let current { return await current.value }
        guard outcome == nil else { return }
        let task = Task {
            await self.openOnce()
            self.current = nil
        }
        current = task
        await task.value
    }

    private func openOnce() async {
        phase = .starting
        let open = self.open
        let cancel = CancelFlag()
        self.cancel = cancel
        let result: Result<ClientStore.Outcome, any Error> = await Task.detached {
            do {
                return .success(try open({ progress in
                    Task { @MainActor [weak self] in self?.show(progress) }
                }, { cancel.isSet }))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(.opened(let store)):
            finish(.success(store))
        case .success(.needsRepoint(let recorded)):
            await askToRepoint(recorded)
        case .success(.otherBuild(let engine)):
            phase = .choice(.restartOtherBuild(engine))
        case .success(.newerEngine(let engine)):
            finish(.failure(BootError(path: databasePath, message: "\(ClientStoreError.newerEngine(engine))", schemaMismatch: true)))
        case .failure(ClientStoreError.cancelled):
            // Retry: the next open is the caller's.
            return
        case .failure(let error as BootError):
            // The open's own boot errors (a failed integrity check, which offers the restore; a refused workspaces folder).
            finish(.failure(error))
        case .failure(let error as ClientStoreError):
            finish(.failure(BootError(path: databasePath, message: "\(error)", schemaMismatch: true)))
        case .failure(OrchestratorLockError.alreadyRunning):
            // Final review F5: the store needs an update and another engine holds the lock (an older app still open, most
            // often): a sentence that says what to do, never the error's bare name.
            finish(.failure(BootError(path: databasePath, message: EngineHeldText.boot)))
        case .failure(let error as StoreError):
            var mismatch = false
            switch error {
            case .newerSchema, .migrationPending: mismatch = true
            default: break
            }
            finish(.failure(BootError(path: databasePath, message: "\(error)", schemaMismatch: mismatch)))
        case .failure(let error):
            finish(.failure(BootError(path: databasePath, message: "\(error)")))
        }
    }

    /// The repoint choice, with the work running now (`running` when that is already known). An engine just answered
    /// (`needsRepoint` comes of its build), so one that does not say is `.unknown`, never "none".
    private func askToRepoint(_ recorded: URL, running known: RunningWork? = nil) async {
        let info = self.engineInfo
        let running: RunningWork
        if let known { running = known } else { running = await Task.detached { info()?.running ?? .unknown }.value }
        phase = .choice(.repoint(recorded: recorded, running: running))
    }

    /// "Updating", with the way out after `slowAfter` of it.
    private func enterUpdating() {
        guard phase != .updating else { return }
        phase = .updating
        slow = false
        slowTimer?.cancel()
        let sleep = self.sleep
        slowTimer = Task { [weak self] in
            do { try await sleep(Self.slowAfter) } catch { return }
            guard let self, !Task.isCancelled, self.phase == .updating else { return }
            self.slow = true
        }
    }

    /// The owner's answer to `choice`: `.accept` takes the offer (re-point the LaunchAgent at this app's engine, after its
    /// running work finishes; or restart the other build on this version, whose drain lets it finish), then the open runs
    /// again; `.acceptInterrupting` re-points at once, interrupting it; `.decline` ends the boot with why.
    public func choose(_ answer: Answer) async {
        guard case .choice(let choice) = phase else { return }
        guard answer != .decline else {
            finish(.failure(BootError(path: databasePath, message: choice.declined, schemaMismatch: true)))
            return
        }
        enterUpdating()
        problem = nil
        switch choice {
        case .repoint(let recorded, _):
            guard await switchProgram(recorded, wait: answer == .accept) else { return }
        case .restartOtherBuild:
            let restart = restartOnThisVersion
            await Task.detached { restart() }.value
        }
        await run()
    }

    /// The repoint. `.accept` always waits: work may have started since the choice was drawn (none runs: no wait). False
    /// when the program was not switched: the owner is asked again (a wait that ran out, was cancelled by Retry, or could
    /// not hold the engine), or the boot ended (the install failed). `switching` stands until the choice is drawn: the phase
    /// says "Updating" till then, and a Retry in between must not open the store.
    private func switchProgram(_ recorded: URL, wait: Bool) async -> Bool {
        let repoint = self.repoint, cancel = CancelFlag()
        self.cancel = cancel
        switching = true
        waitOpen = true
        defer { switching = false }
        let result: Result<EngineDrain.Outcome, any Error> = await Task.detached { [weak self] in
            do {
                return .success(try repoint(wait, { count in
                    Task { @MainActor in
                        // A count read before the wait ended, arriving after it, is dropped.
                        guard let self, self.waitOpen, self.cancel === cancel else { return }
                        self.waitingForWork = count > 0 ? count : nil
                    }
                }, { cancel.isSet }))
            } catch {
                return .failure(error)
            }
        }.value
        waitOpen = false
        waitingForWork = nil
        var known: RunningWork?
        switch result {
        case .success(.done): return true
        case .success(.cancelled): break
        case .success(.unfinished): problem = .workUnfinished
        case .failure(EngineSwitchError.notHeld(let error)):
            FileHandle.standardError.write(Data("brahma: \(TerminalText.sanitize("\(EngineSwitchError.notHeld(error))"))\n".utf8))
            problem = .notTaken
            // Waiting did not work: what runs is unknown, so interrupting is offered whatever a status says.
            known = .unknown
        case .failure(let error):
            finish(.failure(BootError(path: databasePath, message: "the login service was not re-pointed: \(error)", schemaMismatch: true)))
            return false
        }
        await askToRepoint(recorded, running: known)
        return false
    }

    /// Retry, offered once the wait is slow. Waiting for an older engine: this open ends, the service is asked again to
    /// restart on this version, and a new open (and wait) begins. Waiting for running work before a switch: that wait ends
    /// (the engine goes on working) and the owner chooses again. One Retry at a time; the new open can be slow and retried too.
    public func retry() async {
        guard outcome == nil, slow, phase == .updating, !retrying else { return }
        cancel.set()
        if switching { return }
        guard await askAgain() else { return }
        await run()
    }

    /// The Retry up to its new open (whose own Retry must work again): the open that runs ends, and the service is asked again.
    /// False when that open ended on its own meanwhile (opened, failed, or a choice to make).
    private func askAgain() async -> Bool {
        retrying = true
        defer { retrying = false }
        await current?.value
        guard outcome == nil, !isChoice else { return false }
        let restart = restartOnThisVersion
        await Task.detached { restart() }.value
        return true
    }

    /// Reads the live engine's state for the window.
    public func refreshEngine() async {
        let info = self.engineInfo
        engine = await Task.detached { info() }.value
    }

    /// Stops the live engine now, interrupting its running work (the owner's choice from the slow wait); the open then
    /// finds no service, or a new one, and goes on.
    public func stopEngineNow() async {
        let stop = self.stopEngine
        do {
            try await Task.detached { try stop() }.value
            problem = nil
        } catch {
            problem = .notTaken
        }
        await refreshEngine()
    }

    /// Returns once the open ended (tests, the harness).
    public func finished() async {
        if outcome != nil { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func show(_ progress: ClientStore.Progress) {
        guard outcome == nil, !isChoice else { return }
        switch progress {
        case .waitingForUpgrade: enterUpdating()
        case .migrating: phase = .migrating
        }
    }

    private var isChoice: Bool { if case .choice = phase { true } else { false } }

    /// Ends the boot, once: a later end changes nothing.
    private func finish(_ result: Result<Store, BootError>) {
        guard outcome == nil else { return }
        outcome = result
        phase = .finished
        slowTimer?.cancel()
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

/// Set once, read from any thread (the boot's open polls it).
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// What the boot window asks the owner (review B1, B4).
public enum BootChoice: Equatable, Sendable {
    /// The question as drawn: engine words, a program path and a build stamp, read before any store opens, so no stored
    /// value can be in it (the no-values gate, line-capped). Not `BootText`: that gate is the startup error path's only.
    public var shown: Shown { DisplayGate.noStoredValues().line(question, max: 600) }

    /// The LaunchAgent runs another `brahma` (it exists) of an older build: this version's database update waits for the
    /// owner to point the login service at this app's engine. `running`: the work its engine has in flight now (the owner
    /// waits for it, the default, or interrupts it).
    case repoint(recorded: URL, running: RunningWork)
    /// A service of a build whose order against this one cannot be told runs.
    case restartOtherBuild(BuildStamp)

    /// What the boot window asks.
    var question: String {
        switch self {
        case .repoint(let recorded, let running):
            "The engine's login service runs Brahma from \(recorded.path), an older version. This version updates the database "
                + "once the login service runs this app's engine instead."
                + (running.question.map { " \($0)" } ?? "")
        case .restartOtherBuild(let engine):
            "Another build of Brahma runs the engine (\(engine.version), build \(engine.build)), and Brahma can't tell which is "
                + "newer. Restart it on this version? Its running work finishes first."
        }
    }

    /// Whether taking the offer at once may interrupt work (never for a restart: its drain lets it finish).
    public var mayInterrupt: Bool { if case .repoint(_, let running) = self { running.mayRun } else { false } }

    /// Why the boot ended when the owner declined.
    var declined: String {
        switch self {
        case .repoint(let recorded, _):
            "the login service runs the engine from \(recorded.path), an older Brahma; this version can't open the database "
                + "until its own engine runs. Open Brahma again to choose, or run brahma engine install from this version"
        case .restartOtherBuild(let engine):
            "another build of Brahma runs the engine (\(engine.version), build \(engine.build)); this version can't open the "
                + "database until it restarts on this one"
        }
    }
}
