import Foundation
import Observation
import BrahmaCore
import BrahmaEngineClient
import BrahmaService

/// The engine as the app shows it (Plan R Task 19): the service's state (`init(_:)`, one case per `ServiceState`), and what
/// only the app knows (no service answers; the service is another build).
public enum EngineStatus: Equatable, Sendable {
    /// Connecting, or the service is starting (its doctor, crash recovery).
    case starting
    /// The engine service runs the engine.
    case service
    /// An owner command holds the engine (a restore, `brahma workspaces …`); the service resumes on its own.
    case suspended(String)
    /// Another engine holds the engine lock (a terminal `brahma run`); the service takes over when it stops.
    case waitingForLock(Int32?)
    case stopping
    /// No service answers and none is being started (the owner stopped it).
    case stopped
    /// The service is an older build: it finishes its running work, then restarts on this one (`RestartForUpgrade`).
    case updatePending
    /// The service is an older build that the LaunchAgent's other `brahma` runs (review L3): nothing is asked of it while
    /// the owner's choice is open (`kept` false: Engine settings has the question), or after they kept that program
    /// (`kept`: no question is open; a restart starts that program again).
    case olderElsewhere(kept: Bool)
    /// The service is a newer build than this app (review B4): it is never asked to restart; the app should be updated.
    case newerEngine
    /// The service is another build whose order cannot be told (a `dev` build, a stamp without a build number): never
    /// restarted on its own; the owner restarts it from Settings › Engine to run this version.
    case otherBuild
    /// The service stopped after repeated crashes; a Recheck starts it again.
    case crashLoop
    case failed(String)

    /// The table from the service's state.
    public init(_ state: ServiceState) {
        switch state {
        case .starting, .doctoring, .recovering: self = .starting
        case .running: self = .service
        case .suspended(let reason): self = .suspended(reason)
        case .waitingForLock(let pid): self = .waitingForLock(pid)
        case .draining: self = .updatePending
        case .stopping: self = .stopping
        case .stopped: self = .stopped
        case .failed(let why): self = .failed(why)
        case .crashLoop: self = .crashLoop
        }
    }
}

/// What the app asks of the engine service: `LiveEngineClient` over the socket; tests pass a fake.
public protocol EngineClientProtocol: Sendable {
    func connect() async throws -> Welcome
    func status(timeout: Duration) async throws -> EngineStatusReport
    func recheck(ownerKey: Data) async throws
    func loadSecrets(interactive: Bool, ownerKey: Data, timeout: Duration) async throws
    func shutdown(ownerKey: Data, timeout: Duration) async throws
    func restartForUpgrade(ownerKey: Data) async throws -> Accepted
    /// Holds the engine for a switch (nothing new starts; the lease renewed at every call) and says what still runs.
    /// `holder`: one token per hold (`HoldForUpgrade.newHolder`); a release ends only that hold.
    func holdForUpgrade(ownerKey: Data, holder: String, leaseSeconds: Int) async throws -> HoldStatus
    func releaseHold(ownerKey: Data, holder: String) async throws
    /// Send-only and bounded (`EngineSuspension.nudge`, on a thread of its own): never waits on the service.
    func nudge()
    func close() async
}

/// The app's client of the engine service: `EngineClient` with the role `.app`.
public final class LiveEngineClient: EngineClientProtocol {
    let client: EngineClient
    let paths: BrahmaPaths
    let build: BuildStamp

    public init(paths: BrahmaPaths, build: BuildStamp) {
        self.paths = paths
        self.build = build
        client = EngineClient(paths: paths, role: .app, build: build)
    }

    public func connect() async throws -> Welcome { try await client.connect() }
    public func status(timeout: Duration) async throws -> EngineStatusReport { try await client.status(timeout: timeout) }
    public func recheck(ownerKey: Data) async throws { _ = try await client.send(Recheck(), ownerKey: ownerKey) }
    public func loadSecrets(interactive: Bool, ownerKey: Data, timeout: Duration) async throws {
        _ = try await client.send(LoadSecrets(interactive: interactive), ownerKey: ownerKey, timeout: timeout)
    }
    public func shutdown(ownerKey: Data, timeout: Duration) async throws {
        _ = try await client.send(Shutdown(mode: .now), ownerKey: ownerKey, timeout: timeout)
    }
    public func restartForUpgrade(ownerKey: Data) async throws -> Accepted {
        try await client.send(RestartForUpgrade(), ownerKey: ownerKey)
    }
    public func holdForUpgrade(ownerKey: Data, holder: String, leaseSeconds: Int) async throws -> HoldStatus {
        try await client.holdForUpgrade(ownerKey: ownerKey, holder: holder, leaseSeconds: leaseSeconds)
    }
    public func releaseHold(ownerKey: Data, holder: String) async throws {
        _ = try await client.releaseHold(ownerKey: ownerKey, holder: holder)
    }
    public func nudge() {
        let paths = self.paths, build = self.build
        Thread.detachNewThread { _ = EngineSuspension.nudge(paths: paths, build: build) }
    }
    public func close() async { await client.close() }
}

/// The installer the app drives (`ServiceInstaller`; tests pass a fake). Every call may block (launchctl, a wait for the
/// service to stop): `EngineConnection` makes them off the main actor.
public protocol ServiceInstalling: Sendable {
    func status() -> InstallerStatus
    var autostart: Bool { get }
    /// Whether launchd has the job loaded: then `uninstall` stops its service.
    var isLoaded: Bool { get }
    func ensureCurrent(program: URL) throws -> EnsureOutcome
    /// The program the LaunchAgent records now, nil when there is none or it does not read. Only a read: nothing is
    /// rewritten (`ensureCurrent` may).
    func recordedProgram() -> URL?
    @discardableResult func install(program: URL) throws -> InstallerStatus
    func uninstall() throws
    /// Starts the service however this home runs it: launchd's job, or an unmanaged run when there is none.
    func launch(program: URL) throws -> StartOutcome
    func setAutostart(_ on: Bool) throws
}

extension ServiceInstaller: ServiceInstalling {}

