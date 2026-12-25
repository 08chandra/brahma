import Foundation
import GRDB

public enum OrchestratorError: Error, Equatable {
    case idleTimeout(running: Int)
    /// The engine started git on its actor or the cooperative pool instead of in a `Blocking` body (`EngineGitGuard`): the
    /// commands, as reported by `waitUntilIdle`.
    case gitOffBlocking([String])
}

/// Global scheduler: one per machine, across all companies. Each tick unblocks, applies the usage gate and
/// turn budget, then starts turns for the agents `Scheduler.select` picks; each turn runs as a child task.
public actor Orchestrator {
    let store: Store
    let runner: any TurnRunning
    let paths: BrahmaPaths
    let config: SchedulerConfig
    let mcpExecutable: String
    /// The environment each turn's MCP config is written from (`MCPConfig.write(environment:)`): only its
    /// `BRAHMA_SECRET_STORE=file` is read, and passed to the turn's `brahma mcp` so a dev/demo home's file vault reaches it.
    /// Defaults to this process's environment; a host (the live tests) passes its own instead of changing process state.
    let mcpEnvironment: [String: String]
    /// The engine's ceiling on every turn's profile (`brahma run --profile`): nil runs each turn under its company's profile
    /// for the agent's role (`turnProfile`); a value narrows it, never widens it.
    let profileCeiling: PermissionProfile?
    /// The owner's home, the xcrun temp dir and the shell the sandboxed turns' scopes and prefixes use.
    let sandboxEnvironment: SandboxEnvironment
    let clock: @Sendable () -> Date
    let memory: any MemoryPressureSource
    let connectivity: any ConnectivityProbe
    let disk: any DiskSpace
    let exec: Doctor.Exec
    let claudePath: String
    let checkRunner: any CheckRunning
    /// The environment engine-run checks are built from (filtered by `ChildEnvironment`, purpose `.check`).
    let checkBaseEnvironment: [String: String]
    /// Whether the next turn of an agent on its leased item is a plan turn (Plan-first selection arrives with Task 14c).
    /// Forces (or forbids) a plan turn for tests; nil: Plan-first is the mode policy's (compiled once probe V-4 passed).
    let planSelector: (@Sendable (Agent, WorkItem, Company) -> Bool)?
    /// What each turn asserts about the session the CLI reports (the work modes set it; nil asserts nothing).
    let turnExpectations: @Sendable (Agent, Company) -> TurnExpectations?
    let timerJobs: TimerJobRegistry
    /// Handlers run, per company, after a restore re-adopts that company's recorded `main` (`restoreMarkerTick`).
    let restoreHooks: RestoreHooks
    /// Where secret values live; read only to reload the store's redactor. Production passes the store `PlatformSecretVault`
    /// selected (the Keychain, or a dev/demo home's file store); the library default is `UnavailableVault`, never the Keychain.
    nonisolated let vault: any SecretVault
    /// Per-turn transcript capture (`TranscriptCapture`); nil: off (the library default, as for `vault`). The app and
    /// `brahma run` pass one reading the Claude CLI's real transcript directory.
    nonisolated let transcripts: TranscriptCapture?
    /// The per-launch sandbox gate (Task 3): no sandboxed turn starts until the canary passed for the CLI build, the turn's
    /// settings shape and the macOS version. Nil: no gate (a fake runner has no CLI to verify; `Orchestrator.init` sets one for
    /// the real runner unless the host passes its own).
    nonisolated let sandboxCanary: SandboxCanaryGate?
    /// Plan X1 Task 13: the capability probe's seam (gateway, runner, clock, CLI fingerprint). Nil: no probing (no gateway).
    nonisolated let modelProbe: ModelProbeGate?
    /// Plan X1 Task 14: the engine's model gateway (started by the host after the doctor), nil without one: every gateway turn
    /// is then refused (`the model gateway is not running`); subscription turns are unchanged.
    nonisolated let engineGateway: EngineGateway?
    /// Plan X1 Task 17: why the host started no gateway (its start's error), for the doctor's `gateway` item; nil with a gateway.
    nonisolated let gatewayProblem: String?
    /// The Workspace/Full gateway turns' shell-prefix area, established once in `start` (X1-42).
    public nonisolated let gatewayPrefix = GatewayPrefixArea()
    /// Whether the owner is away (Ruling 7′: an unattended subscription turn needs the company's opt-in).
    nonisolated let ownerPresence: OwnerPresence
    /// Company id → whether its subscription gate was open at the last tick (the launch's `subscriptionOpen`).
    var subscriptionOpenByCompany: [String: Bool] = [:]
    /// Companies whose provider-policy closure was logged (cleared when the subscription is allowed again).
    var loggedPolicyClosed = Set<String>()
    /// Plan X1 Task 15 fix round 4 (Ruling 80): companies whose unattended hold was logged, and the last presence recorded.
    var loggedUnattended = Set<String>()
    var recordedOwnerAway: Bool?
    /// Whether this engine has put `running` probe requests of an earlier engine back in the queue (its first probe pass).
    var modelProbeRecovered = false
    /// The canary key the last smoke turn's shape waited for (Ruling 70, Important 1): no probe is claimed until it passed, so
    /// a requeued probe does not spend steps 1–3 again on every tick while the canary runs or backs off.
    var modelProbeCanaryWait: SandboxCanaryKey?
    /// Agent id → the canary key its last turn waited for: not launched again until that key passed. What is remembered of the wait
    /// goes with its entry.
    var canaryWaiting: [String: SandboxCanaryKey] = [:] {
        didSet {
            buildWaiting = buildWaiting.filter { canaryWaiting[$0.key] != nil }
            canaryWaitSettings = canaryWaitSettings.filter { canaryWaiting[$0.key] != nil }
        }
    }
    /// Agent id → the settings its key came from (`CanaryWaitSettings`), but for an agent that waits on the build (`buildWaiting`).
    var canaryWaitSettings: [String: CanaryWaitSettings] = [:]
    /// The agents on their way to their gate, until they have asked there or passed it: which key each of them needs is not known yet,
    /// so no failure of a key that nobody asks for ends meanwhile. A look sends them there; an engine that starts on a failure counts
    /// those with work (`expectAgentsAtTheirGate`). True: the engine asks for the agent's check by itself (`needsTheStandardTurn`), so
    /// with no turn under way it counts only until the next look. False: it counts as long as it comes (`comesToItsGate`).
    var canaryReturning: [String: Bool] = [:]
    /// Keys whose wait was logged (once per key), and when each key's last canary failed (awake seconds).
    var canaryLogged = Set<String>()
    var canaryFailedAt: [String: Double] = [:]
    /// How many canary runs in a row did not pass, per key: the retry delay doubles with each (`canaryRetryDelay`), so a key
    /// that keeps failing does not take the machine every `retryAfter`.
    var canaryFailures: [String: Int] = [:]
    /// Key text → the compiled settings of the first turn that waited for it: what that key's canary run is given (I3).
    var canarySettings: [String: ClaudeSettings] = [:]
    /// The CLI fingerprint, re-read at most every `SandboxCanaryGate.fingerprintCacheSeconds`.
    var fingerprintCache: (value: CLIFingerprint, at: Double)?
    /// The canary probe file's digest (`CanaryProbes.digest`), re-read as often as the fingerprint.
    var probesDigestCache: (value: String, at: Double)?
    /// Plan S Task S7c (addendum §6): key text → a key the engine wants verified with no agent asking (engine start and the
    /// watch), and the standard work turn its run is built for (`canarySpecs`; a key an agent asked for runs with that turn's
    /// settings instead).
    var canaryWanted: [String: SandboxCanaryKey] = [:]
    var canarySpecs: [String: SandboxCanary.TurnSpec] = [:]
    /// The canary turn's settings shape per standard work turn (`SandboxCanary.compiledShape`), compiled once per process.
    var canarySpecShapes: [String: String] = [:]
    /// Key text → the CLI build alone (`CLIFingerprint.key`) the key was computed from: what a pass records as tested.
    var canaryCliKeys: [String: String] = [:]
    /// Agent id → the CLI build a Workspace or Full turn waits on under the hold on claude updates (S7c, addendum §7); the agent
    /// is in `canaryWaiting` too, with the standard-shape key scheduled for that build.
    var buildWaiting: [String: String] = [:]
    /// When the canary keys were last watched (awake seconds). Nil until the engine's start ran the prewarm (S7c fix round 1,
    /// M6): `canaryWatch()` does nothing before it.
    var canaryWatchedAt: Double?
    /// S7c fix round 2 (I-new): spec cache key (`specShapeCacheKey`) → the key whose run verified another shape (M5). Its
    /// failure state (`canaryFailedAt`, `canaryFailures`) is kept while the record lives, so a recompile to the same shape (the
    /// same key text) keeps its back-off. Dropped on a pass, when the spec's key changes, or when no turn uses the spec any more.
    var canaryStaleSpecKeys: [String: SandboxCanaryKey] = [:]
    /// How many refreshes of the engine's canary wants (`refreshCanaryWants`: the prewarm and each watch) have finished, and
    /// what kept the last one from computing a key (S7c fix round 2, m4).
    var canaryWatches = 0
    var canaryWatchProblem: String?
    /// The claude build the concierge waits on under the hold with no canary wanted for it, and the watch count when that was
    /// first seen (S7c fix round 2, m4).
    var conciergeUncheckedBuild: (cliKey: String, since: Int)?

    /// In-memory: turns this orchestrator has in flight, per company. The DB `running` state is the durable record.
    var runningByCompany: [String: Int] = [:] {
        didSet { gauges.set(byCompany: runningByCompany) }
    }
    /// What the service's status says of this engine, readable off the actor: it must answer while the engine is busy.
    package nonisolated let gauges: EngineGauges
    /// Plan R Task 9: every task slot below (`tasks` … `releaseTasks`, `requestPump`) lives here; the properties forward to it
    /// and, as their `didSet`s did, wake the idle waiters after each change (all but `requestPump`, which is not in-flight work).
    let registry: TaskRegistry
    /// Agent id → its turn task.
    var tasks: [String: Task<Void, Never>] {
        get { registry[keyed: .tasks] }
        set { registry[keyed: .tasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Health work that must never block a tick (doctor re-probe, `claude --version`, HTTPS probe, disk checks).
    var healthTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .healthTasks] }
        set { registry[keyed: .healthTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    var health = HealthState()
    /// Git work that must never block a tick: removing worktrees, the orphan sweep, creating a dispatched item's worktree.
    var gitTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .gitTasks] }
        set { registry[keyed: .gitTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Run id → its check task. Checks are child processes: they count in the safety cap next to turns.
    var checkTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .checkTasks] }
        set { registry[keyed: .checkTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Company id → its merge task (one approved item lands at a time per company). Merges are child processes too.
    var mergeTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .mergeTasks] }
        set { registry[keyed: .mergeTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// The merge queue (Plan 4a Task 1b): lands the company's queued requests, one batch per company at a time. A stop observer.
    public nonisolated let mergeQueue: MergeQueue
    /// Companies whose last merge attempt did not land (HEAD not on main, git failed): not tried again before this time.
    var mergeBackoff: [String: Date] = [:]
    /// Company id → merge attempts in a row that failed for the company's own reasons (`MergeInfrastructureError`).
    var mergeFaults: [String: Int] = [:]
    /// Merge-check run id → times its export was put back in the queue for the company's fault (`maxMergeCheckDeferrals`).
    var mergeCheckDeferrals: [String: Int] = [:]
    /// Agents the engine has just leased an item to, until their worktree exists (they are not scheduled meanwhile).
    var dispatching = Set<String>()
    /// The restore marker last ignored and left in place (it could not be removed safely): it is logged once, not every tick.
    var ignoredRestoreMarker: String?
    /// Whether this process has already expired the stale restore events (`expireStaleRestoreEvents`).
    var staleRestoreEventsExpired = false
    /// Items whose dispatch failed in git: not offered again before this time.
    var dispatchBackoff: [String: Date] = [:]
    /// Companies whose `main` changed outside Brahma: no dispatch before this time.
    var mainBlocked: [String: Date] = [:]
    var lastDispatch: Date?
    /// Consecutive lease turns that could not start for want of a worktree, per item.
    var worktreeFailures: [String: Int] = [:]
    static let maxWorktreeFailures = 3
    /// Consecutive turns per agent the runner stopped before they ran because no exact record could name their process.
    var unrecordedTurns: [String: Int] = [:]
    static let maxUnrecordedTurns = 3
    /// The reason that keys the engine alert raised after `maxUnrecordedTurns` such turns in a row.
    static let unrecordedTurnReason = "turn-record"
    /// Failed turns in a row, the last of them stopped at a line of output that is not decoded (`TurnError.unreadableOutput`), after
    /// which the agent is not retried on its own any more: the same message would most likely end the same way. It waits for
    /// the owner, who is told.
    static let maxUnreadableTurns = 3
    static func unreadableOutputReason(_ agentId: String) -> String { "unreadable-output:\(agentId)" }
    var lastSweep: [String: Date] = [:]
    /// Company-active time of each company's last deadlock/aging scan.
    var lastLiveness: [String: Double] = [:]
    /// Companies whose handbook skeleton this engine has ensured since it started.
    var handbookSkeletons: Set<String> = []
    /// Company-active time of each company's last handbook refresh (auto pages and the `.brahma/kb` mirror).
    var lastHandbookRefresh: [String: Double] = [:]
    private var lastPressure: MemoryPressure = .normal
    /// Agents whose last turn failed for infrastructure reasons: not eligible before this time (fixed 15 s).
    var infraCooldown: [String: Date] = [:]
    /// Companies whose weekly-pace closure has been logged (cleared when it reopens).
    var loggedPaceClosed = Set<String>()
    /// Plan X6a Task 5: `measure`'s recorders (idle-while-actionable seconds, reserve breaches), run last in the tick.
    var measureRecorder = MeasureRecorder()
    /// Timer jobs in flight, by timer id (a job never overlaps itself).
    var timerTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .timerTasks] }
        set { registry[keyed: .timerTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Plan C Task C4c: the owner lane's concierge runs in flight (by request id), and the lane that admits them.
    var conciergeTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .conciergeTasks] }
        set { registry[keyed: .conciergeTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    nonisolated let ownerLane = OwnerLane()
    /// The background reload of the store's redactor (vault reads never run on the actor: `reloadSecretsIfDue`).
    var secretsTask: Task<Void, Never>? {
        get { registry[single: .secretsTask] }
        set { registry[single: .secretsTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// C3b Ruling 48: the pass answering turns' gate requests (`Store.serveGateRequests`), off the actor; never overlaps itself.
    var gateTask: Task<Void, Never>? {
        get { registry[single: .gateTask] }
        set { registry[single: .gateTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// The scan of archives waiting to be mirrored (`scanMirrorArchives`), off the actor: it sweeps each company of `mirrorQueue`
    /// in turn until the queue is empty. While it runs the tick's refresh sweeps no resource mirror itself (one sweep of a
    /// mirror at a time); a company it skips is queued instead.
    var mirrorTask: Task<Void, Never>? {
        get { registry[single: .mirrorTask] }
        set { registry[single: .mirrorTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// The companies `mirrorTask` still sweeps, in order, each once.
    var mirrorQueue: [String] = []
    /// Tests only: awaited by `mirrorTask`, in its own task, just before it sweeps a company.
    var mirrorScanWillSweep: (@Sendable (String) async -> Void)?
    /// Plan S Task S10a: the pump answering turns' engine requests (`Store.serveEngineRequests`) every
    /// `engineRequestInterval`, from the engine's start to its shutdown (not counted as in-flight work).
    var requestPump: Task<Void, Never>? {
        get { registry[single: .requestPump] }
        set { registry[single: .requestPump] = newValue }
    }
    static let engineRequestInterval: Duration = .milliseconds(50)
    /// When the tick last swept what failed shares left (`gateTick`).
    var lastShareSweep: Date?
    /// Final wave B1, controller Ruling 23: turns whose end could not record their taint, by turn id (`TaintHold`), and whether
    /// the hold's row is written. Their companies are held (no turn, dispatch or merge starts) until the retry succeeds or the
    /// owner clears the hold; kept here too so a hold whose row could not be written still holds while the engine runs.
    /// `alerted`: the owner's alert for it went out (fix round 1 (3): a hold whose row can't be written alerts on its own).
    var taintHoldMemory: [String: (hold: TaintHold, persisted: Bool, alerted: Bool)] = [:]
    /// FW-B1 re-review M-2: the holds a turn's end latched the instant its taint record failed, from off the actor, before any
    /// `await` (the actor drains them into `taintHoldMemory` at the top of every tick). Nonisolated and lock-guarded.
    nonisolated let taintHoldLatch = TaintHoldLatch()
    /// M-1: whether the "holds unreadable" alert is raised (once per outage; resolved when the holds read again).
    var taintHoldsUnreadableAlerted = false
    /// The retry pass of the held turns' taint records (`taintHoldTick`), off the actor; never overlaps itself.
    var taintRetryTask: Task<Void, Never>? {
        get { registry[single: .taintRetryTask] }
        set { registry[single: .taintRetryTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// The companies whose system timers have been ensured; a change re-runs `SystemTimers.ensure`.
    var ensuredTimerCompanies: Set<String>?
    /// Phone alerts (Task 7b): one dispatcher for the engine's life, and its pass in flight (a pass never overlaps itself).
    nonisolated let pushDispatcher: PushDispatcher
    var pushTask: Task<Void, Never>? {
        get { registry[single: .pushTask] }
        set { registry[single: .pushTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// The owner's emergency stop (Task 7c): what else a stop reaches (previews, deploys, merge queues, browsers, connectors).
    /// The release executor (Plan L Task 7) and the preview runner (L-5lite-A) are always among them.
    nonisolated let stopObservers: [any EmergencyStopObserver]
    /// How a running turn's supervision waits between its reads of the stop (awake time; tests inject their own).
    nonisolated let stopPollSleep: @Sendable (Duration) async throws -> Void
    /// Whether the last tick saw the stop, and the stop (its `since`) whose observers already ran: once per stop.
    var engineStoppedNow = false
    /// A copy of every engine log line (the log itself is stderr, which `brahma run` and the app's host send to the engine
    /// log). Set by a test before `start` only (Plan X1 Task 16: the key-leak scan reads the engine log).
    nonisolated(unsafe) var logSink: (@Sendable (String) -> Void)?
    var stopObserved: Date?
    var stopObserverTask: Task<Void, Never>? {
        get { registry[single: .stopObserverTask] }
        set { registry[single: .stopObserverTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Plan L previews: the runner (one for the engine's life) and its reconcile pass in flight (`previewTick`).
    let previewRunner: PreviewRunner
    var previewTask: Task<Void, Never>? {
        get { registry[single: .previewTask] }
        set { registry[single: .previewTask] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Whether the last preview pass was a sprint-review demo (Plan 4a Task 7): demos and reconciles alternate.
    var lastPreviewTickWasDemo = false
    /// Plan L main smokes (`smokeTick`): what they run through, one slot per company shared with a release's smoke (PR-36),
    /// and the run in flight per company.
    nonisolated let smokeChecks: SmokeChecks
    public nonisolated let smokeSlots: SmokeSlots
    var smokeTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .smokeTasks] }
        set { registry[keyed: .smokeTasks] = newValue; resumeIdleWaitersIfIdle() }
    }
    /// Company id → when its merge smoke, re-queued after the engine's own failure (an export), may start again.
    var smokeBackoff: [String: Date] = [:]
    /// Plan L releases (`releaseTick`): the one executor that carries out approved deploys (a stop observer too), and the
    /// release in progress per company. A release's own smoke on main runs inside its task, so it is tracked with it.
    public nonisolated let releaseExecutor: ReleaseExecutor
    var releaseTasks: [String: Task<Void, Never>] {
        get { registry[keyed: .releaseTasks] }
        set { registry[keyed: .releaseTasks] = newValue; resumeIdleWaitersIfIdle() }
    }

    /// The engine's tools (B9), resolved once at init (`ToolPaths.installForEngine`); `start` logs them.
    public nonisolated let tools: Result<ToolPaths, ToolPathsError>
    /// Plan S Task S8 (spec §6.4): `brahma-helper` beside `mcpExecutable`, verified once at init (`HelperBinary.verify`;
    /// the doctor's `helper` item), and the one client every helper-assigned operation goes through (no in-process
    /// fallback). An unverified helper makes every call `.unavailable`; the owner's emergency stop lets only the read-only
    /// ops through (`HelperGate`).
    public nonisolated let helperBinary: Decision<URL>
    public nonisolated let helper: HelperClient
    /// The engine's git, handed to every turn's `brahma mcp` as `--git` (Ruling S5-4); nil when the engine has none (the
    /// server's git then refuses too).
    nonisolated var engineGit: String? {
        if case .success(let resolved) = tools { return resolved.git }
        return nil
    }

    static let usageRetry: TimeInterval = 15 * 60
    static let hour: TimeInterval = 3600

    public init(store: Store, runner: any TurnRunning, paths: BrahmaPaths, config: SchedulerConfig = .init(),
                mcpExecutable: String, profile: PermissionProfile? = nil, sandboxEnvironment: SandboxEnvironment? = nil,
                clock: @escaping @Sendable () -> Date = { .now },
                memory: any MemoryPressureSource = DispatchMemoryPressureSource(),
                connectivity: any ConnectivityProbe = HTTPSProbe(), disk: any DiskSpace = SystemDiskSpace(),
                exec: Doctor.Exec? = nil, claudePath: String = "claude",
                checkRunner: (any CheckRunning)? = nil,
                checkBaseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                planSelector: (@Sendable (Agent, WorkItem, Company) -> Bool)? = nil,
                turnExpectations: @escaping @Sendable (Agent, Company) -> TurnExpectations? = { _, _ in nil },
                timerJobs: TimerJobRegistry = .system,
                vault: any SecretVault = UnavailableVault(),
                pushChannel: (any PushChannel)? = nil,
                restoreHooks: RestoreHooks = RestoreHooks(),
                transcripts: TranscriptCapture? = nil,
                backupTools: BackupTools = .system,
                walSleeper: @escaping WALShipper.Sleeper = { try await AwakeTime.sleep(for: $0) },
                sleepGuard: SleepGuard = .disabled,
                sandboxCanary: SandboxCanaryGate? = nil,
                stopObservers: [any EmergencyStopObserver] = [],
                stopPollSleep: @escaping @Sendable (Duration) async throws -> Void = { try await AwakeTime.sleep(for: $0) },
                previewDeps: PreviewDependencies? = nil,
                smokeChecks: SmokeChecks? = nil,
                releaseDeps: ReleaseDependencies? = nil,
                mcpEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                modelProbe: ModelProbeGate? = nil, gateway: EngineGateway? = nil, gatewayProblem: String? = nil,
                ownerPresence: OwnerPresence = .present, initialServiceHold: String? = nil) {
        // Plan R Task 16 (SVC-3 review ruling): the service's hold, from the first tick on (a Resume builds a new engine while an
        // upgrade hold stands; no tick may run unheld before `setServiceHold`).
        let gauges = EngineGauges()
        self.gauges = gauges
        self.registry = TaskRegistry(gauges: gauges)
        self.serviceHold = initialServiceHold
        self.stopPollSleep = stopPollSleep
        self.modelProbe = modelProbe
        self.engineGateway = gateway
        self.gatewayProblem = gatewayProblem
        self.ownerPresence = ownerPresence
        // B9 (spec §6.5): the engine's tools by absolute path, resolved once here from the safe PATH directories outside
        // every company workspace and the data home, and installed for every child the engine starts (git, claude, tar …).
        // A store that cannot list its companies installs nothing (Ruling S-c1: never without the real forbidden roots); the
        // engine then has what an earlier install of this process set (the CLI's `openStore`), else `notInstalled`.
        var companyWorkspaces: [String]?
        do {
            let workspaces = try store.companies().map(\.workspacePath)
            companyWorkspaces = workspaces
            self.tools = ToolPaths.installForEngine(paths: paths, workspacePaths: workspaces)
        } catch {
            self.tools = ToolPaths.engine()
        }
        // Plan S Task S8 (spec §6.4.2): the helper is the sibling of the engine's own executable, checked against the same
        // forbidden roots as the tools (the data home, the workspaces directory, every company workspace); without the
        // company list nothing can be checked, so it is unavailable (fail closed).
        let helperTools: ToolPaths?
        if case .success(let resolved) = tools { helperTools = resolved } else { helperTools = nil }
        let (helperBinary, helperClient) = Orchestrator.liveHelper(store: store, paths: paths, executable: mcpExecutable,
                                                                   companyWorkspaces: companyWorkspaces, tools: helperTools,
                                                                   log: { FileHandle.standardError.write(Data("brahma orchestrator: \($0)\n".utf8)) })
        self.helperBinary = helperBinary
        self.helper = helperClient
        // Plan S Task S10: the store's worktree diffs and status checks go through this helper (a test process keeps its
        // in-process default).
        if Store.testDefaultHelper == nil { store.useHelper(helperClient) }
        let engineBlocking = Blocking()
        self.blocking = engineBlocking
        let engineId = UUID().uuidString
        self.engineId = engineId
        let slots = SmokeSlots()
        self.smokeSlots = slots
        // Releases (Plan L): the executor runs its release smoke through the same entry as `runSmoke` (this engine's slot,
        // Blocking and clock), its steps through the platform sandbox by default (`defaultReleaseDependencies`).
        // The engine's ceiling (`profile`) reaches every main smoke, release build and preview as it reaches checks (B2),
        // whichever runners the host injected.
        var smokes = smokeChecks ?? Orchestrator.defaultSmokeChecks(store: store, paths: paths, environment: checkBaseEnvironment)
        smokes.ceiling = profile
        self.smokeChecks = smokes
        let releaseDeps = releaseDeps ?? Orchestrator.defaultReleaseDependencies(store: store, paths: paths)
        let executor = ReleaseExecutor(
            store: store, paths: paths, sandbox: releaseDeps.sandbox, unsandboxed: releaseDeps.unsandboxed, vault: vault, helper: releaseDeps.helper ?? helperClient,
            smoke: Orchestrator.smokeEntry(store: store, checks: smokes, slots: slots, blocking: engineBlocking, clock: clock,
                                           engineId: engineId),
            adapters: releaseDeps.adapters, sleep: releaseDeps.sleep, clock: clock, blocking: engineBlocking,
            environment: releaseDeps.environment ?? checkBaseEnvironment, ceiling: profile, smokeBudget: releaseDeps.smokeBudget)
        self.releaseExecutor = executor
        // Previews (Plan L): the platform sandbox with the checks' baseline by default (`defaultPreviewDependencies`).
        let previewDeps = previewDeps ?? Orchestrator.defaultPreviewDependencies(store: store, paths: paths, helper: helperClient)
        let previews = PreviewRunner(store: store, paths: paths, deps: previewDeps,
                                     sandboxLayout: { SandboxLayout(paths: paths, company: $0, agentHandle: "preview") },
                                     timeouts: PreviewTimeouts(), memory: { memory.current != .normal }, clock: clock,
                                     blocking: engineBlocking, environment: checkBaseEnvironment, ceiling: profile, adapters: previewDeps.adapters)
        self.previewRunner = previews
        // Checks run sandboxed by default (`SandboxedCheckRunner`; Seatbelt on macOS, fail closed elsewhere).
        let checkRunner = checkRunner ?? Orchestrator.defaultCheckRunner(store: store, paths: paths, ceiling: profile)
        // The merge queue (Plan 4a): it replaced 3a's one-item merge step. It shares this engine's `Blocking`, runs its checks
        // through the same sandboxed runner, and scans a candidate for its own company's known secret values only.
        let queue = MergeQueue(store: store, paths: paths, checks: checkRunner,
                               knownValues: { [store] in store.knownSecretValues(companyId: $0) },
                               clock: clock, blocking: engineBlocking, baseEnvironment: checkBaseEnvironment)
        self.mergeQueue = queue
        // The owner's stop reaches the release executor (its steps and smokes), every preview (L-5lite-A) and the merge queue too.
        // Plan X1 Task 14: and the model gateway and its token registry (every token revoked, every stream cut at once).
        self.stopObservers = stopObservers + [executor, previews, queue] + (gateway.map { [$0.gateway, $0.registry] } ?? [])
        self.backupTools = backupTools; self.walSleeper = walSleeper; self.sleepGuard = sleepGuard
        // The engine reads the vault only in the background: never a prompt, whichever vault the host passed.
        let vault = vault.nonInteractive()
        self.pushDispatcher = PushDispatcher(store: store, vault: vault, channel: pushChannel)
        self.timerJobs = timerJobs; self.vault = vault; self.restoreHooks = restoreHooks; self.transcripts = transcripts
        self.planSelector = planSelector
        self.turnExpectations = turnExpectations
        self.store = store; self.runner = runner; self.paths = paths; self.config = config
        self.mcpExecutable = mcpExecutable; self.profileCeiling = profile; self.clock = clock
        self.mcpEnvironment = mcpEnvironment
        let sandboxEnvironment = sandboxEnvironment ?? SandboxEnvironment.engine(paths: paths)
        self.sandboxEnvironment = sandboxEnvironment
        self.memory = memory; self.connectivity = connectivity; self.disk = disk
        // S7c fix round 1 (M1): the engine's own `claude --version` / `--help` (the periodic check, the doctor) carry the owner's
        // hold, read at each run (a failed read holds).
        self.exec = exec ?? { [store] executable, arguments in
            try await Doctor.exec(holdClaudeUpdates: store.holdClaudeUpdatesForSpawn())(executable, arguments)
        }
        self.claudePath = claudePath
        // The real CLI is always gated; a fake runner only when the host asks for it.
        self.sandboxCanary = sandboxCanary ?? (runner is ClaudeProcessRunner
            ? SandboxCanaryGate(canary: SandboxCanary.owners(store: store, paths: paths, environment: sandboxEnvironment, hookExecutable: mcpExecutable,
                                                             holdClaudeUpdates: { store.holdClaudeUpdatesForSpawn() }),
                                runner: runner, claudePath: claudePath)
            : nil)
        self.checkRunner = checkRunner
        self.checkBaseEnvironment = checkBaseEnvironment
        // Plan ML: a restore resets every memory cursor (every company's: the whole database was swapped), a full idempotent
        // re-scan on the next ticks.
        restoreHooks.register(afterRestore: { _ in try MemoryIngest.resetCursors(store: store) })
        // Plan 4a Task 3: the engine's restore step re-affirms the record of a company whose `main` is exactly what the restored
        // database recorded (`takeUpRestore` runs the hooks for those only; a stale pending head goes, 3a's alert closes). It
        // adopts nothing else and never moves `main` (B6, I2: `adoptMain(by: .system)` re-affirms the live head only when it is
        // the record, else refuses): a head the restored database did not record is the main guard's to restore. Git: in a
        // Blocking body.
        let blocking = self.blocking
        restoreHooks.register(afterRestore: { event in
            guard let head = event.mainHead, try store.company(id: event.companyId)?.mainCommit == head else { return }
            _ = try await blocking.tryRun { try store.adoptMainAsEngine(companyId: event.companyId) }
        })
    }

    /// Crash recovery: turns left in progress by a previous run are interrupted; their agents return to ready.
    public func start() async throws {
        try sandboxEnvironment.requireHome()
        try await EngineGitGuard.$engine.withValue(engineId) {
            // Raise the descriptor limit so the egress proxies' pooled sockets cannot starve the engine's own files (A-I2).
            if let raised = FileLimit.raise() { log("file descriptor limit: \(raised)") }
            log("tools: \(Doctor.toolPathsItem(tools).detail)")
            log("helper: \(Doctor.helperItem(helperBinary).detail)")
            // The first load of the secrets, in a Blocking body (vault reads may block; never on the actor).
            let (store, vault) = (self.store, self.vault)
            let failure: String? = await blocking.run {
                do { try store.reloadRedactorIfNeeded(vault: vault); return nil } catch { return "\(error)" }
            }
            if let failure { log("could not load secrets: \(failure)") }
            // Plan C Task C4c: concierge runs an earlier engine left open end now (their credentials with them); their requests
            // stay open until they expire.
            attempt { try store.endOrphanConciergeRuns(now: clock()) }
            // The data home lies outside every workspace and its private directories are 0700 (Task 3).
            let paths = self.paths
            let workspaces = try store.companies().map(\.workspacePath)
            try await blocking.tryRun { try DataHomeGuard.validate(paths: paths, workspacePaths: workspaces) }
            // Plan S step 0: neither the workspaces folder nor the data home is (in, or holds) a source tree it does not manage.
            try await blocking.tryRun { try SourceTreeGuard.validate(paths: paths, workspacePaths: workspaces) }
            // Fix round 1: a checkout below the workspaces folder no company uses is reported, never refused or touched.
            for warning in await blocking.run({ SourceTreeGuard.warnings(workspaces: paths.workspaces, managed: workspaces) }) {
                log("workspaces: \(warning)")
            }
            // One that cannot be made private (a link, a file) is logged, never followed; the owner sees it in the log.
            if let problem = await blocking.run({ () -> String? in
                do { try DataHomeGuard.lockDown(paths: paths); return nil } catch { return "\(error)" }
            }) { log("data home: \(problem)") }
            // Plan S Task S8 (spec §6.4.5 step 10): helper call dirs an earlier engine left (older than an hour), and every
            // quarantined one, go by descriptor.
            for problem in await blocking.run({ HelperClient.removeStaleCallDirs(home: paths.home) }) { log("helper call dirs: \(problem)") }
            // What an interrupted sandbox canary left (a crash mid-run): its throwaway company, tokens and run files, and (S7b
            // fix round 1, M6) its `dev.brahma.canary.*` jobs, plist and preference through the canary's cleanup transport.
            // Only with a gate: without one no canary of this engine ever ran.
            if let sandboxCanary {
                let userHome = sandboxEnvironment.userHome
                // S7b fix round 2 (M-a): the gate's canary is the `SandboxCanary` (the gate itself never is one).
                let cleanup = (sandboxCanary.canary as? SandboxCanary)?.cleanup
                for removed in await blocking.run({ SandboxCanary.sweepStale(paths: paths, userHome: userHome, cleanup: cleanup) }) {
                    log("removed a stale sandbox canary leftover: \(removed)")
                }
                // Plan S Task S7c (B14): the canary runs by itself for the shapes the running sandboxed companies use, before
                // any agent asks (nothing under the owner's stop).
                await canaryPrewarm()
            }
            // The shell prefix's backstop: only an unsandboxed process can read it (the sandbox denies the data home).
            if let sentinel = await blocking.run({ () -> String? in
                do { try Sentinel.write(paths: paths); return nil } catch { return "\(error)" }
            }) { log("could not write the sandbox sentinel: \(sentinel)") }
            // Plan X1 X1-42: the gateway shell-prefix area, once, before any turn; never re-established by this engine.
            if engineGateway != nil {
                let (area, home) = (gatewayPrefix, sandboxEnvironment.userHome)
                if let problem = await blocking.run({ area.establish(userHome: home) }) { log("gateway: \(problem)") }
            }
            // What an earlier engine's turns left behind (it crashed or was killed mid-turn): every recorded leader's session
            // and group, and every sandboxed process carrying a recorded turn's marker (B-I1).
            let records = self.turnRecordDirectory
            let leftovers = await blocking.run { () -> [String: TurnLeftovers] in
                var out: [String: TurnLeftovers] = [:]
                for agentId in TurnRecords.agentIds(in: records) {
                    out[agentId] = (try? TurnRecords.reap(agentId: agentId, in: records)) ?? TurnLeftovers(survivors: [-1])
                }
                return out
            }
            for (agentId, left) in leftovers where !left.killed.isEmpty || !left.survivors.isEmpty {
                log("an earlier engine's turn of agent \(agentId) left processes: killed \(left.killed), still running \(left.survivors)")
            }
            let now = clock()
            // T15 follow-up (Ruling 81): an earlier engine's presence reading (it died before its shutdown) is not this one's.
            clearOwnerPresence()
            attempt { try store.clearModelProbeBlocked() }   // what an engine before this one may have recorded (`Store.clearModelProbeBlocked`)
            recordGatewayStatus()    // Plan X1 Task 17: this engine's gateway, for the doctor
            _ = try store.recoverInterruptedTurns(now: now)
            try await recoverChecks(now: now)
            // Main smokes an earlier engine left running: merge runs at main queued again, the rest `error` (fix I1).
            try await recoverSmokes(now: now)
            // Releases and rollbacks an earlier engine left in progress end without running again (Task 8, builder-check 5).
            try await releaseExecutor.recover(now: now)
            try await recoverMerges()
            // The merge queue's journal: a batch an earlier engine left at some step is finished or abandoned before anything is
            // claimed (the queue also does this by itself before its first batch, and after the owner's stop).
            for company in try store.companies() { await mergeQueue.recover(company: company) }
            // The engine-owned pre-commit hook of every company workspace (Task 5a); a refusal is logged, never fatal.
            let companies = try store.companies()
            for failure in await blocking.run({ () -> [String] in
                companies.compactMap { company in
                    let layout = SandboxLayout(paths: paths, company: company, agentHandle: "engine")
                    let git = store.gitWorkspace(root: layout.workspace, companyId: company.id)
                    do { try CompanyHooks.install(layout: layout, git: git); return nil } catch {
                        store.tellIfOlderHooksRun(git: git, layout: layout, company: company, error: error, now: now)
                        return "\(company.name): \(error)"
                    }
                }
            }) { log("could not install the pre-commit hook: \(failure)") }
            // DB1-R11: a post-tool hook's pending taint a crash left (its turn never reached turn end) is recorded now.
            // The temporary files a killed hook left are swept first (DB1-R16 wave).
            if let failure = await blocking.run({ () -> String? in
                PendingTaint.sweepTemporaries(home: paths.home)
                defer { store.removeStaleSpares(home: paths.home) }
                do { try store.absorbPendingTaint(home: paths.home, now: now); return nil } catch { return "\(error)" }
            }) { log("could not record a leftover pending taint: \(failure)") }
            // A taint flag file a crash left marks its agent's lab (Task 10b, I2).
            if let failure = await blocking.run({ () -> String? in
                do { try store.markLabsForTaintFlags(home: paths.home, now: now); return nil } catch { return "\(error)" }
            }) { log("could not mark the labs of leftover taint flags: \(failure)") }
            // Brahma's built-in extensions (Task 10b), materialized read-only into every workspace; a refusal is logged.
            for failure in await blocking.run({ companies.compactMap { company -> String? in
                let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
                ExtensionTry.sweepStale(paths: paths, workspace: workspace, existing: ExtensionTry.existingNames(store), now: now)
                do { try BuiltinExtensions.materialize(workspace: workspace); return nil } catch { return "\(company.name): \(error)" }
            } }) { log("could not materialize the built-in extensions: \(failure)") }
            try SystemTimers.ensure(store: store, now: now, digestTime: store.ownerPrefs().digestHourMinute)
            ensuredTimerCompanies = Set(try store.companies().map(\.id))
            startWALShipping()
            // Plan S Task S10a: requests an earlier engine left are answered `unavailable`, then the pump starts.
            attempt { _ = try store.sweepStaleEngineRequests(now: now) }
            startRequestPump()
        }
    }

    /// Plan S Task S10a: starts the engine-request pump (once). Each pass that finds a pending request serves the waiting ones
    /// in a Blocking body (the store's helper; outside every turn's sandbox), at most `HelperPool.capacity` at a time.
    /// One tick of the request pump: `serveEngineRequests` (its deletes and sweep run whether or not a request waits).
    /// The failure's text, or nil.
    nonisolated static func engineRequestTick(_ store: Store, now: Date = Store.now()) -> String? {
        do { try store.serveEngineRequests(now: now); return nil } catch { return "\(error)" }
    }

    func startRequestPump() {
        guard requestPump == nil else { return }
        let (store, blocking) = (self.store, self.blocking)
        requestPump = Task.detached { [self] in   // scope-escape: the engine's request pump, cancelled at shutdown
            while !Task.isCancelled {
                // Every tick (S10a re-review): the old and future-dated rows go and stale work is swept even with nothing
                // pending; then whatever is pending is served.
                let failure: String? = await blocking.run { Self.engineRequestTick(store) }
                if let failure { log("engine requests failed: \(failure)") }
                do { try await Task.sleep(for: Self.engineRequestInterval) } catch { break }
            }
        }
    }

    /// Optional Litestream WAL shipping (Task 13b): while it is switched on and this engine runs (it holds the engine lock), litestream
    /// is supervised and restarted with backoff. Without litestream installed nothing starts; the doctor says so.
    func startWALShipping() {
        guard walShipper == nil, let config = try? store.walShipping() else { return }
        guard let litestream = backupTools.litestream else {
            log("WAL shipping is on but litestream is not installed")
            return
        }
        // The stored replica is checked again (a folder may since have become a link into the data home, or lost its drive).
        let workspaces = ((try? store.companies()) ?? []).map { URL(fileURLWithPath: $0.workspacePath, isDirectory: true) }
        do { _ = try WALShipping.validateReplica(config.replica, paths: paths, workspaces: workspaces) } catch {
            log("WAL shipping is on but not started: \(error)")
            // Never a silent stop (a replica refused since it was set, e.g. the home folder): the owner is told once a day.
            do { try BackupTargets.noticeOncePerDay(store: store, title: Self.walNotStartedTitle, body: "\(error)", now: clock()) } catch {
                log("the WAL shipping notice could not be recorded: \(error)")
            }
            return
        }
        do { try WALShipping.config(paths: paths, replica: config.replica) } catch {
            log("WAL shipping config could not be written: \(error)")
            return
        }
        let store = self.store, clock = self.clock
        let shipper = WALShipper(executable: litestream, paths: paths, tools: backupTools, sleeper: walSleeper, note: { [self] in log($0) },
                                 onPaused: { reason in
                                     // An unproven litestream for this database, or a child whose start could not be read (Task 9c fix
                                     // rounds 2 and 3): shipping stays paused and the owner is told once a day, in engine-written text.
                                     let notice = WALShipper.pausedNotice(reason)
                                     try? BackupTargets.noticeOncePerDay(store: store, title: notice.title, body: notice.body, now: clock())
                                 })
        walShipper = shipper
        shipper.start()
    }

    static let walNotStartedTitle = "WAL shipping not started"

    /// Stops the litestream supervisor and its child. Since Task 9c the shutdown does this as a bounded step of its own
    /// (`shutdown`, on a dedicated thread); this method remains for tests. Blocking for at most `WALShipper.stopGrace` + 2 s.
    public func stopWALShipping() {
        walShipper?.stop()
        walShipper = nil
    }

    deinit { walShipper?.stop() }

    /// Keeps the Mac awake while agents run (the owner's `preventSleep`); ended with the engine (`stopSleepPrevention`).
    nonisolated let sleepGuard: SleepGuard

    /// Ends caffeinate. Since Task 9c the shutdown does this as a bounded step of its own (`shutdown`); this method remains for tests.
    public func stopSleepPrevention() async { await sleepGuard.shutdown() }

    public func runningCount() -> Int { runningByCompany.values.reduce(0, +) }

    /// Child processes that are not turns: engine-run checks, merges, main smokes and releases in progress (a deploy's build,
    /// tools and provider CLI steps). They count against the same caps as turns.
    var otherChildren: Int { registry.otherChildren }

    /// Previews' child processes (running servers and starts in flight): against the safety cap only, never the plan tier's
    /// hard cap (`Scheduler.freeSlots(safetyOnly:)`, Task 3 fix I1).
    var previewChildren: Int { previewRunner.activeChildren }

    /// What keeps the Mac awake: turns, checks, merges and preview starts in flight; a preview server that is merely running
    /// does not (Task 3 fix I1).
    var awakeWork: Int { runningCount() + otherChildren + previewRunner.startsInFlight }

    nonisolated let backupTools: BackupTools
    nonisolated let walSleeper: WALShipper.Sleeper
    /// The litestream supervisor, while WAL shipping is on. Not part of `isIdle`: it runs for the engine's whole life.
    var walShipper: WALShipper?

    /// Plan R Task 9: why the service holds the engine (a suspend, an upgrade waiting), or nil. While set the tick's `held` is
    /// true: no turn is admitted or dispatched, and no check, merge, preview, smoke or release starts; work already running
    /// finishes. The service owns the reasons and passes their combined text (Task 16).
    package private(set) var serviceHold: String?

    /// The service's last change of the hold that arrived (`setServiceHold`).
    private var lastHoldChange: UInt64 = 0

    /// Sets or clears the service's hold (`serviceHold`); it applies from the next tick. `change` numbers the service's
    /// changes: one that arrives after a later one is dropped, so the newest stands.
    package func setServiceHold(_ reason: String?, change: UInt64? = nil) {
        if let change {
            guard change > lastHoldChange else { return }
            lastHoldChange = change
        }
        guard reason != serviceHold else { return }
        serviceHold = reason
        log(reason.map { "held by the service: \($0)" } ?? "the service's hold is cleared")
    }

    /// What an upgrade drains before the service restarts the engine (Task 16): turns, checks, merges, releases, concierge runs,
    /// main smokes and model probes in flight. The last three are also held from starting under the service hold (`held`), so
    /// a drain only waits for what was running when it began.
    package func drainableWork() -> Int {
        registry.drainable
    }

    /// The turns running now, per company (`HoldStatus.runningByCompany`; the service's status reads `gauges`).
    package func runningTurnsByCompany() -> [String: Int] { runningByCompany }

    /// This engine's limit on concurrently running blocking (git) bodies.
    let blocking: Blocking
    /// Marks this engine's tasks for `EngineGitGuard`.
    nonisolated let engineId: String

    /// Runs `body` as one of this engine's tasks (`EngineGitGuard.engine`); for the detached ones, which inherit no task-local.
    nonisolated func asEngine<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        try await EngineGitGuard.$engine.withValue(engineId, operation: body)
    }
    private var idleWaiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var nextIdleWaiter = 0

    /// Everything the engine owns that is in flight: the registry's 16 idle slots (`TaskRegistry.idleSlots`). (Whatever a tick
    /// would start next is started synchronously inside that tick, so nothing is "queued" outside these sets.)
    private var isIdle: Bool { registry.isIdle }

    private func resumeIdleWaitersIfIdle() {
        guard isIdle, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters; idleWaiters = [:]
        for (_, c) in waiters { c.resume() }
    }

    /// Every slot `isIdle` covers, by name: a keyed slot's keys, a single slot `running` or `idle` (review nit: none left out).
    func busyDescription() -> String {
        TaskRegistry.idleSlots.map { slot in
            let keys = registry.keys(owner: slot)
            return "\(slot.rawValue)=" + (slot.isKeyed ? "\(keys)" : keys.isEmpty ? "idle" : "running")
        }.joined(separator: " ")
    }

    private func idleWaiterTimedOut(_ id: Int) {
        guard let c = idleWaiters.removeValue(forKey: id) else { return }
        log("waitUntilIdle timed out; still running: \(busyDescription())")
        c.resume(throwing: OrchestratorError.idleTimeout(running: runningCount()))
    }

    /// The clock `waitUntilIdle`'s backstop runs on: awake time (`AwakeTime`, the suspending clock), which stands still while
    /// the Mac sleeps (as a check's timeout does). `Task.sleep(for:)` runs on the continuous clock, which counts the sleep: a
    /// wait that spans a system sleep then times out on wake with the engine's work merely frozen, not stuck.
    public static let idleBackstopClock: any Clock<Duration> = AwakeTime.clock

    /// Returns once no engine-owned work is in flight, woken by the work finishing (no polling). `timeout` is only a hang
    /// backstop, counted in awake time (`idleBackstopClock`): when it passes, the throw names (in the log) what is still running.
    public func waitUntilIdle(timeout: Duration) async throws {
        try await waitUntilIdle(timeout: timeout, clock: Self.idleBackstopClock)
    }

    /// `waitUntilIdle` with its backstop on `clock`.
    public func waitUntilIdle<C: Clock<Duration>>(timeout: Duration, clock: C) async throws {
        try await waitUntilIdleOnly(timeout: timeout, clock: clock)
        let offBlocking = EngineGitGuard.takeViolations(engine: engineId)
        if !offBlocking.isEmpty { throw OrchestratorError.gitOffBlocking(offBlocking) }
    }

    private func waitUntilIdleOnly<C: Clock<Duration>>(timeout: Duration, clock: C) async throws {
        if isIdle { return }
        let id = nextIdleWaiter; nextIdleWaiter += 1
        let backstop = Task { [weak self] in
            try? await clock.sleep(for: timeout)
            await self?.idleWaiterTimedOut(id)
        }
        defer { backstop.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            idleWaiters[id] = c
        }
    }

    /// Ticks until cancelled, then the bounded shutdown (`shutdown`): in-flight turns are cancelled and record their outcome,
    /// every preview is stopped alongside them, and nothing holds the exit past `shutdownBound`.
    public func runForever(interval: Duration = .seconds(1), shutdownBound: Duration = EngineShutdown.bound) async {
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(for: interval)
        }
        _ = await shutdown(bound: shutdownBound)
    }

    /// The engine is stopping (Plan 4a Task 9c). Every task in flight is cancelled (a turn's `claude` gets SIGTERM and, after
    /// `killGrace`, SIGKILL) and waited for; `previewRunner.stopAll()` (every preview's process group stopped, recorded `engine
    /// stopped`; the next engine starts them again), the runner's `waitForChildren`, litestream's stop (SIGTERM, then SIGKILL
    /// after the grace, on its own thread so it never blocks the actor) and caffeinate's run at the same time, all under one
    /// bound (`EngineShutdown.run`, fix round 1 I2: nothing runs before the clock starts). Past the bound the shutdown logs
    /// what was still running, by engine-written name (task kinds and engine ids only), kills every process group the engine
    /// recorded (`EngineShutdown.killEngineProcesses`, fix round 1 M1) and returns anyway. Returns those names (tests read them).
    /// Plan R Task 9 (ruled fix): the gate pass and the taint retry are among the tasks awaited, so none of their Store work
    /// runs on after this returns and the host closes the Store.
    /// Plan R Task 17: `package` so the service can stop an engine it built but never ran (crash recovery failed, or a stop
    /// came during it): the gateway, the tasks `start` spawned and the sleep guard end before the Store closes.
    @discardableResult
    package func shutdown(bound: Duration = EngineShutdown.bound) async -> [String] {
        let shipper = walShipper
        walShipper = nil
        var steps: [EngineShutdown.Step] = []
        if let shipper { steps.append(EngineShutdown.Step(name: "litestream") { await EngineShutdown.onThread { shipper.stop() } }) }
        steps.append(EngineShutdown.Step(name: "sleep guard") { [sleepGuard] in await sleepGuard.shutdown() })
        steps += registry.cancelForShutdown()   // every task of `TaskRegistry.shutdownSlots`, cancelled, one step each
        steps.append(EngineShutdown.Step(name: "previews") { [previewRunner] in await previewRunner.stopAll() })
        steps.append(EngineShutdown.Step(name: "turn children") { [runner] in await runner.waitForChildren() })
        if let gateway = engineGateway { steps.append(EngineShutdown.Step(name: "model gateway") { await gateway.stop() }) }
        let deadline = AwakeTime.deadline(after: bound)
        var left = await EngineShutdown.run(steps, bound: bound)
        // SVC-3 review (3): a task spawned while those ran (a cancelled turn's tail scheduling a canary) was refused, cancelled
        // and kept; each is awaited within what is left of the bound, and named past it.
        while case let late = registry.takeLateSpawns(), !late.isEmpty {
            let remaining = AwakeTime.now.duration(to: deadline)
            guard remaining > .zero else { left += late.map(\.name); break }
            left += await EngineShutdown.run(late, bound: remaining)
        }
        // T15 follow-up (Ruling 81): the presence reading is the running engine's; a stopped engine reads nobody, so `brahma
        // why`/status name no unattended hold once it is gone (the next engine reads the owner again on its first tick).
        clearOwnerPresence()
        attempt { try store.setGatewayStatus(nil) }   // Plan X1 Task 17: no engine, no gateway status
        if !left.isEmpty {
            let killed = EngineShutdown.killEngineProcesses(store: store, paths: paths)
            log("shutdown bound of \(EngineShutdown.seconds(bound)) passed; still running: \(left.sorted().joined(separator: ", ")); "
                + "killed \(killed.groups.terminated.count) recorded process group(s)\(killed.litestream.map { "; \($0)" } ?? ""); exiting anyway")
        }
        return left
    }

    /// Synchronous on the actor (no suspension points), so ticks never interleave with each other.
    public func tick() async {
        // Once the shutdown began nothing new starts: a nudge's tick may come late.
        guard !registry.isShuttingDown else { return }
        gauges.ticked(at: clock())
        EngineGitGuard.$engine.withValue(engineId) {
            do {
                try schedule(now: clock())
            } catch {
                log("tick failed: \(error)")
            }
        }
    }

    private func schedule(now: Date) throws {
        // The owner's emergency stop, first: running turns and checks are cancelled and nothing below admits anything.
        let stopped = try store.engineStopped()
        enforceStop(stopped, now: now)
        // Secrets another process added or removed: reloaded in the background (a Blocking body, non-interactive reads, with
        // backoff after failures); until then admission is held.
        let secretsPending = reloadSecretsIfDue()
        // Active time first, so everything below sees the same clock; then health, which may start or end a hold.
        try store.accrueActiveTime(now: now)
        try healthTick(now: now)
        // Fail closed on secrets: until every secret's value is loaded into the redactor (`Store.secretsHeld`), nothing that
        // would let an agent write text starts: no turn, check, merge or dispatch. The reload logged which secret failed.
        // Plan R Task 9: and while the service holds the engine (`setServiceHold`: a suspend or an upgrade waiting); nil without one.
        let held = try stopped != nil || store.engineHold() != nil || store.secretsHeld || secretsPending || serviceHold != nil
        let pressure = memory.current
        logPressure(pressure, now: now)
        // The owner's plan tier and weekly share apply from the next tick after they are changed.
        var cfg = config
        cfg.planTier = store.planTier()
        cfg.ownerReserve = 1 - store.weeklyShare()
        // Plan X1 Task 15: the owner-wide pacing preset caps model turns (every company and both auth routes together; checks,
        // merges, smoke runs and releases keep the engine's own caps: fix round 1) and, below, narrows the subscription's usage
        // gate; read every tick like the tier and the share.
        let preset = pacingPreset()
        cfg.turnCeiling = preset.concurrency
        let ownerZone = store.ownerTimeZone()
        let companies = try store.companies()
        // Ruling 23 + controller Ruling FW-1: the taint holds first, before any step below starts work. `taintHeld` is every
        // company a hold holds (memory and a fresh read of the store); when the store's holds can't be read, nothing that
        // ships or starts work (turns, dispatch, merges, releases) starts this tick (fail closed).
        let taintHolds = taintHoldTick(now: now)
        let taintHeld = taintHolds.held
        let taintUnknown = !taintHolds.readable
        // Turns, checks and merges in flight keep the Mac awake (and for a minute after the last one), if the owner allows it.
        sleepGuard.update(running: awakeWork, enabled: (try? store.ownerPrefs().preventSleep) ?? false, now: now)
        let calibration = try store.usageCalibration()
        // Ultra reservations a dead engine left open are released, charged in full (Task 14u), before they are counted.
        attempt { try store.releaseOrphanUltraReservations(now: now) }
        let reservedLE = store.openReservationLE()

        // Leases: reap the expired ones and killed holders' (removing their worktrees), sweep orphaned worktrees, and hand
        // ready items to idle individual contributors. Nothing here waits on git.
        let reaped = try store.reapLeases(now: now)
        // Handbook page leases past their active-time expiry, or of killed holders (Plan ML).
        attempt { try store.reapKBLeases(now: now) }
        leaseMaintenance(now: now, companies: companies, reaped: stopped == nil ? reaped : [], held: held)
        // Test-key uses whose lease or item status no longer carries them are closed (Task 4-wire; injection checks the
        // live lease and status as well).
        try store.sweepSecretUses(now: now)

        // A restore left its marker: re-adopt every repository's main (never waits on git). Held while the owner's stop holds.
        if stopped == nil { restoreMarkerTick(companies: companies) }

        // Sleeping agents whose debounced work notices have come due.
        attempt { try store.wakeDueNotices(now: now) }

        // Agents blocked on an item that is done go on. Before the reviews, whose turns put an old blocker back.
        attempt { try store.sweepItemWaiters(now: now) }

        // Pending reviews: blocked reviewers wake for them, paused reviewers' reviews are re-routed after a day.
        attempt { _ = try store.sweepReviews(now: now) }

        // Open asks: expiry, owner reminders, internal aging and paused-approver rerouting (company-active time).
        attempt { _ = try store.sweepAsks(now: now) }

        // Plan C Task C4c: open show requests past an active hour expire.
        for c in companies { attempt { _ = try store.sweepShowRequests(companyId: c.id, now: now) } }

        // Sprints (company-active time): timeboxes, then engine standups (system posts, no LLM turns, nobody wakes). Under
        // `conservative` pacing, a company with no landing since the owner's midnight gets no standup and no audit (Task 15).
        let idleRituals = idleRitualCompanies(preset, companies: companies, timeZone: ownerZone, now: now)
        attempt { _ = try store.enforceTimeboxes(now: now) }
        attempt { _ = try store.postStandups(now: now, skipping: idleRituals) }

        // Deadlocks and item aging, every `Liveness.scanInterval` company-active seconds (a frozen clock never rescans).
        for c in companies {
            let active = store.activeNow(companyId: c.id)
            guard active - (lastLiveness[c.id] ?? -.infinity) >= Liveness.scanInterval else { continue }
            lastLiveness[c.id] = active
            attempt { try store.sweepLiveness(companyId: c.id, now: now) }
        }

        // Company memory (Plan ML): new messages, items, asks, decisions, hand-offs and retros are indexed from restore-safe
        // cursors. Held by the owner's stop (caught up on resume) and while secrets are unloaded (ingest redacts, fail closed).
        if stopped == nil, !store.secretsHeld {
            for c in companies { attempt { try MemoryIngest.run(store: store, companyId: c.id, paths: paths, now: now) } }
        }
        // C3b: turns' gate requests (Ruling 48), answered outside every turn's sandbox, and every `shareSweepInterval` the
        // sweep of what a share made and never posted (Rulings 43 and 49: copies, snapshots, share refs); both run git, so
        // off the actor.
        gateTick(companies: companies.map(\.id), now: now)
        // The pack's handbook sections, once per company per engine start (companies made before Plan ML get theirs here).
        for c in companies where !handbookSkeletons.contains(c.id) {
            do {
                try store.ensureHandbookSkeleton(companyId: c.id, now: now)
                handbookSkeletons.insert(c.id)
            } catch {
                log("handbook skeleton for \(c.id) failed (retried next tick): \(error)")
            }
        }

        // Handbook refresh (Plan ML): every `AutoPages.interval` company-active seconds per company, the engine-rendered pages
        // and then the agent-readable `.brahma/kb` mirror. Held like ingest: by the owner's stop and while secrets are unloaded
        // (both redact). A failure leaves an activity line; a link planted in the mirror raises the engine-file alert. The
        // `.brahma/resources` mirror is swept with it (Task 6c): tampered files are put back from the vault.
        if !HandbookRefresh.isHeld(stopped: stopped != nil, secretsHeld: store.secretsHeld) {
            for c in companies {
                let active = store.activeNow(companyId: c.id)
                guard HandbookRefresh.isDue(active: active, last: lastHandbookRefresh[c.id]) else { continue }
                lastHandbookRefresh[c.id] = active
                // While the archive scan runs it does the reading: this sweep reads and writes nothing, it only takes out what
                // is due (a file a new secret may be in), and the company is swept by the scan after the ones before.
                let scanning = mirrorTask != nil
                let swept = HandbookRefresh.run(store: store, company: c, now: now, mirrorFault: nil, contentVault: ContentVault(paths: paths),
                                                archives: scanning ? .held : .later).resources
                if scanning || swept?.waiting.isEmpty == false { scanMirrorArchives(companyId: c.id) }
            }
        }

        // Audits of auto-merges (9c): every waiting sample is routed to an auditor (a cheap read when there is nothing to do).
        for c in companies where c.status == .running && !idleRituals.contains(c.id) {
            attempt { try store.scheduleAudit(companyId: c.id, now: now) }
        }

        // 1. Timed blockers that have expired.
        for a in try store.agents(states: [.blocked]) {
            let until: Date
            switch a.blocker {
            case .usageLimit(let u)?, .turnBudget(let u)?, .retry(let u, _)?: until = u
            default: continue
            }
            guard until <= now else { continue }
            attempt { try store.transition(agentId: a.id, to: .ready, now: now) { $0.state == .blocked && $0.blocker == a.blocker } }
        }

        // 1b. Timers that are due (jobs run detached; a `.turn` timer sends its agent a system DM).
        attempt { try timersTick(now: now, companies: companies) }

        // 1c. Phone alerts: a detached pass that sends what the delivery plan asks for (see `PushDispatcher`).
        pushTick(now: now)

        // 2. How many live agents each agent is holding up.
        let all = try store.agents()
        var blocking: [String: Int] = (try? store.blockingCounts()) ?? [:]
        for a in all where a.state != .killed {
            if case .agent(let id)? = a.blocker { blocking[id, default: 0] += 1 }
        }
        // A pending review or audit is the critical path for the reviewer: the item (and everything behind it) waits on it.
        for (id, n) in (try? store.pendingReviewCounts()) ?? [:] { blocking[id, default: 0] += n }

        // 3. Usage gate per company. The five-hour limits close a company to everyone and are persisted as blockers
        //    (their reset is a fact). The weekly pace is NOT persisted: it is re-evaluated every tick and applied in
        //    `select`, so raising the share, a company reserve or the plan tier reopens work at once and an agent that
        //    becomes critical-path is admitted without waiting for a stored blocker to expire.
        let info = try store.latestRateLimit()
        let dayStart = dayStartForTick()
        var decisions: [String: UsageDecision] = [:]
        var paceClosed = Set<String>()
        var paceStrict = Set<String>()
        // Plan X1 Task 14 (the plan's `UsageStep`): billing modes. `subscriptionDecisions` is the subscription's own gate (the
        // concierge's lane runs on it); `gatewayAgents` run on a provider key and are never held by the subscription's gate.
        var subscriptionDecisions: [String: UsageDecision] = [:]
        var gatewayAgents = Set<String>()
        let subscriptionAllowed = providerPolicyAllowsSubscription()
        // Ruling 80: the owner's presence, read once per tick (and recorded for `brahma why`/status when it changes).
        let ownerAway = readOwnerPresence(now: now)
        for c in companies {
            // Task 15: the preset's reserve (a floor under conservative and full), five-hour threshold and weekly burst.
            let reserve = preset.reserve(today: cfg.reserve(for: c))
            let parts = UsageGate.evaluateParts(info, mode: c.usageMode, now: now, reserve: reserve,
                                                openReservationLE: reservedLE, pctPerDollar5h: calibration.pctPerDollar5h,
                                                threshold: preset.fiveHourThreshold(c.usageMode), burst: preset.weeklyBurst)
            let readyHere = try store.agents(companyId: c.id, states: [.ready])
            let gatewayHere = gatewayAgentIds(company: c, agents: readyHere)
            gatewayAgents.formUnion(gatewayHere)
            subscriptionOpenByCompany[c.id] = subscriptionAllowed && parts.fiveHour == .open
            let policyClosure: UsageDecision = .closed(until: now.addingTimeInterval(Self.usageRetry))
            subscriptionDecisions[c.id] = subscriptionAllowed ? parts.fiveHour : policyClosure
            switch billingStep(company: c, fiveHour: parts.fiveHour, subscriptionAllowed: subscriptionAllowed, ownerAway: ownerAway,
                               now: now) {
            case .gatewayOpen:
                // api-key, or fallback on its key while the subscription is closed: open, no blocker, no pace (Ruling 20). A
                // subscription limit (or an earlier cap) holding its agents no longer does: they run on the key.
                // Only a fallback company's holds are the subscription's (an api-key company's are its caps', which keep to their reset).
                if c.billingMode == .fallback { releaseUsageHolds(companyId: c.id, now: now) }
                loggedPaceClosed.remove(c.id)
                // Task 15: the daily share never applies to a company on its key; its stored closure stays (fix round 3) and holds
                // again if the subscription reopens the same day.
                continue
            case .capReached(let until, let text):
                // A reached cap is the company's usage closure (`brahma why` and the activity line say which).
                decisions[c.id] = .closed(until: until)
                blockForUsage(company: c, agents: readyHere, skipping: gatewayHere, until: until, now: now, text: { _ in text })
                loggedPaceClosed.remove(c.id)
                continue
            case .policyOff:
                // Ruling 7b: no subscription turn anywhere. Not a usage limit (nothing is persisted): re-read every tick.
                decisions[c.id] = policyClosure
                if loggedPolicyClosed.insert(c.id).inserted {
                    attempt {
                        try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage,
                                                            text: "subscription turns are off by provider policy (brahma settings provider-policy)",
                                                            createdAt: now))
                    }
                }
                continue
            case .subscription:
                loggedPolicyClosed.remove(c.id)
                // Ruling 80: an unattended subscription company (owner away, no `--unattended` opt-in) is held at admission —
                // no agent is marked running, no turn row is written; the launch's `decideAuth` stays the backstop. Not a usage
                // limit (nothing is persisted on the agents). A fallback company whose key is open goes to its key
                // (`billingStep`); one whose key is capped or unusable reaches here and is held too (Ruling 81). Api-key companies
                // and the owner's concierge are unaffected.
                if Store.heldUnattended(c, ownerAway: ownerAway) {
                    decisions[c.id] = .closed(until: now.addingTimeInterval(Self.usageRetry))
                    if loggedUnattended.insert(c.id).inserted {
                        attempt {
                            try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage,
                                                                text: "paused: the owner is away; " + LaunchAuth.unattendedNudge(slug: c.slug),
                                                                createdAt: now))
                        }
                    }
                    continue
                }
                loggedUnattended.remove(c.id)
            }
            if case .closed(let gateUntil) = parts.fiveHour {
                decisions[c.id] = parts.fiveHour
                let until = Self.usageUntil(gateUntil, now: now)
                blockForUsage(company: c, agents: readyHere, skipping: gatewayHere, until: until, now: now) { stopped in
                    "usage gate closed (\(c.usageMode.rawValue) mode) until \(until.ISO8601Format()); \(stopped) agent(s) waiting"
                }
            }
            // Task 15: the daily share (conservative), the short-window guard: it closes every subscription turn of the company,
            // the critical path included, until the owner's midnight. Persisted (`dailyShareClosure`, Ruling 77): the one state
            // every reader shows, kept across restarts.
            if case .closed(let dayEnd) = dailyShareStep(company: c, preset: preset, info: info, reserve: reserve, dayStart: dayStart,
                                                         timeZone: ownerZone, now: now) {
                if case .closed(let earlier)? = decisions[c.id] { decisions[c.id] = .closed(until: max(earlier, dayEnd)) } else { decisions[c.id] = .closed(until: dayEnd) }
            }
            if case .closed(let paceUntil) = parts.pace {
                paceClosed.insert(c.id)
                // Past the owner's reserve nothing runs, not even the critical path.
                if let pace = UsageGate.pace(info, reserve: reserve, now: now, burst: preset.weeklyBurst), !pace.criticalPathExempt {
                    paceStrict.insert(c.id)
                }
                if loggedPaceClosed.insert(c.id).inserted {
                    let text = UsageGate.pace(info, reserve: reserve, now: now, burst: preset.weeklyBurst)?.text ?? "ahead"
                    attempt {
                        try store.appendEvent(ActivityEvent(
                            companyId: c.id, agentId: nil, turnId: nil, kind: .usage,
                            text: "weekly pace closed (\(text), \(Int((reserve * 100).rounded()))% reserved) until about \(paceUntil.ISO8601Format()); only work others wait on runs",
                            createdAt: now))
                    }
                }
            }
            if !paceClosed.contains(c.id) { loggedPaceClosed.remove(c.id) }
        }

        // 4. Per-agent turn budget over the last hour (infrastructure failures don't count).
        let hourAgo = now.addingTimeInterval(-Self.hour)
        for a in try store.agents(states: [.ready]) where try store.turnCount(agentId: a.id, since: hourAgo) >= cfg.turnBudgetPerHour {
            let oldest = try store.oldestTurnStart(agentId: a.id, since: hourAgo) ?? now
            attempt {
                try store.transition(agentId: a.id, to: .blocked, blocker: .turnBudget(until: oldest.addingTimeInterval(Self.hour)),
                                     now: now, if: { $0.state == .ready })
            }
        }

        // 5. Engine-run checks first (cheap, and they unblock reviews), then select and launch turns around them.
        startChecks(now: now, config: cfg, held: held, pressure: pressure, companies: companies)
        // 5a. The main guard (Plan 4a Task 3): for every company, `main` is where the queue left it, before the merge step.
        mainGuardTick(now: now, held: held, companies: companies)
        // Ruling 23 / FW-1: no merge of a company held for an unrecorded taint (its commits may read clean until the record is
        // written), and none at all while the holds can't be read.
        startMerges(now: now, config: cfg, held: held, pressure: pressure,
                    companies: taintUnknown ? [] : companies.filter { !taintHeld.contains($0.id) })
        // 5b. Previews (Plan L): one reconcile pass at a time, after the merge step.
        previewTick(held: held)
        // 5c. The smoke check on main (Plan L): queue a run for a new main, run queued ones one at a time per company.
        smokeTick(now: now, config: cfg, held: held, pressure: pressure, companies: companies)
        // 5d. Releases (Plan L): an approved deploy is carried out once, after the main smoke step.
        releaseTick(now: now, config: cfg, held: held, pressure: pressure,
                    companies: taintUnknown ? [] : companies.filter { !taintHeld.contains($0.id) })

        infraCooldown = infraCooldown.filter { $0.value > now }
        // Ruling 23: companies held because a turn's taint could not be recorded start no turn, dispatch or merge (`taintHeld`,
        // read at the top of the tick).
        let byId = Dictionary(uniqueKeysWithValues: companies.map { ($0.id, $0) })
        let ready = try store.agents(states: [.ready])
        // The holder of an item whose merge is running gets no work turn until the merge ends.
        let mergingHolders = (try? store.agentsLockedOutByMerges()) ?? []
        // Agents waiting for a sandbox canary get no slot (I1): otherwise they would win fair share every tick and be dropped
        // at launch, starving the Workspace and Full companies. From memory, no I/O.
        // Plan S Task S7c: every `canaryWatchSeconds` the canary keys are computed again; a changed key runs before anyone asks.
        canaryWatch()
        let canaryHeldIds = canaryTick(ready: ready, companies: byId)
        // Plan X1 Task 13 (Rulings 15, 68): the capability probe pass, right after the canary pass and before the candidates.
        modelProbeTick(now: now, held: held, taintUnknown: taintUnknown, taintHeld: taintHeld)
        let candidates = ready.compactMap { a -> Candidate? in
            guard !a.paused, tasks[a.id] == nil, !dispatching.contains(a.id), infraCooldown[a.id] == nil, !mergingHolders.contains(a.id),
                  !canaryHeldIds.contains(a.id), !taintUnknown, !taintHeld.contains(a.companyId), let c = byId[a.companyId] else { return nil }
            return Candidate(agent: a, company: c, blockingCount: blocking[a.id] ?? 0)
        }
        let selected = Scheduler.select(candidates: candidates, runningByCompany: runningByCompany, config: cfg,
                                        usage: { decisions[$0.id] ?? .open }, otherChildren: otherChildren,
                                        safetyOnly: previewChildren + conciergeTasks.count, pressure: pressure,
                                        held: held, paceClosed: paceClosed, paceStrict: paceStrict,
                                        ownerRequestAgentIds: (try? store.ownerRequestAgentIds()) ?? [], gatewayAgents: gatewayAgents)
        for agent in selected { launch(agent, now: now) }

        // 5e. Plan C Task C4c: the owner lane (the concierge), outside mode concurrency, under the gate, the hold, the stop and
        //     the safety cap.
        conciergeTick(cfg: cfg, decisions: subscriptionDecisions, paceStrict: paceStrict, held: held, pressure: pressure)

        // 6. Engine dispatch, after admission: only into the slots admission left over, and only for companies whose gate,
        //    pace and concurrency cap would let a new agent run. Leases are never reserved for agents admission would refuse.
        if !held, !taintUnknown {
            // Task 15: and only into the room the pacing preset's turn ceiling leaves.
            let free = min(Scheduler.freeSlots(config: cfg, running: runningCount(), otherChildren: otherChildren,
                                               safetyOnly: previewChildren + conciergeTasks.count,
                                               pressure: pressure, held: held),
                           Scheduler.turnRoom(config: cfg, runningTurns: runningCount()))
            var companyFree: [String: Int] = [:]
            for c in companies where c.status == .running && (decisions[c.id] ?? .open) == .open && !paceClosed.contains(c.id)
                && !taintHeld.contains(c.id) {
                companyFree[c.id] = max(cfg.modeCap(c.usageMode) - (runningByCompany[c.id] ?? 0), 0)
            }
            dispatchTick(now: now, companies: companies, skipping: Set(reaped.map(\.itemId)), freeSlots: free, companyFree: companyFree)
        }
        // 7. Plan X6a Task 5: measure's recorders, last: they read what this tick decided and change none of it. Under a stop
        //    too (a stopped company accrues nothing).
        measureTick(now: now, companies: companies, decisions: decisions, paceClosed: paceClosed, info: info,
                    reserve: preset.reserve(today: cfg.ownerReserve))
        // DB-1: planner statistics, at the engine's first tick and then every 6 hours of wall time.
        attempt { try store.optimizeIfDue(now: now) }
    }

    /// Starts the background redactor reload when one is due (never more than one at a time). Returns whether the redactor
    /// is behind the database, in which case admission is held this tick.
    private func reloadSecretsIfDue() -> Bool {
        let needed = (try? store.secretsReloadNeeded()) ?? true
        guard needed else { return false }
        if secretsTask == nil, (try? store.redactorReloadDue()) ?? false {
            let (store, vault, blocking) = (self.store, self.vault, self.blocking)
            secretsTask = Task.detached { [self] in
                let failure: String? = await blocking.run {
                    do { try store.reloadRedactorIfNeeded(vault: vault); return nil } catch { return "\(error)" }
                }
                if let failure { log("could not reload secrets: \(failure)") }
                await secretsReloadDone()
            }
        }
        return true
    }

    private func secretsReloadDone() { secretsTask = nil }

    /// Starts the pass that answers turns' gate requests when one is pending and none runs (Ruling 48). The helpers run under
    /// the owner's sandbox runner (`Orchestrator.gateArchives`), in this engine's process tree, never a turn's.
    private func gateTick(companies: [String], now: Date) {
        guard gateTask == nil else { return }
        let pending = (try? store.writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM gateRequest WHERE status = 'pending')") ?? false
        }) ?? false
        let sweep = lastShareSweep.map { now.timeIntervalSince($0) >= Self.shareSweepInterval || now < $0 } ?? true
        guard pending || sweep else { return }
        if sweep { lastShareSweep = now }
        let (store, paths, vault, blocking) = (self.store, self.paths, self.vault.nonInteractive(), self.blocking)
        gateTask = Task.detached { [self] in   // scope-escape: the engine's gate pass and share sweep
            let failures: [String] = await blocking.run {
                var failures: [String] = []
                if pending {
                    do {
                        try store.serveGateRequests(archives: { Orchestrator.gateArchives(store: store, paths: paths, companyId: $0) },
                                                    knownValues: { try store.knownSecretValues(companyId: $0, vault: vault) },
                                                    paths: paths, now: Store.now())
                    } catch { failures.append("gate requests failed: \(error)") }
                }
                if sweep {
                    for c in companies {
                        do { try store.sweepShareOrphans(companyId: c, paths: paths, now: now) } catch {
                            failures.append("share sweep of \(c) failed: \(error)")
                        }
                    }
                }
                return failures
            }
            for f in failures { log(f) }
            await gateDone()
        }
    }

    /// How often the tick sweeps what failed shares left (wall-clock seconds between passes).
    static let shareSweepInterval: TimeInterval = 60

    private func gateDone() { gateTask = nil }

    /// Sweeps a company's resource mirror once more off the actor, opening the archives (each in the sandboxed reader) and reading
    /// the large files the tick's sweep left waiting. Queued: one task sweeps every queued company in turn, one at a time, and
    /// stops at the engine's shutdown (`shutdown` cancels and awaits it) between two companies.
    private func scanMirrorArchives(companyId: String) {
        if !mirrorQueue.contains(companyId) { mirrorQueue.append(companyId) }
        guard mirrorTask == nil else { return }
        let (store, paths, blocking) = (self.store, self.paths, self.blocking)
        mirrorTask = Task.detached { [self] in   // scope-escape: the engine's scan of its own resource mirror
            while let next = await nextMirrorScan() {
                await next.willSweep?(next.companyId)
                // The time it is swept at, not the time it was queued at (the queue may be long).
                _ = await blocking.run { store.syncResourceMirror(companyId: next.companyId, contentVault: ContentVault(paths: paths), now: Store.now()) }
            }
        }
    }

    /// The next company `mirrorTask` sweeps; nil (and the task is over, in the same actor step) once none is queued or the task
    /// was cancelled.
    private func nextMirrorScan() -> (companyId: String, willSweep: (@Sendable (String) async -> Void)?)? {
        guard !Task.isCancelled, !mirrorQueue.isEmpty else {
            mirrorQueue = []
            mirrorTask = nil
            return nil
        }
        return (mirrorQueue.removeFirst(), mirrorScanWillSweep)
    }

    /// The engine's archive reader for gate requests: `unzip` and the PDF helper (`brahma-pdf` beside the engine's binary)
    /// under the owner's sandbox runner, each read in a fresh private vault temp directory. Where no sandbox or helper
    /// exists it refuses what it can't read (fail closed).
    public nonisolated static func gateArchives(store: Store, paths: BrahmaPaths, companyId: String) -> any ArchiveReader {
        let vault = Vault(paths: paths, companyId: companyId, content: ContentVault(paths: paths))
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return SandboxedUnzipReader(runner: Orchestrator.ownerSandboxRunner(store: store, paths: paths), scratch: { try vault.makeTempDir() },
                                    pdfHelper: SandboxedPDFReader.locate(executable: executable), helper: store.helper)   // S12: Office text
    }

    private func logPressure(_ level: MemoryPressure, now: Date) {
        guard level != lastPressure else { return }
        lastPressure = level
        let effect = level == .critical ? "paused" : level == .warning ? "limited" : "resumed"
        for c in (try? store.companies()) ?? [] {
            attempt {
                try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage,
                                                    text: "memory pressure \(level.rawValue): new turns \(effect)", createdAt: now))
            }
        }
    }

    private func launch(_ agent: Agent, now: Date) {
        // Waiting for a sandbox canary (Task 3): stays ready, no turn, until its key passed.
        if canaryHeld(agent) { return }
        // No empty turns: nothing to answer, no due notice, no review, no lease to keep working on. No process is started.
        if (try? store.hasActionableWork(agentId: agent.id)) == false {
            attempt { try store.transition(agentId: agent.id, to: .sleeping, now: now, if: { $0.state == .ready && !$0.paused }) }
            return
        }
        let started: (Agent, Turn)
        do {
            guard let s = try store.beginTurn(agentId: agent.id, now: now) else { return }
            started = s
        } catch {
            log("could not start turn for \(agent.id): \(error)")
            return
        }
        let (running, turn) = started
        runningByCompany[running.companyId, default: 0] += 1
        // The task inherits actor isolation, so it cannot run (or end) before this method returns.
        tasks[running.id] = Task {
            // The turn's supervision re-reads the owner's stop every second (`EmergencyStop.pollInterval`): a stop cancels the
            // turn even before the next tick sees it. Whichever ends first ends the other; the turn always runs to its record.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.performTurn(agent: running, turn: turn) }
                group.addTask { await self.waitForStop() }
                await group.next()
                group.cancelAll()
            }
            self.turnEnded(agentId: running.id, companyId: running.companyId)
        }
    }

    /// Runs on every exit path: `performTurn` never throws and runs to completion even when cancelled.
    private func turnEnded(agentId: String, companyId: String) {
        tasks[agentId] = nil
        let n = (runningByCompany[companyId] ?? 1) - 1
        runningByCompany[companyId] = n > 0 ? n : nil
    }

    // MARK: Turn (off the actor)

    /// A session change a turn needs (I2): decided while the turn is prepared, written only once it passed the sandbox gate.
    enum SessionChange { case forceFresh, reset }

    /// The MCP config path of the provisional request the sandbox gate compiles (the real file is written after the gate; the
    /// settings shape ignores strings).
    static let gateMCPPlaceholder = "/dev/null"

    private nonisolated func performTurn(agent: Agent, turn: Turn) async {
        var ctx: TurnContext?
        var state = TurnStreamState()
        var abortReason: String?
        var initModel: String?
        var sentRequest: TurnRequest?
        var lastInfo: RateLimitInfo?
        var failure: String?
        var runnerError: (any Error)?
        var worktreeUnavailable: WorktreeUnavailable?
        var isReview = false
        // The session this turn runs in, whether it resumed one, and what it ran with.
        var scope = SessionScope.base
        var wasResume = false
        var mounts: [ExtensionMount] = []
        var mountSetHash: String?
        var workingDirectory = ""
        var toolsKey = ""
        var usedModel = agent.model
        var keepModel = false
        var sawInit = false
        var plan: PlanWatch?
        var modeDecision: ModeDecision?
        var notLaunched: ModeNotLaunched?
        var sandboxUnverified = false
        // The one-use grants this turn spent, and whether its process started: a turn that spent grants and then did not
        // launch gives them back (I2).
        var spentGrants: [String] = []
        var launched = false
        // A leaseholder's work turn: continuity of its item's branch is checked at the start (the head must be the recorded one)
        // and the head is recorded again at the end (scan (a), Task 4-wire). `held`: continuity held at the start.
        var leaseHead: (git: GitWorkspace, item: WorkItem, held: Bool)?
        // Plan C2a: the head of every item branch the agent holds as the turn starts (where its turn-end taint record starts).
        var heldAtStart: [String: String] = [:]
        // P2 R4-3: every item the agent holds as the turn starts, from its leases (not git: an item whose branch head can't
        // be read then is held all the same) and the turn's own lease; the turn-end mark and record take each of them.
        var heldItemsAtStart: Set<String> = []
        // Task 10: the turn's taint (marked once, from the stream's backup path) and the workspace whose lab is recorded at the end.
        var taintMarked = false
        var recordedSources: Set<String> = []
        var labWorkspace: URL?
        // S30 (10b): the turn end could not write the lab mark: the session keeps its taint and its flag file.
        var labMarkUnwritten = false
        // S33 (10b): the lab's commits as the turn launches; its end records clean (after an owner's clear) only what is new.
        var labAtStart: Set<String>?
        // Task 14u: the Ultra run this turn was admitted for (reserved once it passed the sandbox gate), the watchdog's
        // agent-count kill, and the turn's leader (for its SIGINT).
        var ultraPlan: UltraPlan?
        var ultraReserved = false
        // Plan C Task C4c: a show turn's requests were taken, its session's earlier total, and its soft-cap stop.
        var showBound = false
        var showCostBefore = 0.0
        var showCapped = false
        var agentCapped = false
        var leaderPid: Int32?
        // Plan X1 Task 14: the turn's auth, its gateway token and prefix (ended after the run whatever happened), a refusal of
        // its auth at launch, and the last turn of the session it would resume (whose auth route it must share).
        var decided: DecidedAuth?
        var gatewayTurn: GatewayTurn?
        var authRefused: LaunchAuthRefused?
        var sessionLastTurnId: String?
        var gatewayTaintSeen = false
        do {
            guard let company = try store.company(id: agent.companyId) else { throw StoreError.notFound }
            labWorkspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
            // Nothing of the agent's earlier turns may still run, whatever the profile (M1): this turn waits for their sweep
            // and kills what they (or an earlier engine's) left before any of its own work.
            try await settleEarlierTurns(agent: agent, company: company, turnId: turn.id)
            let template = store.catalog.template(role: agent.role, pack: company.packId)
            let store = self.store
            // Plan C Task C4c: an owner's show request comes first: an itemless `.show` turn that handles only the request(s).
            let showRequests = try store.showRequestsAwaitingTurn(agentId: agent.id)
            let showTurn = !showRequests.isEmpty
            // A pending review is its own clean-context turn: no inbox, no notices, a fresh session.
            let review = showTurn ? nil : try await blocking.tryRun { try Self.prepareReview(store: store, agent: agent, company: company) }
            // Otherwise a batched audit of auto-merges (9c) is the same kind of clean-context turn.
            let audit = review == nil && !showTurn
                ? try await blocking.tryRun { try Self.prepareAudit(store: store, agent: agent, company: company) } : nil
            isReview = review != nil || audit != nil
            var turnPrompt = RenderedPrompt.empty
            var sent = agent
            // The company's profile for this role, under the engine's ceiling.
            let profile = turnProfile(agent: agent, company: company)
            // Read before its sandbox is built: a grant that comes while the turn is prepared is a change, should the turn have to wait.
            let builtFrom = profile == .sandboxed && sandboxCanary != nil ? try await waitSettings(agent: agent, company: company) : nil
            // Plan S Task S7c (B17): the owner's hold on claude updates, read once for this turn's `claude` (its build gate and
            // its Ultra probe use this value too, M4). A hold that cannot be read refuses the turn (S7c fix round 1, M2).
            let holdClaudeUpdates: Bool
            do { holdClaudeUpdates = try store.holdClaudeUpdates() } catch {
                throw SandboxRefusal(reason: "the owner's hold on claude updates could not be read (\(error)); the turn did not start")
            }
            // Plan S Task S7c (B17), before anything of the turn is consumed or created and before any `claude` of it starts
            // (S7c fix round 2, m2: Ultra's control probe below): under the owner's hold on claude updates a Workspace or Full
            // turn never runs on a CLI build without a canary pass (a sandboxed turn's key carries the build already).
            if profile != .sandboxed, let buildGate = sandboxCanary {
                try await requireBuildTested(gate: buildGate, agent: agent, company: company, held: holdClaudeUpdates)
            }
            var sandboxed: SandboxedTurn?
            // The system prompt is byte-stable per agent and role: the roster, items and times ride in the orientation.
            var systemPrompt = RolePrompt.prompt(agent: agent, company: company, template: template, sandboxed: profile == .sandboxed)
            // `ModePolicy.select` decides each turn's mode, model and effort from the role, the item's effective spec, the company's
            // usage mode and the pressure on the plan (design §3.2).
            let deciding = (try? store.askModelContext(agentId: agent.id)) ?? ModelContext()
            var kind = TurnKind.work
            workingDirectory = company.workspacePath
            var addDirs: [String] = []
            var cacheBreak: String?
            var slotModel: String?
            var slotTools: String?
            var sessionTokens = 0
            toolsKey = "work:" + template.companyTools.joined(separator: ",")
            var planDirectory: String?
            var facts: ItemModeFacts?
            var itemBudget = false
            // A session change this turn needs, decided here and written only once the turn passed the sandbox gate (I2): a
            // turn that does not launch keeps the agent's session.
            var sessionChange: SessionChange?
            var freshReason = "mounts changed"

            if let review {
                sent.sessionId = UUID().uuidString
                sent.sessionStarted = false
                systemPrompt = PromptBuilder.joined([systemPrompt, ReviewDigest.instructionsPrompt(worktree: review.worktree.path)], separator: "\n\n")
                turnPrompt = review.digest
                workingDirectory = review.worktree.path
                addDirs = [review.worktree.path]
                facts = try? store.itemModeFacts(itemId: review.item.id, holderId: nil)
                if profile == .sandboxed {
                    // The review runs in the reviewer's lab and reads the worktree (read-only).
                    let prepared = try await prepareSandbox(agent: agent, company: company, kind: .review, item: review.item, turnId: turn.id)
                    sandboxed = prepared
                    workingDirectory = prepared.scope.cwd.path
                    addDirs = prepared.scope.readOnlyDirs.map(\.path)
                }
            } else if let audit {
                sent.sessionId = UUID().uuidString
                sent.sessionStarted = false
                systemPrompt = PromptBuilder.joined([systemPrompt, AuditDigest.instructionsPrompt], separator: "\n\n")
                turnPrompt = audit.digest
                toolsKey = "audit"
                if profile == .sandboxed {
                    let prepared = try await prepareSandbox(agent: agent, company: company, kind: .audit, item: nil, turnId: turn.id)
                    sandboxed = prepared
                    workingDirectory = prepared.scope.cwd.path
                    addDirs = prepared.scope.readOnlyDirs.map(\.path)
                }
            } else {
                // Reads the item's recent commits (git): off the cooperative pool.
                let paths = self.paths
                var c = try await blocking.tryRun {
                    try TurnContext.load(store: store, paths: paths, agent: agent, company: company).redacted(by: store.redactor)
                }
                if showTurn {
                    // Plan C Task C4c: the request is the turn's only inbox content. No item, lease, notice or message is shown,
                    // and nothing is delivered (the rest waits for the next ordinary turn); the turn reads no relayed text.
                    c.item = nil; c.lease = nil; c.playbook = nil
                    c.inbox = []; c.inboxOverflow = 0; c.channelCounts = []; c.threadRoots = [:]; c.attachments = [:]
                    c.notices = []; c.collapsedNotices = 0; c.inboxItemIds = []; c.quietItemIds = []; c.noticeIds = []
                    c.pendingReviewCount = 0; c.newResources = []; c.askRelays = []; c.asksToDecide = []; c.asksToDecideCount = 0
                    c.relayedTaint = try store.importTaint(companyId: company.id)
                }
                let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
                var checkout: URL?
                var git: GitWorkspace?
                // A leaseholder works inside its item's worktree (with the shared `.brahma` directory); everyone else in the workspace.
                if c.lease != nil, let leased = c.item {
                    let g = store.gitWorkspace(root: workspace, companyId: company.id)
                    let wt = g.worktreePath(key: leased.key)
                    if g.needsWorktree(key: leased.key) {
                        let key = leased.key
                        do {
                            try await blocking.tryRun { try g.addWorktree(key: key) }
                            store.noteWorktreeSetupSuccess(companyId: company.id, now: clock())
                        } catch {
                            // Never run a leaseholder's turn outside its worktree: the turn does not start.
                            throw WorktreeUnavailable(itemId: leased.id, key: leased.key, reason: "\(error)")
                        }
                    }
                    await clearWorktreeFailures(itemId: leased.id)
                    workingDirectory = wt.path
                    addDirs = [wt.path, workspace.appending(path: ".brahma", directoryHint: .isDirectory).path]
                    checkout = wt
                    git = g
                    if c.lease?.agentId == agent.id {
                        // The branch must be where the engine left it (git, off the cooperative pool); a move outside the holder's
                        // turns flags the item and refuses its submits until a manager re-adopts it.
                        let now = clock()
                        let held = try await blocking.tryRun {
                            try store.checkBranchContinuity(item: leased, agent: agent, head: try g.head(of: g.branchRef(key: leased.key)), now: now)
                        }
                        leaseHead = (g, leased, held)
                    }
                }
                heldAtStart = await blocking.run { store.leaseHeads(agentId: agent.id, workspace: workspace) }
                heldItemsAtStart = Set(heldAtStart.keys)
                if let lease = c.lease, lease.agentId == agent.id { heldItemsAtStart.insert(lease.itemId) }
                do { heldItemsAtStart.formUnion(try store.leases(agentId: agent.id).map(\.itemId)) } catch {
                    self.log("could not read the leases \(agent.name) holds at turn start: \(error)")
                }
                // Only work updates to read and nothing to answer: a notice-only turn (cheapest model for `auto` agents). A
                // leaseholder's updates are its work, so its turns stay work turns.
                if c.onlyNotices, c.lease == nil { kind = .notice }
                if showTurn { kind = .show }
                scope = kind == .notice ? .base : c.scope
                if scope != c.scope {
                    c.recentSummaries = (try? store.recentTurnSummaries(agentId: agent.id, scope: scope)) ?? []
                    c.summariesOmitted = (try? store.recentTurnSummariesTainted(agentId: agent.id, scope: scope)) ?? 0
                }
                if let itemId = scope.itemId {
                    // A leaseholder's failed checks and review rejections may raise the item's floor before this turn picks
                    // its rung (design §3.3), so the fix turn already runs at it.
                    if c.lease != nil, let g = git {
                        // Its `nameStatus` diffs are git: off the cooperative pool.
                        let now = clock()
                        await blocking.run { self.escalate(itemId: itemId, agent: agent, git: g, now: now) }
                    }
                    facts = try? store.itemModeFacts(itemId: itemId, holderId: c.lease?.agentId ?? agent.id)
                    itemBudget = c.lease?.agentId == agent.id && c.lease?.itemId == itemId
                        && facts.map { Self.budgetApplies($0.item) } == true
                }

                // Plan-first (design §2.4): only on a clean worktree, so the write barrier can tell. The selection is the mode
                // policy's (compiled only once probe V-4 passed); tests may force it.
                var planGit: (head: String, barrier: GitWorkspace.PlanBarrier)?
                if kind == .work, let leased = c.item, let git, let checkout,
                   planSelector.map({ $0(agent, leased, company) })
                    ?? ModePolicy.select(modeInputs(kind: .work, agent: agent, company: company, template: template, deciding: deciding,
                                                    facts: facts, hasItem: true, itemBudget: itemBudget, sessionModel: nil,
                                                    sessionTokens: 0)).planFirst {
                    let key = leased.key
                    planGit = await blocking.run { () -> (head: String, barrier: GitWorkspace.PlanBarrier)? in
                        guard (try? git.isDirty(in: checkout)) == false, let head = try? git.headCommit(in: checkout),
                              let barrier = try? git.planBarrier(key: key, in: checkout) else { return nil }
                        return (head, barrier)
                    }
                }
                if let leased = c.item, let git, let checkout, let (head, barrier) = planGit,
                   let dir = Self.planDirectory(workspace: workspace, key: leased.key, store: store, companyId: company.id) {
                    kind = .plan
                    planDirectory = dir.path
                    // A plan turn reads the code (its working directory) and writes only into the plans directory.
                    addDirs = [dir.path]
                    toolsKey = "plan:" + template.companyTools.joined(separator: ",")
                    plan = PlanWatch(git: git, worktree: checkout, preHead: head, itemId: leased.id, key: leased.key, directory: dir,
                                     barrier: barrier)
                }

                // The extension parts this turn mounts (Task 5a): the pack's suggestions, the company's overrides and the agent's
                // extension grants, rehashed; their declared egress joins the scope below. Blocking (it hashes the trees).
                let mountKind = kind, mountItemId = scope.itemId
                mounts = try await blocking.tryRun {
                    let grants = GrantResolver.inputs(try store.activeGrants(agent: agent, itemId: mountItemId, kind: mountKind))
                    return try ExtensionLibrary.mounts(company: company, role: agent.role, agent: agent, grants: grants, profile: profile,
                                                       kind: mountKind, store: store, paths: paths, now: self.clock())
                }
                // A sandboxed turn runs where its scope says (the item worktree for a leaseholder, the plans directory for a plan
                // turn, else the lab), computed before the session is chosen so its stored cwd is the one the turn uses.
                if profile == .sandboxed {
                    let prepared = try await prepareSandbox(agent: agent, company: company, kind: kind,
                                                            item: checkout != nil ? c.item : nil, turnId: turn.id,
                                                            extraDomains: ExtensionLibrary.agentNetwork(mounts))
                    sandboxed = prepared
                    workingDirectory = prepared.scope.cwd.path
                    addDirs = prepared.scope.readOnlyDirs.map(\.path)
                    toolsKey += "|sandboxed"
                }

                // The mount set is frozen per session (Task 5a): a different set on this turn forces a fresh session, never --resume.
                var slot = try store.sessionSlot(agent: agent, scope: scope)
                mountSetHash = ExtensionLibrary.mountSetHash(mounts)
                if slot.started, (slot.mountSetHash ?? ExtensionLibrary.mountSetHash([])) != mountSetHash {
                    // Decided as the fresh slot `forceFreshSession` leaves; written after the gate (`sessionChange`).
                    sessionChange = .forceFresh
                    slot.started = false; slot.cwd = nil; slot.model = nil; slot.tools = nil; slot.endedAt = nil
                    slot.lastTurnId = nil; slot.mountSetHash = nil
                }
                // Warm-only resume: a cold or large session starts over with the role card, the orientation and Continuity.
                slotModel = slot.model
                slotTools = slot.tools
                sessionLastTurnId = slot.lastTurnId
                let transcript = store.sessionTranscriptTokens(turnId: slot.lastTurnId)
                let decision = SessionPolicy.decide(
                    started: slot.started, storedCwd: slot.cwd, cwd: workingDirectory, endedAt: slot.endedAt,
                    tokens: transcript, now: clock())
                switch decision {
                case .resume:
                    sent.sessionId = slot.sessionId
                    sent.sessionStarted = true
                    wasResume = true
                    sessionTokens = transcript ?? 0
                case .fresh(let reason):
                    // A reset is written after the gate (`sessionChange`), which then sets the new session id.
                    if reason != .new, sessionChange == nil { sessionChange = .reset }
                    sent.sessionId = slot.sessionId
                    sent.sessionStarted = false
                    c.fresh = true
                    slotModel = nil
                    slotTools = nil
                }
                if showTurn {
                    // The request's text is gated against the stored values (fail closed: an unreadable vault fails the turn).
                    let (companyId, vault) = (company.id, self.vault)
                    let known = try await blocking.tryRun { try store.allKnownSecretValues(companyId: companyId, vault: vault) }
                    turnPrompt = TurnDigest.showPrompt(c, requests: showRequests, gate: GlobalSearch.TextGate(knownValues: known))
                } else {
                    turnPrompt = TurnDigest.prompt(c, agent: agent, company: company)
                }
                ctx = c
            }

            // The model of an (agent, item) session is fixed after its first work turn; the effort may vary.
            let fixedModel = wasResume && scope.itemId != nil && review == nil ? slotModel : nil
            var inputs = modeInputs(kind: review != nil ? .review : audit != nil ? .audit : kind, agent: agent, company: company, template: template,
                                    deciding: deciding, facts: facts, hasItem: review != nil || scope.itemId != nil,
                                    itemBudget: review == nil && itemBudget, sessionModel: fixedModel, sessionTokens: sessionTokens)
            // Task 14u: the item's approved Ultra run is admitted (eligible, every hard gate, a fresh get_usage) or refused.
            let ultra = await ultraPreflight(kind: review != nil ? .review : audit != nil ? .audit : kind, itemBudget: review == nil && itemBudget,
                                             facts: facts, inputs: inputs, agent: agent, company: company, profile: profile,
                                             relayedTaint: ctx?.relayedTaint != nil, holdClaudeUpdates: holdClaudeUpdates)
            if showTurn { inputs.showDirectRefsOnly = showRequests.allSatisfy { store.showCandidatesAreDirect($0, company: company) } }
            inputs.ultraTrigger = ultra.trigger
            inputs.ultra = ultra.plan?.admission
            inputs.ultraRefusal = ultra.refusal
            ultraPlan = ultra.plan
            var mode = ModePolicy.select(inputs)
            if review != nil, inputs.reviewSpendCapped, let f = facts {
                attempt { try store.noteReviewSpendCap(item: f.item, now: clock()) }
            }
            if let refusal = mode.refusal { throw ModeNotLaunched(reason: refusal, overBudgetItem: nil) }
            if !mode.launch, review == nil {
                throw ModeNotLaunched(reason: mode.reason, overBudgetItem: scope.itemId)
            }
            var model = mode.model
            // The model the mode policy picked (its class is the auth decision's); an explicit Anthropic route may replace the
            // turn's model with its own (Plan X1 Task 14, fix round 1).
            var selectedModel = mode.model
            sent.model = model
            usedModel = model
            modeDecision = mode
            // An explicit escalation to Opus re-pins the session's model; otherwise an item session keeps the one it has.
            keepModel = scope.itemId != nil && agent.model == "auto" && !mode.cacheBreak
            if wasResume {
                var changes: [String] = []
                if let old = slotModel, old != model { changes.append("model \(old) -> \(model)") }
                if let old = slotTools, old != toolsKey { changes.append("tools changed") }
                if !changes.isEmpty { cacheBreak = changes.joined(separator: "; ") }
            }
            /// Task 14u: the turn re-selects without a fan-out shape it may not use after all (its canary key, a refused
            /// reservation, taint found at launch); everything chosen from the decision follows it.
            func adopt(_ i: ModeInputs) throws {
                inputs = i
                mode = ModePolicy.select(inputs)
                if !mode.launch, review == nil { throw ModeNotLaunched(reason: mode.reason, overBudgetItem: scope.itemId) }
                model = mode.model
                selectedModel = mode.model
                sent.model = model
                usedModel = model
                modeDecision = mode
                keepModel = scope.itemId != nil && agent.model == "auto" && !mode.cacheBreak
                applyRoutedModel()
            }
            /// The turn runs `m` (a re-decided auth's model, `Orchestrator.turnModel`).
            func useModel(_ m: String) {
                mode.model = m
                model = m
                sent.model = m
                usedModel = m
                modeDecision = mode
            }
            /// Plan X1 Task 14 (fix round 1): the subscription turn of an explicit `anthropic/<model>` route runs that model
            /// (`LaunchAuth` checked it against the allowlist): `--model <model>`.
            func applyRoutedModel() {
                guard let routed = decided?.auth.subscriptionModel, mode.model != routed else { return }
                mode.model = routed
                model = routed
                sent.model = routed
                usedModel = routed
                modeDecision = mode
            }
            func dropUltra(_ why: String) throws {
                ultraPlan = nil
                var i = inputs
                i.ultra = nil
                i.ultraRefusal = why
                try adopt(i)
            }

            // The turn's request; `mcpConfigPath` is the one string not known before the gate (the shape ignores strings).
            let settingsFile = SettingsFile.path(paths: paths, agentId: agent.id)
            func turnRequest(mcpConfigPath: String) throws -> TurnRequest {
                // Plan O gate fix round 2: the last gate on what the agent reads (its inbox, items, check output, summaries): a
                // row stored before its value was a secret, or before the gate read its encoding, was never redacted. No turn
                // is admitted before the secrets are loaded (`Store.secretsHeld`).
                var request = TurnRequest(
                    agent: sent, company: company, prompt: turnPrompt.redacted(by: store.redactor),
                    appendSystemPrompt: systemPrompt.redacted(by: store.redactor),
                    mcpConfigPath: mcpConfigPath,
                    workingDirectory: workingDirectory, profile: profile, addDirs: addDirs,
                    environment: ["BRAHMA_AGENT_ID": agent.id, "BRAHMA_HOME": paths.home.path,
                                  "BRAHMA_WORKSPACES": paths.workspaces.path])
                request.kind = review != nil ? .review : audit != nil ? .audit : kind
                request.holdClaudeUpdates = holdClaudeUpdates
                request.mounts = mounts.map(\.url)
                request.planDirectory = planDirectory
                request.mode = mode
                request.hookExecutable = mcpExecutable
                request.turnRecordDirectory = turnRecordDirectory
                request.expectations = turnExpectations(agent, company)
                    ?? TurnProfileCompiler.expectations(for: mode, agents: store.recordedBuiltinAgents())
                request.expectations?.extensions = Set(mounts.map(\.id))
                // The settings travel in a file only the engine can read or write (`<runDir>/<agentId>.settings.json`, 0600).
                request.settingsFilePath = settingsFile.path
                // Task 10: every turn records its taint through the PostToolUse hook; the pre-tool hook reads it back.
                request.postToolHook = TaintPolicy.postToolHook(executable: mcpExecutable, database: paths.database.path, agentId: agent.id)
                request.taintFlagFile = TaintFlag.url(home: paths.home, agentId: agent.id)?.path
                request.taintDatabase = paths.database.path
                // Task 14u: a Task turn keeps its web tools only once F7-agents passed for this CLI build.
                request.taskWebTools = passedProbeGates(.sandboxedTask, fingerprint: probeFingerprint()).contains("F7-agents")
                if let sandboxed {
                    request.sandbox = sandboxed.scope
                    request.shellPrefix = sandboxed.shellPrefix.path
                    request.containmentMarker = sandboxed.marker
                } else if profile == .workspace {
                    request.deniedPaths = try workspaceDeniedPaths(company: company, agent: agent)
                }
                return request
            }
            // Plan X1 Task 14: the turn's auth (`LaunchAuth.decide`), before anything of it is consumed or created. A refusal
            // throws (the canary's wait, a probe queued, or `LaunchAuthRefused`).
            func decide() async throws {
                decided = try await decideAuth(agent: agent, company: company, model: selectedModel,
                                               request: try turnRequest(mcpConfigPath: Self.gateMCPPlaceholder),
                                               gate: profile == .sandboxed ? sandboxCanary : nil, builtFrom: builtFrom)
            }
            try await decide()
            // Ultra is the subscription's (its reservation counts in the five-hour window): a gateway turn runs the computed rung.
            if decided?.auth.route == .gateway, ultraPlan != nil {
                try dropUltra("Ultra runs on the subscription only")
                try await decide()
            }
            applyRoutedModel()
            let authRoute = decided?.auth.route ?? .subscription
            // The per-launch sandbox gate (Task 3, I2), before anything of the turn is consumed or created: no one-use grant
            // spent, no session reset, no credential, no MCP file. The shape is the one this turn would run with (a gateway
            // turn's is its own, `+gateway`).
            let gate = profile == .sandboxed ? sandboxCanary : nil
            // Task 14u: a fan-out shape (Task, Ultra) runs only once its own canary key passed. Until then this turn falls back
            // to the computed rung without it (the shape's canary is asked for in the background); the agent never waits on it.
            // Run again after any later re-selection (fix round 2, N1): a computed rung that fans out falls back the same way.
            func settleFanOut() async throws {
                guard let gate else { return }
                for _ in 0..<2 {
                    guard let launch = CanaryShape.launch(mode) else { break }
                    let settings = TurnProfileCompiler.profile(for: try turnRequest(mcpConfigPath: Self.gateMCPPlaceholder)).settings
                    if await fanOutVerified(gate: gate, settings: settings, launch: launch, company: company) { break }
                    if mode.workflow != nil { ultraPlan = nil }
                    try adopt(Self.withoutFanOut(inputs, launch: launch))
                }
            }
            try await settleFanOut()
            var gatedShape: String?
            if let gate {
                let settings = TurnProfileCompiler.profile(for: try turnRequest(mcpConfigPath: Self.gateMCPPlaceholder)).settings
                try await requireSandboxVerified(gate: gate, settings: settings, agent: agent, company: company, launch: CanaryShape.launch(mode),
                                                 auth: authRoute, builtFrom: builtFrom)
                gatedShape = Self.canaryShapeKey(settings, launch: CanaryShape.launch(mode), auth: authRoute)
            }
            // The turn launches: its one-use grants are spent now, never by a turn that does not run. A turn that does not
            // launch after all gives them back (`spentGrants`, below).
            if var prepared = sandboxed, !prepared.grants.isEmpty {
                let asked = prepared.grants.count
                try await consumeSandboxGrants(&prepared, agent: agent, company: company, item: prepared.item, turnId: turn.id)
                spentGrants = prepared.grants.map(\.id)
                sandboxed = prepared
                addDirs = prepared.scope.readOnlyDirs.map(\.path)
                // A grant lost meanwhile rebuilt the scope: its shape is gated again before anything else is created.
                if prepared.grants.count != asked, let gate {
                    let settings = TurnProfileCompiler.profile(for: try turnRequest(mcpConfigPath: Self.gateMCPPlaceholder)).settings
                    try await requireSandboxVerified(gate: gate, settings: settings, agent: agent, company: company,
                                                     launch: CanaryShape.launch(mode), auth: authRoute, builtFrom: builtFrom)
                    gatedShape = Self.canaryShapeKey(settings, launch: CanaryShape.launch(mode), auth: authRoute)
                }
            }
            // Task 14u: the admitted Ultra run is reserved now (its approval consumed, the item's budget raised by its cap once,
            // its extra slots held), and its digest line names who approved it.
            // The count gates are judged again in the reserving transaction (S28): a run that lost a race runs the computed rung.
            let promptBeforeUltra = turnPrompt
            if let plan = ultraPlan, mode.workflow != nil, let itemId = scope.itemId {
                do {
                    try await reserveUltraRun(plan, turnId: turn.id, company: company, itemId: itemId)
                    ultraReserved = true
                    if let w = mode.workflow {
                        // Plan S Task S13: the Ultra line is engine text appended to the built digest.
                        var b = PromptBuilder()
                        b.include(turnPrompt)
                        b.blank()
                        b.line(UltraDigest.text(w))
                        turnPrompt = b.build()
                    }
                } catch let refusal as UltraRefusal {
                    try dropUltra(refusal.reason)
                    try await settleFanOut()
                }
            } else {
                ultraPlan = nil
            }
            // Fix round 1, I2: gate 10 again, right before anything of the launch is created. The taint this turn takes at launch
            // (what a tainted session wrote, the fan-out pre-taint while V-1 is unproven) or the session already has refuses the
            // run: its reservation is released uncharged (the approval kept) and the computed rung runs; its shape is gated again
            // by the backstop below.
            if ultraReserved, let plan = ultraPlan {
                let probe = TurnProfileCompiler.profile(for: try turnRequest(mcpConfigPath: Self.gateMCPPlaceholder))
                var fanOut = Set(probe.tools ?? probe.allowedTools)
                fanOut.insert("Workflow")
                let closed = await isClosed(probe.settings, route: authRoute, agent: agent, item: sandboxed?.item)
                let preTainted = TaintPolicy.preTaint(tools: fanOut, closed: closed, hookVerified: await postToolGateVerified())
                let flagged = TaintFlag.url(home: paths.home, agentId: agent.id).map(TaintFlag.exists) ?? true
                    || HookCalls.left(home: paths.home, agentId: agent.id)
                let stored = ((try? store.agent(id: agent.id)) ?? nil)?.sessionTainted ?? true
                if ctx?.relayedTaint != nil || preTainted || flagged || stored {
                    await endUltraRun(plan, turnId: turn.id, companyId: company.id, launched: false)
                    ultraReserved = false
                    turnPrompt = promptBeforeUltra
                    try dropUltra("the session read outside content")
                    try await settleFanOut()
                }
            }
            // Plan X1 Task 14: a re-selection since the decision (Ultra dropped, fan-out left out) that changed the model's class
            // is decided again; an auth other than the one gated does not launch (retried shortly). Task 15 fix-in: a subscription
            // decision that stays on the subscription is adopted, with the new class's routed model (or the policy's own).
            if let d = decided, ModelClass.of(family: ModelAllowlist.family(selectedModel)) != d.decisionClass {
                let retry = LaunchAuthRefused(reason: "the turn's model changed after its auth was decided; it is retried",
                                              until: clock().addingTimeInterval(EngineHealth.infraCooldown))
                guard let c = ModelClass.of(family: ModelAllowlist.family(selectedModel)), let again = Self.redecided(d, class: c) else {
                    throw retry
                }
                decided = again
                if again.auth != d.auth { useModel(Self.turnModel(policy: selectedModel, auth: again.auth)) }
            }
            // A gateway turn's isolated config dir, checked before every gateway turn (Ruling 63): a link or a planted file refuses
            // the turn or quarantines the dir (a new one has no session).
            var gatewayConfig: GatewayConfigDir.Prepared?
            if authRoute == .gateway { gatewayConfig = try GatewayConfigDir.prepare(paths: paths, agent: agent, store: store, now: clock()) }
            // Rulings 62, 63: a session never crosses auth routes, and a new or quarantined gateway config dir holds none: such a
            // turn starts a fresh session with the hand-off note (Continuity), never --resume.
            if wasResume, review == nil, audit == nil {
                let last = try sessionLastTurnId.flatMap { try store.turn(id: $0) }
                let lastRoute = last?.authRoute.flatMap(AuthRoute.init(rawValue:)) ?? .subscription
                let why: String? = gatewayConfig?.needsFreshSession == true ? "new gateway config dir"
                    : lastRoute != authRoute ? "auth route changed (\(lastRoute.rawValue) to \(authRoute.rawValue))" : nil
                if let why {
                    sessionChange = .forceFresh
                    freshReason = why
                    wasResume = false
                    sent.sessionStarted = false
                    cacheBreak = nil
                    if var c = ctx, !showTurn {
                        c.fresh = true
                        ctx = c
                        turnPrompt = TurnDigest.prompt(c, agent: agent, company: company)
                        if ultraReserved, let w = mode.workflow {
                            var b = PromptBuilder()
                            b.include(turnPrompt)
                            b.blank()
                            b.line(UltraDigest.text(w))
                            turnPrompt = b.build()
                        }
                    }
                }
            }
            // The session change decided above, now that the turn launches.
            switch sessionChange {
            case .forceFresh?:
                try store.forceFreshSession(agentId: agent.id, itemId: scope.itemId, reason: freshReason, now: clock())
                try store.applyPendingSessionReset(agentId: agent.id, turnId: turn.id, scope: scope)
                sent.sessionId = try store.sessionSlot(agent: try store.agent(id: agent.id) ?? agent, scope: scope).sessionId
            case .reset?:
                try store.resetSession(agentId: agent.id, scope: scope)
                sent.sessionId = try store.sessionSlot(agent: try store.agent(id: agent.id) ?? agent, scope: scope).sessionId
            case nil:
                break
            }
            // A reason an earlier turn left (Task 10's taint reset, B-M12): only a turn of its own scope takes it. Review and audit
            // turns run in throwaway sessions and leave it pending.
            if review == nil, audit == nil, sessionChange != .forceFresh {
                try store.applyPendingSessionReset(agentId: agent.id, turnId: turn.id, scope: scope)
            }

            let turnToken: String
            if let review {
                try store.setTurnContext(turnId: turn.id, kind: .review, itemId: review.item.id)
                turnToken = try store.issueTurnCredential(turnId: turn.id, kind: "review", itemId: review.item.id)
            } else if let audit {
                try store.bindAuditTurn(turnId: turn.id, agentId: agent.id, itemIds: audit.itemIds)
                turnToken = try store.issueTurnCredential(turnId: turn.id, kind: "audit")
            } else {
                // A blocker kept for a review turn that did not come, or left by a crash, is not this turn's to end in.
                if kind != .show, let stale = agent.requestedBlocker { try store.dropRequestedBlocker(stale, agentId: agent.id) }
                if kind != .work || scope.itemId != nil { try store.setTurnContext(turnId: turn.id, kind: kind, itemId: scope.itemId) }
                if let cacheBreak { try store.setTurnCacheBreak(turnId: turn.id, cacheBreak) }
                // A plan turn's server offers the read-mostly surface: its credential says so.
                // The mode's quotas ride on the credential row; `brahma mcp` enforces them from there.
                turnToken = kind == .plan
                    ? try store.issueTurnCredential(turnId: turn.id, kind: "plan", itemId: scope.itemId, quotas: mode.quotas)
                    : try store.issueTurnCredential(turnId: turn.id, quotas: mode.quotas)
            }
            try store.setTurnMode(turnId: turn.id, decision: mode)
            var request = try turnRequest(
                mcpConfigPath: try MCPConfig.write(paths: paths, executable: mcpExecutable, agent: agent, turnToken: turnToken,
                                                   git: engineGit, reviewItem: review?.item.key, audit: audit != nil,
                                                   environment: mcpEnvironment))
            // The test keys the holder took with `use_secret` (Task 4-wire): only a work turn on the leased item, applied by the
            // runner after `ChildEnvironment`'s drop step; a plan, review, audit or notice turn gets none. Read after the sandbox
            // gate (a read, nothing consumed), never part of the gated shape.
            // Never on an Ultra turn (fix round 2, N5): its workflow agents share the parent's environment and MCP server.
            if kind == .work, mode.workflow == nil, let leased = leaseHead?.item {
                request.secrets = try store.injectableSecrets(agentId: agent.id, itemId: leased.id)
            }
            // Plan X1 Task 14: a gateway turn's token (its grant), shell prefix (Workspace/Full), claude proxy and launch. The token
            // is the turn's second credential; it ends with the turn (`endGatewayTurn`, below, whatever happened).
            if let d = decided, d.auth.route == .gateway, let dir = gatewayConfig?.url {
                try beginGatewayTurn(d, request: &request, turnId: turn.id, itemId: review?.item.id ?? scope.itemId, configDir: dir,
                                     made: &gatewayTurn)
            }
            // Ruling 74: a gateway decision never launches without its gateway launch (never on the owner's login).
            guard authRoute != .gateway || request.gateway != nil else {
                throw LaunchAuthRefused(reason: "the gateway turn could not be prepared", until: clock().addingTimeInterval(EngineHealth.infraCooldown))
            }
            var compiled = TurnProfileCompiler.profile(for: request)
            if let g = request.gateway {
                // The settings the runtime compiles for the gateway (aliases, the config dir's and prefix area's deny rules, no
                // WebFetch preflight): strings only, so the shape is the one gated.
                ClaudeGatewayCompile.settings(&compiled.settings, g,
                                              prefixArea: request.profile != .sandboxed ? gatewayPrefix.established?.area.path : nil)
            }
            if request.profile == .sandboxed { request.expectations?.allowedTools = Set(compiled.tools ?? []) }
            // Backstop: the shape that runs is the shape that was gated (they differ only if a string-free field changed).
            if let gate, Self.canaryShapeKey(compiled.settings, launch: CanaryShape.launch(mode), auth: authRoute) != gatedShape {
                try await requireSandboxVerified(gate: gate, settings: compiled.settings, agent: agent, company: company,
                                                 launch: CanaryShape.launch(mode), auth: authRoute, builtFrom: builtFrom)
            }
            // Whether the turn is closed is found here, once, from the settings it will run with: a change of the company's network
            // while it runs changes neither them nor this. In a closed company a turn that has a network all the same is marked.
            var closed = await isClosed(compiled.settings, route: authRoute, agent: agent, item: sandboxed?.item)
            if company.networkClosed, sandboxed != nil, !compiled.settings.hasNoNetwork {
                try markTaintedOrFlag(agent: agent, source: TaintPolicy.closedCompanySource)
                taintMarked = true
            }
            // Plan L Task 14 (fix round 1, S1): every turn of an imported company the owner has not trusted (work, plan, review,
            // audit) reads the imported tree, so it is tainted at launch with the import's source, wherever it was scheduled from.
            if let imported = try store.importTaint(companyId: company.id) {
                try markTaintedOrFlag(agent: agent, source: imported)
                taintMarked = true
            }
            // Pre-taint (Task 10, F4): a turn that can fan out is tainted at launch until this CLI build passed V-1 (PostToolUse
            // fires for sub-agent and workflow calls), unless it has no network and no web tools.
            var builtins = Set(compiled.tools ?? compiled.allowedTools)
            if compiled.settings.enableWorkflows == true { builtins.insert("Workflow") }
            if !builtins.isDisjoint(with: ["Task", "Agent", "Workflow"]) {
                let verified = await postToolGateVerified()
                if TaintPolicy.preTaint(tools: builtins, closed: closed, hookVerified: verified) {
                    try markTaintedOrFlag(agent: agent, source: TaintPolicy.preTaintSource)
                    taintMarked = true
                }
            }
            // I2: the turn reads what a tainted session wrote (a message, a work notice, the item's hand-off or review notes).
            if !taintMarked, let relayed = ctx?.relayedTaint {
                try markTaintedOrFlag(agent: agent, source: relayed)
                // O19 final review: every ask relay the turn reads is a source of its own (the decide exemption reads all).
                for more in ctx?.askRelays ?? [] where more != relayed { try markTaintedOrFlag(agent: agent, source: more) }
                taintMarked = true
            }
            // S19: a review or audit of marked work is tainted at launch too (its verdict tool stays exempt).
            if !taintMarked, let review, review.untrusted {
                try markTaintedOrFlag(agent: agent, source: "relayed: \(review.item.key) under review")
                taintMarked = true
            }
            if !taintMarked, let audit, audit.untrusted {
                try markTaintedOrFlag(agent: agent, source: TaintPolicy.auditRelaySource)
                taintMarked = true
            }
            // What the post-tool hook falls back on when the disk is full. No room for it now: nothing the turn reads could be
            // recorded, so it starts tainted.
            let home = paths.home
            if !(await blocking.run { HookCalls.prepare(home: home, agentId: agent.id) }) {
                try markTaintedOrFlag(agent: agent, source: TaintPolicy.uncheckedSource)
                taintMarked = true
            }
            // Ruling 45: a tainted turn's grant loses every provider-side tool for good.
            if let g = gatewayTurn, taintMarked || agent.sessionTainted { engineGateway?.registry.markTainted(g.token) }
            // A turn marked at its launch is an open one. The hook of a closed one is told so, in the request and the settings alike.
            closed = closed && !taintMarked
            if closed {
                request.postToolHook = TaintPolicy.postToolHook(executable: mcpExecutable, database: paths.database.path, agentId: agent.id,
                                                                closed: true)
                compiled = TurnProfileCompiler.profile(for: request)
            }
            let settingsText = try TurnProfileCompiler.settingsJSON(compiled)
            try await blocking.tryRun { try SettingsFile.write(settingsText, to: settingsFile) }
            await canaryGatePassed(agentId: agent.id)
            // A review session is never recorded as the agent's own.
            var sessionMarked = wasResume || review != nil || audit != nil
            sentRequest = request
            if let labWorkspace {
                let (store, handle, companyId) = (self.store, agent.name, agent.companyId)
                labAtStart = await blocking.run {
                    LabProvenance.commitSet(store: store, workspace: labWorkspace, handle: handle, companyId: companyId)
                }
            }
            // Plan C Task C4c: the show turn takes its requests (and their DMs) as it starts; its session's cost so far is what
            // its soft cap is measured past (the CLI's total is cumulative over `--resume`).
            if showTurn {
                try store.bindShowTurn(turnId: turn.id, agentId: agent.id, requestIds: showRequests.map(\.id))
                showBound = true
                showCostBefore = wasResume ? store.sessionCostBefore(sessionId: sent.sessionId, turnId: turn.id) : 0
            }
            let showCalibration = showTurn ? ((try? store.usageCalibration()) ?? UsageCalibration()) : UsageCalibration()
            // Leaving the loop early (`break`) drops the stream, which terminates the child process.
            do {
                events: for try await event in runner.run(request) {
                    launched = true
                    state.apply(event)
                    // Ruling 45 (fix round 1): the sync PostToolUse hook's taint flag (the real taint event) takes every provider-side
                    // tool from the turn's grant for good, as soon as the stream moves after it.
                    if let g = gatewayTurn, !gatewayTaintSeen,
                       TaintFlag.url(home: paths.home, agentId: agent.id).map(TaintFlag.exists) ?? true
                        || HookCalls.left(home: paths.home, agentId: agent.id) {
                        engineGateway?.registry.markTainted(g.token)
                        gatewayTaintSeen = true
                    }
                    switch event {
                    case .initialized(_, let reported):
                        sawInit = true
                        initModel = reported
                        if !sessionMarked {
                            try store.markSessionStarted(agentId: agent.id, scope: scope, cwd: workingDirectory, model: model, tools: toolsKey,
                                                         mountSetHash: mountSetHash)
                            sessionMarked = true
                        }
                    case .initInfo(let info):
                        if let why = TurnAudit.initViolation(info, expectations: request.expectations) {
                            abortReason = why
                            break events
                        }
                    case .rateLimit(let info):
                        // A garbled event parses as "unknown"; saving it would close the gate for everyone. A gateway turn's is
                        // never the subscription's (Plan X1 Task 14): ignored.
                        guard info.status != "unknown", gatewayTurn == nil else { continue }
                        lastInfo = info
                        try store.saveRateLimit(info)
                    case .spawned(let pid):
                        leaderPid = pid
                        try store.setTurnPid(turnId: turn.id, pid: pid)
                    case .taskProgress:
                        // Task 14u, the watchdog's agent-count kill: past the variant's distinct workflow agents the turn is
                        // stopped (SIGINT to its leader, then its whole group as the stream is dropped) and charged its cap.
                        if let w = mode.workflow, state.workflowAgentIds.count > w.variant.agentKill {
                            agentCapped = true
                            Self.interruptLeader(leaderPid)
                            break events
                        }
                    case .sandboxNote(let text):
                        try store.appendEvent(ActivityEvent(companyId: agent.companyId, agentId: agent.id, turnId: turn.id,
                                                            kind: .error, text: text, createdAt: clock()))
                    case .result(let r) where showTurn:
                        // Plan C Task C4c: a show turn past its soft cap (`ShowTurnCaps.softCap5h` of 5H) is stopped.
                        if let total = r.costUSD,
                           ShowCost.share5h(max(0, total - showCostBefore), calibration: showCalibration) > ShowTurnCaps.softCap5h {
                            showCapped = true
                            break events
                        }
                    case .toolCall(let name, let input):
                        // The backup taint path (Task 10): every tool call, the sub-agents' and workflow agents' included. Every
                        // source is recorded, not only the first (2d): a verdict's exemption depends on all of them.
                        let companyId = agent.companyId
                        if let source = TaintPolicy.source(toolName: name, toolInput: input, closed: closed, publisher: { id in
                            (try? store.extensionPublisher(companyId: companyId, extId: id)) ?? nil
                        }), recordedSources.insert(source).inserted {
                            try markTaintedOrFlag(agent: agent, source: source)
                            taintMarked = true
                            if let g = gatewayTurn { engineGateway?.registry.markTainted(g.token) }
                        }
                    case .toolUse(let name, _):
                        // Company tools log their own event from the MCP server.
                        guard !name.hasPrefix("mcp__company__") else { continue }
                        try store.appendEvent(ActivityEvent(companyId: agent.companyId, agentId: agent.id, turnId: turn.id,
                                                            kind: .toolUse, text: "@\(agent.name) \(name)", createdAt: clock()))
                    default:
                        break
                    }
                }
            } catch {
                runnerError = error
                // The line may have held any call: the session counts as one that read outside content, and its transcript, which
                // holds the line too, is not resumed (a review's session never is).
                if case .unreadableOutput? = error as? TurnError {
                    attempt { try markTaintedOrFlag(agent: agent, source: TaintPolicy.unreadableOutputSource) }
                    if !isReview { attempt { try store.requestFreshSession(agentId: agent.id) } }
                }
                throw error
            }
        } catch let e as WorktreeUnavailable {
            worktreeUnavailable = e
        } catch let e as ModeNotLaunched {
            notLaunched = e
        } catch is SandboxNotVerified {
            sandboxUnverified = true
        } catch let e as LaunchAuthRefused {
            authRefused = e
        } catch {
            failure = String(describing: error)
        }
        // Plan X1 Task 14: the gateway turn is over: its token ends and its shell prefix goes.
        if let g = gatewayTurn { endGatewayTurn(g) }
        // The runner stopped the child it had just spawned because no exact record could name it (its start time unreadable,
        // or its leader record unwritable). Its `.spawned` event made it look launched, but the turn never ran (Task 9c fix
        // round 4): for every account it was not launched. Its one-use grants are given back, an Ultra turn gets no charge
        // floor and keeps its approval, and the item is charged nothing. Taint and the lab still treat it as launched (fail
        // closed: a process did exist).
        let unrecorded: Bool
        switch runnerError as? TurnError {
        case .startNotRecorded?, .leaderNotRecorded?: unrecorded = true
        default: unrecorded = false
        }
        let ran = launched && !unrecorded
        if !ran, !spentGrants.isEmpty {
            let ids = spentGrants
            attempt { try store.restoreGrants(ids: ids) }
            log("@\(agent.name)'s turn did not start: its one-use grants were given back")
        }

        let now = clock()
        // The last result of the turn (the usage of all of them added up).
        let result = state.result
        // Only a rejection or overage is a limit; `allowed_warning` (any window) is not.
        let limited = lastInfo.map(UsageGate.isHardLimit) ?? false
        let end: TurnEnd
        // Set where the turn ends on the fixed infrastructure delay with no infrastructure class (a missing worktree, a turn
        // that could not be recorded): the delay outlives `noteOutcome` (it would otherwise retry on the very next tick).
        var infraDelayed = false
        // The hold for an active usage limit; HTTP 429 with no rejecting rate-limit event records one so the gate closes for
        // every company.
        func noteUsageLimit() -> Date {
            let until = Self.usageUntil(limited ? lastInfo?.resetsAt : nil, now: now)
            // A gateway turn's 429 (the gateway busy, a provider's own limit) is never the subscription's (Plan X1 Task 14).
            if !limited, gatewayTurn == nil {
                attempt {
                    try store.saveRateLimit(RateLimitInfo(status: "rejected", resetsAt: until, rateLimitType: nil,
                                                          isUsingOverage: false, fiveHourUtilization: nil,
                                                          sevenDayUtilization: nil, observedAt: now))
                }
            }
            return until
        }
        if sandboxUnverified {
            // Nothing was started: the agent is ready again with no penalty and waits for the canary (`canaryHeld`).
            end = .interrupted()
        } else if authRefused != nil {
            // Plan X1 Task 14: the turn's auth was refused at launch (nothing started, no penalty): the agent waits for the reason
            // to pass (below, after the turn is recorded).
            end = .interrupted()
        } else if let notLaunched {
            // Nothing was started. The no-launch rule blocks the item over budget (its lease goes back, the manager is told) and
            // the agent is ready again with no penalty; a model outside the allowlist is the owner's to fix.
            if let itemId = notLaunched.overBudgetItem {
                attempt { try store.blockOverBudget(itemId: itemId, agentId: agent.id, now: now) }
                end = .interrupted()
            } else {
                if agent.consecutiveFailures == 0 {
                    attempt {
                        try EngineAlerts.raise(store: store, text: "@\(agent.name)'s turns do not start: \(notLaunched.reason). Set an "
                                               + "allowed model (haiku, sonnet, opus or auto).", now: now, reason: "model-pin",
                                               scope: .company(agent.companyId))
                    }
                }
                end = .failed(notLaunched.reason)
            }
        } else if let unavailable = worktreeUnavailable, unavailable.review {
            // A reviewer holds no lease: the missing worktree is an undecided review attempt (three of them escalate), and the
            // agent waits out the short fixed infrastructure delay. The engine's own fault: the owner hears of it.
            store.noteWorktreeSetupFailure(companyId: agent.companyId, what: "the worktree of \(unavailable.key) for its review",
                                           error: WorktreeSetupError(reason: unavailable.reason), now: now)
            attempt { try store.noteReviewWorktreeFailure(itemId: unavailable.itemId, agentId: agent.id, reason: unavailable.reason, now: now) }
            await setInfraCooldown(agentId: agent.id, until: now.addingTimeInterval(EngineHealth.infraCooldown))
            infraDelayed = true
            end = .interrupted()
        } else if let unavailable = worktreeUnavailable {
            // Not the agent's fault and nothing ran: back to ready after the short fixed infrastructure delay. After
            // `maxWorktreeFailures` in a row the lease is given back instead of retrying for its whole lifetime. The engine's
            // own fault: the owner hears of it.
            store.noteWorktreeSetupFailure(companyId: agent.companyId, what: "the worktree of \(unavailable.key) for @\(agent.name)'s turn",
                                           error: WorktreeSetupError(reason: unavailable.reason), now: now)
            if await noteWorktreeFailure(itemId: unavailable.itemId) >= Self.maxWorktreeFailures {
                await clearWorktreeFailures(itemId: unavailable.itemId)
                attempt {
                    try store.appendEvent(ActivityEvent(
                        companyId: agent.companyId, agentId: agent.id, turnId: turn.id, kind: .error,
                        text: "@\(agent.name) turn not started: the worktree of \(unavailable.key) is missing and could not be created "
                            + "(\(Self.maxWorktreeFailures) tries): \(unavailable.reason); lease released",
                        createdAt: now))
                    try store.releaseLease(itemId: unavailable.itemId, agentId: agent.id,
                                           note: "the worktree could not be created", now: now)
                }
            } else {
                log("worktree of \(unavailable.key) unavailable for @\(agent.name): \(unavailable.reason)")
            }
            await setInfraCooldown(agentId: agent.id, until: now.addingTimeInterval(EngineHealth.infraCooldown))
            infraDelayed = true
            end = .interrupted()
        } else if Task.isCancelled {
            end = .interrupted(partial: result)
        } else if abortReason != nil {
            end = .interrupted()
        } else if agentCapped || showCapped {
            end = .interrupted(partial: result)
        } else if unrecorded {
            // Nothing ran: the runner killed the child it had just spawned because no exact record could name it (Task 9c fix
            // rounds 3 and 4). The engine's fault, not the agent's: `interrupted`, so no charge to the agent or the item (no
            // failure count, no backoff, the lease kept, nothing spent: `ran` above). It is retried after the short fixed
            // infrastructure delay, never on the next tick, and after `maxUnrecordedTurns` in a row the owner is alerted.
            let why = if case .startNotRecorded? = runnerError as? TurnError {
                "the start time of its process could not be read, so the engine could not record it"
            } else {
                "the engine could not write the record of its process"
            }
            attempt {
                try store.appendEvent(ActivityEvent(
                    companyId: agent.companyId, agentId: agent.id, turnId: turn.id, kind: .error,
                    text: "@\(agent.name)'s turn was stopped before it ran: \(why); it is retried in "
                        + "\(Int(EngineHealth.infraCooldown)) s",
                    createdAt: now))
            }
            await setInfraCooldown(agentId: agent.id, until: now.addingTimeInterval(EngineHealth.infraCooldown))
            infraDelayed = true
            end = .interrupted()
        } else if case .interrupted? = runnerError as? TurnError {
            // SIGTERM, or killed with background work pending (even after an early result): not the agent's doing.
            end = .interrupted(partial: result)
        } else if case .timedOut? = runnerError as? TurnError {
            // The engine's own wall clock killed it (even after an early result, with background work still pending): never a
            // success. Under an active usage limit it is held until the reset (not the agent's fault); otherwise it failed like
            // any other timeout (normal backoff) and its usage is still booked and budgeted.
            if limited || (result?.apiErrorStatus == 429 && gatewayTurn == nil) {
                end = .usageLimited(until: noteUsageLimit(), summary: result?.text)
            } else {
                end = .failed(failure ?? "timed out", nil, partial: result)
            }
        } else if case .unreadableOutput(let reason)? = runnerError as? TurnError {
            // Killed at a line that is not decoded: never a success, even after an early good result.
            end = .failed(reason, nil, partial: result)
        } else if let r = result, !r.isError {
            // A completed turn always counts, even if it also hit the limit: re-running it would repeat its posts.
            end = .succeeded(r, usageHold: limited ? Self.usageUntil(lastInfo?.resetsAt, now: now) : nil)
        } else if let r = result, r.stopReason != nil {
            // A controlled stop (`--max-turns`, `--max-budget-usd`) is the engine's own cap, decided before the infrastructure
            // classifier ever sees the text: not infra, no backoff, counted in the item's usage and judged normally.
            end = .capped(r, usageHold: limited ? Self.usageUntil(lastInfo?.resetsAt, now: now) : nil)
        } else if gatewayTurn != nil, result?.apiErrorStatus == 429 {
            // Plan X1 Task 14 (fix round 1): a gateway turn's 429 (the gateway busy, a provider's own limit) is never a usage limit:
            // the turn failed and the agent backs off as after any failure.
            end = .failed("the model gateway answered 429 (busy or the provider's rate limit): \(result?.text ?? "")", nil, partial: result)
        } else if result?.apiErrorStatus == 429 || limited {
            end = .usageLimited(until: noteUsageLimit(), summary: result?.text)
        } else if let failure {
            // Only the runner's launch error is classifiable; a timeout or "exited without a result" carries stderr.
            var input: InfraInput?
            if let runnerError, !(runnerError is TurnError) { input = InfraInput(text: failure, status: nil) }
            end = .failed(failure, input, partial: result)
        } else if let r = result {
            end = .failed(r.text ?? r.subtype, InfraInput(text: r.text ?? "", status: r.apiErrorStatus, subtype: r.subtype), partial: r)
        } else {
            end = .failed("claude exited without a result")
        }

        // A plan turn must not have changed the worktree: the engine checks and resets before anything else looks at it (git,
        // off the cooperative pool).
        if let plan { await blocking.run { self.finishPlanTurn(plan, agent: agent, end: end, now: now) } }
        // The holder's own commits of this turn become the recorded head when they descend from it (or a submit the engine
        // accepted recorded a new one); a rewrite that was not submitted in this turn flags the branch instead. Only when
        // continuity held at the start, and only while the agent still holds the lease (git, off the cooperative pool).
        if let leaseHead, leaseHead.held {
            let (store, git, key) = (self.store, leaseHead.git, leaseHead.item.key)
            await blocking.run {
                do {
                    guard let head = try git.head(of: git.branchRef(key: key)) else { return }
                    try store.recordTurnEndHead(item: leaseHead.item, agent: agent, head: head,
                                                isDescendant: { try git.isAncestor($0, of: head) }, now: now)
                } catch { self.log("could not record the head of \(key): \(error)") }
            }
        }

        // Plan C2a: a turn of a session that read outside content records the commits it made on every item branch it touched
        // (rulings 4 and 6: what it held as it started, everything it claimed during the turn, even released since, and what it
        // holds now; `recordTurnTaints`). The taint is the session's now (ML's `currentTaint`, so a resumed turn that read
        // nothing itself still counts; unreadable: tainted), read before any fresh-session reset below. Git, off the
        // cooperative pool.
        // Ruling 23 (final wave B1): a record that could not be written holds the company (`holdForTaint`, below).
        // DB1-R11: what the post-tool hook could not record (the database's schema was not its build's) becomes the session's
        // taint first, so everything below reads it. A failure falls back to the flag file (fail closed).
        if launched {
            let (store, paths, ended) = (self.store, self.paths, now)
            if let failure = await blocking.run({ () -> String? in
                do { try store.absorbPendingTaint(home: paths.home, agentId: agent.id, now: ended); return nil } catch {
                    TaintFlag.write(home: paths.home, agentId: agent.id, source: TaintPolicy.hookErrorSource)
                    return "\(error)"
                }
            }) { log("@\(agent.name)'s pending taint could not be recorded (\(failure)); its session is flagged tainted") }
        }
        var taintSource: String?
        var taintRecorded = true
        if launched {
            let (store, paths, turnId, started, leasedItem) = (self.store, self.paths, turn.id, heldAtStart, leaseHead?.item.id)
            let held = Array(heldItemsAtStart)
            let (latch, markItems) = (taintHoldLatch, !isReview)
            (taintSource, taintRecorded) = await blocking.run { () -> (String?, Bool) in
                let source: String?
                do { source = try store.currentTaint(agentId: agent.id, paths: paths) } catch { source = "session" }
                guard let source else { return (nil, true) }
                let complete = store.recordTurnTaints(companyId: agent.companyId, agentId: agent.id, turnId: turnId, heldAtStart: started,
                                                      heldItemsAtStart: held, leasedItemId: leasedItem, source: source, now: now)
                // M-2: held the instant the record failed, before any `await` could let the actor start another turn.
                if !complete {
                    latch.insert(TaintHold(turnId: turnId, companyId: agent.companyId, agentId: agent.id, heldAtStart: started,
                                           heldItemsAtStart: held, leasedItemId: leasedItem, source: source, markItems: markItems,
                                           createdAt: now))
                }
                return (source, complete)
            }
            store.refHooks.afterTurnTaintRecord?()
        }

        // Plan C4b (controller ruling): every launched turn records the commits it made on the item branches it held or claimed
        // (`recordTurnCommits`), the only source of commit authorship. Git, off the cooperative pool.
        if launched {
            let (store, turnId, started) = (self.store, turn.id, heldAtStart)
            await blocking.run {
                store.recordTurnCommits(companyId: agent.companyId, agentId: agent.id, turnId: turnId, heldAtStart: started, now: now)
            }
        }

        // A resumed session that no longer exists: it is reset and the agent is ready again at once (no penalty). The next
        // turn starts a fresh session. A fresh session that is "not found" again is an ordinary failure.
        var sessionLost: SessionScope?
        if case .failed(let text, _, _) = end, wasResume, !isReview,
           Self.isSessionNotFound([text, failure, result?.text].compactMap { $0 }.joined(separator: "\n")) {
            sessionLost = scope
        }
        // An infrastructure failure puts the agent on its fixed cooldown before the turn is recorded, so there is no
        // moment at which it is `ready` and eligible again.
        if case .failed(_, let input?, _) = end, EngineHealth.classify(input) != .none {
            await setInfraCooldown(agentId: agent.id, until: now.addingTimeInterval(EngineHealth.infraCooldown))
        }
        let use = !isReview && (wasResume || sawInit)
            ? SessionUse(scope: scope, model: keepModel ? nil : usedModel, tools: toolsKey, cwd: workingDirectory) : nil
        var infra = InfraClass.none
        var telemetry = TurnTelemetry(
            toolSignature: state.toolSignature, workflowAgents: state.workflowAgentIds.count,
            subagentsSpawned: state.subagentsSpawned,
            modeNote: state.effortCapRequested.map { "effort '\($0)' exceeded the org cap and was lowered" },
            observation: state.observation,
            modeModel: modeDecision?.model, modeEffort: modeDecision?.effort,
            stopReason: agentCapped ? UltraAccounting.agentCapStop : nil,
            chargeAtLeastLE: ultraReserved && ran
                ? Self.ultraChargeFloor(ultraPlan, end: end, runnerError: runnerError, agentCapped: agentCapped) : nil,
            releasesUltra: ultraReserved && ran)
        if case .unreadableOutput? = runnerError as? TurnError { telemetry.unreadableOutput = true }
        // Plan X1 Task 14: the turn's auth route, and on a gateway turn the provider and model that served its decision class.
        if let sentRequest {
            telemetry.auth = sentRequest.gateway == nil ? .subscription : .gateway
            if sentRequest.gateway != nil, let d = decided, let served = Self.routedModel(d) {
                telemetry.gatewayProvider = served.provider
                telemetry.routedModel = served.model
            }
            if sentRequest.gateway != nil { telemetry.initModel = initModel }
        }
        attempt {
            infra = try store.endTurn(agentId: agent.id, turn: turn, end: end,
                                      deliveredItemIds: (ctx?.inboxItemIds ?? []) + (ctx?.quietItemIds ?? []),
                                      deliveredNoticeIds: ctx?.noticeIds ?? [], sessionReset: sessionLost, sessionUse: use,
                                      telemetry: telemetry, taintHome: paths.home, now: now)
        }
        // Plan X1 Task 14: a refused launch holds the agent until its reason may have passed (a cap's reset, a probe, a retry),
        // with the reason on the activity line; never released by the company's usage step (a retry, not a usage limit).
        if let authRefused {
            attempt {
                try store.transition(agentId: agent.id, to: .blocked,
                                     blocker: .retry(until: authRefused.until, failures: agent.consecutiveFailures), now: now,
                                     if: { $0.state == .ready })
                try store.appendEvent(ActivityEvent(companyId: agent.companyId, agentId: agent.id, turnId: turn.id, kind: .usage,
                                                    text: "@\(agent.name)'s turn did not start: \(authRefused.reason)", createdAt: now))
            }
        }
        // Plan C Task C4c: the show turn's cost lands on its requests; one it left open is answered by its DM to the owner, or
        // expires (a soft-cap stop says so).
        if showBound {
            let ownCost = ((try? store.turn(id: turn.id)) ?? nil)?.costUSD ?? result?.costUSD.map { max(0, $0 - showCostBefore) }
            attempt {
                if showCapped { try store.expireShowTurn(turnId: turn.id, agentId: agent.id, reason: "stopped past its soft cap of \(Int(ShowTurnCaps.softCap5h))% of 5H", now: now) }
                try store.finishShowTurn(turnId: turn.id, agentId: agent.id, startedAt: turn.startedAt, costUSD: ownCost, now: now)
            }
        }
        // Task 10: the lab's new commits are recorded with the session's taint state, then a fresh session a refused high-risk
        // call asked for is applied (both flags and the flag file cleared). Git, off the cooperative pool.
        // A tainted session marks every item it holds at turn end, leases taken mid-turn included (S21), and (Plan C Ruling 20)
        // every item the turn touched and released: held as it started (R4-3: from its leases, whether or not git could read
        // the branch head then, and its own lease), or in its claim log. The hook flag is read under `paths`.
        var itemsMarked = true
        if launched, !isReview {
            do {
                try store.markHeldItemsIfTainted(agentId: agent.id, turnId: turn.id, heldAtStart: Array(heldItemsAtStart), home: paths.home)
            } catch {
                itemsMarked = false
                // M-2: latched at once (no `await` before it).
                taintHoldLatch.insert(TaintHold(turnId: turn.id, companyId: agent.companyId, agentId: agent.id, heldAtStart: heldAtStart,
                                                heldItemsAtStart: Array(heldItemsAtStart), leasedItemId: leaseHead?.item.id,
                                                source: taintRecorded ? nil : (taintSource ?? "session"), markItems: true, createdAt: now))
                log("@\(agent.name)'s held items could not be marked after its turn (\(error)); the company is held")
            }
        }
        if !taintRecorded || !itemsMarked {
            await holdForTaint(TaintHold(turnId: turn.id, companyId: agent.companyId, agentId: agent.id, heldAtStart: heldAtStart,
                                   heldItemsAtStart: Array(heldItemsAtStart), leasedItemId: leaseHead?.item.id,
                                   source: taintRecorded ? nil : (taintSource ?? "session"), markItems: launched && !isReview,
                                   createdAt: now), now: now)
        }
        if launched, let labWorkspace {
            let (store, handle, turnId, ended, start) = (self.store, agent.name, turn.id, now, labAtStart)
            // The row OR the flag file (10b, I2); a tainted turn's lab is marked here, before the flag can be cleared below. S30: when
            // that could not be written, the session keeps its taint and its flag file (no clear below): fail closed.
            let tainted: Bool
            do { tainted = try store.turnEndTaint(agentId: agent.id, home: paths.home, now: ended) } catch {
                tainted = true
                labMarkUnwritten = true
                log("@\(agent.name)'s lab mark could not be written (\(error)); its session stays tainted")
            }
            let outcome = await blocking.run {
                LabProvenance.record(store: store, workspace: labWorkspace, handle: handle, companyId: agent.companyId,
                                     agentId: agent.id, turnId: turnId, tainted: tainted, now: ended, startCommits: start)
            }
            if case .refused(let why) = outcome { log("@\(agent.name)'s lab commits were not recorded (tainted instead): \(why)") }
        }
        if !labMarkUnwritten { attempt { try store.clearTaintIfRequested(agentId: agent.id, scope: scope, now: now) } }
        // S19: a review or audit runs in a throwaway session. Taint it took there is recorded on the turn and on what it wrote;
        // it does not outlive the session when the agent's own session was clean before.
        if isReview, !agent.sessionTainted { attempt { try store.endThrowawaySessionTaint(agentId: agent.id) } }
        // Task 13a: the turn's slice of the Claude session transcript, redacted and stored. Never fails the turn.
        if let transcripts, let sessionId = state.result?.sessionId ?? state.inits.last?.sessionId ?? (sawInit ? sentRequest?.agent.sessionId : nil) {
            let (store, turn, ended) = (self.store, turn, now)
            // A gateway turn's session lives in the agent's own config dir (Plan X1 Ruling 62).
            let capture = transcripts.reading(configDir: sentRequest?.gateway?.configDir)
            _ = await blocking.run { capture.capture(turn: turn, sessionId: sessionId, store: store, now: ended) }
        }
        if let why = abortReason {
            // The hold first, on its own (S4 fix round 1, M9): an alert that throws never skips it.
            attempt { try store.holdForDoctor(agentId: agent.id, reason: why, now: now) }
            attempt {
                try EngineAlerts.raise(store: store, text: "A turn of @\(agent.name) was stopped at start: \(why). Its next turn "
                                       + "waits until `brahma doctor` passes again.", now: now, reason: "init", scope: .allCompanies(.cli))
            }
        } else if let r = result, let sentRequest {
            auditResult(r, request: sentRequest, initModel: initModel, agent: agent, turn: turn, now: now)
        }
        if let requested = state.effortCapRequested {
            attempt {
                try store.appendEvent(ActivityEvent(
                    companyId: agent.companyId, agentId: agent.id, turnId: turn.id, kind: .usage,
                    text: "@\(agent.name) asked for effort '\(requested)', which exceeds the org cap; the turn ran at the cap",
                    createdAt: now))
            }
        }
        if ultraReserved, let plan = ultraPlan {
            await endUltraRun(plan, turnId: turn.id, companyId: agent.companyId, launched: ran)
        }
        // A persistent cause (the process table or the run directory failing the engine) would retry forever, every 15 s:
        // after `maxUnrecordedTurns` such turns in a row the owner hears of it once (engine-written text only).
        if await noteUnrecordedTurn(agentId: agent.id, unrecorded) == Self.maxUnrecordedTurns {
            attempt {
                try EngineAlerts.raise(
                    store: store,
                    text: "@\(agent.name)'s last \(Self.maxUnrecordedTurns) turns were stopped before they ran: the engine could not "
                        + "record their process (its start time could not be read, or the record could not be written). It keeps "
                        + "retrying every \(Int(EngineHealth.infraCooldown)) s. If this goes on, relaunch Brahma.",
                    now: now, reason: Self.unrecordedTurnReason, scope: .company(agent.companyId))
            }
        }
        if telemetry.unreadableOutput {
            attempt {
                guard case .owner? = try store.agent(id: agent.id)?.blocker else { return }
                try EngineAlerts.raise(
                    store: store,
                    text: "@\(agent.name) is not retried any more: \(Self.maxUnreadableTurns) or more of its turns in a row failed, the last one "
                        + "because \(failure ?? "its output could not be read"). It waits for you: a message from you gives it one more try.",
                    now: now, reason: Self.unreadableOutputReason(agent.id), scope: .company(agent.companyId))
            }
        }
        let outcome = end.outcome
        if let decided, let provider = Self.routedModel(decided)?.provider {
            // A gateway turn: what failed is its provider's, never the owner's login or line. The engine's rules do not see it.
            attempt { try noteProviderOutcome(provider, infra: infra, end: end, agent: agent, now: now) }
            await noteOutcome(agentId: agent.id, infra: .none, interrupted: true, keepCooldown: infraDelayed || infra != .none, now: now)
        } else {
            await noteOutcome(agentId: agent.id, infra: infra, interrupted: outcome == .interrupted, keepCooldown: infraDelayed, now: now)
        }
    }

    /// `markTainted`, and when that write fails the flag file (fail closed, M2) before the error ends the turn.
    nonisolated func markTaintedOrFlag(agent: Agent, source: String) throws {
        do { try store.markTainted(agentId: agent.id, source: source, now: clock()) } catch {
            TaintFlag.write(home: paths.home, agentId: agent.id, source: TaintPolicy.hookErrorSource)
            throw error
        }
    }

    /// The write barrier of a plan turn: the worktree must be clean and `HEAD` where it was. Otherwise the engine resets it,
    /// records `planTurnWrote` and does not count the plan. A good plan is read from the plans directory (else the result
    /// text) and recorded as `planWritten`.
    private nonisolated func finishPlanTurn(_ plan: PlanWatch, agent: Agent, end: TurnEnd, now: Date) {
        var wrote: [String] = []
        let dirty = (try? plan.git.isDirty(in: plan.worktree)) ?? true
        let head = try? plan.git.headCommit(in: plan.worktree)
        if dirty { wrote.append("uncommitted changes") }
        if head != plan.preHead { wrote.append("a commit") }
        // Ignored files and the repository's own config and hooks are put back as well.
        // A barrier that cannot tell (a listing failed, timed out or was cut) fails closed: the turn counts as a write.
        do { wrote += try plan.git.enforcePlanBarrier(plan.barrier, key: plan.key, in: plan.worktree) }
        catch let e as GitWorkspace.PlanBarrierError { wrote += e.found; wrote.append(e.description) }
        catch { wrote.append("barrier check failed: \(error)") }
        if !wrote.isEmpty {
            attempt { try plan.git.resetHard(in: plan.worktree, to: plan.preHead) }
            let shown = wrote.count > Self.maxBarrierFindings
                ? wrote.prefix(Self.maxBarrierFindings) + ["\(wrote.count - Self.maxBarrierFindings) more"] : wrote[...]
            let detail = String(shown.joined(separator: ", ").prefix(Self.maxBarrierDetail))
            attempt { try store.recordPlanTurnWrote(itemId: plan.itemId, agentId: agent.id, detail: detail, now: now) }
            return
        }
        guard case .succeeded(let r, _) = end else { return }
        let text = Self.readPlan(in: plan.directory) ?? String((r.text ?? "").prefix(Self.maxPlanBytes))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        attempt { try store.recordPlan(itemId: plan.itemId, agentId: agent.id, text: text, now: now) }
    }

    static let maxPlanBytes = 64 * 1024
    static let maxBarrierFindings = 20
    static let maxBarrierDetail = 2000

    /// `<ws>/.brahma/plans/<KEY>/`, a real directory inside the workspace (`EngineFiles`); nil when any part of it is a link
    /// or not a directory (a plan directory the agent redirected is never used; with `store` the owner is alerted).
    nonisolated static func planDirectory(workspace: URL, key: String, store: Store? = nil, companyId: String? = nil) -> URL? {
        do { return try EngineFiles.directory(workspace: workspace, ".brahma/plans/\(key)") } catch {
            if let refused = error as? UnsafeEngineFile, let store, let companyId { store.alertEngineFile(refused, companyId: companyId) }
            return nil
        }
    }

    /// The newest plan file: only regular, non-symlink, single-link `.md` files of this user (`EngineFiles.copyProblem`, S7)
    /// that really sit in `directory`, at most `maxPlanBytes` of it. The file is opened without following a link and must
    /// still be the file that was checked. (S15 ruling S15-R2: no re-check after the open is needed here: the `lstat` that
    /// chose the file saw one link, and the descriptor must be that inode; an owner file linked in always shows two.)
    nonisolated static func readPlan(in directory: URL, limit: Int = maxPlanBytes) -> String? {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: directory.path))?[.type] as? FileAttributeType == .typeDirectory else { return nil }
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.path
        var best: (url: URL, mtime: timespec, device: dev_t, inode: ino_t)?
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".md") {
            let url = directory.appending(path: name)
            var st = stat()
            guard lstat(url.path, &st) == 0, EngineFiles.copyProblem(st) == nil,
                  url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == base else { continue }
            let m = st.st_mtimespec
            if let b = best, (m.tv_sec, m.tv_nsec) <= (b.mtime.tv_sec, b.mtime.tv_nsec) { continue }
            best = (url, m, st.st_dev, st.st_ino)
        }
        guard let best else { return nil }
        let fd = open(best.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, EngineFiles.copyProblem(st) == nil,
              st.st_dev == best.device, st.st_ino == best.inode else { return nil }
        guard let data = try? handle.read(upToCount: limit) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// `claude --resume` of a session it never persisted fails the same way forever; spot that so the next turn
    /// starts a fresh session instead.
    static func isSessionNotFound(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("no conversation found") || (t.contains("session") && t.contains("not found"))
    }

    /// When a usage-limited agent may try again: the real reset if it is still ahead, else `usageRetry` from now,
    /// so a missing or stale (past) `resetsAt` cannot unblock it on the next tick and re-hit the limit every tick.
    static func usageUntil(_ resetsAt: Date?, now: Date) -> Date {
        if let resetsAt, resetsAt > now { return resetsAt }
        return now.addingTimeInterval(usageRetry)
    }

    /// Ruling 23: holds the turn's company for an unrecorded taint: in memory at once, and its row and the company's alert
    /// (de-duplicated) when the database takes them (else the next tick tries again).
    func holdForTaint(_ hold: TaintHold, now: Date) {
        log("the taint of turn \(hold.turnId) could not be recorded; company \(hold.companyId) is held until it is")
        var persisted = false, alerted = false
        do {
            try store.holdForTaint(hold, now: now)
            (persisted, alerted) = (true, true)
        } catch {
            log("the taint hold of turn \(hold.turnId) could not be written (\(error)); it holds in memory and is written again every tick")
            alerted = alertUnwrittenHold(hold, now: now)
        }
        taintHoldMemory[hold.turnId] = (hold, persisted, alerted)
    }

    /// FW-B1 fix round 1 (3): the owner's alert for a hold whose row could not be written (the alert is its own write: it may
    /// land when the row did not). Keyed like the hold's own alert, so the Inbox shows one. Returns whether it was raised.
    func alertUnwrittenHold(_ hold: TaintHold, now: Date) -> Bool {
        do {
            try EngineAlerts.raise(store: store, text: Store.taintHoldText + " " + Self.taintHoldUnwrittenNote, now: now,
                                   reason: Store.taintHoldReason(hold.companyId), scope: .company(hold.companyId))
            return true
        } catch {
            log("the alert for the taint hold of turn \(hold.turnId) could not be raised either (\(error)); retried next tick")
            return false
        }
    }

    static let taintHoldUnwrittenNote = "Its hold record could not be written yet; Brahma holds the company in memory and writes the record again every tick."

    /// Ruling 23, at the top of every tick (controller Ruling FW-1: before any step that starts work): reconciles the in-memory
    /// holds with the database (a row the owner cleared, or a retry deleted, lifts its hold; a row this engine did not know,
    /// e.g. after a restart, holds at once), writes the rows not yet written, and starts the retry pass when none runs. Returns
    /// the held companies, and whether the database's holds could be read (unreadable: the caller starts nothing that ships,
    /// and the owner is alerted once).
    func taintHoldTick(now: Date) -> (held: Set<String>, readable: Bool) {
        // M-2: what turn ends latched off the actor joins the in-memory holds first (not yet written, not yet alerted).
        for hold in taintHoldLatch.drain() where taintHoldMemory[hold.turnId] == nil {
            taintHoldMemory[hold.turnId] = (hold, false, false)
        }
        var readable = true
        do {
            let rows = try store.taintHolds()
            let ids = Set(rows.map(\.turnId))
            taintHoldMemory = taintHoldMemory.filter { !$0.value.persisted || ids.contains($0.key) }
            for row in rows { taintHoldMemory[row.turnId] = (row, true, taintHoldMemory[row.turnId]?.alerted ?? true) }
            // M-1: the outage is over: its alert answers itself "resolved".
            if taintHoldsUnreadableAlerted {
                do {
                    try store.writer.write { db in try store.resolveEngineAlerts(db, reasons: [Self.taintHoldsUnreadableReason], now: now) }
                    taintHoldsUnreadableAlerted = false
                } catch { log("the taint-holds alert could not be resolved (\(error)); retried next tick") }
            }
        } catch {
            readable = false
            log("the taint holds could not be read (\(error)); no turn, merge or release starts this tick")
            // M-1: one alert per outage (its DMs and activity lines once), not one per tick.
            if !taintHoldsUnreadableAlerted,
               (try? EngineAlerts.raise(store: store, text: Self.taintHoldsUnreadableText, now: now, reason: Self.taintHoldsUnreadableReason,
                                        scope: .allCompanies(.taintHolds))) != nil {
                taintHoldsUnreadableAlerted = true
            }
        }
        // Fix round 1 (3): every tick, a hold whose row isn't written is written again (and alerted, if that failed too).
        for (turnId, entry) in taintHoldMemory where !entry.persisted {
            do {
                try store.holdForTaint(entry.hold, now: now, alert: !entry.alerted)
                taintHoldMemory[turnId]?.persisted = true
                taintHoldMemory[turnId]?.alerted = true
            } catch {
                log("the taint hold of turn \(turnId) still could not be written (\(error))")
                if !entry.alerted, alertUnwrittenHold(entry.hold, now: now) { taintHoldMemory[turnId]?.alerted = true }
            }
        }
        if taintRetryTask == nil, !taintHoldMemory.isEmpty {
            let (store, home, blocking, holds) = (self.store, self.paths.home, self.blocking, taintHoldMemory.values.map(\.hold))
            taintRetryTask = Task.detached { [self] in   // scope-escape: the engine's taint-record retry (git, off the actor)
                let lifted: [String] = await blocking.run {
                    holds.filter { store.retryTaintHold($0, home: home, now: Store.now()) }.map(\.turnId)
                }
                await taintRetryDone(lifted)
            }
        }
        return (Set(taintHoldMemory.values.map(\.hold.companyId)), readable)
    }

    /// FW-1: the alert when the taint holds can't be read (keyed once; nothing that ships starts until they can).
    static let taintHoldsUnreadableReason = "taint-holds-unreadable"
    static let taintHoldsUnreadableText = "Brahma couldn't read whether any company is held for an unrecorded taint, so no turn, merge or "
        + "release starts until it can. Check the database (brahma doctor)."

    private func taintRetryDone(_ lifted: [String]) {
        taintHoldLatch.remove(lifted)
        for turnId in lifted {
            if taintHoldMemory.removeValue(forKey: turnId) != nil { log("the taint of turn \(turnId) was recorded; its hold is lifted") }
        }
        taintRetryTask = nil
    }

    nonisolated func attempt(_ body: () throws -> Void) {
        do { try body() } catch { log("\(error)") }
    }

    nonisolated func log(_ message: String) {
        let line = "brahma orchestrator: \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
        logSink?(line)
    }
}

/// What a plan turn needs afterwards: where to look for a write and where to go back to.
struct PlanWatch {
    var git: GitWorkspace
    var worktree: URL
    var preHead: String
    var itemId: String
    var key: String
    var directory: URL
    var barrier: GitWorkspace.PlanBarrier
}

/// The session a turn used, remembered when the turn ends (warm rule, size rule, cache-break detection).
struct SessionUse: Sendable {
    var scope: SessionScope
    /// Nil keeps the stored model (an item session's model is fixed).
    var model: String?
    var tools: String
    var cwd: String
}

/// A leaseholder's worktree is missing and could not be recreated.
struct WorktreeUnavailable: Error { var itemId: String; var key: String; var reason: String; var review = false }

/// What a worktree that could not be made came to, as text (`WorktreeUnavailable.reason`), for the owner's alert.
struct WorktreeSetupError: Error, CustomStringConvertible { var reason: String; var description: String { reason } }

enum TurnEnd {
    /// `usageHold`: the turn completed but also hit the usage limit; if work is pending, the agent waits until then.
    case succeeded(TurnResult, usageHold: Date?)
    /// The summary, and the error text the infrastructure classifier may read (an error `result` event or a launch error).
    /// `partial`: the result the turn did print (an error result, or an early result before an engine wall-clock kill). Its
    /// tokens and cost are still recorded and the budget step runs; the turn stays failed.
    case failed(String, InfraInput? = nil, partial: TurnResult? = nil)
    /// A controlled stop: the engine's own `--max-turns` or `--max-budget-usd` ended the turn. It did its work, so it is
    /// delivered, billed and budgeted like a success, but recorded `failed` with a `stopReason`; it never counts against the
    /// agent (no backoff) and is never infrastructure.
    case capped(TurnResult, usageHold: Date?)
    case usageLimited(until: Date, summary: String?)
    /// Stopped before it finished (SIGTERM, a kill with background work pending). An engine wall-clock kill is a `failed` timeout. `partial` is the early
    /// result, whose tokens and cost are still recorded. Never counted against the agent.
    case interrupted(partial: TurnResult? = nil)

    var outcome: TurnOutcome {
        switch self {
        case .succeeded: .succeeded
        case .failed, .capped: .failed
        case .usageLimited: .usageLimited
        case .interrupted: .interrupted
        }
    }
}

/// Retry backoff after `failures` consecutive failed turns: 30 s doubling, capped at 30 min.
func retryBackoff(failures: Int) -> TimeInterval {
    let exponent = min(max(failures - 1, 0), 10)
    return min(30 * Double(1 << exponent), 30 * 60)
}

extension Store {
    /// Transitions only if the freshly read agent still satisfies `condition`, in one transaction.
    @discardableResult
    func transition(agentId: String, to: AgentState, blocker: Blocker? = nil, now: Date,
                    if condition: (Agent) -> Bool) throws -> Agent? {
        try writer.write { db in
            guard let a = try Agent.fetchOne(db, key: agentId), condition(a) else { return nil }
            return try transitionAndRelease(db: db, agentId: agentId, to: to, blocker: blocker, now: now)
        }
    }

    /// ready → running, a new in-progress turn and a `turnStarted` event, atomically. Nil if the agent is no
    /// longer ready (or was paused) by the time the write runs, or while the owner's purge holds the company's
    /// `PurgeFence` (C2b fix round 1: the turn is recorded under the fence held shared, so a purge's running-turn check
    /// and its git prune never race a turn start; the agent stays ready and starts on a later tick).
    func beginTurn(agentId: String, now: Date) throws -> (Agent, Turn)? {
        guard let home = dataHome ?? refHooks.fenceHome else { return try beginTurnRecord(agentId: agentId, now: now) }
        guard let companyId = try writer.read({ db in
            try String.fetchOne(db, sql: "SELECT companyId FROM agent WHERE id = ?", arguments: [agentId])
        }) else { return nil }
        return try PurgeFence.withShared(home: home, companyId: companyId, wait: .zero) {
            try beginTurnRecord(agentId: agentId, now: now)
        } ?? nil
    }

    private func beginTurnRecord(agentId: String, now: Date) throws -> (Agent, Turn)? {
        try writer.write { db in
            guard let a = try Agent.fetchOne(db, key: agentId), a.state == .ready, !a.paused else { return nil }
            let agent = try Store.transition(db: db, agentId: agentId, to: .running, now: now)
            var turn = Turn(id: UUID().uuidString, agentId: agentId, companyId: agent.companyId, startedAt: now,
                            endedAt: nil, outcome: .inProgress, summary: nil, costUSD: nil)
            try turn.insert(db)
            // A pending fresh-session reason is applied once the turn's scope is known (`performTurn`, B-M12).
            try ActivityEvent(companyId: agent.companyId, agentId: agentId, turnId: turn.id, kind: .turnStarted,
                              text: "@\(agent.name) turn started", createdAt: now).insert(db)
            return (agent, turn)
        }
    }

    func markSessionStarted(agentId: String) throws {
        try writer.write { db in
            _ = try Agent.filter(key: agentId).updateAll(db, Column("sessionStarted").set(to: true))
        }
    }

    /// Records the turn outcome and moves the agent on, in one transaction, so a message that arrives while the
    /// turn ends either lands before the pending-inbox check or wakes the agent from its new state.
    /// `sessionReset`: the resumed session no longer exists. It is reset (a new id, so the next turn starts over with
    /// `--session-id`, the role prompt and the orientation), the turn is recorded `failed` with `sessionResetReason`, and the
    /// agent is `ready` again at once: no backoff, `consecutiveFailures` unchanged, the inbox undelivered. Budgets, the watchdog
    /// and facts ignore the turn. `sessionUse`: the session the turn ran in, noted for the next turn's warm and size rules.
    /// `taintHome`: the data home whose taint flag files the episode's taint reads (nil: the store's own).
    ///
    /// A failure whose error text classifies as network/account is recorded `failed` with `infra = true`: the agent
    /// goes back to `ready` with no backoff, `consecutiveFailures` is unchanged and the inbox stays undelivered.
    /// The 5th consecutive infra failure of one agent is recorded as an ordinary failure. Returns the infra class
    /// that was applied (`.none` for everything else).
    @discardableResult
    func endTurn(agentId: String, turn: Turn, end: TurnEnd, deliveredItemIds: [Int64], deliveredNoticeIds: [Int64] = [],
                 sessionReset: SessionScope? = nil, sessionUse: SessionUse? = nil, telemetry: TurnTelemetry = TurnTelemetry(),
                 taintHome: URL? = nil, now: Date) throws -> InfraClass {
        try writer.write { db in
            var summary: String?
            var cost: Double?
            var infraClass = InfraClass.none
            switch end {
            case .succeeded(let r, _): summary = try redact(r.text)
            case .capped(let r, _): summary = try redact(r.text ?? r.subtype as String?)
            case .failed(let text, let input, _):
                summary = try redact(text)
                if let input { infraClass = EngineHealth.classify(input) }
            case .usageLimited(_, let text): summary = try redact(text)
            case .interrupted: summary = "interrupted"
            }
            // The result's total is cumulative over `--resume`: the turn's own cost is the difference (Task 14a, L-4). A gateway
            // turn's is the gateway's (`meteredUSD`, `writeAccounting`): no `costUSD`, nothing for the subscription's calibration.
            let accounting = try Store.accounting(db: db, turnId: turn.id, end: end)
            cost = telemetry.isGateway ? nil : accounting.cost
            var completed = false
            switch end {
            case .succeeded, .capped: completed = true
            default: break
            }
            if completed {
                try Store.markDelivered(db: db, itemIds: deliveredItemIds, turnId: turn.id)
                try Store.markNoticesDelivered(db: db, ids: deliveredNoticeIds, turnId: turn.id)
            }
            guard var agent = try Agent.fetchOne(db, key: agentId) else { throw StoreError.notFound }
            // The 5th infra failure in a row is an ordinary failure; any non-infra outcome resets the count.
            if infraClass != .none {
                if agent.consecutiveInfraFailures + 1 >= EngineHealth.maxConsecutiveInfra {
                    infraClass = .none
                    agent.consecutiveInfraFailures = 0
                } else {
                    agent.consecutiveInfraFailures += 1
                }
            } else {
                agent.consecutiveInfraFailures = 0
            }
            // A session that is gone is no penalty, unless the failure is an infrastructure one.
            let lostScope = infraClass == .none ? sessionReset : nil
            var reported: String?
            if case .succeeded(let r, _) = end { reported = TurnStatus.parse(r.text) }
            // False when crash recovery already closed this turn; recovery also moved the agent, so the state
            // guard below leaves it alone.
            let closed = try Store.finishTurn(db: db, id: turn.id, outcome: end.outcome, summary: summary, costUSD: cost,
                                              infra: infraClass != .none, reportedStatus: reported,
                                              sessionResetReason: lostScope == nil ? nil : "session not found", now: now)
            if closed, lostScope == nil, let use = sessionUse {
                try Store.noteSessionTurn(db: db, agentId: agentId, scope: use.scope, turnId: turn.id, endedAt: now,
                                          model: use.model, tools: use.tools, cwd: use.cwd)
            }
            if closed, let cost { try Store.recordSpend(db, cost) }
            // Plan ML: the turn's episode, before any fresh-session reset (the orchestrator's `clearTaintIfRequested` runs after
            // this transaction), with the session's taint as it stands now. Never fails the turn end; a failure leaves an
            // `error` activity line.
            if closed {
                EpisodeRecorder.nonFatal(db: db, companyId: agent.companyId, agentId: agentId,
                                         what: "the episode of @\(agent.name)'s turn", now: now) {
                    guard let ended = try Turn.fetchOne(db, key: turn.id) else { throw StoreError.notFound }
                    let taint: String?
                    // Unreadable: tainted (fail closed).
                    do { taint = try Store.currentTaint(db: db, agentId: agentId, home: taintHome ?? dataHome) } catch { taint = "session" }
                    // The turn's item, else the item the agent holds.
                    let itemKey = try String.fetchOne(db, sql: """
                        SELECT key FROM workItem WHERE id = COALESCE(?, (SELECT itemId FROM workLease WHERE agentId = ? ORDER BY acquiredAt DESC LIMIT 1))
                        """, arguments: [ended.itemId, agentId])
                    try EpisodeRecorder.turnEnded(db: db, turn: ended, agent: agent, itemKey: itemKey, taint: taint, now: now)
                }
            }
            var watchdogBlock: Blocker?
            var budgeted = completed
            if case .failed(_, _, let partial) = end, partial != nil { budgeted = true }
            if closed {
                try Store.writeAccounting(db: db, turnId: turn.id, accounting: accounting, telemetry: telemetry, end: end,
                                          resetSession: lostScope != nil)
                try noteReviewTurnEnd(db: db, turnId: turn.id, agent: agent, end: end, infra: infraClass != .none, now: now)
                // Budget step (Task 14a): a counted work turn can take its item over its tier's budget. Review turns, session
                // resets and infrastructure failures are never budgeted.
                if infraClass == .none, lostScope == nil, budgeted { try budgetStep(db: db, turnId: turn.id, agent: agent, now: now) }
                // Watchdog step (14b): completed turns (controlled stops included) are judged; infrastructure failures and session
                // resets never are.
                if infraClass == .none, lostScope == nil, completed {
                    let observation = telemetry.observation ?? TurnObservation(signature: telemetry.toolSignature)
                    watchdogBlock = try watchdogStep(db: db, turnId: turn.id, agent: agent, observation: observation, now: now)
                }
            }
            var text = "@\(agent.name) turn \(end.outcome.rawValue)"
            if let summary, !summary.isEmpty { text += ": \(summary.prefix(200))" }
            try ActivityEvent(companyId: agent.companyId, agentId: agentId, turnId: turn.id, kind: .turnFinished,
                              text: text, createdAt: now).insert(db)

            switch end {
            case .succeeded, .capped: agent.consecutiveFailures = 0
            case .failed: if infraClass == .none, lostScope == nil { agent.consecutiveFailures += 1 }
            default: break
            }
            // A requested blocker belongs to the turn that set it.
            let requested = agent.requestedBlocker
            agent.requestedBlocker = nil
            let columns = ["consecutiveFailures", "consecutiveInfraFailures", "requestedBlocker"]
            if let lostScope {
                try Store.resetSession(db: db, agentId: agentId, scope: lostScope)
                try ActivityEvent(companyId: agent.companyId, agentId: agentId, turnId: turn.id, kind: .error,
                                  text: "@\(agent.name) session not found; next turn starts a fresh session",
                                  createdAt: now).insert(db)
            }
            try agent.update(db, columns: columns)

            // Killed (or otherwise moved) mid-turn: the turn is recorded, the state is left alone.
            guard agent.state == .running else { return infraClass }
            if completed { try Store.renewLeases(db: db, agentId: agentId, now: now) }
            if agent.paused {
                try Store.transition(db: db, agentId: agentId, to: .sleeping, now: now)
                return infraClass
            }
            switch end {
            case .interrupted:
                try Store.transition(db: db, agentId: agentId, to: .ready, now: now)
            case .usageLimited(let until, _):
                try Store.transition(db: db, agentId: agentId, to: .blocked, blocker: .usageLimit(until: until), now: now)
            case .failed where infraClass != .none || lostScope != nil:
                // Not the agent's fault: ready again at once (the orchestrator adds a fixed cooldown), no backoff.
                try Store.transition(db: db, agentId: agentId, to: .ready, now: now)
            case .failed:
                let n = agent.consecutiveFailures
                if telemetry.unreadableOutput, n >= Orchestrator.maxUnreadableTurns {
                    try Store.transition(db: db, agentId: agentId, to: .blocked,
                                         blocker: .owner(reason: "\(n) turns in a row failed; the last one's output could not be read"), now: now)
                    return infraClass
                }
                try Store.transition(db: db, agentId: agentId, to: .blocked,
                                     blocker: .retry(until: now.addingTimeInterval(retryBackoff(failures: n)), failures: n), now: now)
            case .succeeded where watchdogBlock != nil, .capped where watchdogBlock != nil:
                // The watchdog took the work back: the agent waits for whoever was told.
                try Store.transition(db: db, agentId: agentId, to: .blocked, blocker: watchdogBlock, now: now)
            case .succeeded(_, let usageHold), .capped(_, let usageHold):
                // Anything still pending arrived mid-turn: the router saw `running` and did not wake us.
                let senders = try String.fetchAll(db, sql: """
                    SELECT message.senderId FROM inboxItem JOIN message ON message.id = inboxItem.messageId
                    WHERE inboxItem.agentId = ? AND inboxItem.deliveredTurnId IS NULL AND inboxItem.wakes = 1
                    """, arguments: [agentId])
                var answered = false
                if let blocker = requested {
                    switch blocker {
                    case .agent(let id): answered = senders.contains(id)
                    case .owner:
                        answered = try senders.contains("owner")
                            || (Store.decisionEnds(db: db, blocker) && Store.hasUnreadDecision(db: db, agentId: agentId))
                    default: break   // an item that is done by now: the next tick (`sweepItemWaiters`)
                    }
                    if !answered, try Store.hasUnreadOwnerDM(db: db, agentId: agentId) {
                        answered = try Store.ownerDMEnds(db: db, blocker, of: agent)
                    }
                    // Still waiting on someone: when they answer, the usage gate re-checks before the next turn.
                    if !answered {
                        try Store.transition(db: db, agentId: agentId, to: .blocked, blocker: blocker, now: now)
                        return infraClass
                    }
                }
                if senders.isEmpty, !(try Store.hasPendingWork(db: db, agentId: agentId)) {
                    // Nothing left to do: sleep; a new message wakes it and the usage gate holds it if still closed.
                    try Store.transition(db: db, agentId: agentId, to: .sleeping, now: now)
                } else if let usageHold {
                    try Store.transition(db: db, agentId: agentId, to: .blocked, blocker: .usageLimit(until: usageHold), now: now)
                } else {
                    try Store.transition(db: db, agentId: agentId, to: .ready, now: now)
                }
            }
            return infraClass
        }
    }
}

extension Orchestrator {
    /// Plan S Task S8 (spec §6.4.2): the helper is the sibling of `executable` (the engine's own), checked against the same
    /// forbidden roots as the tools (the data home, the workspaces directory, every company workspace); without the company
    /// list nothing can be checked, so it is unavailable (fail closed). S10: also the owner CLI's (`openStore`), so its
    /// worktree status checks and diffs run in the helper too.
    public static func liveHelper(store: Store, paths: BrahmaPaths, executable: String, companyWorkspaces: [String]?, tools: ToolPaths?,
                                  log: @escaping @Sendable (String) -> Void) -> (Decision<URL>, HelperClient) {
        let helperBinary: Decision<URL> = companyWorkspaces.map { workspaces in
            HelperBinary.verifySibling(of: executable, forbiddenRoots: [paths.home, paths.workspaces]
                                       + workspaces.map { URL(fileURLWithPath: $0, isDirectory: true) },
                                       protected: Orchestrator.ownerSandboxBaseline(store: store, paths: paths)().protected)
        } ?? .deny("the company list could not be read, so the helper's place cannot be checked")
        let client = HelperClient.live(binary: helperBinary, tools: tools, home: paths.home,
                                       baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths),
                                       groups: ChildGroups(dir: ChildGroups.directory(runDir: paths.runDir), kind: "helper"),
                                       gate: { [store] op in HelperGate.decide(op, stopped: Result { try store.engineStopped() != nil }) },
                                       log: log)
        return (helperBinary, client)
    }
}

/// What the engine shows of itself without being asked (the service's status reads it from any thread, however busy the
/// engine's actor is): its running turns and drainable work, kept in step with its own counts, its last tick, and the sandbox
/// canary's last verdict.
package final class EngineGauges: @unchecked Sendable {
    /// The sandbox canary's last verdict: this engine's last run, or before one what the Store remembers.
    package struct Canary: Equatable, Sendable {
        package var passed: Bool
        package var detail: String
        /// When the run ended, if known.
        package var at: Date?

        package init(passed: Bool, detail: String, at: Date? = nil) {
            self.passed = passed
            self.detail = detail
            self.at = at
        }
    }

    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var work = 0
    private var tickedAt: Date?
    private var verdict: Canary?
    package init() {}

    /// Running turns per company.
    package var byCompany: [String: Int] { lock.withLock { counts } }
    /// `Orchestrator.drainableWork()`: turns, checks, merges, releases, concierge runs, main smokes, model probes.
    package var drainable: Int { lock.withLock { work } }
    /// When the engine last began a tick.
    package var lastTickAt: Date? { lock.withLock { tickedAt } }
    package var canary: Canary? { lock.withLock { verdict } }

    func set(byCompany new: [String: Int]) { lock.withLock { counts = new } }
    func set(drainable new: Int) { lock.withLock { work = new } }
    func ticked(at date: Date) { lock.withLock { tickedAt = date } }
    func set(canary new: Canary) { lock.withLock { verdict = new } }
    /// `remembered`, unless a run of this engine already gave a verdict.
    func seed(canary remembered: Canary) { lock.withLock { if verdict == nil { verdict = remembered } } }
}
