import Foundation
import Dispatch
import BrahmaCore
import BrahmaEngineClient

/// The service's constants (Global Constraints) and its tunables (tests shorten them).
public struct EngineServiceConfig: Sendable {
    /// The exit code of an upgrade restart (Task 16); launchd restarts on any non-zero exit.
    public static let upgradeExitCode: Int32 = 75
    /// How long an upgrade drain waits for work to finish, awake time (Task 16).
    public static let upgradeDrain: Duration = .seconds(600)

    /// How often the engine ticks.
    public var tickInterval: Duration
    /// The `waitingForLock` retry: `lockRetryFirst`, doubling to `lockRetryMax`, awake time (ruling 13).
    public var lockRetryFirst: Duration
    public var lockRetryMax: Duration
    /// How long a stop waits for the engine's bounded shutdown before it kills the recorded process groups (⌥ Quit, `engine
    /// stop`: 15 s).
    public var stopTimeout: Duration
    /// What `status` reports about the LaunchAgent (the installer, Task 17, knows it; an unmanaged run is `unmanaged`).
    public var installer: InstallerStatus
    /// Whether `run()` handles SIGTERM, SIGINT and SIGHUP itself (`engine serve`); tests call `signalReceived` instead.
    public var installSignalHandlers: Bool
    /// A greeted connection with no request in this long (none in flight, no subscription) is closed, so idle connections
    /// cannot hold every slot (`IPCServer.maxConnections`) and lock the owner out (SVC-5 fix-check).
    public var connectionIdleTimeout: Duration
    /// How long a connection with no checked proof is safe from being closed to make room for another
    /// (`IPCServer.reservedForProved`).
    public var connectionGrace: Duration
    /// How long an upgrade drain waits for running work (`upgradeDrain`; tests shorten it).
    public var drainTimeout: Duration

    public init(tickInterval: Duration = .seconds(1), lockRetryFirst: Duration = .seconds(1), lockRetryMax: Duration = .seconds(30),
                stopTimeout: Duration = .seconds(15), installer: InstallerStatus = .unmanaged, installSignalHandlers: Bool = false,
                connectionIdleTimeout: Duration = .seconds(60), connectionGrace: Duration = .seconds(5),
                drainTimeout: Duration = EngineServiceConfig.upgradeDrain) {
        self.connectionIdleTimeout = connectionIdleTimeout
        self.connectionGrace = connectionGrace
        self.drainTimeout = drainTimeout
        self.tickInterval = tickInterval
        self.lockRetryFirst = lockRetryFirst
        self.lockRetryMax = lockRetryMax
        self.stopTimeout = stopTimeout
        self.installer = installer
        self.installSignalHandlers = installSignalHandlers
    }
}

/// What the service is built from (Plan R Task 15). Tests inject a stub runner, a passing doctor and fixed tools; `engine
/// serve` (Task 17) passes the real ones.
/// A start's doctor report, and whether it is the one the database held when the start read it (`saved`). The database
/// may be another by the time the service opens it (a restore meanwhile; review M5), so the report is compared with
/// the open Store's either way (`saveStartReport`).
public struct StartDoctor: Sendable {
    public var report: DoctorReport
    public var saved: Bool
    public init(report: DoctorReport, saved: Bool) {
        self.report = report
        self.saved = saved
    }
}

public struct EngineServiceDeps: Sendable {
    /// The engine, built once the lock is held and the Store is open, with the service's hold as it stands then
    /// (`Orchestrator(initialServiceHold:)`, Task 16: a Resume while an update hold stands builds a held engine).
    public var makeOrchestrator: @Sendable (Store, EngineTools, _ initialServiceHold: String?) -> Orchestrator
    /// Opens the Store (`migrations: .apply`, the verified pre-migration snapshot first in `<home>/backups`), only ever with
    /// `EngineLock` held (ruling 8).
    public var openStore: @Sendable (BrahmaPaths) throws -> Store
    /// The doctor, for a `claude` path: a full live run.
    public var doctor: @Sendable (String) async -> DoctorReport
    /// The start's doctor, before the lock is taken (final review F3): as the app's engine did (`Doctor.ensure`), the stored
    /// report when it passed, is recent and of the same `claude`, else a full run with the owner's hold on claude updates;
    /// `saved` says the report is already in the database. Unset: `doctor`, not saved (the service saves it once its Store
    /// is open).
    public var startDoctor: @Sendable (_ claudePath: String, BrahmaPaths) async -> StartDoctor
    /// `Recheck`'s doctor while the engine runs: a full run with the open Store's hold on claude updates. Unset: `doctor`.
    public var freshDoctor: @Sendable (_ claudePath: String, Store) async -> DoctorReport
    /// Final review F1: this process's environment made ready before any tool is resolved, at each start and at a Recheck:
    /// the login shell's `PATH` merged in (`LoginPath.prepare`), the account's `USER`, `LOGNAME` and `SHELL` set. Nil (the
    /// default, and tests): the environment is left as it is.
    public var prepareEnvironment: @Sendable (BrahmaPaths) -> LoginPath.Resolved?
    /// The login shell's `PATH` asked again and saved, with nothing of this process changed (`Recheck` of a running engine).
    public var lookAtEnvironment: @Sendable (BrahmaPaths) -> LoginPath.Resolved?
    /// The tools, resolved at each start (`ToolEnvironment.serviceTools`).
    public var tools: @Sendable () -> Result<EngineTools, EngineSetupError>
    /// The engine's own tools (git, curl …; B9), installed process-wide once the Store is open, with the data home and
    /// every company workspace as forbidden roots, as `brahma run` and the app do before an engine starts
    /// (`ToolPaths.installForEngine`, from the service's `PATH`).
    public var installEngineTools: @Sendable (BrahmaPaths, _ workspacePaths: [String]) -> Result<ToolPaths, ToolPathsError>
    /// The owner's secret load (`LoadSecrets`), run off the service's actor: it may sit behind a Keychain dialog.
    public var loadSecrets: @Sendable (Store, _ interactive: Bool) throws -> Void
    public var vault: any SecretVault
    public var ownerKeyStore: any OwnerKeyStore
    public var clock: @Sendable () -> Date
    public var awake: any AwakeClock
    public var peer: any PeerInspecting
    /// Why the service must not run here (an owner-shell refusal: it was started inside an agent turn), or nil.
    public var ownerShellRefusal: @Sendable (BrahmaPaths) -> String?
    /// The owner key, checked before each engine start. A hash that can't be read now keeps the service up with no engine until
    /// it can be (`awaitOwnerKey`); a key that is missing or does not match ends the service, as `engine serve` refuses one.
    package var ownerKeyCheck: @Sendable (BrahmaPaths) -> OwnerKey.Check
    /// The running turns' leaders (D-R11 item 4), from the open Store when there is one and always from the turn records
    /// (ruling 21: the records alone while the Store is closed). Throws when they cannot be read.
    public var turnLeaders: @Sendable (BrahmaPaths, Store?) throws -> Set<Int32>
    /// Ends the process at once with a code: a second signal, after the engine's groups were killed (SVC-5 review fix 5).
    /// Tests record it instead.
    public var exitNow: @Sendable (Int32) -> Void