/// What Settings › Engine asks for that stops the live service.
public enum EngineAction: Equatable, Sendable {
    /// Install (or Use this app's engine).
    case install
    case restart
    /// Remove the LaunchAgent.
    case remove
    case stop
}

/// An action that waits for the owner's word, as `running` would be cut short by it.
public struct PendingEngineAction: Equatable, Sendable {
    public var action: EngineAction
    public var running: RunningWork

    /// What the owner is asked.
    var question: String? { action == .stop ? running.stopQuestion : running.question }
}

/// The app's side of the engine service (Plan R Task 19, spec §6.4): the app never runs an engine of its own. It connects
/// first (ruling 8), checks the LaunchAgent names this app's `brahma` (`ensureCurrent`; a different program that exists is the
/// owner's call, `repointCandidate`, ruling 9), and starts the service when none answers: launchd's job, or an unmanaged run
/// when the LaunchAgent is not installed or the owner disabled it. Then it reads the service's status every `pollInterval`,
/// reconnecting with the client backoff (0.1 s doubling to 5 s). An older service is asked once per launch to restart on this
/// build (`RestartForUpgrade`, `UpgradeAsks`) and shown as `updatePending`; a newer one is never asked (`newerEngine`), nor one
/// whose order cannot be told (`otherBuild`, review B4). Quitting the app leaves the service running (`close`).
@MainActor @Observable
public final class EngineConnection {
    public private(set) var status: EngineStatus = .starting
    /// The service's last status report (every text in it is the service's: shown only through the gated paths).
    public private(set) var report: EngineStatusReport?
    /// The LaunchAgent as last read; nil before the first read or without an installer.
    public private(set) var installerStatus: InstallerStatus?
    public private(set) var autostart = true
    /// The program the LaunchAgent names when it is not this app's and still exists (ruling 9: the owner chooses).
    public private(set) var repointCandidate: URL?
    /// The LaunchAgent was looked at (`checkInstaller`) since this connection began.
    @ObservationIgnored private var installerChecked = false
    /// Starts by this connection since a service last answered (`quietLaunchLimit`).
    @ObservationIgnored private var quietLaunches = 0
    /// This connection stopped starting the service: it never came up (`notComingUp`).
    @ObservationIgnored private var gaveUp = false
    /// When the first of those starts was made (the time of day): an older `ServiceRefusal` is not about them.
    @ObservationIgnored private var quietSince: Date?
    /// Why the last start could not be made at all (`installer.launch` threw).
    @ObservationIgnored private var lastLaunchError: String?
    /// The owner kept the LaunchAgent's other `brahma` (`keepRecordedProgram`; review M1): `repointCandidate` stays, so
    /// Settings › Engine still offers this app's engine, and nothing asks any more.
    public private(set) var keptRecordedProgram = false
    /// The LaunchAgent's other program is gone, or no longer one that can be run (seen when it was read, or when it was to
    /// be started; review P1). Nothing is started while this stands, this app's program least of all: the owner is asked,
    /// with this app's engine offered.
    public private(set) var repointCandidateGone = false
    /// The engine that last answered was an older one of the LaunchAgent's other program (R2). Kept through the starts that
    /// follow, whatever the status becomes: until the owner chooses or an install or a removal ends the question, no start
    /// from here runs another program than that one.
    @ObservationIgnored private var servedByOther = false
    /// The other program was found gone, and the owner has not chosen since (R1): nothing is started, of either program,
    /// also once it is back (`repointCandidateGone` false again, the normal question open).
    @ObservationIgnored private var choiceBeforeStart = false
    /// The program a Restart starts, as it was when the owner asked (before any wait for running work).
    @ObservationIgnored private var restartOther: URL?
    /// An installer or service action is running (Settings › Engine's buttons wait).
    public private(set) var working = false
    /// The last action's failure (raw: drawn through the app-wide gate, `AppModel.shownEngineProblem`).
    var problem: String?
    /// Fix-check: an install, a restart or a removal asked while work runs: the owner chooses to wait for it (`proceedWhenIdle`,
    /// the default) or interrupt it (`proceedNow`); a stop asked then only waits for their word (`proceedNow`). Nil when
    /// nothing is asked.
    public private(set) var pending: PendingEngineAction?
    /// The action waits for this much running work to finish (the engine held: nothing new starts).
    public private(set) var waitingForWork: Int?

    /// The owner cancelled the action that waits.
    @ObservationIgnored private var actionCancelled = false
    @ObservationIgnored public let paths: BrahmaPaths
    @ObservationIgnored let client: any EngineClientProtocol
    @ObservationIgnored let installer: (any ServiceInstalling)?
    /// The `brahma` this app starts the service with (the bundle's `Contents/Helpers/brahma`); nil: none found.
    @ObservationIgnored let program: URL?
    @ObservationIgnored let build: BuildStamp
    @ObservationIgnored let ownerKey: @Sendable () -> Data?
    /// Where the owner key's hash lives: `start` makes the owner key when there is none (only the app and `brahma owner init`
    /// make it; owner commands are default-deny without one). Nil: nothing is made (tests).
    @ObservationIgnored let ownerKeyStore: (any OwnerKeyStore)?
    @ObservationIgnored let pollInterval: Duration
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    /// Awake seconds (`AwakeTime.uptime`); tests pass their own.
    @ObservationIgnored let now: @Sendable () -> Double
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var backoff = ReconnectBackoff()
    /// The owner stopped the service from here: it is not started again until they start it.
    @ObservationIgnored private(set) var ownerStopped = false
    /// The engine build `RestartForUpgrade` was sent to (once per build).
    @ObservationIgnored private(set) var upgradeAskedFor: BuildStamp?
    /// The service's state when it last answered.
    @ObservationIgnored private var lastState: ServiceState?
    /// When this connection last started the service (awake seconds); no second start inside `launchGrace`.
    @ObservationIgnored private var lastLaunch: Double?
    @ObservationIgnored private var polls = 0
    /// When a service that answered before was first found gone (awake seconds); reset when one answers.
    @ObservationIgnored private var goneSince: Double?
    /// The once-per-launch `RestartForUpgrade` (shared with the boot's `ClientStore`).
    @ObservationIgnored let upgradeAsks: UpgradeAsks
    /// Whether the owner stopped the service (`OwnerStopMarker`); tests pass their own.
    @ObservationIgnored let stoppedByOwner: @Sendable (BrahmaPaths) -> Bool
    /// Why the service refused to start, as it recorded it (`ServiceRefusal`).
    @ObservationIgnored let refusal: @Sendable (BrahmaPaths) -> ServiceRefusal.Record?
    /// The time of day (a refusal record's time is the file's).
    @ObservationIgnored let wallClock: @Sendable () -> Date
    /// Whether a program the LaunchAgent names can be run (the kept engine, before it is started from here).
    @ObservationIgnored let isExecutable: @Sendable (URL) -> Bool
    /// The pid of a live service (it holds `service.lock`), whether or not it answers.
    @ObservationIgnored let livePid: @Sendable (BrahmaPaths) -> Int32?
    /// Why no service can serve this data home at all (`EngineConnection.socketPathProblem`; tests' homes have long paths and
    /// no real socket).
    @ObservationIgnored let socketProblem: @Sendable (BrahmaPaths) -> String?
    /// A Load secrets is running (review B5): a second one is answered at once.
    @ObservationIgnored private(set) var loadingSecrets = false

