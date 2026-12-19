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
    func holdForUpgrade(ownerKey: Data, leaseSeconds: Int) async throws -> HoldStatus
    func releaseHold(ownerKey: Data) async throws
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
    public func holdForUpgrade(ownerKey: Data, leaseSeconds: Int) async throws -> HoldStatus {
        try await client.holdForUpgrade(ownerKey: ownerKey, leaseSeconds: leaseSeconds)
    }
    public func releaseHold(ownerKey: Data) async throws { _ = try await client.releaseHold(ownerKey: ownerKey) }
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
    func ensureCurrent(program: URL) throws -> EnsureOutcome
    @discardableResult func install(program: URL) throws -> InstallerStatus
    func uninstall() throws
    /// Starts the service however this home runs it: launchd's job, or an unmanaged run when there is none.
    func launch(program: URL) throws -> StartOutcome
    func setAutostart(_ on: Bool) throws
}

extension ServiceInstaller: ServiceInstalling {}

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
    /// An installer or service action is running (Settings › Engine's buttons wait).
    public private(set) var working = false
    /// The last action's failure (raw: drawn through the app-wide gate, `AppModel.shownEngineProblem`).
    var problem: String?
    /// Fix-check: Install (or Use this app's engine) asked while these turns run: the owner chooses to wait for them
    /// (`installAfterRunningTurns`, the default) or interrupt them (`installInterrupting`); nil when nothing is asked.
    public private(set) var switchPending: RunningTurns?
    /// The switch waits for this many running turns to finish (the engine held: nothing new starts).
    public private(set) var switchWaitingFor: Int?

    /// The owner cancelled the switch that waits.
    @ObservationIgnored private var switchCancelled = false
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
        self.sleep = sleep
        self.now = now
    }

    /// Whether the service answered at the last poll.
    public var isConnected: Bool { report != nil && lastState != nil }

    // MARK: Monitor

    /// Starts watching the service (once): the first poll connects, then the LaunchAgent is checked, then the service is
    /// started when it did not answer.
    public func start() {
        guard monitor == nil else { return }
        // A missing key is made; an existing one is never replaced here (a lost hash is `OwnerKeyRotation`'s, with presence).
        if let ownerKeyStore { try? OwnerKey.ensure(paths: paths, store: ownerKeyStore) }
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
                await checkInstaller()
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
        let engine = welcome.build
        if !engine.mismatches(build) {
            status = EngineStatus(read.state)
        } else if engine.isOlder(than: build) {
            status = .updatePending
            await askForUpgrade(engineBuild: engine)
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
        if ownerStopped {
            status = .stopped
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
        await launch()
    }

    /// Starts the service (launchd's job, or an unmanaged run). Nothing to start it with: `stopped` and why.
    private func launch() async {
        guard let installer, let program else {
            status = .stopped
            problem = problem ?? "this app has no engine program to start (Contents/Helpers/brahma is missing)"
            return
        }
        lastLaunch = now()
        lastState = nil
        status = .starting
        do {
            _ = try await Self.offMain { try installer.launch(program: program) }
        } catch {
            status = .failed("the engine service could not be started: \(error)")
        }
        await readInstaller()
    }

    /// Ruling 9: the plist is rewritten on its own only when the program it names is gone; a different one that exists is
    /// the owner's choice (`repointCandidate`).
    private func checkInstaller() async {
        guard let installer, let program else { return }
        do {
            switch try await Self.offMain({ try installer.ensureCurrent(program: program) }) {
            case .needsOwner(let recorded): repointCandidate = recorded
            case .current, .rewrote, .notInstalled: repointCandidate = nil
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
        await act { await self.launch() }
        await poll()
    }

    /// Stops the service (`Shutdown(now)`, 15 s for the reply); it stays stopped until the owner starts it.
    public func stopService() async {
        await act { _ = await self.shutdown(timeout: .seconds(15)) }
    }

    /// Stops the service, waits for it to go (at most 30 s), and starts it again.
    public func restartService() async {
        await act {
            _ = await self.shutdown(timeout: .seconds(15))
            let paths = self.paths
            let deadline = self.now() + 30
            while self.now() < deadline, ServiceLockRecord.live(paths) != nil {
                do { try await self.sleep(.milliseconds(200)) } catch { return }
            }
            self.ownerStopped = false
            self.lastLaunch = nil
            await self.launch()
        }
        await poll()
    }

    /// Installs the LaunchAgent for this app's `brahma` (a running service is stopped and started again by launchd). Never
    /// over running turns silently (fix-check): the engine is held while the install looks (so none starts under it), and
    /// while turns run, or a live engine does not say, nothing is switched and the owner is asked (`switchPending`).
    public func install() async {
        guard installer != nil, program != nil, !working else { return }
        switchPending = nil
        await act {
            guard await self.isServiceLive() else { return await self.performInstall(held: nil) }
            guard let key = self.ownerKey() else {
                self.switchPending = .unknown
                return
            }
            do {
                let running = try await self.hold(key)
                guard running == 0 else {
                    await self.release(key)
                    self.switchPending = .count(running)
                    return
                }
            } catch {
                self.switchPending = .unknown
                return
            }
            await self.performInstall(held: key)
        }
    }

    /// The owner's default for a switch over running turns: the engine is held (nothing new starts) until none runs, then
    /// the install; past `EngineDrain.limit`, when the hold is refused or the owner cancels (`cancelSwitch`), nothing is
    /// switched and the hold is released.
    public func installAfterRunningTurns() async {
        guard !working else { return }
        switchPending = nil
        switchCancelled = false
        await act {
            defer { self.switchWaitingFor = nil }
            guard let key = self.ownerKey() else {
                self.problem = "the owner key could not be read, so the engine was not held for the switch; nothing was switched"
                return
            }
            let deadline = self.now() + Double(EngineDrain.limit.components.seconds)
            while true {
                let running: Int
                do { running = try await self.hold(key) } catch {
                    await self.release(key)
                    self.problem = "\(EngineSwitchError.notHeld(error))"
                    return
                }
                if running == 0 { break }
                self.switchWaitingFor = running
                if self.switchCancelled {
                    await self.release(key)
                    return
                }
                if self.now() >= deadline {
                    await self.release(key)
                    self.problem = "the running turns did not finish within \(EngineDrain.limit.components.seconds / 60) minutes; nothing was switched"
                    return
                }
                do { try await self.sleep(.seconds(1)) } catch {
                    await self.release(key)
                    return
                }
            }
            self.switchWaitingFor = nil
            await self.performInstall(held: key)
        }
    }

    /// The owner chose to interrupt the running turns: the install at once.
    public func installInterrupting() async {
        guard !working else { return }
        switchPending = nil
        await act { await self.performInstall(held: nil) }
    }

    /// The owner dropped the switch: the question goes, and a wait for running turns ends at its next look.
    public func cancelSwitch() {
        switchPending = nil
        switchCancelled = true
    }

    /// Whether a service answers, or its lock names a live one that does not.
    private func isServiceLive() async -> Bool {
        if (try? await client.status(timeout: Self.statusTimeout)) != nil { return true }
        let paths = self.paths
        return await Self.offMain { ServiceLockRecord.live(paths) != nil }
    }

    /// Holds the engine (or renews the hold); the turns still running.
    private func hold(_ key: Data) async throws -> Int {
        try await client.holdForUpgrade(ownerKey: key, leaseSeconds: EngineDrain.leaseSeconds).runningByCompany.values.reduce(0, +)
    }

    /// Best effort: the lease ends on its own.
    private func release(_ key: Data) async {
        try? await client.releaseHold(ownerKey: key)
    }

    /// The install. One that fails changes nothing here (the repoint offer and the owner's stop stand), and the hold taken
    /// with `held` is released, so a service it did not stop goes on working.
    private func performInstall(held key: Data?) async {
        guard let installer, let program else { return }
        do {
            _ = try await Self.offMain { try installer.install(program: program) }
            repointCandidate = nil
            ownerStopped = false
        } catch {
            problem = "the login service was not installed: \(error)"
            if let key { await release(key) }
        }
        lastLaunch = now()
        await readInstaller()
    }

    /// Ruling 9: the owner chose this app's `brahma` over the one the LaunchAgent names.
    public func repoint() async { await install() }

    /// The owner keeps the LaunchAgent's program.
    public func keepRecordedProgram() { repointCandidate = nil }

    /// Removes the LaunchAgent (its service stops); the app then runs the service unmanaged.
    public func uninstall() async {
        guard let installer else { return }
        await act {
            do { try await Self.offMain { try installer.uninstall() } } catch {
                self.problem = "the login service was not removed: \(error)"
            }
            await self.readInstaller()
            self.lastState = nil
            self.lastLaunch = nil
            if !self.ownerStopped { await self.launch() }
        }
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
