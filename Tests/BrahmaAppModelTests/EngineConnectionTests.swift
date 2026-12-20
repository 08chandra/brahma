import Testing
import Foundation
import BrahmaCore
import BrahmaEngineClient
@testable import BrahmaAppModel
import BrahmaService

/// The engine service as the app's tests see it: answers are scripted, every request recorded. No socket, no process.
final class FakeEngineClient: EngineClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _reachable = true
    private var _state: ServiceState = .running
    private var _build = BuildStamp(version: "1", build: "dev")
    private var _doctor: DoctorLine?
    private var _secretsHeld: [String] = []
    private var _alertsUnread: [String]?
    private var _requests: [String] = []
    private var _connects = 0
    /// A wedged service: requests that need an answer never get one.
    var wedged: Bool { get { lock.withLock { _wedged } } set { lock.withLock { _wedged = newValue } } }
    private var _wedged = false
    /// What `Recheck` sets the doctor to.
    var recheckGives: DoctorLine?
    var loadSecretsError: (any Error)?
    /// The sandbox canary's verdict the status carries.
    var canary: CanaryLine? { get { lock.withLock { _canary } } set { lock.withLock { _canary = newValue } } }
    private var _canary: CanaryLine?
    /// Where the engine's `PATH` is from, as the status carries it.
    var toolPath: ToolPathLine? { get { lock.withLock { _toolPath } } set { lock.withLock { _toolPath = newValue } } }
    private var _toolPath: ToolPathLine?
    /// A Load secrets that waits (the owner's Keychain dialog) until this is cleared.
    var loadHolds: Bool { get { lock.withLock { _loadHolds } } set { lock.withLock { _loadHolds = newValue } } }
    private var _loadHolds = false

    var reachable: Bool { get { lock.withLock { _reachable } } set { lock.withLock { _reachable = newValue } } }
    /// The work the status reports running (nil: it does not say).
    var running: Int? { get { lock.withLock { _running } } set { lock.withLock { _running = newValue } } }
    private var _running: Int? = 0
    /// The next holds throw this (an engine that does not take them).
    var holdError: (any Error)? { get { lock.withLock { _holdError } } set { lock.withLock { _holdError = newValue } } }
    private var _holdError: (any Error)?
    /// The holders' tokens, one per request: holds and releases.
    var holders: [String] { lock.withLock { _holders } }
    private var _holders: [String] = []
    /// What each `HoldForUpgrade` says runs, in turn (the last repeats).
    var holdRunning: [Int] { get { lock.withLock { _holdRunning } } set { lock.withLock { _holdRunning = newValue } } }
    private var _holdRunning: [Int] = [0]
    var state: ServiceState { get { lock.withLock { _state } } set { lock.withLock { _state = newValue } } }
    var build: BuildStamp { get { lock.withLock { _build } } set { lock.withLock { _build = newValue } } }
    var doctor: DoctorLine? { get { lock.withLock { _doctor } } set { lock.withLock { _doctor = newValue } } }
    var alertsUnread: [String]? { get { lock.withLock { _alertsUnread } } set { lock.withLock { _alertsUnread = newValue } } }
    var secretsHeld: [String] { get { lock.withLock { _secretsHeld } } set { lock.withLock { _secretsHeld = newValue } } }
    var requests: [String] { lock.withLock { _requests } }
    var connects: Int { lock.withLock { _connects } }

    private func record(_ what: String) { lock.withLock { _requests.append(what) } }

    private func hang() async {
        while wedged { await Task.yield() }
    }

    func connect() async throws -> Welcome {
        lock.withLock { _connects += 1 }
        guard reachable else { throw EngineClientError.notListening(path: "/scratch/run/engine.sock") }
        return Welcome(protocol: WireProtocol.version, build: build, schemaVersion: "x", engineId: "e", state: state, nonce: Data(count: 32))
    }

    func status(timeout: Duration) async throws -> EngineStatusReport {
        guard reachable else { throw EngineClientError.notListening(path: "/scratch/run/engine.sock") }
        return EngineStatusReport(state: state, pid: 4242, build: build, startedAt: Date(timeIntervalSince1970: 0),
                                  drainable: running,
                                  secretsHeldNames: secretsHeld, alertCredentialsUnread: alertsUnread, canary: canary, doctor: doctor, installer: .unmanaged,
                                  toolPath: toolPath)
    }

    func recheck(ownerKey: Data) async throws {
        record("Recheck")
        if let recheckGives { doctor = recheckGives }
    }

    func loadSecrets(interactive: Bool, ownerKey: Data, timeout: Duration) async throws {
        record("LoadSecrets(interactive: \(interactive))")
        while loadHolds { await Task.yield() }
        if let loadSecretsError { throw loadSecretsError }
        secretsHeld = []
        alertsUnread = []
    }

    func shutdown(ownerKey: Data, timeout: Duration) async throws {
        record("Shutdown(now)")
        await hang()
        state = .stopped
    }

    func restartForUpgrade(ownerKey: Data) async throws -> Accepted {
        record("RestartForUpgrade")
        return Accepted(deferredUntilResume: false)
    }

    func holdForUpgrade(ownerKey: Data, holder: String, leaseSeconds: Int) async throws -> HoldStatus {
        record("Hold")
        lock.withLock { _holders.append(holder) }
        if let holdError { throw holdError }
        let n: Int = lock.withLock { _holdRunning.count > 1 ? _holdRunning.removeFirst() : (_holdRunning.first ?? 0) }
        return HoldStatus(held: true, leaseRemainingSeconds: leaseSeconds, runningByCompany: [:], drainable: n)
    }

    func releaseHold(ownerKey: Data, holder: String) async throws {
        record("ReleaseHold")
        lock.withLock { _holders.append(holder) }
    }

    func nudge() { record("Nudge") }

    func close() async { record("close") }
}

/// A LaunchAgent the tests drive: no launchd, no process.
final class FakeInstaller: ServiceInstalling, @unchecked Sendable {
    private let lock = NSLock()
    private var _status: InstallerStatus
    private var _calls: [String] = []
    var ensure: EnsureOutcome = .current
    var autostart: Bool { lock.withLock { _autostart } }
    var isLoaded: Bool { status() == .loaded }
    /// Runs at each install (what stopping the service does to the fake client).
    var onInstall: @Sendable () -> Void = {}
    private var _autostart = true
    /// Runs at each launch (a test makes the fake service reachable there).
    var onLaunch: @Sendable () -> Void = {}

    init(_ status: InstallerStatus = .notInstalled) { _status = status }

    var calls: [String] { lock.withLock { _calls } }
    private func record(_ what: String) { lock.withLock { _calls.append(what) } }

    func status() -> InstallerStatus { lock.withLock { _status } }
    func ensureCurrent(program: URL) throws -> EnsureOutcome { record("ensureCurrent"); return ensure }
    /// The next installs throw this.
    var installError: ServiceInstallerError? { get { lock.withLock { _installError } } set { lock.withLock { _installError = newValue } } }
    private var _installError: ServiceInstallerError?
    func install(program: URL) throws -> InstallerStatus {
        record("install \(program.lastPathComponent)")
        if let installError { throw installError }
        onInstall()
        return lock.withLock {
            _status = .loaded
            return .loaded
        }
    }
    /// The program the LaunchAgent records when read again (nil: it does not say).
    var recorded: URL? { get { lock.withLock { _recorded } } set { lock.withLock { _recorded = newValue } } }
    private var _recorded: URL?
    func recordedProgram() -> URL? { recorded }
    /// The next uninstalls throw this.
    var uninstallError: ServiceInstallerError? { get { lock.withLock { _uninstallError } } set { lock.withLock { _uninstallError = newValue } } }
    private var _uninstallError: ServiceInstallerError?
    func uninstall() throws {
        record("uninstall")
        if let uninstallError { throw uninstallError }
        lock.withLock { _status = .notInstalled }
    }
    /// The next launches throw this.
    var launchError: ServiceInstallerError? { get { lock.withLock { _launchError } } set { lock.withLock { _launchError = newValue } } }
    private var _launchError: ServiceInstallerError?
    /// The program of each launch.
    var launched: [URL] { lock.withLock { _launched } }
    private var _launched: [URL] = []
    func launch(program: URL) throws -> StartOutcome {
        record("launch")
        lock.withLock { _launched.append(program) }
        if let launchError { throw launchError }
        onLaunch()
        return status() == .notInstalled ? .unmanaged(pid: 4242) : .launchd
    }
    func setAutostart(_ on: Bool) throws {
        record("autostart \(on)")
        lock.withLock { _autostart = on }
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func append(_ item: T) { lock.withLock { items.append(item) } }
    var values: [T] { lock.withLock { items } }
}

final class RanFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Bool?
    func set(_ value: Bool) { lock.withLock { v = value } }
    var value: Bool? { lock.withLock { v } }
}