    /// How long a started service is given to answer before it is started again.
    static let launchGrace: Double = 20
    /// How long `recheck` waits for the service's fresh doctor report.
    static let recheckWait: Duration = .seconds(120)
    /// How long a Load secrets may wait (a Keychain dialog waits on the owner).
    static let loadSecretsWait: Duration = .seconds(300)
    static let statusTimeout: Duration = .seconds(5)

    public init(paths: BrahmaPaths, client: any EngineClientProtocol, installer: (any ServiceInstalling)?, program: URL?,
                build: BuildStamp, ownerKeyStore: (any OwnerKeyStore)?, ownerKey: @escaping @Sendable () -> Data?,
                pollInterval: Duration = .seconds(1), upgradeAsks: UpgradeAsks = .shared,
                stoppedByOwner: @escaping @Sendable (BrahmaPaths) -> Bool = OwnerStopMarker.exists,
                refusal: @escaping @Sendable (BrahmaPaths) -> ServiceRefusal.Record? = ServiceRefusal.latest,
                wallClock: @escaping @Sendable () -> Date = { Date() },
                isExecutable: @escaping @Sendable (URL) -> Bool = { Darwin.access($0.path, X_OK) == 0 },
                livePid: (@Sendable (BrahmaPaths) -> Int32?)? = nil,
                socketProblem: @escaping @Sendable (BrahmaPaths) -> String? = EngineConnection.socketPathProblem,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Double = { AwakeTime.uptime() }) {
        self.paths = paths
        self.client = client
        self.installer = installer
        self.program = program
        self.build = build
        self.ownerKey = ownerKey
        self.ownerKeyStore = ownerKeyStore
        self.pollInterval = pollInterval
        self.upgradeAsks = upgradeAsks
        self.stoppedByOwner = stoppedByOwner
        self.refusal = refusal
        self.wallClock = wallClock
        self.isExecutable = isExecutable
        self.livePid = livePid ?? { ServiceLockRecord.live($0)?.pid }
        self.socketProblem = socketProblem
        self.sleep = sleep
        self.now = now
    }

    // MARK: A service that does not come up (final review F4)

    /// How many starts by this connection go unanswered before it stops starting and says why.
    static let quietLaunchLimit = 3

    /// Why no service will ever answer at this data home, known without starting one: its socket path is too long.
    public nonisolated static func socketPathProblem(_ paths: BrahmaPaths) -> String? {
        let path = paths.serviceSocket.path
        return path.utf8.count > LocalSocket.maxPathBytes ? "The engine can't run for this data home: " + EngineSocket.tooLong(path: path) + "." : nil
    }

    /// What the owner reads after `quietLaunchLimit` unanswered starts: the service's own reason when it left one
    /// (`ServiceRefusal`); a service that runs and does not answer, called that, with the way out; else where to look.
    func notComingUp() -> String {
        // A live service first: it removed any earlier refusal when it started, so one that is there is not its own.
        if let pid = livePid(paths) {
            return "The engine service is running (pid \(pid)) but does not answer. In Terminal, run brahma engine kill to end it, then press Retry."
        }
        // Review L5: only a refusal of one of these starts. A record from before the first of them is another day's, and
        // maybe another cause's (a second of slack for the file's time).
        if let record = refusal(paths), let since = quietSince, record.at >= since.addingTimeInterval(-1) {
            return "The engine service does not start: \(record.text). Fix that, then press Retry." + keptOffer
        }
        // Review L6: a start that could not even be made says why itself.
        if let lastLaunchError {
            return "The engine service could not be started: \(lastLaunchError). Fix that, then press Retry." + keptOffer
        }
        return generic + keptOffer
    }

    /// Which program a start runs in place of this app's (review P1: one answer for the automatic start, Start, Retry and
    /// Restart): the LaunchAgent's other one whenever the owner kept it (for as long as this connection holds that choice),
    /// or while the engine that runs is an older one of it. Neither Keep nor a restart turns into a switch of programs.
    private var otherProgram: URL? {
        if keptRecordedProgram || servedByOther { return repointCandidate }
        if case .olderElsewhere = status { return repointCandidate }
        return nil
    }

    /// The question about the LaunchAgent's other program is over (an install, a removal, a LaunchAgent that names this
    /// app's program): nothing of it is kept.
    private func endChoice() {
        repointCandidate = nil
        keptRecordedProgram = false
        repointCandidateGone = false
        servedByOther = false
        choiceBeforeStart = false
    }

    /// The other program is there again after it was gone. Nothing is started for that alone.
    static func otherBack(_ other: URL) -> String {
        "The login service's engine (\(other.path)) can be run again. Nothing was started: choose in Settings › Engine whether to "
            + "keep it or to use this app's engine."
    }