    package init(makeOrchestrator: @escaping @Sendable (Store, EngineTools, String?) -> Orchestrator,
                openStore: @escaping @Sendable (BrahmaPaths) throws -> Store = {
                    try Store(path: $0.database.path, backupsDir: $0.backupsDir, migrations: .apply)
                },
                doctor: @escaping @Sendable (String) async -> DoctorReport,
                startDoctor: (@Sendable (String, BrahmaPaths) async -> StartDoctor)? = nil,
                freshDoctor: (@Sendable (String, Store) async -> DoctorReport)? = nil,
                prepareEnvironment: @escaping @Sendable (BrahmaPaths) -> LoginPath.Resolved? = { _ in nil },
                lookAtEnvironment: @escaping @Sendable (BrahmaPaths) -> LoginPath.Resolved? = { _ in nil },
                tools: @escaping @Sendable () -> Result<EngineTools, EngineSetupError>,
                installEngineTools: @escaping @Sendable (BrahmaPaths, [String]) -> Result<ToolPaths, ToolPathsError>
                    = { ToolPaths.installForEngine(paths: $0, workspacePaths: $1) },
                loadSecrets: (@Sendable (Store, Bool) throws -> Void)? = nil,
                vault: any SecretVault, ownerKeyStore: any OwnerKeyStore,
                clock: @escaping @Sendable () -> Date = { .now }, awake: any AwakeClock = SystemAwakeClock(),
                peer: any PeerInspecting = SystemPeerInspector(),
                ownerShellRefusal: @escaping @Sendable (BrahmaPaths) -> String? = EngineServiceDeps.ownerShellRefusal,
                ownerKeyCheck: (@Sendable (BrahmaPaths) -> OwnerKey.Check)? = nil,
                turnLeaders: @escaping @Sendable (BrahmaPaths, Store?) throws -> Set<Int32> = EngineServiceDeps.turnLeaders,
                exitNow: @escaping @Sendable (Int32) -> Void = { exit($0) }) {
        self.exitNow = exitNow
        self.makeOrchestrator = makeOrchestrator
        self.openStore = openStore
        self.doctor = doctor
        self.startDoctor = startDoctor ?? { claude, _ in StartDoctor(report: await doctor(claude), saved: false) }
        self.freshDoctor = freshDoctor ?? { claude, _ in await doctor(claude) }
        self.prepareEnvironment = prepareEnvironment
        self.lookAtEnvironment = lookAtEnvironment
        self.tools = tools
        self.installEngineTools = installEngineTools
        self.loadSecrets = loadSecrets ?? { store, _ in _ = try store.ownerLoadSecrets(vault: vault) }
        self.vault = vault
        self.ownerKeyStore = ownerKeyStore
        self.clock = clock
        self.awake = awake
        self.peer = peer
        self.ownerShellRefusal = ownerShellRefusal
        self.ownerKeyCheck = ownerKeyCheck ?? { OwnerKey.check(paths: $0, store: ownerKeyStore) }
        self.turnLeaders = turnLeaders
    }

    /// The owner-shell check every owner command makes (`requireOwnerShell`): no turn variable in this process's environment,
    /// and no running turn's leader among its ancestors. The environment is the one the process started with
    /// (`ServiceEnvironment.atStart`): this runs again at every start, also one a request began, and a turn's variables are
    /// what the process was born with.
    public static func ownerShellRefusal(_ paths: BrahmaPaths) -> String? {
        OwnerShellGuard.refusal(environment: ServiceEnvironment.atStart, ancestors: ProcessAncestry.chain(of: getpid()),
                                runningTurnPids: Store.recordedTurnLeaders(paths: paths))
    }

    /// The open Store's running turns and the turn records' leaders. The records' directory (`<home>/run/turns`) must be a
    /// real directory that lists, or be missing; anything else throws (fail closed).
    public static func turnLeaders(_ paths: BrahmaPaths, _ store: Store?) throws -> Set<Int32> {
        let run = try EngineFiles.openAnchored(paths.runDir)
        switch run.kind(of: "turns") {
        case .missing: break
        case .directory: _ = try run.child("turns").names()
        case .link, .other: throw UnsafeEngineFile(path: paths.runDir.appending(path: "turns").path, problem: "is not a real directory")
        }
        var leaders = Store.recordedTurnLeaders(paths: paths)
        if let store { leaders.formUnion(try store.runningTurnPids()) }
        return leaders
    }
}

/// The engine service (spec §6.4, Plan R Task 15): one process per data home that holds `service.lock`, serves the control
/// socket, and runs the engine (`Orchestrator`) under `EngineLock`. `run()` returns the process's exit code: 0 for an
/// orderly stop, a second `serve`, or a refusal found before anything started (ruling 7: launchd's `KeepAlive
/// {SuccessfulExit false}` then leaves it down).
public final class EngineService: Sendable {
    let core: ServiceCore

    public init(paths: BrahmaPaths, config: EngineServiceConfig, deps: EngineServiceDeps, build: BuildStamp) {
        core = ServiceCore(paths: paths, config: config, deps: deps, build: build)
    }

    public func run() async -> Int32 { await core.runToEnd() }

    public var state: ServiceState { get async { await core.state } }

    /// The first state, from now on, that `predicate` accepts (now, when the current one does). Tests wait on this instead
    /// of polling; their suite's time limit bounds the wait.
    package func awaitState(where predicate: @escaping @Sendable (ServiceState) -> Bool) async -> ServiceState {
        await core.awaitState(where: predicate)
    }

    /// The running engine's service hold (`Orchestrator.serviceHold`), nil with no engine (tests).
    package var engineHold: String? { get async { await core.engineHold() } }

    /// The refusal that ended `run()` before anything started (ruling 7), as it went to stderr; nil otherwise.
    package var refusal: String? { get async { await core.refusal } }

    /// The shutdown path with `exitCode` (tests: the upgrade's 75 is an orderly exit too).
    func shutdown(exitCode: Int32, byOwner: Bool = false) async { await core.shutdown(exitCode: exitCode, byOwner: byOwner) }

    /// SIGTERM, SIGINT or SIGHUP (what `run()`'s signal handlers call): the first takes the shutdown path (exit 0); a second
    /// one kills the engine's recorded process groups and records the turns at once.
    public func signalReceived(_ signal: Int32) async { await core.signalReceived(signal) }
}