final class Launches: @unchecked Sendable {
    private let lock = NSLock()
    private var at: [Double] = []
    func add(_ t: Double) { lock.withLock { at.append(t) } }
    var values: [Double] { lock.withLock { at } }
}

/// A manual clock: every wait the connection asks for parks until the test advances it (`advance`), the clock moving by that
/// wait. No test here waits on the wall clock, and nothing spins: the monitor runs one iteration per step.
final class FakeTime: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Duration] = []
    private var _now: Double = 1000
    private var sleeper: CheckedContinuation<Void, any Error>?
    private var sleeping: Duration = .zero
    private var parkWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelled = false

    var waits: [Duration] { lock.withLock { _waits } }
    var now: Double { lock.withLock { _now } }

    func sleep(_ d: Duration) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let (waiters, refuse): ([CheckedContinuation<Void, Never>], Bool) = lock.withLock {
                    if cancelled { return ([], true) }
                    _waits.append(d)
                    sleeper = c
                    sleeping = d
                    defer { parkWaiters = [] }
                    return (parkWaiters, false)
                }
                if refuse { c.resume(throwing: CancellationError()) }
                waiters.forEach { $0.resume() }
            }
        } onCancel: {
            let s: CheckedContinuation<Void, any Error>? = lock.withLock {
                cancelled = true
                defer { sleeper = nil }
                return sleeper
            }
            s?.resume(throwing: CancellationError())
        }
    }

    /// Returns once something sleeps on this clock.
    func parked() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if sleeper != nil { return true }
                parkWaiters.append(c)
                return false
            }
            if now { c.resume() }
        }
    }

    /// Something sleeps on this clock now.
    var hasSleeper: Bool { lock.withLock { sleeper != nil } }

    /// Ends the pending wait, the clock moved on by it.
    func advance() {
        let s: CheckedContinuation<Void, any Error>? = lock.withLock {
            guard let s = sleeper else { return nil }
            sleeper = nil
            _now += Double(sleeping.components.seconds) + Double(sleeping.components.attoseconds) / 1e18
            return s
        }
        s?.resume()
    }
}

@MainActor @Suite(.scratch) struct EngineConnectionTests {
    /// This test's clock (a suite instance per test).
    let time = FakeTime()
    /// `OwnerStopMarker` as this test sets it.
    let ownerStop = StopFlag()
    /// This test's once-per-launch upgrade ask (never the process-wide one).
    let asks = UpgradeAsks()
    static let appBuild = BuildStamp(version: "1", build: "dev")
    static let program = URL(fileURLWithPath: "/Applications/Brahma.app/Contents/Helpers/brahma")

    func connection(_ paths: BrahmaPaths, client: FakeEngineClient, installer: FakeInstaller? = FakeInstaller(), time: FakeTime? = nil,
                    key: Data? = Data("k".utf8), build: BuildStamp = appBuild) -> EngineConnection {
        EngineConnection(paths: paths, client: client, installer: installer, program: Self.program, build: build,
                         ownerKeyStore: nil, ownerKey: { key }, pollInterval: .seconds(1), upgradeAsks: asks,
                         stoppedByOwner: { [ownerStop] _ in ownerStop.value }, isExecutable: { _ in true }, socketProblem: { _ in nil },
                         sleep: { [clock = time ?? self.time] in try await clock.sleep($0) }, now: { [clock = time ?? self.time] in clock.now })
    }

    /// Steps the monitor (one iteration per wait, at most `max`) until `condition` holds.
    func until(_ clock: FakeTime? = nil, max: Int = 200, _ condition: @MainActor () -> Bool) async -> Bool {
        let clock = clock ?? time
        for _ in 0..<max {
            if condition() { return true }
            await clock.parked()
            if condition() { return true }
            clock.advance()
        }
        return condition()
    }

    /// Like `until`, for work that may end without sleeping again (never parks: a wait for a sleeper that never comes would
    /// hang the test): the pending wait is ended whenever there is one, else the main actor yields; at most `max` yields.
    func drive(_ clock: FakeTime? = nil, max: Int = 200_000, _ condition: @MainActor () -> Bool) async -> Bool {
        let clock = clock ?? time
        for _ in 0..<max {
            if condition() { return true }
            if clock.hasSleeper { clock.advance() } else { await Task.yield() }
        }
        return condition()
    }