    /// R1: the other program looked at again, when the owner acts (Retry, Start, Restart) and before "gone" is said. The
    /// LaunchAgent is read again first (only read: `brahma engine install` may have changed it since): one that names this
    /// app's program ends the question, another program replaces the one asked about (a Keep was for the old one). Then
    /// whether it can be run: one that is back is no longer "gone", and the normal question is open.
    private func lookAgainAtOther() async {
        guard repointCandidate != nil else { return }
        if let installer, let program {
            if let recorded = await Self.offMain({ installer.recordedProgram() }) {
                if recorded.standardizedFileURL.path.lowercased() == program.standardizedFileURL.path.lowercased() {
                    endChoice()
                    return
                }
                if recorded != repointCandidate {
                    // Another program than the one asked about: a new question, and nothing starts before its answer.
                    repointCandidate = recorded
                    keptRecordedProgram = false
                    servedByOther = false
                    choiceBeforeStart = true
                }
            }
        }
        guard let other = repointCandidate else { return }
        if isExecutable(other) { repointCandidateGone = false } else if !repointCandidateGone { markOtherGone() }
    }

    /// While the kept engine is the one being started: which it is, and the way to this app's.
    private var keptOffer: String {
        guard keptRecordedProgram, let kept = repointCandidate else { return "" }
        return " The engine you kept (\(kept.path)) is the one being started; to run this app's instead, choose Use this app's engine "
            + "in Settings › Engine."
    }

    /// The other program's start was refused. This app's is not started in its place: that switch is the owner's.
    private func otherNotStarted(_ other: URL, _ why: String) -> String {
        "\(keptRecordedProgram ? "The engine you kept" : "The login service's engine") (\(other.path)) can't be started: \(why). "
            + "Brahma did not start its own engine in its place; to do that, choose Use this app's engine in Settings › Engine."
    }

    /// The other program is gone, or not one that can be run. Said once for every way it is found.
    static func otherGone(_ other: URL, restart: Bool = false) -> String {
        "The login service's engine (\(other.path)) is gone, or is no longer a program that can be run, so "
            + (restart ? "the engine was not restarted. " : "it was not started. ")
            + "Brahma did not start its own engine in its place; to do that, choose Use this app's engine in Settings › Engine."
    }

    /// The other program cannot be run (review P1): the owner's Keep, if any, is over and they are asked again
    /// (`repointCandidateGone`: Settings › Engine offers this app's engine). Nothing is tried again and nothing else started.
    private func markOtherGone() {
        keptRecordedProgram = false
        repointCandidateGone = true
        choiceBeforeStart = true
        if case .olderElsewhere = status { status = .olderElsewhere(kept: false) }
    }

    private var generic: String {
        "The engine service was started \(quietLaunches) times and did not come up. In Terminal, run brahma engine logs --stderr "
            + "to see why (or brahma engine serve to watch it start), then press Retry."
    }

    /// Whether the service answered at the last poll.
    public var isConnected: Bool { report != nil && lastState != nil }

    // MARK: Monitor

    /// Starts watching the service (once): the first poll connects, then the LaunchAgent is checked, then the service is
    /// started when it did not answer.
    public func start() {
        guard monitor == nil else { return }
        // A missing key is made; an existing one is never replaced here (a lost hash is `OwnerKeyRotation`'s, with presence).
        if let ownerKeyStore {
            try? OwnerKey.ensure(paths: paths, store: ownerKeyStore)
            // A hash an earlier build stored is read once here, where the owner just opened the app (macOS may ask), and
            // stored again in the form the service reads without asking. Off the main actor: the question waits for its
            // answer. Refused: the service keeps saying what to do, and the next start of the app asks again.
            if case .unreadable = ownerKeyStore.reading(for: paths) {
                let paths = self.paths
                Task.detached {
                    do { _ = try ownerKeyStore.migrateAsOwner(for: paths) } catch {}   // the service's state says it
                }
            }
        }
        status = .starting
        monitor = Task { [weak self] in await self?.run() }
    }

    /// Stops watching and closes the connection. The service keeps running (RQ1).
    public func close() async {
        monitor?.cancel()
        monitor = nil
        await client.close()
    }

    private func run() async {
        var first = true
        while !Task.isCancelled {
            let reached = await poll()
            if first {
                first = false
                if !installerChecked { await checkInstaller() }
            }
            if reached {
                backoff.succeeded()
                if polls % 30 == 1 { await readInstaller() }
                do { try await sleep(pollInterval) } catch { return }
            } else {
                await unreachable()
                backoff.failed()
                do { try await sleep(backoff.pending ?? ReconnectBackoff.initial) } catch { return }
            }
        }
    }

    /// One status read; false when no service answered.
    @discardableResult
    func poll() async -> Bool {
        polls += 1
        let welcome: Welcome, read: EngineStatusReport
        do {
            welcome = try await client.connect()
            read = try await client.status(timeout: Self.statusTimeout)
        } catch {
            report = nil
            return false
        }
        report = read
        lastState = read.state
        lastLaunch = nil
        goneSince = nil
        quietLaunches = 0
        gaveUp = false
        quietSince = nil
        lastLaunchError = nil
        let engine = welcome.build
        if !engine.mismatches(build) {
            status = EngineStatus(read.state)
            servedByOther = false   // this app's build answers
        } else if engine.isOlder(than: build) {
            // Final review F6: the LaunchAgent is looked at before the first ask (the monitor's own look comes after its
            // first poll). While it names another `brahma` that exists, a restart would only start that older program
            // again: nothing is asked until the owner chose this app's engine (the install restarts it) and nothing after
            // they chose to keep the other one.
            if !installerChecked { await checkInstaller() }
            if repointCandidate == nil {
                status = .updatePending
                await askForUpgrade(engineBuild: engine)
            } else {
                // Review L3: nothing is updating; an older engine of another program runs, and stays until the owner chooses.
                status = .olderElsewhere(kept: keptRecordedProgram)
                servedByOther = true
            }
        } else if engine.isNewer(than: build) {
            status = .newerEngine
        } else {
            status = .otherBuild
        }
        return true
    }