actor ServiceCore: ServiceRequestHandling {
    let paths: BrahmaPaths
    let config: EngineServiceConfig
    let deps: EngineServiceDeps
    let build: BuildStamp
    let engineId = UUID().uuidString
    let startedAt: Date

    var machine = ServiceStateMachine()
    var stateWaiters: [(id: UInt64, accepts: @Sendable (ServiceState) -> Bool, done: CheckedContinuation<ServiceState, Never>)] = []
    var nextStateWaiter: UInt64 = 0
    /// `run()` returned: no state comes after it.
    var runEnded = false
    var log = ServiceLog.detached()
    var serviceLock: ServiceLock?
    var server: IPCServer?
    var engineLock: EngineLock?
    var store: Store? {
        // Plan P Task 6 (POL-2): the change feed reads this Store's file through a connection of its own, closed with it (a
        // suspend, a restore, a stop) and reopened for the next.
        didSet { if store !== oldValue { changeFeed.follow(store) } }
    }
    /// A suspend is closing `store` (`quitEngine`): reads of it fail from some moment on, and it is still set.
    var storeClosing = false
    /// Plan P Task 6 (POL-2): pushes the change counters to the connections subscribed to `changes`.
    let changeFeed: ChangeFeed
    var orchestrator: Orchestrator?
    /// The engine in its crash recovery, not running yet: a change of the hold reaches it, and it says itself what it runs.
    var recoveringEngine: Orchestrator?
    var engineTask: Task<Void, Never>?
    var startTask: Task<Void, Never>?
    var lockRetry: Task<Void, Never>?
    /// When the owner key's hash was last read and could not be, while a start waits to read it again.
    var ownerKeyUnreadableAt: Duration?
    var lastDoctor: DoctorReport?
    /// The doctor's checks are numbered as they begin (`beginCheck`), and the number alone says which of two stands: a clock
    /// that was set back says nothing about that. `doctorCheck`: the one `lastDoctor` came from.
    var checksBegun: UInt64 = 0
    var doctorCheck: UInt64 = 0
    /// The report to write next, and whether one is being written: one write at a time, the newest last (`setDoctor`).
    var reportToSave: (report: DoctorReport, store: Store)?
    var savingReport = false
    var tools: EngineTools?
    /// This run's start is in `service-starts` as unclean (`CrashLoopGuard.record`), not yet marked clean.
    var startCounted = false
    var stopping = false
    var signals = 0
    var tickPending = false
    var subscribers: [ObjectIdentifier: (connection: ServiceConnection, streams: Set<EventStream>)] = [:]
    var exitCode: Int32?
    /// A `LoadSecrets` is running (its Keychain reads may wait on the owner's dialog): a second one is answered at once.
    var loadingSecrets = false
    /// The last check of the phone alerts' credentials (`checkAlertCredentials`).
    var alertCheck: AlertCheck?
    var checkingAlerts = false
    var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    var signalSources: [DispatchSourceSignal] = []
    private(set) var refusal: String?
    /// The owner-shell check refused this process (SVC-5 review fix 1): terminal, no `Recheck` starts the engine after it.
    var ownerShellRefused = false
    /// Whether `log` writes to `<home>/logs` (`openLog`).
    var logOpened = false

    // Task 16: suspend, upgrade hold, upgrade drain.
    /// The reasons the service holds the engine for (`ServiceHolds`).
    var holds = ServiceHolds()
    /// How many changes of the hold went to an engine (`applyHold`).
    var holdChanges: UInt64 = 0
    /// The processes that hold a suspend, by pid (ruling 13), and the order they came in.
    var suspenders: [Int32: Suspender] = [:]
    var suspendOrder: [Int32] = []
    /// When each holder's update hold ends (awake time, `deps.awake`), by its token.
    var leases: [String: Duration] = [:]
    var leaseTask: Task<Void, Never>?
    /// A `RestartForUpgrade` answered while suspended (or recovering): its drain starts once the engine runs again.
    var restartDeferred = false
    var drainTask: Task<Void, Never>?
    /// The suspend or resume in progress: the next one waits for it, so they never interleave.
    var transition: Task<Void, Never>?
    /// The watch on the lock holder's exit while `waitingForLock` (it retries at once when that process exits).
    var lockHolderWatch: ProcessExitWatch?
    /// A start that shutdown stopped waiting for (its bound passed) still holds `EngineLock` until its Store open returns;
    /// it then closes that Store and drops the lock itself (SVC-5 fix-check).
    var startAbandoned = false
    /// The start's doctor report while no open Store has taken it yet (`saveStartReport`).
    var unsavedStartReport: DoctorReport?
    /// Where this process's `PATH` is from (`prepareEnvironment`); nil when the service leaves its environment as it is.
    var toolPath: LoginPath.Resolved?
    /// Tests: stands in for `deps.prepareEnvironment` from then on.
    var prepareOverride: (@Sendable (BrahmaPaths) -> LoginPath.Resolved?)?
    /// Tests: stands in for `deps.lookAtEnvironment` from then on.
    var lookOverride: (@Sendable (BrahmaPaths) -> LoginPath.Resolved?)?
    /// A Recheck of the running engine read a `PATH` other than `toolPath`'s (`lookAtEnvironment`).
    var toolPathFound = false
    /// The subscribed connections whose subscription carried no owner proof (`maxUnprovedSubscribers`).
    var unprovedSubscribers: Set<ObjectIdentifier> = []
    /// "request refused" log lines, rate-limited (SVC-5 review fix 4).
    var refusalLog = RefusalLogLimiter()

    init(paths: BrahmaPaths, config: EngineServiceConfig, deps: EngineServiceDeps, build: BuildStamp) {
        _ = ServiceEnvironment.atStart   // read before any socket is open
        self.paths = paths
        self.config = config
        self.deps = deps
        self.build = build
        self.startedAt = deps.clock()
        self.changeFeed = ChangeFeed(clock: deps.awake)
    }

    var state: ServiceState { machine.state }

    func engineHold() async -> String? { await orchestrator?.serviceHold }

    // MARK: run

    /// The order of Task 15 step 3: (0) a data home in a source tree, then a socket path over 103 bytes, refused before
    /// anything is created; (1) `service.lock` (busy: exit 0); the log and the socket; the owner-shell check; (2) the start
    /// recorded, then the crash-loop check; (3)–(8) the engine (`startEngine`). Then it serves until a shutdown.
    func run() async -> Int32 {
        if let why = SourceTreeGuard.refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME") {
            return refuseBeforeStart(why, cause: "the data home is a source tree", record: false)
        }
        let socketPath = paths.serviceSocket.path
        let socketBytes = socketPath.utf8.count
        guard socketBytes <= LocalSocket.maxPathBytes else {
            return refuseBeforeStart(EngineSocket.tooLong(path: socketPath), cause: "the socket path is too long", record: false)
        }
        do { try DataHomeGuard.lockDown(paths: paths) } catch {
            return refuseBeforeStart("the data home is refused: \(error)", cause: "the data home is refused")
        }
        // SVC-5 review fix 1: a process inside an agent turn never takes `service.lock` (it would keep the real service out)
        // and never runs the engine: refused before anything is held, exit 0 (no respawn: it is not launchd's).
        if let why = deps.ownerShellRefusal(paths) {
            ownerShellRefused = true
            return refuseBeforeStart(why, cause: "started inside an agent turn", record: false)
        }
        let acquired: ServiceLock.Acquired
        do { acquired = try ServiceLock.acquire(paths: paths) } catch {
            return refuseBeforeStart("the engine service lock is refused: \(error)", cause: "the service lock is refused")
        }
        let lock: ServiceLock
        switch acquired {
        case .held(let held): lock = held
        case .busy(let pid):
            say("the engine service is already running for \(paths.home.path) (pid \(pid))")
            return 0
        case .contended:
            // SVC-6 review 3: not a live service: a non-zero exit, so launchd starts this one again shortly.
            say("the engine service lock for \(paths.home.path) is held, but not by a running service; exiting to be restarted")
            return Self.lockContendedExitCode
        }
        serviceLock = lock
        openLog()
        log.write("service started", ["pid": .int(Int64(getpid()))])
        clearOwnerStop()
        // Final review F4: this run holds the service lock, so an earlier run's refusal no longer stands.
        do { try ServiceRefusal.clear(paths) } catch { log.write("refusal record left", ["error": .error(error)]) }
        let listener: Int32
        do throws(LocalSocketError) {
            let socketURL = paths.serviceSocket
            listener = try LocalSocket.listen(runDir: socketURL.deletingLastPathComponent().path, name: socketURL.lastPathComponent)
        } catch {
            // SVC-5 review fix 2: refused, not a crash: exit 0 with the reason (a non-zero exit would be respawned forever by
            // launchd on the same refusal). `service.lock` is released first.
            log.write("socket refused")
            serviceLock = nil
            return refuseBeforeStart("the engine socket could not be opened: \(error)", cause: "the socket could not be opened")
        }
        let server = IPCServer(listener: listener, handler: self, idleTimeout: config.connectionIdleTimeout, grace: config.connectionGrace)
        self.server = server
        server.start()
        if config.installSignalHandlers { installSignalHandlers() }
        countStart()
        switch CrashLoopGuard.loopCheck(at: paths.serviceStarts, now: deps.clock()) {
        case .looping:
            move(.crashLoop)
        case .unreadable(let error):
            // SVC-5 review fix 7: a starts file that cannot be read is no proof of health: fail closed into `crashLoop`, whose
            // owner-proved `Recheck` resets the file.
            log.write("start record unreadable", ["error": .error(error)])
            move(.crashLoop)
        case .notLooping:
            beginStart()
        }
        return await waitForExit()
    }

    /// A refusal before anything started (ruling 7): to stderr, and to the log when `<home>/logs` is already there. Exit 0:
    /// no crash, no respawn. Final review F4: the log line says which refusal (`cause`, the engine's fixed words; the
    /// sentence itself may quote a path and stays out of the log), and with `record` the sentence is left in
    /// `ServiceRefusal` for the app that started this service (never from inside a turn, never into a data home that was
    /// refused as a source tree, and never creating anything: a run directory that is not there gets no record).
    func refuseBeforeStart(_ why: String, cause: StaticString, record: Bool = true) -> Int32 {
        refusal = why
        say(why)
        if !logOpened, let logs = existingLogsDirectory(), logs { openLog() }
        if logOpened { log.write("refused before start", ["cause": .cause(cause)]) }
        if record { ServiceRefusal.record(why, paths: paths) }
        return 0
    }

    func existingLogsDirectory() -> Bool? {
        do { return try EngineFiles.openAnchored(paths.home).kind(of: paths.logsDir.lastPathComponent) == .directory } catch { return nil }
    }

    func openLog() {
        logOpened = true
        let clock = deps.clock
        do { log = try ServiceLog(paths: paths, clock: clock) } catch {
            say("the engine log could not be opened: \(error)")
            log = ServiceLog.detached(clock: clock)
        }
        log.setListener { [weak self] line in
            guard let self else { return }
            Task { await self.publish(.log(line)) }
        }
    }

    /// One line to stderr: `engine serve`'s owner reads it in a terminal; launchd keeps it in the system log.
    nonisolated func say(_ line: String) {
        FileHandle.standardError.write(Data(("brahma engine: " + line + "\n").utf8))
    }

    func waitForExit() async -> Int32 {
        if let exitCode { return exitCode }
        return await withCheckedContinuation { exitWaiters.append($0) }
    }

    // MARK: Engine start (steps 3–8)

    func beginStart() {
        guard startTask == nil, !stopping, !ownerShellRefused else { return }
        // Belt and braces (SVC-5 review fix 1): the owner-shell check again at every start; a refusal is terminal.
        if let why = deps.ownerShellRefusal(paths) {
            ownerShellRefused = true
            enterFailed(why)
            return
        }
        startTask = Task { await self.startEngine(); self.startFinished() }
    }

    func startFinished() {
        startTask = nil
        // A start shutdown gave up on, ended anywhere (the doctor, the lock, the Store): whatever lock it took is dropped.
        if startAbandoned { dropAbandonedLock() }
    }

    /// Final review F1: the engine's `PATH`, before any tool is resolved and before the engine runs (off the actor: the
    /// login shell may take its whole bound). Which one is in use is logged at every start.
    func prepareEnvironment() async {
        let prepare = prepareOverride ?? deps.prepareEnvironment, paths = self.paths
        toolPathFound = false
        guard let resolved = await Self.onThread({ prepare(paths) }) else { return }
        toolPath = resolved
        switch resolved.source {
        case .loginShell: log.write("engine PATH from the login shell")
        case .saved: log.write("engine PATH from the saved copy: the login shell gave none")
        case .unavailable: log.write("engine PATH is launchd's only: the login shell gave none and none is saved; tools may be missing")
        case .notAsked: log.write("engine PATH as started: no login shell is asked")
        }
    }

    /// `Recheck` of a running engine (review L1): the shell is asked again and a good answer saved, and nothing of this
    /// process is changed: the engine's environments are captured and its tools resolved, and its threads read the
    /// environment. A `PATH` that is not the one the engine runs with is said (`LoginPath.foundLine`): a restart takes it.
    func lookAtEnvironment() async {
        let look = lookOverride ?? deps.lookAtEnvironment, paths = self.paths
        guard let running = toolPath, let now = await Self.onThread({ look(paths) }) else { return }
        guard now.source == .loginShell || now.source == .saved else {
            log.write("login shell gave no PATH at this check; the engine keeps the one it runs with")
            return
        }
        if now.path == running.path {
            toolPathFound = false
            toolPath = now
        } else {
            toolPathFound = true
            log.write("login shell's PATH differs from the running engine's; a restart takes it")
        }
    }

    func startEngine() async {
        guard await awaitOwnerKey() else { return }
        move(.doctoring)
        await prepareEnvironment()
        guard !stopping else { return }
        let tools: EngineTools
        switch deps.tools() {
        case .failure(let problem):
            enterFailed(problem.message)
            return
        case .success(let resolved):
            tools = resolved
        }
        self.tools = tools
        let check = beginCheck()
        let checked = await deps.startDoctor(tools.claudePath, paths)
        guard !stopping else { return }
        let report = checked.report
        doctorCheck = check   // no other check begins while one starts (`recheck`)
        lastDoctor = report
        // Final review F3: the report belongs in the database (the engine reads its last probe for the agents a turn may
        // list, the plan it runs on and the `claude` it was made with); kept until a Store is open to take it.
        // Review M5: also one read from the database before the lock was held; a restore may have replaced it since.
        unsavedStartReport = report
        if let bad = report.items.first(where: { $0.status == .fail }) {
            enterFailed("Claude Code check failed: \(bad.detail). Run brahma doctor in Terminal for details.")
            return
        }
        guard await takeEngineLock() else { return }
        await openEngine(tools: tools)
    }

    /// Steps 6–8, once `EngineLock` is held: the Store (migrations under the lock), the guards, the engine's tools, crash
    /// recovery, then `running`. Also what a `Resume` runs after it re-took the lock (Task 16).
    func openEngine(tools: EngineTools) async {
        guard !stopping else {
            dropAbandonedLock()
            return
        }
        move(.recovering)
        let store: Store
        let openStore = deps.openStore, paths = self.paths
        // Off the actor (SVC-5 review fix 3): migrations can take a while; `status` keeps answering.
        let opened: Result<Store, any Error> = await Self.onThread { Result { try openStore(paths) } }
        // A stop while the Store opened (SVC-5 fix-check): the engine is never built; the Store is closed and the lock,
        // held through the open so nothing else migrated beside it, is dropped.
        guard !stopping else {
            if case .success(let late) = opened {
                do { try late.close() } catch { log.write("store close failed", ["error": .error(error)]) }
            }
            dropAbandonedLock()
            return
        }
        do { store = try opened.get() } catch {
            engineLock = nil
            log.write("store refused", ["error": .error(error)])
            enterFailed(storeRefusal(error))
            return
        }
        self.store = store
        log.setGate(ServiceLog.storeGate(store))
        saveStartReport(to: store)
        // The data home outside every workspace, and the engine's tools installed with every workspace forbidden (B9), as
        // `brahma run` does once its Store is open; the claude resolved at the doctor step must lie outside them too.
        let workspaces: [String]
        do {
            workspaces = try store.companies().map(\.workspacePath)
            try DataHomeGuard.validate(paths: paths, workspacePaths: workspaces)
            try SourceTreeGuard.validate(paths: paths, workspacePaths: workspaces)
        } catch {
            log.write("data home refused", ["error": .error(error)])
            enterFailed(ErrorText.shown(error))
            return
        }
        if case .failure(let problem) = deps.installEngineTools(paths, workspaces) {
            log.write("engine tools refused", ["error": .error(problem)])
            enterFailed("\(problem) Run brahma doctor in Terminal for details.")
            return
        }
        let claude = URL(fileURLWithPath: tools.claudePath)
        let forbidden = [paths.home, paths.workspaces] + workspaces.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard ToolPaths.lookup(claude.lastPathComponent, path: claude.deletingLastPathComponent().path, forbiddenRoots: forbidden) != nil else {
            log.write("claude refused inside a workspace")
            enterFailed("Claude Code at \(tools.claudePath) lies inside the data home or a company workspace; the engine does not run it.")
            return
        }
        let orchestrator = deps.makeOrchestrator(store, tools, holds.text)
        recoveringEngine = orchestrator
        defer { recoveringEngine = nil }
        do { try await orchestrator.start() } catch {
            log.write("crash recovery failed", ["error": .error(error)])
            // SVC-7: the engine never runs, but what its host and `start` began does (the model gateway's listener and its
            // proxies, the tasks `start` spawned): its bounded shutdown ends them before the Store closes. Without it each
            // failed start (and each `Recheck` retry) left a gateway serving in this process.
            await abandon(orchestrator)
            closeEngine()
            enterFailed("Crash recovery failed: \(ErrorText.shown(error))")
            return
        }
        // The hold as it stands now is in force before the first tick, whatever changed it during the recovery.
        var applied: String?
        repeat {
            applied = holds.text
            await applyHold()
        } while applied != holds.text
        // A stop during crash recovery: no engine task; the engine built is shut down (as above), the Store this start opened
        // is closed here, the lock dropped.
        guard !stopping else {
            await abandon(orchestrator)
            if self.store === store {
                self.store = nil
                log.setGate(nil)
            }
            do { try store.close() } catch { log.write("store close failed", ["error": .error(error)]) }
            dropAbandonedLock()
            return
        }
        self.orchestrator = orchestrator
        let interval = config.tickInterval
        engineTask = Task.detached { await orchestrator.runForever(interval: interval) }
        countStart()
        move(.running)
        if restartDeferred {
            restartDeferred = false
            beginDrain()
        }
    }

    /// The start's doctor report, saved once (final review F3). One that cannot be saved is logged and tried again at the
    /// next open (a Resume, a Recheck's start).
    func saveStartReport(to store: Store) {
        guard let report = unsavedStartReport else { return }
        do {
            // Written only when the database holds none, or an older one (review M5: a reused report after a restore;
            // review P2: never over a newer one that `brahma doctor` or a run saved while this start waited for its lock).
            let stored = try store.latestProbe()
            var write = true
            // One whose time lies in the future (the clock was corrected since) counts as older: otherwise no start's report
            // would take its place until the clock had passed it.
            if let stored, stored.checkedAt <= Date(), !stored.isOlder(than: report) { write = false }
            if write { try store.saveProbe(report) }
            unsavedStartReport = nil
        } catch {
            log.write("doctor report not saved", ["error": .error(error)])
        }
    }

    /// An engine built but never run: its bounded shutdown (`Orchestrator.shutdown`), bounded below the service's stop bound
    /// so a stop waiting on this start still sees it end.
    func abandon(_ orchestrator: Orchestrator) async {
        let bound = min(EngineShutdown.bound, config.stopTimeout / 2)
        let left = await orchestrator.shutdown(bound: bound)
        if !left.isEmpty { log.write("abandoned engine did not stop in time", ["left": .int(Int64(left.count))]) }
    }

    /// A start that found the service stopping after an await: the lock it took is dropped (whether or not shutdown already
    /// gave up waiting for it).
    func dropAbandonedLock() {
        engineLock = nil
        startAbandoned = false
    }

    /// Step 5: `EngineLock`, before the Store opens (ruling 8). Held elsewhere: `waitingForLock`, retried on the awake-time
    /// backoff (or at once on `Recheck`); never a crash, never `crashLoop` (ruling 13). False when the start ends here.
    func takeEngineLock() async -> Bool {
        var delay = config.lockRetryFirst
        while !stopping {
            do {
                engineLock = try EngineLock.acquire(paths: paths, engine: true)
                lockHolderWatch?.cancel()
                lockHolderWatch = nil
                return true
            } catch OrchestratorLockError.alreadyRunning {
                let holder = EngineLock.recordedHolder(paths: paths)
                if ServiceStateMachine.Kind(machine.state) != .waitingForLock {
                    log.write("engine lock held elsewhere", ["holder": .int(Int64(holder ?? 0))])
                }
                move(.waitingForLock(pid: holder))
                uncountStart()
                if restartIfDeferred() { return false }
                await waitForLockRetry(delay)
                delay = min(delay * 2, config.lockRetryMax)
            } catch {
                enterFailed("Can't take the engine lock in \(paths.home.path): \(error)")
                return false
            }
        }
        return false
    }

    /// What `failed` says while the owner key's stored hash can't be read.
    static func ownerKeyUnreadable(_ why: String) -> String {
        "the engine \(OwnerKey.unreadableText(why)) The engine tries again by itself."
    }

    /// The least time between two reads of the owner key while its hash can't be read.
    static let ownerKeyReadGap: Duration = .seconds(2)

    /// A client asked something while the owner key's hash can't be read: perhaps the app, which has just stored it in a form
    /// this build reads. The hash is read again now (never a question, and no oftener than `ownerKeyReadGap`), not only when
    /// the backoff ends: until it reads, no proof verifies, so no client can ask for it with a `Recheck`.
    func ownerKeyWanted() {
        guard let last = ownerKeyUnreadableAt, deps.awake.now - last >= Self.ownerKeyReadGap else { return }
        ownerKeyUnreadableAt = nil
        lockRetry?.cancel()
    }

    /// Before anything else of a start: the owner key verifies. While its hash can't be read (a record an earlier build wrote,
    /// a locked Keychain) the state is `failed` with what to do, and the read is tried again on the lock retry's backoff, or
    /// at once on a `Recheck`. Missing or not matching: the service ends (exit 0: launchd does not start it again). False
    /// when the start ends here.
    func awaitOwnerKey() async -> Bool {
        var delay = config.lockRetryFirst
        while !stopping {
            let check = deps.ownerKeyCheck, paths = self.paths
            switch await Self.onThread({ check(paths) }) {
            case .valid:
                return !stopping
            case .invalid:
                log.write("owner key refused")
                say("owner key missing or invalid; run 'brahma owner init' in Terminal or open the app")
                Task { await self.shutdown(exitCode: 0) }
                return false
            case .unreadable(let why):
                guard !stopping else { return false }
                if ServiceStateMachine.Kind(machine.state) != .failed { log.write("owner key unreadable") }
                // Said once: a client that keeps asking has it read again, and nothing has changed for anyone.
                if machine.state != .failed(Self.ownerKeyUnreadable(why)) { enterFailed(Self.ownerKeyUnreadable(why)) }
                ownerKeyUnreadableAt = deps.awake.now
                await waitForRetry(delay)
                ownerKeyUnreadableAt = nil
                delay = min(delay * 2, config.lockRetryMax)
            }
        }
        return false
    }

    /// Waits `delay` of awake time, or until `lockRetry` is cancelled (a `Recheck`, a stop, the lock holder's exit).
    func waitForRetry(_ delay: Duration) async {
        let awake = deps.awake
        let retry = Task {
            let deadline = awake.now + delay
            do { try await awake.sleep(until: deadline) } catch { return }
        }
        lockRetry = retry
        await retry.value
        lockRetry = nil
    }

    func waitForLockRetry(_ delay: Duration) async {
        // Task 16: the holder's exit (the pid in the lock file) retries at once, without waiting out the backoff.
        if lockHolderWatch == nil, let holder = EngineLock.recordedHolder(paths: paths), holder != getpid() {
            lockHolderWatch = ProcessExitWatch(pid: holder, start: ProcessTable.entry(holder)?.start) { [weak self] in
                guard let self else { return }
                Task { await self.lockHolderExited() }
            }
        }
        await waitForRetry(delay)
    }

    func lockHolderExited() {
        lockHolderWatch = nil
        lockRetry?.cancel()
    }

    /// The text `failed` carries for a Store that did not open: the schema errors in the owner's words.
    func storeRefusal(_ error: any Error) -> String {
        switch error {
        case StoreError.newerSchema: "database is newer than this engine (build \(build.build))"
        case StoreError.migrationPending(let count): "database needs migration (\(count) pending); it is applied when the service starts on this version (brahma engine restart)"
        default: "the database did not open: \(ErrorText.shown(error))"
        }
    }

    /// `failed(why)`: no engine, the lock released, IPC up and serving `status`; a `Recheck` starts over from the doctor.
    /// Not a crash: this run's start is marked clean (ruling 7).
    func enterFailed(_ why: String) {
        closeEngine()
        guard !stopping else { return }
        move(.failed(why))
        uncountStart()
        restartIfDeferred()
    }

    func closeEngine() {
        orchestrator = nil
        log.setGate(nil)
        store = nil
        engineLock = nil
    }

    // MARK: Crash-loop record

    func countStart() {
        guard !startCounted else { return }
        do {
            try CrashLoopGuard.record(start: deps.clock(), at: paths.serviceStarts)
            startCounted = true
        } catch {
            log.write("start record failed", ["error": .error(error)])
        }
    }

    func uncountStart() {
        do {
            try CrashLoopGuard.markClean(at: paths.serviceStarts)
            startCounted = false
        } catch {
            log.write("start record failed", ["error": .error(error)])
        }
    }

    // MARK: State

    func move(_ next: ServiceState) {
        guard machine.state != next else { return }
        let from = machine.state
        guard machine.move(to: next) else {
            log.write("state move refused", ["from": .state(from), "to": .state(next)])
            return
        }
        log.write("state", ["to": .state(next)])
        publish(.state(next))
        let (ready, waiting) = (stateWaiters.filter { $0.accepts(next) }, stateWaiters.filter { !$0.accepts(next) })
        stateWaiters = waiting
        for waiter in ready { waiter.done.resume(returning: next) }
    }

    /// `run()`, then every state waiter is answered (no state comes after the end).
    func runToEnd() async -> Int32 {
        let code = await run()
        runEnded = true
        let waiters = stateWaiters
        stateWaiters = []
        waiters.forEach { $0.done.resume(returning: machine.state) }
        return code
    }

    /// The first state `predicate` accepts. Cancelling the caller, or the end of `run()`, ends the wait with the state then
    /// (which `predicate` may not accept), so a test waiting for a state that never comes fails instead of hanging.
    func awaitState(where predicate: @escaping @Sendable (ServiceState) -> Bool) async -> ServiceState {
        if predicate(machine.state) || runEnded { return machine.state }
        nextStateWaiter += 1
        let id = nextStateWaiter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: machine.state)
                } else {
                    stateWaiters.append((id, predicate, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelStateWaiter(id) }
        }
    }

    private func cancelStateWaiter(_ id: UInt64) {
        guard let index = stateWaiters.firstIndex(where: { $0.id == id }) else { return }
        stateWaiters.remove(at: index).done.resume(returning: machine.state)
    }

    func publish(_ event: ServiceEvent) {
        let stream: EventStream
        switch event {
        case .state: stream = .state
        case .log: stream = .log
        case .changed: stream = .changes   // the change feed sends these itself, coalesced per connection
        }
        let body: JSONValue
        do { body = try Envelope.bodyOf(event) } catch { return }
        let envelope = Envelope(id: 0, kind: .event, type: ServiceEvent.type, body: body)
        for (_, subscriber) in subscribers where subscriber.streams.contains(stream) { subscriber.connection.send(envelope) }
    }

    // MARK: Stop

    /// The shutdown path (`Shutdown(now)`, SIGTERM): today's Quit. The engine's task is cancelled (its bounded shutdown:
    /// turns interrupted and recorded), awaited up to `stopTimeout`, then the recorded process groups are killed; the Store
    /// and the lock are released, the start marked clean, the socket closed and its name removed, `service.lock` released.
    func shutdown(exitCode code: Int32, byOwner: Bool = false) async {
        guard !stopping else { return }
        stopping = true
        // Review B3: the owner's stop is recorded before anything else, so the app does not start this service again.
        if byOwner { markOwnerStop() }
        move(.stopping)
        log.write("stopping", ["exit": .int(Int64(code))])
        lockRetry?.cancel()
        lockHolderWatch?.cancel()
        lockHolderWatch = nil
        for (_, suspender) in suspenders { suspender.watch?.cancel() }
        suspenders = [:]
        suspendOrder = []
        leaseTask?.cancel()
        leaseTask = nil
        if let start = startTask {
            start.cancel()
            // Bounded (SVC-5 review fix 5): a start stuck in its doctor or its Store never holds the stop up.
            if !(await Self.waitBounded(start, timeout: config.stopTimeout, awake: deps.awake)) {
                log.write("start did not stop in time")
                startAbandoned = true
            }
        }
        var engineStopped = true
        if let task = engineTask {
            task.cancel()
            let returned = await Self.waitBounded(task, timeout: config.stopTimeout, awake: deps.awake)
            if !returned, let store {
                let killed = EngineShutdown.killEngineProcesses(store: store, paths: paths)
                log.write("stop bound passed", ["groups": .int(Int64(killed.groups.terminated.count))])
            }
            engineStopped = returned
        }
        engineTask = nil
        if !engineStopped {
            // SVC-6 review 5: an engine task still running keeps `EngineLock` to the end of the process, so nothing else
            // opens the data home beside it.
            orchestrator = nil
            log.setGate(nil)
            store = nil
            log.write("engine lock kept: the engine did not stop")
        } else if startAbandoned {
            // The start still in its Store open holds the lock (it drops it when the open returns); no engine was built.
            orchestrator = nil
            log.setGate(nil)
            store = nil
        } else {
            closeEngine()
        }
        uncountStart()
        changeFeed.stop()
        move(.stopped)
        let server = self.server
        self.server = nil
        if let server {
            await EngineShutdown.onThread { server.stop() }
            removeSocketName()
        }
        log.write("stopped")
        signalSources.forEach { $0.cancel() }
        signalSources = []
        serviceLock = nil
        exitCode = code
        let waiters = exitWaiters
        exitWaiters = []
        waiters.forEach { $0.resume(returning: code) }
    }

    /// Review B3: `OwnerStopMarker` written (the owner stopped this service).
    func markOwnerStop() {
        do { _ = try EngineFiles.createNoFollow(Data(), under: paths.runDir, OwnerStopMarker.name, mode: 0o600) } catch {
            log.write("owner stop not recorded", ["error": .error(error)])
        }
    }

    /// Review B3: `OwnerStopMarker` removed at start (under `service.lock`): this run was started, so it is not stopped.
    func clearOwnerStop() {
        do { try OwnerStopMarker.clear(paths) } catch {
            log.write("owner stop marker left", ["error": .error(error)])
        }
    }

    /// The socket's name, removed under `service.lock` (still held here), through `EngineFiles`.
    func removeSocketName() {
        do {
            let run = try EngineFiles.openAnchored(paths.runDir)
            try BoundedRemoval.check(paths.serviceSocket, strictlyUnder: paths.runDir)
            try run.remove(paths.serviceSocket.lastPathComponent)
        } catch {
            log.write("socket name left", ["error": .error(error)])
        }
    }

    /// The exit when `service.lock` is held by something other than a live service (`ServiceLock.Acquired.contended`):
    /// non-zero, so launchd's `KeepAlive {SuccessfulExit false}` restarts the service.
    static let lockContendedExitCode: Int32 = 1

    /// Whether `task` returned within `timeout` of awake time.
    static func waitBounded(_ task: Task<Void, Never>, timeout: Duration, awake: any AwakeClock) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce(continuation)
            Task.detached {
                await task.value
                once.resume(true)
            }
            Task.detached {
                let deadline = awake.now + timeout
                do { try await awake.sleep(until: deadline) } catch {
                    // Nothing cancels this sleep; were it cancelled, the bound still counts as passed.
                    once.resume(false)
                    return
                }
                once.resume(false)
            }
        }
    }

    func signalReceived(_ signal: Int32) {
        signals += 1
        log.write("signal", ["signal": .int(Int64(signal)), "count": .int(Int64(signals))])
        if signals > 1 {
            // A second signal: the engine's recorded process groups killed and the turns recorded interrupted, now (as
            // `brahma run`'s second Ctrl-C), then the shutdown path finishes as far as it gets.
            if let store { _ = EngineShutdown.force(store: store, paths: paths) }
            // SVC-5 review fix 5: then the process ends now, marked clean (the owner asked twice); the socket's name goes too.
            uncountStart()
            removeSocketName()
            log.write("exit on second signal")
            deps.exitNow(0)
            return
        }
        Task { await self.shutdown(exitCode: 0, byOwner: true) }
    }

    func installSignalHandlers() {
        signal(SIGPIPE, SIG_IGN)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [weak self] in
                guard let self else { return }
                Task { await self.signalReceived(sig) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Requests

    func hello(_ hello: Hello, envelope: Envelope, connection: ServiceConnection) async -> (answer: Envelope, keep: Bool) {
        guard hello.protocol == WireProtocol.version else {
            return (IPCServer.refusal(to: envelope, .protocolMismatch(engine: WireProtocol.version, client: hello.protocol)), false)
        }
        // The peer, read once, now (D-R11 item 3; the SVC-4 security review): this user, and the process that says it sent
        // the Hello. Every check later on this connection uses this reading.
        guard let peer = connection.wire.withOpenDescriptor({ deps.peer.identity(fd: $0) }) else {
            return (IPCServer.refusal(to: envelope, .refused("the engine can't tell who is connecting")), false)
        }
        guard peer.uid == getuid() else {
            log.write("peer refused", ["uid": .int(Int64(peer.uid))])
            return (IPCServer.refusal(to: envelope, .refused("the engine serves only its own user")), false)
        }
        guard peer.pid == hello.pid else {
            return (IPCServer.refusal(to: envelope, .refused("the Hello's pid is not the connecting process's")), false)
        }
        // Right after the token read: the pid's start time and its ancestry, the identity every later request is held to.
        guard let start = ProcessTable.entry(peer.pid)?.start else {
            return (IPCServer.refusal(to: envelope, .refused("the engine can't tell who is connecting")), false)
        }
        let ancestors = ProcessAncestry.chain(of: peer.pid)
        // A suspender sends no stamp; any other client without one is a mismatch (fail closed).
        let mismatch: Bool
        if hello.role == .suspender {
            mismatch = false
        } else if let stamp = hello.build {
            mismatch = stamp.mismatches(build)
        } else {
            mismatch = true
        }
        connection.greet(ServiceConnection.Greeted(role: hello.role, peer: peer, buildMismatch: mismatch, start: start,
                                                   ancestors: ancestors))
        ownerKeyWanted()
        let welcome = Welcome(build: build, schemaVersion: Migrations.newest, engineId: engineId, state: machine.state,
                              nonce: connection.nonce, capabilities: WireCapability.all)
        return (Self.answer(to: envelope, welcome), true)
    }

    func closed(_ connection: ServiceConnection) async {
        connection.markClosed()
        dropSubscriber(ObjectIdentifier(connection))
        // SVC-6 review 2: the suspends this connection carried end with it.
        await connectionClosed(ObjectIdentifier(connection))
    }

    func dropSubscriber(_ id: ObjectIdentifier) {
        subscribers[id] = nil
        unprovedSubscribers.remove(id)
        changeFeed.unsubscribe(id)
    }

    func handle(_ envelope: Envelope, connection: ServiceConnection) async -> Envelope? {
        guard let greeted = connection.greeted, let row = RequestPolicy.row(for: envelope) else {
            return IPCServer.refusal(to: envelope, .refused("the engine does not know that request"))
        }
        if row.key == .hello { return IPCServer.refusal(to: envelope, .refused("this connection already said hello")) }
        ownerKeyWanted()
        if case .failure(let gone) = PeerAuth.samePeer(greeted.peer, start: greeted.start, now: { ProcessTable.entry($0)?.start }) {
            return IPCServer.refusal(to: envelope, gone)
        }
        // Off the actor (SVC-5 review fix 3): the turn leaders and the owner key (a Keychain read that may wait behind a
        // dialog holding the same lock) are read on a thread of their own; `status` keeps answering meanwhile. The state may
        // move meanwhile (SVC-5 fix-check), and the Store with it: the same kind of state over another Store is after a
        // suspend and its resume. The verdict is taken again for the state and the Store it acts in, a few times at most.
        var verdict: PeerAuth.Verdict = .refuse(Self.changingState)
        for _ in 0..<Self.verdictAttempts {
            let paths = self.paths, deps = self.deps, store = self.store, state = machine.state
            let (decided, unread) = await Self.onThread { () -> (PeerAuth.Verdict, Bool) in
                var unread = false
                let decided = PeerAuth.decide(
                    row: row, role: greeted.role, state: state, buildMismatch: greeted.buildMismatch, hasProof: envelope.proof != nil,
                    notUnderTurn: {
                        PeerAuth.notUnderTurn(peerPid: greeted.peer.pid, helloAncestors: greeted.ancestors, leaders: {
                            do { return try deps.turnLeaders(paths, store) } catch {
                                unread = true
                                throw error
                            }
                        })
                    },
                    proofOK: { PeerAuth.proofOK(envelope, nonce: connection.nonce, key: OwnerProofKey.load(paths: paths, store: deps.ownerKeyStore)) })
                return (decided, unread)
            }
            guard ServiceStateMachine.Kind(machine.state) == ServiceStateMachine.Kind(state), self.store === store else { continue }
            // The turns could not be read because their Store is closing: not what to tell the owner, and over in a moment.
            if unread, storeClosing {
                do { try await AwakeTime.sleep(for: Self.storeClosingPause) } catch { break }
                continue
            }
            verdict = decided
            break
        }
        if case .refuse = verdict {} else if row.proof == .required { connection.markProved() }
        switch verdict {
        case .refuse(let refusal):
            if row.proof == .required { logRefusal(row.key) }
            return IPCServer.refusal(to: envelope, refusal)
        case .ignore:
            return nil
        case .acknowledgeAtOnce:
            // A suspend acknowledged at once (no engine holds the lock) still keeps its holder's connection open for the
            // holder's work (SVC-6 review 1): its `Resume` comes on it.
            if row.key == .suspend { connection.keepOpenWhileIdle() }
            return Self.answer(to: envelope, Ack())
        case .serve:
            return await serve(row.key, envelope, connection, greeted: greeted, under: nil)
        case .serveUnder(let allowance):
            return await serve(row.key, envelope, connection, greeted: greeted, under: allowance)
        }
    }

    func serve(_ key: RequestPolicy.Key, _ envelope: Envelope, _ connection: ServiceConnection,
                       greeted: ServiceConnection.Greeted, under allowance: RequestPolicy.Allowance?) async -> Envelope? {
        switch key {
        case .hello:
            return IPCServer.refusal(to: envelope, .refused("this connection already said hello"))
        case .status:
            checkAlertCredentials()
            return Self.answer(to: envelope, statusReport())
        case .subscribeState, .subscribeLog, .subscribeChanges:
            let request: Subscribe
            do { request = try envelope.decodeStrict(Subscribe.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
            // `closed` ran already for a client that is gone: nothing would take its subscription out again.
            if let dropped = dropped(envelope, key, connection) { return dropped }
            // SVC-5 fix-check: subscriptions with no owner proof (the state stream) are capped, so they cannot hold the slots.
            // Proved means the row needs the proof, so it was checked: a `proof` on a row that needs none says nothing. At the
            // cap, the one that did nothing for longest goes, so none keeps its place for good.
            let id = ObjectIdentifier(connection)
            let proved = RequestPolicy.table.contains { $0.key == key && $0.proof == .required }
            if proved {
                unprovedSubscribers.remove(id)
            } else if subscribers[id] == nil {
                if unprovedSubscribers.count >= Self.maxUnprovedSubscribers {
                    let held = unprovedSubscribers.compactMap { subscribers[$0]?.connection }
                    guard let gone = server?.closeIdlest(of: held) else {
                        return IPCServer.refusal(to: envelope, .refused("too many event subscriptions without the owner's proof"))
                    }
                    dropSubscriber(ObjectIdentifier(gone))
                }
                unprovedSubscribers.insert(id)
            }
            subscribers[id] = (connection, request.streams)
            connection.keepOpenWhileIdle()   // a subscription is idle by design
            // Plan P Task 6 (POL-2): the change feed sends the counters (the current ones first) while the stream is asked for.
            if request.streams.contains(.changes) {
                changeFeed.subscribe(id) { event in
                    if let envelope = ChangeFeed.envelope(event) { connection.send(envelope) }
                }
            } else {
                changeFeed.unsubscribe(id)
            }
            return Self.answer(to: envelope, Ack())
        case .nudge:
            // A hint: nothing answers it (`EngineClient.nudge` writes and waits for nothing); past the rate it is dropped.
            if connection.admitNudge(now: deps.awake.now) { nudge() }
            return nil
        case .recheck:
            if ownerShellRefused {
                return IPCServer.refusal(to: envelope, .refused("this engine process runs inside an agent turn and never starts the engine"))
            }
            recheck()
            return Self.answer(to: envelope, Ack())
        case .loadSecrets:
            return await loadSecrets(envelope, connection)
        case .shutdown:
            let request: Shutdown
            do { request = try envelope.decodeStrict(Shutdown.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
            guard request.mode == .now else {
                return IPCServer.refusal(to: envelope, .refused("this engine stops only now (interrupting running turns); a graceful stop waits for the upgrade drain"))
            }
            // The answer is queued before the stop begins, and the stop drains every connection before it closes it.
            connection.send(Self.answer(to: envelope, Ack()))
            Task { await self.shutdown(exitCode: 0, byOwner: true) }
            return nil
        case .suspend:
            return await suspend(envelope, greeted: greeted, connection: connection)
        case .resume:
            return await resume(envelope, peer: greeted.peer, connection: connection)
        case .restartForUpgrade:
            return await restartForUpgrade(envelope, connection, under: allowance)
        case .holdForUpgrade:
            return await holdForUpgrade(envelope, connection, from: greeted.role, under: allowance)
        case .releaseHold:
            return await releaseHold(envelope)
        }
    }

    /// "request refused", at most `RefusalLogLimiter.perWindow` lines a minute; the rest counted and summed up in the next
    /// window's first line (SVC-5 review fix 4).
    func logRefusal(_ key: RequestPolicy.Key) {
        switch refusalLog.admit(now: deps.awake.now) {
        case .write(let suppressedBefore):
            if suppressedBefore > 0 { log.write("requests refused, not logged", ["count": .int(Int64(suppressedBefore))]) }
            log.write("request refused", ["request": .request(key)])
        case .suppress:
            break
        }
    }

    /// One pending tick at most: a nudge while one waits joins it (spec: a hint, coalesced, the same tick code).
    func nudge() {
        guard !tickPending, let orchestrator, case .running = machine.state else { return }
        tickPending = true
        Task {
            await orchestrator.tick()
            self.tickDone()
        }
    }

    func tickDone() { tickPending = false }

    /// `Recheck` (ruling 14: the doctor runs off the actor and posts its result back):
    /// - `crashLoop`: the starts forgotten (`CrashLoopGuard.reset`), this start recorded again, the normal path from the doctor;
    /// - `failed`: the normal path from the doctor (the owner key is read again at once when that is what failed);
    /// - `waitingForLock`: the lock is tried now;
    /// - `running`: a fresh doctor report for `status`.
    func recheck() {
        switch machine.state {
        case .crashLoop:
            do { try CrashLoopGuard.reset(at: paths.serviceStarts) } catch { log.write("start record failed", ["error": .error(error)]) }
            startCounted = false
            countStart()
            beginStart()
        case .failed:
            lockRetry?.cancel()   // a start waiting to read the owner key again
            beginStart()
        case .waitingForLock:
            lockRetry?.cancel()
        case .running:
            guard let tools else { return }
            let doctor = deps.doctor, fresh = deps.freshDoctor, store = self.store, check = beginCheck()
            Task.detached {
                // The login shell's `PATH` is asked again (review L1): saved, and said when a restart would change it.
                await self.lookAtEnvironment()
                let report = if let store { await fresh(tools.claudePath, store) } else { await doctor(tools.claudePath) }
                // Plan R Task 19: the app's Retry reads this report's counts; it is saved as the engine's last probe too, as
                // the app's own Retry saved it before (the hold it clears is the app's owner write).
                await self.setDoctor(report, check: check, store: store)
            }
        case .starting, .doctoring, .recovering, .suspended, .draining, .stopping, .stopped:
            break
        }
    }

    /// The number of a check that begins now.
    func beginCheck() -> UInt64 {
        checksBegun += 1
        return checksBegun
    }

    /// The report of check number `check`. Two checks at once: the one begun last stands, decided here once for `status` and
    /// for the database, so an older pass never takes the place of a newer failure in either. It is written to `store` off the
    /// actor (`status` keeps answering), one write after the other, so the newest is written last.
    func setDoctor(_ report: DoctorReport, check: UInt64, store: Store?) async {
        guard check > doctorCheck else { return }
        doctorCheck = check
        lastDoctor = report
        // A newer report stands: the start's is not written over it later.
        unsavedStartReport = nil
        guard let store else { return }
        reportToSave = (report, store)
        guard !savingReport else { return }   // the write under way takes it next
        savingReport = true
        while let next = reportToSave {
            reportToSave = nil
            let saved: Result<Void, any Error> = await Self.onThread { Result { try next.store.saveProbe(next.report) } }
            if case .failure(let error) = saved { log.write("doctor report not saved", ["error": .error(error)]) }
        }
        savingReport = false
    }

    /// `LoadSecrets` (ruling 14): on a thread of its own, so the actor keeps answering `status` while a Keychain dialog is up.
    func loadSecrets(_ envelope: Envelope, _ connection: ServiceConnection) async -> Envelope {
        let request: LoadSecrets
        do { request = try envelope.decodeStrict(LoadSecrets.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        guard let store, case .running = machine.state else {
            return IPCServer.refusal(to: envelope, .refused("the engine is not running, so it holds no secrets to load"))
        }
        // A Keychain dialog for a window that is gone would ask the owner about nothing.
        if let dropped = dropped(envelope, .loadSecrets, connection) { return dropped }
        // Review B5: one load at a time; a second request while one runs (a Keychain dialog may be waiting) is refused.
        guard !loadingSecrets else {
            return IPCServer.refusal(to: envelope, .refused(Self.loadSecretsInProgress))
        }
        loadingSecrets = true
        defer {
            loadingSecrets = false
            alertCheck = nil   // the next `status` has them read again
        }
        let load = deps.loadSecrets
        let failure: String? = await Self.onThread {
            do {
                try load(store, request.interactive)
                return nil
            } catch {
                return ErrorText.shown(error)
            }
        }
        // Loaded, or not, for an engine that a suspend ended meanwhile: neither says anything of the one that runs now.
        guard self.store === store else { return IPCServer.refusal(to: envelope, Self.changingState) }
        if let failure { return IPCServer.refusal(to: envelope, .refused("the secrets could not be loaded: \(failure)")) }
        return Self.answer(to: envelope, Ack())
    }

    struct AlertCheck: Sendable {
        var version: Int, provider: PushProvider?, at: Duration, unread: [String]
    }

    /// How soon credentials that could not be read are read again: `brahma secret load` in a terminal may have stored them.
    static let alertCheckGap: Duration = .seconds(10)

    /// Whether the engine can read the credentials of the phone alerts, for a later `status`: read once, off the actor and
    /// without a question, and again when the owner changed them, after a Load secrets, or while one can't be read.
    func checkAlertCredentials() {
        guard let store, case .running = machine.state, !checkingAlerts, !loadingSecrets else { return }
        checkingAlerts = true
        let last = alertCheck, now = deps.awake.now, vault = deps.vault
        Task {
            let found = await Self.onThread { () -> AlertCheck? in
                do {
                    let version = try store.pushCredentialsVersion(), provider = try store.ownerPrefs().pushProvider
                    if let last, last.version == version, last.provider == provider, last.unread.isEmpty || now - last.at < Self.alertCheckGap { return last }
                    return AlertCheck(version: version, provider: provider, at: now, unread: try store.unreadAlertCredentials(vault: vault))
                } catch { return last }   // the database can't be read now: the next status asks again
            }
            if !loadingSecrets { alertCheck = found }
            checkingAlerts = false
        }
    }

    /// The answer to a `LoadSecrets` while another runs.
    static let loadSecretsInProgress = "loading the secrets is already in progress (macOS may be waiting for you to answer its Keychain dialog)"

    func statusReport() -> EngineStatusReport {
        // A `PATH` that is launchd's only counts as one of the doctor's warnings (final review F1).
        let pathLine = toolPath.map { running in
            // Review M3: a `PATH` found now warns only when the engine runs without a login one. A login `PATH` that differs
            // in every shell (fnm puts a directory of the shell's pid into it) is only said: no restart would cure a warning.
            toolPathFound
                ? ToolPathLine(source: LoginPath.foundSource, detail: LoginPath.foundLine,
                               warning: running.source == .unavailable ? LoginPath.foundWarning : nil)
                : ToolPathLine(source: running.source.rawValue, detail: running.line, warning: running.warning)
        }
        let pathWarned = pathLine?.warning == nil ? 0 : 1
        let doctor = lastDoctor.map { report in
            DoctorLine(passed: report.items.filter { $0.status == .pass }.count,
                       warned: report.items.filter { $0.status == .warn }.count + pathWarned,
                       failed: report.items.filter { $0.status == .fail }.count, at: report.checkedAt)
        }
        // Read off the engine's actor, which may be busy (`EngineGauges`). Without an engine nothing runs.
        let gauges = orchestrator?.gauges
        return EngineStatusReport(state: machine.state, pid: getpid(), build: build, startedAt: startedAt, lastTickAt: gauges?.lastTickAt,
                                  runningByCompany: gauges?.byCompany ?? [:], drainable: gauges?.drainable ?? 0, holds: holdLines(),
                                  secretsHeldNames: store?.redactor.failedNames ?? [], alertCredentialsUnread: alertCheck?.unread,
                                  canary: gauges?.canary.map { CanaryLine(passed: $0.passed, detail: $0.detail, at: $0.at) },
                                  doctor: doctor, installer: config.installer,
                                  toolPath: pathLine)
    }

    static func answer(to request: Envelope, _ message: some Encodable) -> Envelope {
        do {
            return Envelope(id: request.id, kind: .response, type: request.type, body: try Envelope.bodyOf(message))
        } catch {
            return IPCServer.refusal(to: request, .refused("the engine could not encode its answer"))
        }
    }

    /// How many times a request's verdict is taken while the state keeps moving under it.
    static let verdictAttempts = 3
    /// The pause before it is taken again while the Store closes.
    static let storeClosingPause: Duration = .milliseconds(200)
    static let changingState = WireError.refused("the engine is changing state; try again")
    /// At most this many event subscriptions without the owner's proof at once (the rest are refused).
    static let maxUnprovedSubscribers = 16

    /// `body` on a thread of its own, its result handed back.

    static func onThread<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            let thread = Thread { continuation.resume(returning: body()) }
            thread.name = "brahma.engine.work"
            thread.start()
        }
    }
}

/// Resumes a continuation once, whichever of two racers comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func resume(_ value: Bool) {
        let pending: CheckedContinuation<Bool, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}