    @Test func mapsEveryState() {
        let table: [(ServiceState, EngineStatus)] = [
            (.starting, .starting), (.doctoring, .starting), (.recovering, .starting), (.running, .service),
            (.suspended(reason: "restore"), .suspended("restore")), (.waitingForLock(pid: 7), .waitingForLock(7)),
            (.waitingForLock(pid: nil), .waitingForLock(nil)), (.draining, .updatePending), (.stopping, .stopping),
            (.stopped, .stopped), (.failed("why"), .failed("why")), (.crashLoop, .crashLoop),
        ]
        for (state, status) in table { #expect(EngineStatus(state) == status, "\(state)") }
    }

    /// The reconnect backoff: 0.1 s doubling to 5 s while nothing answers, back to the 1 s poll once it does. A service the
    /// app started is given `launchGrace` before it is started again.
    @Test func reconnectsWithBackoff() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        let launches = Launches(), time = self.time
        installer.onLaunch = { launches.add(time.now) }
        client.reachable = false
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { time.waits.count >= 12 })
        let first = Array(time.waits.prefix(9))
        #expect(first == [.milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800), .milliseconds(1600),
                          .milliseconds(3200), .seconds(5), .seconds(5), .seconds(5)], "\(first)")
        // Started at once, then not again inside the grace (a started service is given time to answer).
        let at = launches.values
        #expect(at.first == 1000, "\(at)")
        #expect(zip(at, at.dropFirst()).allSatisfy { $1 - $0 >= 20 }, "\(at)")
        #expect(c.status == .starting)
        client.reachable = true
        #expect(await until { c.status == .service })
        let mark = time.waits.count
        #expect(await until { time.waits.count > mark + 1 })
        #expect(time.waits.dropFirst(mark).allSatisfy { $0 == .seconds(1) })
        await c.close()
    }

    /// Connect first (ruling 8): a service that answers is never started again; the LaunchAgent is checked after. Closing the
    /// connection (quit) sends nothing that stops the service (RQ1).
    @Test func quitLeavesServiceRunning() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.status == .service && installer.calls.contains("ensureCurrent") })
        #expect(!installer.calls.contains("launch"))
        await c.close()
        #expect(client.requests.last == "close")
        #expect(!client.requests.contains("Shutdown(now)"), "quitting leaves the service running (RQ1)")
    }

    @Test func buildMismatchShowsUpdatePendingAndRequestsRestart() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        client.build = BuildStamp(version: "1", build: "10.abc123")
        let c = connection(paths, client: client, build: BuildStamp(version: "1", build: "11.def456"))
        c.start()
        #expect(await until { c.status == .updatePending })
        #expect(await until { time.waits.count >= 3 })
        #expect(client.requests.filter { $0 == "RestartForUpgrade" }.count == 1, "once per launch: \(client.requests)")
        // The new build answers: running again.
        client.build = BuildStamp(version: "1", build: "11.def456")
        #expect(await until { c.status == .service })
        // Another older build later in the same launch is not asked again (review B4: once per launch).
        client.build = BuildStamp(version: "1", build: "9.old")
        #expect(await until { c.status == .updatePending })
        #expect(client.requests.filter { $0 == "RestartForUpgrade" }.count == 1)
        await c.close()
    }

    /// Review B4: a newer engine is never asked to restart (this app needs updating), nor one whose order cannot be told;
    /// and the ask the boot's store open already made is not made again.
    @Test func onlyAnOlderEngineIsAskedToRestart() async throws {
        let (_, paths) = try makeHome()
        let app = BuildStamp(version: "1.2.0", build: "500.app")
        for (engine, status) in [(BuildStamp(version: "1.3.0", build: "400.newer"), EngineStatus.newerEngine),
                                 (BuildStamp(version: "1.2.0", build: "600.newer"), .newerEngine),
                                 (BuildStamp(version: "1.2.0", build: "abc-no-number"), .otherBuild),
                                 (BuildStamp(version: "1.2.0", build: BuildStamp.devBuild), .otherBuild)] {
            let client = FakeEngineClient(), clock = FakeTime()
            client.build = engine
            let c = connection(paths, client: client, time: clock, build: app)
            c.start()
            #expect(await until(clock) { c.status == status }, "\(engine)")
            #expect(await until(clock) { clock.waits.count >= 3 })
            #expect(!client.requests.contains("RestartForUpgrade"), "\(engine): \(client.requests)")
            await c.close()
        }
        // The boot already asked this launch: an older engine shows updatePending, nothing is sent again.
        #expect(asks.claim())
        let client = FakeEngineClient(), clock = FakeTime()
        client.build = BuildStamp(version: "1.2.0", build: "499.older")
        let c = connection(paths, client: client, time: clock, build: app)
        c.start()
        #expect(await until(clock) { c.status == .updatePending })
        #expect(await until(clock) { clock.waits.count >= 3 })
        #expect(!client.requests.contains("RestartForUpgrade"))
        await c.close()
    }

    /// Ruling 9: a LaunchAgent naming another `brahma` that exists is the owner's call; the app asks, never rewrites it.
    @Test func ensureCurrentAsksBeforeRepointing() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let other = URL(fileURLWithPath: "/Users/x/old/Brahma.app/Contents/Helpers/brahma")
        installer.ensure = .needsOwner(recorded: other)
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.repointCandidate == other })
        #expect(!installer.calls.contains { $0.hasPrefix("install") })
        await c.repoint()
        #expect(installer.calls.contains("install brahma"))
        #expect(c.repointCandidate == nil)
        await c.close()
    }

    /// Fix-check: Install (and Use this app's engine) over running turns asks first: "Wait for them" (the default) holds the
    /// engine until none runs, then installs; "Interrupt them" installs at once; a wait past the drain's bound, or one the
    /// owner cancels, switches nothing and releases the hold.
    @Test func installOverRunningTurnsAsksAndWaitsByDefault() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        func installs() -> Int { installer.calls.filter { $0 == "install brahma" }.count }
        func holds() -> Int { client.requests.filter { $0 == "Hold" }.count }
        // The last status read said none runs: the install looks again, under the hold.
        client.holdRunning = [2]
        let c = connection(paths, client: client, installer: installer)
        // One poll, no monitor: the switch's waits are the only ones on the clock below (a cancelled monitor would leave
        // the fake clock refusing every later sleep).
        #expect(await c.poll())

        await c.install()
        #expect(c.pending == PendingEngineAction(action: .install, running: .count(2)))
        #expect(installs() == 0, "nothing switched before the owner chose")
        #expect(client.requests.last == "ReleaseHold", "the engine goes on working while the owner thinks")
        #expect(Set(client.holders).count == 1 && client.holders.count == 2, "a release names its own hold")
        c.cancelPending()
        #expect(c.pending == nil)

        await c.install()
        client.holdRunning = [2, 1, 0]
        var before = holds()
        let waiting = Task { await c.proceedWhenIdle() }
        #expect(await drive { installs() == 1 })
        await waiting.value
        #expect(holds() - before == 3)
        #expect(Set(client.holders.suffix(3)).count == 1, "one hold, renewed")
        #expect(c.pending == nil && c.waitingForWork == nil && c.problem == nil)

        client.holdRunning = [2]
        await c.install()
        #expect(c.pending?.running == .count(2))
        before = holds()
        await c.proceedNow()
        #expect(installs() == 2)
        #expect(holds() == before, "interrupting holds nothing")

        client.holdRunning = [3]
        await c.install()
        let stuck = Task { await c.proceedWhenIdle() }
        #expect(await drive { c.problem != nil })
        await stuck.value
        #expect(c.problem?.contains("did not finish within 10 minutes; nothing was switched") == true)
        #expect(client.requests.last == "ReleaseHold")
        #expect(installs() == 2)

        await c.install()
        let dropped = Task { await c.proceedWhenIdle() }
        #expect(await drive { c.waitingForWork == 3 })
        c.cancelPending()
        #expect(await drive { !c.working })
        await dropped.value
        #expect(client.requests.last == "ReleaseHold")
        #expect(installs() == 2 && c.problem == nil && c.waitingForWork == nil)
    }

    /// Fix round 2 (6): a Cancel while the switch waits wins, though the next look finds nothing running.
    @Test func cancelWinsOverAnIdleLook() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let c = connection(paths, client: client, installer: installer)
        #expect(await c.poll())
        client.holdRunning = [1]
        await c.install()
        client.holdRunning = [1, 0]
        let waiting = Task { await c.proceedWhenIdle() }
        await time.parked()
        #expect(c.waitingForWork == 1)
        c.cancelPending()
        time.advance()
        await waiting.value
        #expect(!installer.calls.contains("install brahma"))
        #expect(client.requests.last == "ReleaseHold")
    }

    /// Fix round 2 (9): an engine that does not take the hold is not switched: the owner is told why and asked again, with what
    /// runs unknown, so interrupting is offered; so is one whose answer has no count.
    @Test func refusedHoldAsksAgainWithInterruptOffered() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let c = connection(paths, client: client, installer: installer)
        #expect(await c.poll())
        client.holdError = WireError.refused("engine suspended (pid 7)")
        await c.install()
        let asked = PendingEngineAction(action: .install, running: .unknown)
        #expect(c.pending == asked)
        await c.proceedWhenIdle()
        #expect(c.pending == asked, "asked again, not left without a way on")
        #expect(c.problem?.contains("engine suspended (pid 7)") == true)
        #expect(!installer.calls.contains("install brahma"))
        await c.proceedNow()
        #expect(installer.calls.contains("install brahma"))
        #expect(c.pending == nil && c.problem == nil)
    }

    /// Fix-check (10): nothing answers, but launchd has the job and is about to start the engine again: an action asks first, and
    /// the wait looks for it (and its work) before it goes on. One the owner stopped, or with no job loaded, is not waited for.
    @Test func anEngineAboutToComeBackIsAskedAbout() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        client.reachable = false
        let c = connection(paths, client: client, installer: installer)
        await c.install()
        #expect(c.pending == PendingEngineAction(action: .install, running: .unknown))
        #expect(!installer.calls.contains("install brahma"))
        client.holdError = EngineClientError.notListening(path: "/scratch/run/engine.sock")
        let waiting = Task { await c.proceedWhenIdle() }
        await time.parked()
        #expect(!installer.calls.contains("install brahma"), "still in the gap")
        (client.reachable, client.holdError) = (true, nil)
        client.holdRunning = [2, 0]
        time.advance()
        await time.parked()
        #expect(c.waitingForWork == 2, "it came back with work")
        time.advance()
        await waiting.value
        #expect(installer.calls.contains("install brahma") && c.pending == nil)

        let none = FakeInstaller(.notInstalled), gone = FakeEngineClient()
        gone.reachable = false
        let d = connection(paths, client: gone, installer: none)
        await d.install()
        #expect(none.calls.contains("install brahma") && d.pending == nil)
    }

    /// Fix round 2 (4): while the installer switches the program (its service stopped, with no owner's mark), the monitor
    /// starts no service of its own beside it.
    @Test func monitorStartsNothingDuringAnInstall() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded), goOn = StopFlag(), stopped = StopFlag()
        installer.onInstall = {
            client.reachable = false
            stopped.value = true
            let idle = DispatchSemaphore(value: 0)
            while !goOn.value { _ = idle.wait(timeout: .now() + .milliseconds(5)) }
            client.reachable = true
        }
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.status == .service })
        let install = Task { await c.install() }
        while !stopped.value { await Task.yield() }
        let start = time.now
        #expect(await until { time.now - start > 60 })
        #expect(c.status == .starting && !installer.calls.contains("launch"), "\(installer.calls)")
        goOn.value = true
        await install.value
        #expect(await until { c.status == .service })
        await c.close()
    }

    /// Ruling B: Restart and Remove follow Install: at once when nothing runs, otherwise the owner chooses to wait (the engine
    /// held) or interrupt. Removing a job launchd has not loaded stops nothing, so it asks nothing.
    @Test func restartAndRemoveWaitForRunningWork() async throws {
        let (_, paths) = try makeHome()
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a directory mode
        for action in [EngineAction.restart, .remove] {
            let client = FakeEngineClient(), installer = FakeInstaller(.loaded), time = FakeTime()
            let c = connection(paths, client: client, installer: installer, time: time)
            func ask() async { if action == .restart { await c.restartService() } else { await c.uninstall() } }
            func done() -> Bool { action == .restart ? client.requests.contains("Shutdown(now)") : installer.calls.contains("uninstall") }
            #expect(await c.poll())
            client.holdRunning = [2]
            await ask()
            #expect(c.pending == PendingEngineAction(action: action, running: .count(2)))
            #expect(!done(), "\(action): nothing stopped before the owner chose")
            client.holdRunning = [1, 0]
            // What the service leaves as it stops: an action's stop is not the owner's, so it goes.
            try Data().write(to: paths.runDir.appending(path: OwnerStopMarker.name))
            let waiting = Task { await c.proceedWhenIdle() }
            #expect(await drive(time) { done() })
            await waiting.value
            #expect(!OwnerStopMarker.exists(paths), "\(action)")
            #expect(installer.calls.contains("launch"), "\(action): the engine runs again")
            #expect(c.pending == nil && c.waitingForWork == nil)

            client.holdRunning = [2]
            let other = FakeInstaller(.loaded), d = connection(paths, client: client, installer: other, time: FakeTime())
            if action == .restart { await d.restartService() } else { await d.uninstall() }
            #expect(d.pending?.running == .count(2))
            await d.proceedNow()
            #expect(other.calls.contains("launch"), "\(action): interrupted at once")
        }
        let client = FakeEngineClient(), unloaded = FakeInstaller(.installed)
        client.holdRunning = [2]
        let c = connection(paths, client: client, installer: unloaded)
        await c.uninstall()
        #expect(unloaded.calls.contains("uninstall") && c.pending == nil)
    }

    /// Ruling B: Stop is immediate, but asks first when work runs (or may), and never holds or waits.
    @Test func stopAsksFirstWhenWorkRuns() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        let c = connection(paths, client: client)
        for running in [3, nil] as [Int?] {
            client.running = running
            await c.stopService()
            #expect(c.pending == PendingEngineAction(action: .stop, running: RunningWork(running)))
            #expect(c.pending?.question?.contains("turns or other work") == true)
            #expect(!client.requests.contains("Shutdown(now)"))
            await c.proceedWhenIdle()
            #expect(c.pending != nil, "a stop does not wait")
            c.cancelPending()
            #expect(!client.requests.contains("Shutdown(now)"))
        }
        await c.stopService()
        await c.proceedNow()
        #expect(client.requests == ["Shutdown(now)"], "nothing held")
        #expect(c.pending == nil)
        client.running = 0
        await c.stopService()
        #expect(client.requests == ["Shutdown(now)", "Shutdown(now)"], "nothing runs: at once")
    }

    /// Fix-check: an install that fails releases the hold (a service it did not stop goes on working), says why, and keeps
    /// the repoint offer, so the owner can try again. With no turn running the install asks nothing.
    @Test func failedInstallReleasesTheHold() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        installer.ensure = .needsOwner(recorded: recorded)
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.repointCandidate != nil })
        installer.installError = .invalid("launchd said no")
        await c.repoint()
        #expect(c.problem?.contains("launchd said no") == true)
        #expect(client.requests.last(where: { $0.hasSuffix("Hold") }) == "ReleaseHold")
        #expect(c.repointCandidate == recorded)
        installer.installError = nil
        await c.repoint()
        #expect(c.problem == nil && c.repointCandidate == nil && c.pending == nil)
        #expect(client.requests.last(where: { $0.hasSuffix("Hold") }) == "Hold", "held through the switch")
        await c.close()
    }

    /// The owner stopped the service: it stays stopped (never started again by the app) until they start it.
    @Test func ownerStopIsKept() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.status == .service })
        await c.stopService()
        #expect(client.requests.contains("Shutdown(now)"))
        client.reachable = false
        let mark = time.waits.count
        #expect(await until { time.waits.count > mark + 5 })
        #expect(c.status == .stopped)
        #expect(!installer.calls.contains("launch"))
        installer.onLaunch = { client.reachable = true; client.state = .running }
        await c.startService()
        #expect(installer.calls.contains("launch"))
        #expect(await until { c.status == .service })
        await c.close()
    }

    /// An unmanaged service that crashed (it did not stop cleanly) is started again at once (nothing else would).
    @Test func crashedUnmanagedServiceIsStartedAgain() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.notInstalled)
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.status == .service })
        client.reachable = false
        #expect(await until { installer.calls.contains("launch") })

        await c.close()
    }

    /// Review B3: a job launchd keeps loaded that exits cleanly between polls (a `busy` exit, `brahma engine kill`, a quick
    /// stop that left no owner-stop record) is given `launchGrace` for launchd to start it again, then kickstarted from here
    /// (`launch`), so the app never stays at `starting`; the installer is read again while nothing answers. One the owner
    /// stopped (`OwnerStopMarker`) is `stopped` and left alone.
    @Test func loadedJobThatExitedCleanlyIsKickstarted() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient(), installer = FakeInstaller(.loaded)
        let launches = Launches(), time = self.time
        installer.onLaunch = { launches.add(time.now) }
        let c = connection(paths, client: client, installer: installer)
        c.start()
        #expect(await until { c.status == .service })
        let reads = installer.calls.count
        client.reachable = false
        let gone = time.now
        // 300 monitor iterations with nothing answering.
        for _ in 0..<300 {
            await time.parked()
            time.advance()
        }
        let at = launches.values
        #expect(!at.isEmpty, "kickstarted after the grace: \(at)")
        #expect(at.allSatisfy { $0 - gone >= EngineConnection.launchGrace }, "launchd was given the grace first: \(at)")
        #expect(zip(at, at.dropFirst()).allSatisfy { $1 - $0 >= EngineConnection.launchGrace }, "\(at)")
        // Final review F4: not for ever. After `quietLaunchLimit` kickstarts with no answer the app says so and stops.
        #expect(at.count == EngineConnection.quietLaunchLimit, "\(at)")
        #expect(installer.calls.count == reads + EngineConnection.quietLaunchLimit)
        #expect(failure(c)?.hasPrefix("The engine service was started 3 times and did not come up.") == true)
        // It answers again.
        client.reachable = true
        #expect(await until { c.status == .service })

        // The owner stopped it (`brahma engine stop`, between polls): stopped, never started again.
        let before = launches.values.count
        ownerStop.value = true
        client.reachable = false
        for _ in 0..<300 {
            await time.parked()
            time.advance()
        }
        #expect(c.status == .stopped)
        #expect(launches.values.count == before)
        await c.close()
    }

    @Test func recheckUsesService() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        client.doctor = DoctorLine(passed: 3, warned: 0, failed: 1, at: Date(timeIntervalSince1970: 1))
        client.recheckGives = DoctorLine(passed: 4, warned: 0, failed: 0, at: Date(timeIntervalSince1970: 2))
        let c = connection(paths, client: client)
        c.start()
        #expect(await until { c.status == .service })
        let line = await c.recheck()
        #expect(line == .finished(try #require(client.recheckGives)))
        #expect(client.requests.contains("Recheck"))
        await c.close()
    }

    /// Review B5: a Recheck of a service that is not running is a request (it starts again from its check), not a check
    /// that did not finish.
    @Test func recheckOfAStoppedServiceIsARequest() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        client.state = .crashLoop
        let c = connection(paths, client: client)
        c.start()
        #expect(await until { c.status == .crashLoop })
        #expect(await c.recheck() == .requested)
        #expect(client.requests.contains("Recheck"))
        await c.close()
    }

    /// Review B5: one Load secrets at a time; a second press while the first waits on the Keychain dialog is told so.
    @Test func secondLoadSecretsWhileOneRunsIsRefused() async throws {
        let (store, paths) = try makeHome()
        let client = FakeEngineClient()
        client.loadHolds = true
        let c = connection(paths, client: client)
        c.start()
        #expect(await until { c.status == .service })
        let first = Task { @MainActor in try await c.loadSecrets() }
        while !client.requests.contains("LoadSecrets(interactive: true)") { await Task.yield() }
        await #expect(throws: EngineConnectionError.loadInProgress) { try await c.loadSecrets() }
        // The model's own guard: the button's second press says so, and nothing more is sent.
        let model = AppModel(store: store, paths: paths, secretVault: MemoryVault())
        model.engine = c
        model.secretsLoadRunning = true
        await model.loadSecrets()
        #expect(model.errorMessage == AppModel.secretsLoadInProgress)
        model.secretsLoadRunning = false
        client.loadHolds = false
        try await first.value
        #expect(client.requests.filter { $0 == "LoadSecrets(interactive: true)" }.count == 1)
        await c.close()
    }

    /// ⌥ Quit against a wedged service: the reply is waited for at most the bound, then the app goes on.
    @Test func optionQuitShutsDownBounded() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        let c = connection(paths, client: client)
        c.start()
        #expect(await until { c.status == .service })
        client.wedged = true
        // The wedged fake never answers: only the bound can end this wait (no wall-clock check, which loaded runs break).
        let answered = await c.shutdown(timeout: .milliseconds(300))
        #expect(!answered)
        #expect(client.requests.contains("Shutdown(now)"))
        client.wedged = false
        await c.close()
    }

    @Test func noOwnerKeySendsNothing() async throws {
        let (_, paths) = try makeHome()
        let client = FakeEngineClient()
        let c = connection(paths, client: client, key: nil)
        c.start()
        #expect(await until { c.status == .service })
        #expect(await c.recheck() == .notSent)
        await #expect(throws: EngineConnectionError.noOwnerKey) { try await c.loadSecrets() }
        #expect(!client.requests.contains("Recheck"))
        await c.close()
    }

    // MARK: The app over the service

    /// Ruling 8: a database with a pending migration and an older service: the app opens `.refuseIfPending`, asks the service
    /// once to restart on this build, waits, and never migrates under it; with no service (or this build's) it migrates with
    /// the engine suspended.
    @Test func appDoesNotMigrateUnderOlderService() throws {
        let (store, _) = try makeHome()
        let app = BuildStamp(version: "1", build: "11.new"), old = BuildStamp(version: "1", build: "10.old")
        var policies: [MigrationPolicy] = [], asked = 0, migrated = 0, clock = 0.0, progress: [ClientStore.Progress] = []
        #expect(throws: ClientStoreError.updatePending) {
            _ = try ClientStore.open(build: app, store: { policy in
                policies.append(policy)
                throw StoreError.migrationPending(count: 1)
            }, service: { .build(old) }, installer: { .current }, askUpgrade: { asked += 1 },
            migrate: { migrated += 1; return store }, asks: UpgradeAsks(), progress: { progress.append($0) }, wait: .seconds(30),
            pause: { clock += Double($0.components.seconds) + 0.5 }, now: { clock })
        }
        #expect(asked == 1)
        #expect(migrated == 0)
        #expect(!policies.isEmpty && policies.allSatisfy { $0 == .refuseIfPending })
        #expect(!progress.isEmpty && progress.allSatisfy { $0 == .waitingForUpgrade })

        // The new service took over and migrated: the next open needs nothing.
        var opens = 0
        let opened = try ClientStore.open(build: app, store: { _ in
            opens += 1
            if opens == 1 { throw StoreError.migrationPending(count: 1) }
            return store
        }, service: { opens == 1 ? .build(old) : .build(app) }, installer: { .current }, askUpgrade: {},
        migrate: { Issue.record("migrated under the old service"); return store }, asks: UpgradeAsks(), pause: { _ in }, now: { 0 })
        guard case .opened(let first) = opened else { Issue.record("\(opened)"); return }
        #expect(first === store)

        // No service: migrated here, under the suspension.
        migrated = 0
        let none = try ClientStore.open(build: app, store: { policy in
            if policy == .refuseIfPending { throw StoreError.migrationPending(count: 1) }
            return store
        }, service: { .none }, installer: { Issue.record("no installer check without an older service"); return nil },
        askUpgrade: { Issue.record("no service to ask") }, migrate: { migrated += 1; return store }, asks: UpgradeAsks(),
        pause: { _ in }, now: { 0 })
        guard case .opened = none else { Issue.record("\(none)"); return }
        #expect(migrated == 1)

        // Another open error is thrown as it is.
        #expect(throws: StoreError.newerSchema(unknown: ["x"])) {
            _ = try ClientStore.open(build: app, store: { _ in throw StoreError.newerSchema(unknown: ["x"]) }, service: { .none },
                                     installer: { nil }, askUpgrade: {}, migrate: { store }, asks: UpgradeAsks(), pause: { _ in }, now: { 0 })
        }
    }

    /// Review B1: under an older service whose LaunchAgent names another `brahma` that still exists, asking would only
    /// restart that old program: nothing is asked, nothing waited for, nothing migrated; the owner chooses.
    @Test func oldProgramInLaunchAgentAsksTheOwnerFirst() throws {
        let (store, _) = try makeHome()
        let app = BuildStamp(version: "1", build: "11.new")
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        var asked = 0, paused = 0
        let outcome = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) },
                                           service: { .build(BuildStamp(version: "1", build: "10.old")) },
                                           installer: { .needsOwner(recorded: recorded) }, askUpgrade: { asked += 1 },
                                           migrate: { Issue.record("migrated"); return store }, asks: UpgradeAsks(),
                                           pause: { _ in paused += 1 }, now: { 0 })
        guard case .needsRepoint(let named) = outcome else { Issue.record("\(outcome)"); return }
        #expect(named == recorded)
        #expect(asked == 0 && paused == 0)
    }

    /// Review B1: a service of another build that turns up inside the migration's suspension (started in the restart gap)
    /// stops the migration; the open looks again and waits for the upgrade instead.
    @Test func migrationRefusedUnderAServiceOfAnotherBuild() throws {
        let (store, _) = try makeHome()
        let app = BuildStamp(version: "1", build: "11.new"), old = BuildStamp(version: "1", build: "10.old")
        var probes = 0, migrations = 0, clock = 0.0
        #expect(throws: ClientStoreError.updatePending) {
            _ = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) }, service: {
                probes += 1
                return probes == 1 ? .none : .build(old)
            }, installer: { .current }, askUpgrade: {}, migrate: {
                migrations += 1
                throw EngineSuspensionError.otherBuild(old)
            }, asks: UpgradeAsks(), wait: .seconds(5), pause: { clock += Double($0.components.seconds) + 0.5 }, now: { clock })
        }
        #expect(migrations == 1)
        _ = store
    }

    /// Review B4: a newer service is never asked (a newer schema under it, or a pending one, says to update this app); one
    /// whose order cannot be told is the owner's call; the ask is once per launch, shared with the connection.
    @Test func newerOrUnknownServiceIsNeverAsked() throws {
        let (store, _) = try makeHome()
        let app = BuildStamp(version: "1.2.0", build: "11.app")
        let newer = BuildStamp(version: "1.3.0", build: "3.newer")
        for thrown in [StoreError.migrationPending(count: 1), StoreError.newerSchema(unknown: ["v99"])] {
            let outcome = try ClientStore.open(build: app, store: { _ in throw thrown }, service: { .build(newer) }, installer: { nil },
                                               askUpgrade: { Issue.record("a newer engine was asked") },
                                               migrate: { Issue.record("migrated"); return store }, asks: UpgradeAsks(),
                                               pause: { _ in }, now: { 0 })
            guard case .newerEngine(let engine) = outcome else { Issue.record("\(outcome)"); continue }
            #expect(engine == newer)
        }
        let unknown = BuildStamp(version: "1.2.0", build: BuildStamp.devBuild)
        let outcome = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) },
                                           service: { .build(unknown) }, installer: { nil },
                                           askUpgrade: { Issue.record("an unordered engine was asked") },
                                           migrate: { Issue.record("migrated"); return store }, asks: UpgradeAsks(),
                                           pause: { _ in }, now: { 0 })
        guard case .otherBuild = outcome else { Issue.record("\(outcome)"); return }
        // Fix-check: under a LaunchAgent naming another `brahma`, the repoint comes first (restarting would bring that back).
        let old = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        let repoint = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) },
                                           service: { .build(unknown) }, installer: { .needsOwner(recorded: old) },
                                           askUpgrade: { Issue.record("asked") }, migrate: { Issue.record("migrated"); return store },
                                           asks: UpgradeAsks(), pause: { _ in }, now: { 0 })
        guard case .needsRepoint(let recorded) = repoint, recorded == old else { Issue.record("\(repoint)"); return }

        // Once per launch: the connection's ask already went out, so the boot does not ask again.
        let asks = UpgradeAsks()
        #expect(asks.claim())
        var asked = 0, clock = 0.0
        #expect(throws: ClientStoreError.updatePending) {
            _ = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) },
                                     service: { .build(BuildStamp(version: "1.2.0", build: "10.old")) }, installer: { .current },
                                     askUpgrade: { asked += 1 }, migrate: { store }, asks: asks, wait: .seconds(2),
                                     pause: { clock += Double($0.components.seconds) + 0.5 }, now: { clock })
        }
        #expect(asked == 0)
    }

    /// Review B2: the boot's open runs off the main actor and says what it waits for; a choice waits for the owner, whose
    /// "Use this app's engine" re-points the LaunchAgent and opens again; declining ends the boot with why.
    @Test func storeBootRunsOffMainAndWaitsForTheOwnersChoice() async throws {
        let (store, _) = try makeHome()
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        let ran = RanFlag(), repointed = StopFlag()
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { progress, _ in
            ran.set(pthread_main_np() == 0)
            progress(.waitingForUpgrade)
            return repointed.value ? .opened(store) : .needsRepoint(recorded: recorded)
        }, repoint: { wait, _, _ in
            #expect(wait, "a turn may have started since the choice was drawn")
            repointed.value = true
            return .done
        }, restartOnThisVersion: { Issue.record("not this choice") }, engineInfo: { Self.engine(running: 0) })
        await boot.run()
        #expect(ran.value == true, "the open ran off the main thread")
        #expect(boot.phase == .choice(.repoint(recorded: recorded, running: .count(0))))
        #expect(!BootChoice.repoint(recorded: recorded, running: .count(0)).mayInterrupt)
        #expect(boot.outcome == nil)
        await boot.choose(.accept)
        #expect(repointed.value)
        guard case .success(let opened)? = boot.outcome else { Issue.record("\(String(describing: boot.outcome))"); return }
        #expect(opened === store)

        let declined = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in .otherBuild(BuildStamp(version: "1", build: "dev")) },
                                 repoint: { _, _, _ in .done }, restartOnThisVersion: { Issue.record("declined") })
        await declined.run()
        #expect(declined.phase == .choice(.restartOtherBuild(BuildStamp(version: "1", build: "dev"))))
        await declined.choose(.decline)
        guard case .failure(let error)? = declined.outcome else { Issue.record("declined boot did not end"); return }
        #expect(error.schemaMismatch)
    }

    nonisolated static func engine(running: Int) -> EngineDrain.Info {
        EngineDrain.Info(pid: 41, build: BuildStamp(version: "1.1.0", build: "9.old"), state: .running, running: .count(running))
    }

    /// Fix-check: the boot's repoint never interrupts running turns silently: the choice says how many run; "Wait for them"
    /// (the default) switches once they finished, "Interrupt them" at once. An engine that does not say is asked about too.
    @Test func bootRepointWaitsForRunningTurnsUnlessTheOwnerInterrupts() async throws {
        let (store, _) = try makeHome()
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        for answer in [StoreBoot.Answer.accept, .acceptInterrupting] {
            let switched = StopFlag(), waited = Recorder<Bool>()
            let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in
                switched.value ? .opened(store) : .needsRepoint(recorded: recorded)
            }, repoint: { wait, turns, _ in
                waited.append(wait)
                if wait { turns(1); turns(0) }
                switched.value = true
                return .done
            }, restartOnThisVersion: { Issue.record("not this choice") }, engineInfo: { Self.engine(running: 2) })
            await boot.run()
            guard case .choice(let choice) = boot.phase else { Issue.record("\(boot.phase)"); return }
            #expect(choice == .repoint(recorded: recorded, running: .count(2)))
            #expect(choice.mayInterrupt)
            #expect(choice.shown.text.contains("2 turns or other work are running: wait for them to finish, or interrupt them."))
            await boot.choose(answer)
            #expect(waited.values == [answer == .accept])
            guard case .success? = boot.outcome else { Issue.record("\(answer): \(String(describing: boot.outcome))"); continue }
        }

        let silent = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in .needsRepoint(recorded: recorded) },
                               repoint: { _, _, _ in .done }, restartOnThisVersion: {}, engineInfo: { nil })
        await silent.run()
        guard case .choice(let choice) = silent.phase else { Issue.record("\(silent.phase)"); return }
        #expect(choice == .repoint(recorded: recorded, running: .unknown) && choice.mayInterrupt)
        #expect(choice.shown.text.contains("did not say whether turns or other work are running"))
    }

    /// Fix-check: a wait that ran out, or an engine that did not take the hold, switches nothing: the owner is told and asked
    /// again. An install that fails ends the boot with why.
    @Test func bootRepointThatDidNotSwitchAsksAgain() async throws {
        struct Refused: Error {}
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        func boot(_ repoint: @escaping @Sendable () throws -> EngineDrain.Outcome) -> StoreBoot {
            StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in .needsRepoint(recorded: recorded) },
                      repoint: { _, _, _ in try repoint() }, restartOnThisVersion: { Issue.record("not this choice") },
                      engineInfo: { Self.engine(running: 0) })
        }
        // Fix round 2 (9): after a refused hold what runs is unknown, whatever the status says, so Interrupt is offered.
        let cases: [(StoreBoot, StoreBoot.Problem, RunningWork)] = [
            (boot { .unfinished }, .workUnfinished, .count(0)), (boot { throw EngineSwitchError.notHeld(Refused()) }, .notTaken, .unknown)]
        for (boot, problem, running) in cases {
            await boot.run()
            await boot.choose(.accept)
            #expect(boot.phase == .choice(.repoint(recorded: recorded, running: running)))
            #expect(boot.problem == problem)
            #expect(boot.outcome == nil)
        }
        let failed = boot { throw EngineSwitchError.install(ServiceInstallerError.invalid("launchd said no")) }
        await failed.run()
        await failed.choose(.accept)
        guard case .failure(let error)? = failed.outcome else { Issue.record("the boot did not end"); return }
        #expect(error.message.contains("launchd said no"))
    }

    /// Fix-check: 30 s of "Updating" offers Retry, Quit and the engine's state. A Retry ends the open (`cancelled`), asks the
    /// service again and opens anew, once however often it is pressed.
    @Test func slowUpgradeWaitOffersRetry() async throws {
        let (store, _) = try makeHome()
        let older = BuildStamp(version: "1.2.0", build: "10.old"), app = BuildStamp(version: "1.2.0", build: "11.app")
        var looks = 0
        #expect(throws: ClientStoreError.cancelled) {
            _ = try ClientStore.open(build: app, store: { _ in throw StoreError.migrationPending(count: 1) },
                                     service: { .build(older) }, installer: { .current }, askUpgrade: {}, migrate: { store },
                                     asks: UpgradeAsks(), cancelled: { looks += 1; return looks > 3 }, pause: { _ in }, now: { 0 })
        }

        let opens = Recorder<Int>(), asked = Recorder<Int>(), slept = Recorder<Duration>(), clock = FakeTime()
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { progress, cancelled in
            opens.append(1)
            if opens.values.count > 1 { return .opened(store) }
            progress(.waitingForUpgrade)
            progress(.waitingForUpgrade)
            let idle = DispatchSemaphore(value: 0)   // never signalled: a 5 ms bounded wait between looks, not a spin
            while !cancelled() { _ = idle.wait(timeout: .now() + .milliseconds(5)) }
            throw ClientStoreError.cancelled
        }, repoint: { _, _, _ in .done }, restartOnThisVersion: { asked.append(1) },
           sleep: { slept.append($0); try await clock.sleep($0) })
        let running = Task { await boot.run() }
        await clock.parked()
        #expect(boot.phase == .updating)
        #expect(!boot.slow)
        await boot.retry()
        #expect(asked.values.isEmpty, "Retry is not offered yet")
        clock.advance()
        while !boot.slow { await Task.yield() }
        #expect(slept.values == [.seconds(30)], "one timer per stretch of Updating")
        async let again: Void = boot.retry()
        await boot.retry()
        await again
        await running.value
        #expect(asked.values.count == 1, "Retry asks the service again, once")
        #expect(opens.values.count == 2)
        guard case .success? = boot.outcome else { Issue.record("\(String(describing: boot.outcome))"); return }
    }

    /// Fix-check: the wait for running turns before a repoint is "Updating" too: after 30 s Retry ends it (the engine goes on
    /// working) and the owner chooses again; nothing was switched and no restart was asked.
    @Test func retryEndsAWaitForRunningTurns() async throws {
        let (store, _) = try makeHome()
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        let clock = FakeTime(), switched = StopFlag()
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, cancelled in
            if cancelled() { throw ClientStoreError.cancelled }
            return switched.value ? .opened(store) : .needsRepoint(recorded: recorded)
        }, repoint: { wait, turns, cancelled in
            if wait {
                turns(2)
                let idle = DispatchSemaphore(value: 0)
                while !cancelled() { _ = idle.wait(timeout: .now() + .milliseconds(5)) }
                return .cancelled
            }
            switched.value = true
            return .done
        }, restartOnThisVersion: { Issue.record("not this choice") }, engineInfo: { Self.engine(running: 2) },
           sleep: { try await clock.sleep($0) })
        await boot.run()
        let waiting = Task { await boot.choose(.accept) }
        await clock.parked()
        while boot.waitingForWork != 2 { await Task.yield() }
        #expect(boot.waitingForWorkShown?.text.contains("Waiting for 2 turns or other work") == true)
        clock.advance()
        while !boot.slow { await Task.yield() }
        await boot.retry()
        await waiting.value
        #expect(boot.phase == .choice(.repoint(recorded: recorded, running: .count(2))))
        #expect(boot.problem == nil && boot.waitingForWork == nil && !switched.value)
        // The choice still works after a Retry (its cancel is spent).
        await boot.choose(.acceptInterrupting)
        guard case .success? = boot.outcome else { Issue.record("\(String(describing: boot.outcome))"); return }
    }

    /// Fix round 2 (2): each new open can be slow again, and its Retry works as the first did.
    @Test func retryWorksEveryTime() async throws {
        let (store, _) = try makeHome()
        let opens = Recorder<Int>(), asked = Recorder<Int>(), clock = FakeTime()
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { progress, cancelled in
            opens.append(1)
            if opens.values.count > 3 { return .opened(store) }
            progress(.waitingForUpgrade)
            let idle = DispatchSemaphore(value: 0)
            while !cancelled() { _ = idle.wait(timeout: .now() + .milliseconds(5)) }
            throw ClientStoreError.cancelled
        }, repoint: { _, _, _ in .done }, restartOnThisVersion: { asked.append(1) }, sleep: { try await clock.sleep($0) })
        let running = Task { await boot.run() }
        var retries: [Task<Void, Never>] = []
        for round in 1...3 {
            await clock.parked()
            #expect(opens.values.count == round && !boot.slow)
            clock.advance()
            #expect(await drive(FakeTime()) { boot.slow }, "round \(round): the new wait is slow too")
            retries.append(Task { await boot.retry() })
            let reopened = await drive(FakeTime()) { opens.values.count == round + 1 }
            #expect(reopened, "round \(round): Retry opened again")
            guard reopened else { return }
        }
        for retry in retries { await retry.value }
        await running.value
        #expect(asked.values.count == 3)
        guard case .success? = boot.outcome else { Issue.record("\(String(describing: boot.outcome))"); return }
    }

    /// Fix round 2 (1): while the choice is prepared after a wait that ended (the engine is asked what runs, which can take
    /// seconds), Retry opens nothing: two opens would run at once. A run beside a live open waits for that one, and an end
    /// after the end changes nothing.
    @Test func onlyOneOpenRunsAtATime() async throws {
        struct Refused: Error {}
        let (store, _) = try makeHome()
        let recorded = URL(fileURLWithPath: "/Applications/Old Brahma.app/Contents/Helpers/brahma")
        let clock = FakeTime(), opens = Recorder<Int>(), infos = Recorder<Int>(), live = Recorder<Int>()
        let endWait = StopFlag(), infoGate = StopFlag(), openGate = StopFlag()
        @Sendable func block(_ flag: StopFlag) {
            let idle = DispatchSemaphore(value: 0)
            while !flag.value { _ = idle.wait(timeout: .now() + .milliseconds(5)) }
        }
        let boot = StoreBoot(databasePath: "/scratch/brahma.sqlite", open: { _, _ in
            opens.append(1)
            if opens.values.count == 1 { return .needsRepoint(recorded: recorded) }
            live.append(1)
            defer { live.append(-1) }
            block(openGate)
            return .opened(store)
        }, repoint: { wait, turns, _ in
            if wait { turns(2); block(endWait); return .unfinished }
            return .done
        }, restartOnThisVersion: { Issue.record("Retry asked for a restart while the choice was prepared") }, engineInfo: {
            infos.append(1)
            if infos.values.count == 2 { block(infoGate) }
            return Self.engine(running: 2)
        }, sleep: { try await clock.sleep($0) })
        await boot.run()
        let waiting = Task { await boot.choose(.accept) }
        await clock.parked()
        clock.advance()
        #expect(await drive(FakeTime()) { boot.slow })
        endWait.value = true
        while infos.values.count < 2 { await Task.yield() }
        #expect(boot.phase == .updating)
        let retry = Task { await boot.retry() }
        _ = await drive(FakeTime(), max: 2_000) { opens.values.count > 1 }
        guard opens.values.count == 1 else {
            Issue.record("an open began beside the choice being prepared")
            (infoGate.value, openGate.value) = (true, true)
            return
        }
        infoGate.value = true
        await waiting.value
        await retry.value
        #expect(boot.phase == .choice(.repoint(recorded: recorded, running: .count(2))))

        // The choice works, its open's cancel not spent by that Retry; two more runs share it.
        let answered = Task { await boot.choose(.acceptInterrupting) }
        while live.values.isEmpty { await Task.yield() }
        let beside = [Task { await boot.run() }, Task { await boot.run() }]
        for _ in 0..<200 { await Task.yield() }
        #expect(live.values == [1], "one open runs")
        openGate.value = true
        await answered.value
        for run in beside { await run.value }
        #expect(opens.values.count == 2)
        guard case .success(let opened)? = boot.outcome, opened === store else { Issue.record("\(String(describing: boot.outcome))"); return }
        await boot.run()
        #expect(opens.values.count == 2, "nothing opens once the boot ended")
        #expect(boot.phase == .finished)
    }

    /// Ruling C: the sandbox canary's row appears from what the status says, gated like every text of the service's.
    @Test func settingsShowTheCanaryAndTheQuestion() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths)
        await model.load()
        await model.refreshDisplayGates(force: true)
        defer { model.stopPolling() }
        let client = FakeEngineClient()
        let ended = Date(timeIntervalSince1970: 1_790_000_000)
        client.canary = CanaryLine(passed: true, detail: "claude 2.1.325", at: ended)
        client.running = 2
        let c = connection(paths, client: client)
        model.engine = c
        #expect(await c.poll())
        let row = try #require(model.engineSettings?.rows.first { $0.label.text == "Sandbox canary" })
        // The gate makes the time's narrow space a plain one.
        let when = ended.formatted(.dateTime.month().day().hour().minute()).replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(row.value.text == "passed \(when): claude 2.1.325")
        await c.stopService()
        let settings = try #require(model.engineSettings)
        #expect(settings.pendingAction == .stop)
        #expect(settings.question?.text == "2 turns or other work are running. Stopping the engine interrupts them.")
    }

    /// Ruling 11: the restore runs off the main actor (the suspension's socket I/O and the restore itself), and the model's
    /// store is closed around it and reopened after.
    @Test func restoreRunsOffMainActor() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths)
        await model.load()
        let ran = RanFlag()
        model.restoring = { _, _, _ in
            ran.set(pthread_main_np() == 0)
            throw RestoreError.failed("stub")
        }
        await #expect(throws: RestoreError.self) { try await model.restore(from: paths.home.appending(path: "x.sqlite")) }
        #expect(ran.value == true, "off the main thread")
        #expect(model.loaded, "the store was reopened after the failed restore")
        model.stopPolling()
    }

    /// The secrets banner follows the service's held names (its redactor is the one agents run under); Load secrets asks
    /// the service with the interactive store.
    @Test func secretsBannerFromServiceStatus() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths, secretVault: MemoryVault())
        let client = FakeEngineClient()
        client.secretsHeld = ["ANTHROPIC_API_KEY"]
        let c = connection(paths, client: client)
        model.engine = c
        c.start()
        #expect(await until { c.status == .service })
        model.refreshSecrets()
        #expect(model.secretsBanner?.contains("ANTHROPIC_API_KEY") == true)
        await model.loadSecrets()
        #expect(client.requests.contains("LoadSecrets(interactive: true)"))
        model.refreshSecrets()
        #expect(model.secretsBanner == nil)
        await c.close()
    }

    /// Load secrets is offered also when only a phone-alert credential can't be read, and nothing claims that agents wait.
    @Test func secretsBannerForAlertCredentialsAlone() async throws {
        let (store, paths) = try makeHome()
        let model = AppModel(store: store, paths: paths, secretVault: MemoryVault())
        let client = FakeEngineClient()
        client.alertsUnread = ["NTFY_TOKEN"]
        let c = connection(paths, client: client)
        model.engine = c
        c.start()
        #expect(await until { c.status == .service })
        model.refreshSecrets()
        let shown = try #require(model.shownSecretsBanner)
        #expect(shown == EngineLabels.alertsUnreadBanner && shown.text == AppModel.alertsUnreadBanner)
        #expect(shown.text.contains("Press Load secrets") && !shown.text.contains("paused"))
        await model.loadSecrets()
        #expect(client.requests.contains("LoadSecrets(interactive: true)"))
        model.refreshSecrets()
        #expect(model.secretsBanner == nil)
        await c.close()
    }

    /// A hostile `failed(…)` text from the service is drawn only through the app-wide gate: a stored value in it is withheld.
    @Test func serviceTextIsGated() async throws {
        let (store, paths) = try makeHome()
        let value = "QzK7p2Lm9Xw4" + "Rt8Bvv"
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        let vault = MemoryVault()
        try store.setSecret(companyId: company.id, name: "KEY_1", value: value, isTest: false, vault: vault)
        let model = AppModel(store: store, paths: paths, secretVault: vault)
        await model.load()
        await model.refreshDisplayGates(force: true)
        let client = FakeEngineClient()
        client.state = .failed("the gateway refused \(value)")
        let c = connection(paths, client: client)
        model.engine = c
        c.start()
        #expect(await until { if case .failed = c.status { return true } else { return false } })
        let shown = try #require(model.shownEngineFailure)
        #expect(!shown.text.contains(value), "\(shown.text)")
        let settings = try #require(model.engineSettings)
        #expect(!settings.state.text.contains(value))
        #expect(!model.menuBar.shownEngine.text.contains(value))
        model.stopPolling()
        await c.close()
    }

    // MARK: Owner key (moved from EngineHostTests)

    @Test func appLaunchCreatesVerifiedOwnerKey() async throws {
        let (_, paths) = try makeHome()
        let keys = InMemoryOwnerKeyStore()
        let client = FakeEngineClient()
        let c = EngineConnection(paths: paths, client: client, installer: nil, program: nil, build: Self.appBuild, ownerKeyStore: keys,
                                 ownerKey: { nil })
        c.start()
        #expect(OwnerKey.verify(paths: paths, store: keys))
        let first = try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8)
        await c.close()
        let again = EngineConnection(paths: paths, client: client, installer: nil, program: nil, build: Self.appBuild, ownerKeyStore: keys,
                                     ownerKey: { nil })
        again.start()   // a valid key is kept
        #expect(try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8) == first)
        await again.close()
    }

    /// Final review A item 1c: the app's start, an owner action, migrates a hash that only an earlier build could read.
    @Test func appLaunchMigratesAnUnreadableHash() async throws {
        final class OldRecord: OwnerHashRecords, @unchecked Sendable {
            let inner = InMemoryOwnerKeyStore()
            let migrated = AsyncStream<Void>.makeStream()
            private let lock = NSLock()
            private var old = false
            func makeOld() { lock.withLock { old = true } }
            func hash(for paths: BrahmaPaths) -> String? { lock.withLock { old } ? nil : inner.hash(for: paths) }
            func record(for paths: BrahmaPaths) -> OwnerHashReading {
                lock.withLock { old } ? .unreadable("old") : inner.reading(for: paths)
            }
            func setHash(_ hash: String, for paths: BrahmaPaths) throws { try inner.setHash(hash, for: paths) }
            func removeHash(for paths: BrahmaPaths) { inner.removeHash(for: paths) }
            func migrateRecord(for paths: BrahmaPaths) throws -> Bool {
                lock.withLock { old = false }
                migrated.continuation.finish()
                return true
            }
        }
        let (_, paths) = try makeHome()
        let keys = OldRecord()
        try OwnerKey.create(paths: paths, store: keys)
        let before = try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8)
        keys.makeOld()
        let c = EngineConnection(paths: paths, client: FakeEngineClient(), installer: nil, program: nil, build: Self.appBuild,
                                 ownerKeyStore: keys, ownerKey: { nil })
        c.start()
        for await _ in keys.migrated.stream {}
        #expect(OwnerKey.verify(paths: paths, store: keys))
        #expect(try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8) == before, "the key itself is untouched")
        await c.close()
    }

    @Test func appLaunchNeverReplacesAnInvalidKey() async throws {
        let (_, paths) = try makeHome()
        let keys = InMemoryOwnerKeyStore()
        try OwnerKey.create(paths: paths, store: keys)
        keys.removeHash(for: paths)   // the key file exists but cannot be verified
        let before = try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8)
        let c = EngineConnection(paths: paths, client: FakeEngineClient(), installer: nil, program: nil, build: Self.appBuild,
                                 ownerKeyStore: keys, ownerKey: { nil })
        c.start()
        await c.close()
        #expect(try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8) == before)
        #expect(!OwnerKey.verify(paths: paths, store: keys))
    }

    @Test func rotationNeedsUserPresence() async throws {
        let (_, paths) = try makeHome()
        let keys = InMemoryOwnerKeyStore()
        try OwnerKey.create(paths: paths, store: keys)
        keys.removeHash(for: paths)   // lost hash: only the app, with user presence, can recover
        let before = try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8)
        await #expect(throws: OwnerKeyRotationError.notAuthorized) {
            try await OwnerKeyRotation(authenticate: { _ in false }).rotate(paths: paths, store: keys)
        }
        #expect(try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8) == before)
        try await OwnerKeyRotation(authenticate: { _ in true }).rotate(paths: paths, store: keys)
        #expect(OwnerKey.verify(paths: paths, store: keys))
        #expect(try String(contentsOf: OwnerKey.url(paths: paths), encoding: .utf8) != before)
    }
}