    /// An older service is asked to finish its work and restart on this build: once per launch (`UpgradeAsks`, shared with
    /// the boot's store open).
    private func askForUpgrade(engineBuild: BuildStamp) async {
        guard let key = ownerKey() else {
            problem = "the engine service is an older build and this app has no owner key to ask it to restart"
            return
        }
        guard upgradeAsks.claim() else { return }
        upgradeAskedFor = engineBuild
        do { _ = try await client.restartForUpgrade(ownerKey: key) } catch {
            problem = "the engine service did not accept the restart for this version: \(error)"
        }
    }

    /// No service answered (review B3). The installer is read again (a job launchd let go is no longer `loaded`). A service the
    /// owner stopped (from here, or `OwnerStopMarker`: `brahma engine stop`) is `stopped` and left alone (past this
    /// connection's own start's grace). Otherwise it is started: at once when none answered since this connection began;
    /// within `launchGrace` of this connection's own start or of a loaded job's going (launchd's `KeepAlive` may be
    /// restarting it), `starting`; after that, started from here
    /// (`launch`: a loaded job is kickstarted), so a job that exited cleanly between polls (a `busy` exit, `brahma engine
    /// kill`) never leaves the app at `starting`.
    private func unreachable() async {
        await readInstaller()
        // Final review F4: a data home no service can serve is said at once; nothing is started for it.
        if let why = socketProblem(paths) {
            status = .failed(why)
            return
        }
        if ownerStopped {
            status = .stopped
            return
        }
        // An install, a restart or a removal runs: it stopped the service and starts the next one itself.
        if working {
            status = .starting
            return
        }
        // This connection's own start (Start, Restart, Install) is given its grace first: the marker it may still find is
        // the stop that start undoes (the service removes it when it starts).
        if let lastLaunch, now() - lastLaunch < Self.launchGrace {
            status = .starting
            return
        }
        if lastState != nil || goneSince != nil, stoppedByOwner(paths) {
            status = .stopped
            return
        }
        if lastState != nil {
            if goneSince == nil { goneSince = now() }
            lastState = nil
        }
        if let goneSince, installerStatus == .loaded, now() - goneSince < Self.launchGrace {
            status = .starting
            return
        }
        // Final review F4: never "Starting" for ever. After `quietLaunchLimit` starts with no answer nothing more is
        // started from here; the state says why (read again at every poll) until a service answers or the owner retries.
        if quietLaunches >= Self.quietLaunchLimit {
            gaveUp = true
            status = .failed(notComingUp())
            return
        }
        await launch()
    }

    /// Starts the service (launchd's job, or an unmanaged run). Nothing to start it with: `stopped` and why.
    /// `recorded`: the LaunchAgent's other program, for a restart of the engine the owner has not switched from (review M1).
    ///
    /// Every other start (none answers, Start, Retry) runs the program the owner kept, while this connection holds that
    /// choice. One that cannot be started (gone, not a program, or the start is refused) is said, and this app's program is
    /// not started in its place.
    ///
    /// `owner`: the owner asked (Start, Retry): a program found gone is looked at again (R1).
    private func launch(recorded: URL? = nil, owner: Bool = false) async {
        if owner, choiceBeforeStart { await lookAgainAtOther() }
        var other = recorded ?? otherProgram
        if !choiceBeforeStart, let found = other, !isExecutable(found) {
            // Before "gone" is said the LaunchAgent is read again; it may name this app's program by now (then there is
            // no question left), or another one.
            await lookAgainAtOther()
        }
        // Review P1, R1: the LaunchAgent's other program is gone, or was and the owner has not chosen since: no start, of
        // either program; one that is back is said, and the question is theirs.
        if choiceBeforeStart, let asked = repointCandidate {
            status = .failed(repointCandidateGone ? Self.otherGone(asked) : Self.otherBack(asked))
            return
        }
        if repointCandidate == nil { other = nil }
        guard let installer, let program = other ?? program else {
            status = .stopped
            problem = problem ?? "this app has no engine program to start (Contents/Helpers/brahma is missing)"
            return
        }
        if let other, !isExecutable(other) {
            // No start was made and none is tried again: the owner is asked.
            markOtherGone()
            status = .failed(Self.otherGone(other))
            return
        }
        lastLaunch = now()
        lastState = nil
        if quietLaunches == 0 { quietSince = wallClock() }
        quietLaunches += 1
        status = .starting
        do {
            _ = try await Self.offMain { try installer.launch(program: program) }
            lastLaunchError = nil
        } catch {
            lastLaunchError = "\(error)"
            status = .failed(other.map { otherNotStarted($0, "\(error)") } ?? "the engine service could not be started: \(error)")
        }
        await readInstaller()
    }

    /// Ruling 9: the plist is rewritten on its own only when the program it names is gone; a different one that exists is
    /// the owner's choice (`repointCandidate`).
    private func checkInstaller() async {
        installerChecked = true
        guard let installer, let program else { return }
        do {
            switch try await Self.offMain({ try installer.ensureCurrent(program: program) }) {
            case .needsOwner(let recorded):
                repointCandidate = recorded
                // Review P1: named while work runs, and gone (`ServiceInstaller.ensureCurrent` leaves the choice to the owner).
                if isExecutable(recorded) { repointCandidateGone = false } else { markOtherGone() }
            case .current, .rewrote, .notInstalled:
                endChoice()
            }
        } catch {
            if case ServiceInstallerError.invalid = error {} else { problem = "the login service could not be checked: \(error)" }
        }
        await readInstaller()
    }

    private func readInstaller() async {
        guard let installer else { return }
        let (state, on) = await Self.offMain { (installer.status(), installer.autostart) }
        installerStatus = state
        autostart = on
    }

    // MARK: Requests

    /// The owner's Retry: the service runs its doctor again (`Recheck`). Review B5: what happened, told apart (`RecheckOutcome`).
    public func recheck() async -> RecheckOutcome {
        // Final review F4: no service came up and this connection stopped starting one: Retry starts it again.
        if gaveUp {
            gaveUp = false
            quietLaunches = 0
            lastLaunch = nil
            problem = nil
            await launch(owner: true)
            return .requested
        }
        // R1: nothing is started while the question about a program that was gone is open; Retry looks at it again.
        if choiceBeforeStart, report == nil {
            problem = nil
            await launch(owner: true)
            return .requested
        }
        guard let key = ownerKey() else {
            problem = "this app has no owner key to ask the engine service"
            return .notSent
        }
        let running = lastState == .running
        let before = report?.doctor?.at
        do { try await client.recheck(ownerKey: key) } catch {
            problem = "the engine service did not run its check: \(error)"
            return .notSent
        }
        // A stopped, failed or crash-looping service starts again from its doctor; the status shows how that goes.
        guard running else { return .requested }
        let deadline = now() + Double(Self.recheckWait.components.seconds)
        while now() < deadline {
            if let read = try? await client.status(timeout: Self.statusTimeout) {
                report = read
                if let doctor = read.doctor, doctor.at != before { return .finished(doctor) }
            }
            do { try await sleep(.milliseconds(500)) } catch { return .unfinished }
        }
        problem = "the engine service's check did not finish in time"
        return .unfinished
    }

    /// The owner's Load secrets (spike 3): the service reads every secret with the interactive store, so macOS may ask the
    /// owner to allow access to it. Throws what the service answered.
    public func loadSecrets() async throws {
        guard let key = ownerKey() else { throw EngineConnectionError.noOwnerKey }
        // Review B5: one at a time (the first may be waiting on the owner's Keychain dialog).
        guard !loadingSecrets else { throw EngineConnectionError.loadInProgress }
        loadingSecrets = true
        defer { loadingSecrets = false }
        try await client.loadSecrets(interactive: true, ownerKey: key, timeout: Self.loadSecretsWait)
        await poll()
    }

    /// ⌥ Quit and Stop (ruling 18): `Shutdown(now)`, waiting at most `timeout` for the reply; then this returns whatever
    /// happened (the service finishes on its own, or launchd handles it; the app never kills it). True when it answered.
    @discardableResult
    public func shutdown(timeout: Duration) async -> Bool {
        ownerStopped = true
        guard let key = ownerKey() else {
            problem = "this app has no owner key to stop the engine service"
            return false
        }
        status = .stopping
        let client = self.client
        let answered = Flag()
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            once.install(continuation)
            Task.detached {
                do {
                    try await client.shutdown(ownerKey: key, timeout: timeout)
                    answered.set()
                } catch {}
                once.fire()
            }
            once.fire(afterAwake: timeout)
        }
        return answered.value
    }

    /// STOP EVERYTHING's nudge (ruling 18): send-only and bounded, so a wedged service never holds the stop up.
    public func nudge() { client.nudge() }

    // MARK: Settings › Engine

    /// Starts the service after the owner stopped it (or it stopped).
    public func startService() async {
        ownerStopped = false
        lastLaunch = nil
        quietLaunches = 0
        gaveUp = false
        await act { await self.launch(owner: true) }
        await poll()
    }

    /// Stops the service (`Shutdown(now)`, 15 s for the reply); it stays stopped until the owner starts it. At once when
    /// nothing runs; otherwise the owner is asked first (`pending`), as a stop interrupts it.
    public func stopService() async {
        await act {
            let running = await self.runningWork()
            guard !running.mayRun else {
                self.pending = PendingEngineAction(action: .stop, running: running)
                return
            }
            _ = await self.shutdown(timeout: .seconds(15))
        }
    }

    /// What the live service runs now, as its status says (nothing is held): none without one.
    public func runningWork() async -> RunningWork {
        if let read = try? await client.status(timeout: Self.statusTimeout) { return RunningWork(read.drainable) }
        return await isLockHeld() ? .unknown : .count(0)
    }

    /// Stops the service, waits for it to go (at most 30 s), and starts it again; never over running work silently.
    ///
    /// Review M1: a service of another build whose order cannot be told (`otherBuild`), while the LaunchAgent names another
    /// program: a restart could start either, so none is made; the owner's choice of this app's engine is what runs this
    /// version.
    ///
    /// Review P1: which program starts is the owner's choice, not the status of the moment (`otherProgram`), and it is
    /// recorded here, before any wait. A kept program is restarted whatever the engine's build is; `otherBuild` refuses
    /// only while nothing is kept. A program that is gone is never restarted for: the running engine is left alone.
    public func restartService() async {
        // R1: looked at again first, and before anything is stopped. A program that is back is said; the choice is the
        // owner's before any restart.
        if repointCandidate != nil {
            await lookAgainAtOther()
            if choiceBeforeStart, !repointCandidateGone, let back = repointCandidate {
                await act { self.problem = Self.otherBack(back) }
                return
            }
        }
        let other = otherProgram
        if status == .otherBuild, other == nil, let recorded = repointCandidate {
            await act {
                self.problem = "the login service runs another copy of Brahma (\(recorded.path)), so a restart could start that one again; "
                    + "choose Use this app's engine to run this version"
            }
            return
        }
        if let gone = repointCandidateGone ? repointCandidate : other.flatMap({ isExecutable($0) ? nil : $0 }) {
            await act {
                self.markOtherGone()
                self.problem = Self.otherGone(gone, restart: true)
            }
            return
        }
        restartOther = other
        await request(.restart)
    }

    /// Installs the LaunchAgent for this app's `brahma` (a running service is stopped and started again by launchd); never
    /// over running work silently.
    public func install() async {
        guard installer != nil, program != nil else { return }
        await request(.install)
    }

    /// Removes the LaunchAgent (its service stops; the app then runs the service unmanaged); never over running work silently.
    /// A job launchd has not loaded runs no service, so nothing is interrupted.
    public func uninstall() async {
        guard let installer else { return }
        guard await Self.offMain({ installer.isLoaded }) else { return await act { await self.performRemove(nil) } }
        await request(.remove)
    }

    /// Fix-check: `action` at once when nothing runs. The engine is held while this looks (so nothing starts under it); while
    /// work runs, or a live engine does not say, nothing is done and the owner is asked (`pending`).
    private func request(_ action: EngineAction) async {
        await act {
            guard await self.isServiceLive() else {
                // None runs. One launchd is about to start again (it crashed, or restarted) may have work by then: asked about.
                guard !self.ownerStopped, !self.stoppedByOwner(self.paths), await self.isJobLoaded() else {
                    return await self.perform(action, nil)
                }
                self.pending = PendingEngineAction(action: action, running: .unknown)
                return
            }
            guard let hold = self.newHold() else {
                self.pending = PendingEngineAction(action: action, running: .unknown)
                return
            }
            let running = (try? await self.renew(hold)) ?? .unknown
            guard !running.mayRun else {
                await self.release(hold)
                self.pending = PendingEngineAction(action: action, running: running)
                return
            }
            await self.perform(action, hold)
        }
    }

    /// The owner's default for an action over running work: the engine is held (nothing new starts) until none runs, then the
    /// action (`DrainWait`, as `EngineDrain`'s). Past `EngineDrain.limit`, or when the owner cancels (`cancelPending`), nothing
    /// is done and the hold is released; when the hold is refused, so is it, and the owner is asked again, with
    /// interrupting offered.
    public func proceedWhenIdle() async {
        guard let pending, pending.action != .stop else { return }
        let action = pending.action
        await act {
            defer { self.waitingForWork = nil }
            @MainActor func refused(_ why: String) {
                self.problem = why
                self.pending = PendingEngineAction(action: action, running: .unknown)
            }
            guard let hold = self.newHold() else {
                return refused("the owner key could not be read, so the engine was not held for the switch; nothing was switched")
            }
            var wait = DrainWait(now: self.now())
            while true {
                let look = await self.look(hold)
                switch wait.next(look, cancelled: self.actionCancelled, now: self.now()) {
                case .done:
                    self.waitingForWork = nil
                    return await self.perform(action, hold)
                case .again(let running):
                    if let running { self.waitingForWork = running }
                    do { try await self.sleep(.seconds(1)) } catch { return await self.release(hold) }
                case .end(let outcome):
                    await self.release(hold)
                    if outcome == .unfinished {
                        self.problem = "the running turns or other work did not finish within \(EngineDrain.limit.components.seconds / 60) minutes; nothing was switched"
                    }
                    return
                case .notHeld(let error):
                    await self.release(hold)
                    return refused("\(EngineSwitchError.notHeld(error))")
                }
            }
        }
    }

    /// The owner chose to interrupt the running work: the pending action at once.
    public func proceedNow() async {
        guard let action = pending?.action else { return }
        await act { await self.perform(action, nil) }
    }

    /// The owner dropped the action: the question goes, and a wait for running work ends at its next look.
    public func cancelPending() {
        pending = nil
        actionCancelled = true
    }

    /// Whether a service answers, or its lock names a live one that does not.
    private func isServiceLive() async -> Bool {
        if (try? await client.status(timeout: Self.statusTimeout)) != nil { return true }
        return await isLockHeld()
    }

    private func isLockHeld() async -> Bool {
        let paths = self.paths
        return await Self.offMain { ServiceLockRecord.live(paths) != nil }
    }

    /// One hold on the engine: the owner's proof and the hold's own token.
    private struct Hold {
        let key: Data
        let holder = HoldForUpgrade.newHolder()
    }

    /// A hold not taken yet; nil without an owner key.
    private func newHold() -> Hold? { ownerKey().map { Hold(key: $0) } }

    /// Holds the engine (or renews the hold); the work still running.
    private func renew(_ hold: Hold) async throws -> RunningWork {
        RunningWork(try await client.holdForUpgrade(ownerKey: hold.key, holder: hold.holder, leaseSeconds: EngineDrain.leaseSeconds).drainable)
    }

    private func look(_ hold: Hold) async -> DrainWait.Look {
        do { return .held(try await renew(hold)) } catch {
            if await isServiceLive() { return .refused(error) }
            let stopped = stoppedByOwner(paths)
            return .gone(stopped: stopped, respawns: stopped ? false : await isJobLoaded())
        }
    }

    /// Whether launchd has the job loaded: a service that is gone then comes back (`DrainWait`).
    private func isJobLoaded() async -> Bool {
        guard let installer else { return false }
        return await Self.offMain { installer.isLoaded }
    }

    /// Best effort: the lease ends on its own.
    private func release(_ hold: Hold) async {
        try? await client.releaseHold(ownerKey: hold.key, holder: hold.holder)
    }

    /// The action itself, under `hold` when it waited. The owner's Cancel is looked at once more, right before it.
    private func perform(_ action: EngineAction, _ hold: Hold?) async {
        guard !actionCancelled else {
            if let hold { await release(hold) }
            return
        }
        switch action {
        case .install: await performInstall(hold)
        case .restart: await performRestart(hold)
        case .remove: await performRemove(hold)
        case .stop: _ = await shutdown(timeout: .seconds(15))
        }
    }

    /// The install. One that fails changes nothing here (the repoint offer and the owner's stop stand), and the hold taken
    /// for it is released, so a service it did not stop goes on working.
    private func performInstall(_ hold: Hold?) async {
        guard let installer, let program else { return }
        do {
            _ = try await Self.offMain { try installer.install(program: program) }
            endChoice()
            ownerStopped = false
        } catch {
            problem = "the login service was not installed: \(error)"
            if let hold { await release(hold) }
        }
        lastLaunch = now()
        await readInstaller()
    }

    /// The restart. A service that did not stop in time is not started beside: it goes on (its hold released), and the owner is
    /// told. The stop is the restart's, so its mark is removed: a start that fails is tried again.
    ///
    /// Review M1: which program starts. A restart of an older engine from the LaunchAgent's other program
    /// (`olderElsewhere`) starts that program again, however this home runs it: the switch to this app's is the owner's
    /// (Use this app's engine), never a side effect.
    private func performRestart(_ hold: Hold?) async {
        // The owner's choice as it was when they asked (`restartService`), unless they switched meanwhile.
        let recorded = repointCandidate == nil ? nil : restartOther
        restartOther = nil
        // Gone since (a wait for running work may be long): a running engine is not stopped for a start that cannot be made.
        if let recorded, !isExecutable(recorded) {
            if let hold { await release(hold) }
            await lookAgainAtOther()
            if repointCandidate != nil {
                markOtherGone()
                problem = Self.otherGone(recorded, restart: true)
            } else {
                problem = "the login service names this app's engine now; press Restart again"
            }
            return
        }
        _ = await shutdown(timeout: .seconds(15))
        let deadline = now() + 30
        while now() < deadline, await isLockHeld() {
            do { try await sleep(.milliseconds(200)) } catch { return }
        }
        ownerStopped = false
        lastLaunch = nil
        clearStopMark()   // also of a stop still under way: it was not the owner's
        guard await !isLockHeld() else {
            if let hold { await release(hold) }
            problem = problem ?? "the engine service did not stop within 30 seconds, so it was not restarted; try again, or run brahma engine kill"
            return
        }
        await launch(recorded: recorded)
        await poll()
    }

    /// The mark a service leaves as it stops, removed after a stop that was an action's and not the owner's.
    private func clearStopMark() {
        do { try OwnerStopMarker.clear(paths) } catch {
            FileHandle.standardError.write(Data("brahma: the mark of the engine's stop was left: \(TerminalText.sanitize("\(error)"))\n".utf8))
        }
    }

    /// The removal. The hold is released whatever happened: a service it did not stop goes on working.
    private func performRemove(_ hold: Hold?) async {
        guard let installer else { return }
        do {
            try await Self.offMain { try installer.uninstall() }
            // R3: the LaunchAgent is gone, and with it the question about its program (as after an install).
            endChoice()
        } catch {
            problem = "the login service was not removed: \(error)"
        }
        if let hold { await release(hold) }
        await readInstaller()
        lastState = nil
        lastLaunch = nil
        if !ownerStopped {
            clearStopMark()
            await launch()
        }
    }

    /// Ruling 9: the owner chose this app's `brahma` over the one the LaunchAgent names.
    public func repoint() async { await install() }

    /// The owner keeps the LaunchAgent's program.
    /// The owner keeps the LaunchAgent's program (review M1): the choice is recorded and the program stays known, so
    /// nothing asks again and Settings › Engine still offers this app's engine.
    public func keepRecordedProgram() {
        guard let other = repointCandidate else { return }
        // R1: looked at again: a program that is back can be kept, one still gone cannot.
        guard isExecutable(other) else {
            if !repointCandidateGone { markOtherGone() }
            return
        }
        repointCandidateGone = false
        choiceBeforeStart = false
        keptRecordedProgram = true
        if case .olderElsewhere = status { status = .olderElsewhere(kept: true) }
    }

    /// Whether the service starts at login.
    public func setAutostart(_ on: Bool) async {
        guard let installer else { return }
        await act {
            do { try await Self.offMain { try installer.setAutostart(on) } } catch {
                self.problem = "the login setting was not changed: \(error)"
            }
            await self.readInstaller()
        }
    }

    private func act(_ body: @escaping @MainActor () async -> Void) async {
        guard !working else { return }
        working = true
        problem = nil
        pending = nil
        actionCancelled = false
        // An owner's action starts the count of unanswered starts again (final review F4).
        quietLaunches = 0
        gaveUp = false
        await body()
        working = false
    }

    /// `body` on a thread of the cooperative pool, never the main actor (launchctl and the installer's waits block).
    nonisolated static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }

    nonisolated static func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await Task.detached { body() }.value
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.withLock { flag = true } }
        var value: Bool { lock.withLock { flag } }
    }
}

package enum EngineConnectionError: Error, Equatable, CustomStringConvertible {
    case noOwnerKey
    case loadInProgress
    package var description: String {
        switch self {
        case .noOwnerKey: "this app has no owner key to ask the engine service"
        case .loadInProgress: "loading the secrets is already in progress (macOS may be waiting for you to answer its Keychain dialog)"
        }
    }
}

/// What the owner's Retry got (review B5).
public enum RecheckOutcome: Equatable, Sendable {
    /// The running service ran its check: its fresh counts.
    case finished(DoctorLine)
    /// The service was not running: it was asked to start again from its check (the status shows how that goes).
    case requested
    /// The running service did not finish its check in time.
    case unfinished
    /// Not asked: no owner key, or the service did not take the request (`problem` says which).
    case notSent
}

/// The once-per-launch `RestartForUpgrade` (review B4): the boot's store open and the connection share it, so an older
/// service is asked at most once while this app runs.
public final class UpgradeAsks: @unchecked Sendable {
    public static let shared = UpgradeAsks()
    private let lock = NSLock()
    private var asked = false

    public init() {}

    /// True the first time only.
    public func claim() -> Bool { lock.withLock { defer { asked = true }; return !asked } }
    public var claimed: Bool { lock.withLock { asked } }
}

extension EngineConnection {
    /// The last lines of the service's log (`<home>/logs/engine.log`, written through the secret gate), read without
    /// following a link: at most `maxLines`, from at most the last 64 KB. Shown only through the app-wide gate.
    nonisolated static func logTail(paths: BrahmaPaths, maxLines: Int = 200) -> [String] {
        guard let fd = try? EngineFiles.openFileNoFollow(under: paths.home, "logs/\(ServiceLog.fileName)", flags: O_RDONLY) else { return [] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > 65_536 ? size - 65_536 : 0
        do { try handle.seek(toOffset: start) } catch { return [] }
        guard let data = try? handle.readToEnd() else { return [] }
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if start > 0, !lines.isEmpty { lines.removeFirst() }   // a partial first line
        return Array(lines.suffix(maxLines))
    }
}
