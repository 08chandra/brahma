import Foundation
import BrahmaCore
import BrahmaEngineClient

/// How much work the live service has in flight that a stop would cut short (turns, checks, merges, releases, concierge runs,
/// main smokes, model probes: what `RestartForUpgrade` waits for), as far as it says.
public enum RunningWork: Equatable, Sendable {
    /// This much (0: none, or no service runs).
    case count(Int)
    /// A service is live but did not say.
    case unknown

    /// What a hold or a status report said: one without the count is unknown, never none.
    public init(_ drainable: Int?) { self = drainable.map { .count($0) } ?? .unknown }

    /// Whether stopping the service now may cut work short.
    public var mayRun: Bool { self != .count(0) }

    /// "1 turn or other work", "3 turns or other work".
    public static func phrase(_ n: Int) -> String { "\(n) turn\(n == 1 ? "" : "s") or other work" }

    /// What the owner is asked before a switch, or nil when nothing can be interrupted.
    public var question: String? {
        switch self {
        case .count(0): nil
        case .count(1): "\(Self.phrase(1)) is running: wait for it to finish, or interrupt it."
        case .count(let n): "\(Self.phrase(n)) are running: wait for them to finish, or interrupt them."
        case .unknown: "The engine did not say whether turns or other work are running: wait for them to finish, or interrupt them."
        }
    }

    /// What the owner is asked before a stop, or nil when nothing can be interrupted.
    public var stopQuestion: String? {
        switch self {
        case .count(0): nil
        case .count(1): "\(Self.phrase(1)) is running. Stopping the engine interrupts it."
        case .count(let n): "\(Self.phrase(n)) are running. Stopping the engine interrupts them."
        case .unknown: "The engine did not say whether turns or other work are running. Stopping it interrupts any that are."
        }
    }
}

/// The one rule of every wait for running work (`EngineDrain`'s blocking one, the app's over its client): what each look at
/// the held engine means.
public struct DrainWait {
    /// What a look found.
    public enum Look {
        /// The engine is held, and this much still runs.
        case held(RunningWork)
        /// A live service did not take the hold.
        case refused(any Error)
        /// No live service. `stopped`: its owner stopped it (`OwnerStopMarker`), so none comes back on its own. `respawns`:
        /// launchd has the job loaded, and starts it again.
        case gone(stopped: Bool, respawns: Bool)
    }

    public enum Step {
        /// Nothing runs: go on (the hold, if any, stands).
        case done
        /// Look again in a second; `running` is still in flight (nil: not said this time).
        case again(running: Int?)
        case end(EngineDrain.Outcome)
        case notHeld(any Error)
    }

    /// How long a service that took the hold may fail to answer (it is stopping, starting again, or busy).
    static let silence: Double = 20
    /// How long a service that went away during the wait may take to come back: launchd starts one that crashed, or restarted
    /// for an upgrade, again after its throttle.
    static let comeback = Double(LaunchAgentPlist.throttleInterval) + 5
    /// How long a service may refuse every connection (its listen backlog is full) before the wait gives up on it.
    static let busy: Double = 5

    let deadline: Double
    /// When the service was last known to be held, or (after a gap) to have been gone.
    private var known: Double?
    private var goneSince: Double?
    private var busySince: Double?

    public init(now: Double, limit: Duration = EngineDrain.limit) { deadline = now + Double(limit.components.seconds) }

    public mutating func next(_ look: Look, cancelled: Bool, now: Double) -> Step {
        // The owner's Cancel first: work that just finished never turns it into a switch.
        if cancelled { return .end(.cancelled) }
        var running: Int?
        switch look {
        case .held(.count(0)): return .done
        case .held(.count(let n)):
            (known, goneSince, running) = (now, nil, n)
        case .held(.unknown): return .notHeld(EngineDrainError.workNotSaid)
        case .refused(let error):
            let busy = EngineDrainError.isBusy(error)
            // One that never took the hold is given up on at once, unless it is busy.
            let patient: Bool
            if let known {
                patient = now - known < Self.silence
            } else {
                let since = busySince ?? now
                busySince = since
                patient = busy && now - since < Self.busy
            }
            guard patient else { return .notHeld(busy ? EngineDrainError.busy : error) }
            goneSince = nil
        case .gone(let stopped, let respawns):
            // Its owner stopped it, or none runs and none will. One that went away by itself (during the wait, or just before
            // it: launchd has the job) may be starting again, with its work: looked for a while longer.
            guard !stopped, known != nil || respawns else { return .done }
            let since = goneSince ?? now
            guard now - since < Self.comeback else { return .done }
            (goneSince, known) = (since, now)
        }
        return now >= deadline ? .end(.unfinished) : .again(running: running)
    }
}

/// Fix-check after the SVC-9 review: a switch of the engine's program (Settings › Engine › Install, Restart and Remove, the
/// repoint, the boot's repoint choice, `brahma engine install`, `restart` and `uninstall`) never interrupts running work
/// silently. The default waits for it: the engine is held (`HoldForUpgrade`: nothing new starts) until none runs, as
/// `RestartForUpgrade`'s drain, and only then switched. These are the blocking forms (the boot's, off the main actor, the
/// installer's and the CLI's); `EngineConnection` does the same over its client. One value is one hold (its `holder`).
public struct EngineDrain: Sendable {
    /// How long a wait for running work may take (the upgrade drain's bound).
    public static let limit: Duration = EngineServiceConfig.upgradeDrain
    /// The hold's lease: renewed at every look, so a waiter that dies leaves the engine held at most this long.
    public static let leaseSeconds = 60
    /// How long (seconds) a service that refuses every connection is tried again (`DrainWait.busy`).
    public static var busyWait: Double { DrainWait.busy }

    /// How a wait or a switch ended.
    public enum Outcome: Equatable, Sendable {
        /// Nothing runs (the wait; the engine is still held), or the program was switched.
        case done
        /// The work did not finish within the limit: nothing was switched, the hold was released.
        case unfinished
        /// The owner ended the wait: nothing was switched, the hold was released.
        case cancelled
    }

    public let paths: BrahmaPaths
    public let build: BuildStamp?
    /// Who asks: `.app` from the app, `.cli` from a shell.
    public let role: ClientRole
    let holder = HoldForUpgrade.newHolder()
    /// Whether launchd has the service's job loaded (`ServiceInstaller.isLoaded`): a service that is gone then comes back.
    let respawns: @Sendable () -> Bool

    public init(paths: BrahmaPaths, build: BuildStamp? = nil, role: ClientRole, respawns: @escaping @Sendable () -> Bool = { false }) {
        self.paths = paths
        self.build = build
        self.role = role
        self.respawns = respawns
    }

    /// The live service's status, or nil when no service answers.
    public func status() -> EngineStatusReport? {
        guard ServiceLockRecord.live(paths) != nil else { return nil }
        do {
            let client = try SyncEngineClient(paths: paths, role: role, build: build, timeout: .seconds(2))
            defer { client.close() }
            return try client.send(StatusRequest(), timeout: .seconds(5))
        } catch {
            return nil
        }
    }

    /// The work the live service has in flight; `.count(0)` without a service.
    public func running() -> RunningWork {
        if let report = status() { return RunningWork(report.drainable) }
        return ServiceLockRecord.live(paths) == nil ? .count(0) : .unknown
    }

    /// One look under the hold: the live service is held and says what runs. `.count(0)` without a service, `.unknown` when it
    /// did not take the hold. The caller releases it (`release`) unless it stops the service.
    public func hold() -> RunningWork {
        guard ServiceLockRecord.live(paths) != nil else { return .count(0) }
        do { return try renew() } catch { return .unknown }
    }

    /// Runs `install` (which stops the live service). With `waitForWork`, once none of its work runs; otherwise, and only when
    /// the owner chose to interrupt it, at once. When `install` throws, the hold is released: a service it did not stop goes on
    /// working. Throws what the hold or `install` threw.
    public func switchProgram(waitForWork: Bool, limit: Duration = limit, cancelled: () -> Bool = { false },
                              progress: (Int) -> Void = { _ in }, install: () throws -> Void) throws -> Outcome {
        if waitForWork {
            let waited = try self.waitForWork(limit: limit, cancelled: cancelled, progress: progress)
            guard waited == .done else { return waited }
        }
        // The last look before the point of no return.
        guard !cancelled() else {
            if waitForWork { release() }
            return .cancelled
        }
        do { try install() } catch {
            if waitForWork { release() }
            throw EngineSwitchError.install(error)
        }
        return .done
    }

    /// Holds the live service (nothing new starts) and waits until nothing runs, at most `limit` of awake time; `progress`
    /// gets the count at every look. `.done` when nothing runs, or no service does (any more); the hold then stands for the
    /// caller's switch. Throws when the service does not take the hold (it is released).
    public func waitForWork(limit: Duration = limit, cancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in },
                            pause: (Duration) -> Void = { Thread.sleep(forTimeInterval: Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
                            now: () -> Double = { AwakeTime.uptime() }) throws -> Outcome {
        var wait = DrainWait(now: now(), limit: limit)
        while true {
            let look = self.look()
            if case .held(.count(let n)) = look { progress(n) }
            switch wait.next(look, cancelled: cancelled(), now: now()) {
            case .done: return .done
            case .again: pause(.seconds(1))
            case .end(let outcome):
                release()
                return outcome
            case .notHeld(let error):
                release()
                throw EngineSwitchError.notHeld(error)
            }
        }
    }

    private func look() -> DrainWait.Look {
        guard ServiceLockRecord.live(paths) != nil else { return gone() }
        do { return .held(try renew()) } catch { return ServiceLockRecord.live(paths) == nil ? gone() : .refused(error) }
    }

    private func gone() -> DrainWait.Look {
        let stopped = OwnerStopMarker.exists(paths)
        return .gone(stopped: stopped, respawns: !stopped && respawns())
    }

    /// Takes or renews the hold; what still runs.
    private func renew() throws -> RunningWork {
        RunningWork(try send(HoldForUpgrade(leaseSeconds: Self.leaseSeconds, holder: holder)).drainable)
    }

    /// Releases this hold (no other holder's). One that is not released ends with its lease: said, not thrown.
    public func release() {
        guard ServiceLockRecord.live(paths) != nil else { return }
        do { _ = try send(ReleaseHold(holder: holder)) } catch {
            FileHandle.standardError.write(Data(("brahma: the engine's hold was not released (\(TerminalText.sanitize("\(error)"))); "
                                                 + "it ends by itself within \(Self.leaseSeconds) s\n").utf8))
        }
    }

    /// Stops the live service now (`Shutdown(now)`: running work is interrupted), owner proof from `<home>/owner.key`.
    public func stopNow() throws {
        _ = try send(Shutdown(mode: .now), timeout: .seconds(15))
    }

    private func send<R: OwnerRequest>(_ request: R, timeout: Duration = .seconds(5)) throws -> R.Response {
        let key = try OwnerProofKey.fromFile(paths: paths)
        let client = try SyncEngineClient(paths: paths, role: role, build: build, timeout: .seconds(2))
        defer { client.close() }
        return try client.send(request, ownerKey: key, timeout: timeout)
    }
}

/// Why a service's answer to the hold was no use.
public enum EngineDrainError: Error, Equatable, CustomStringConvertible {
    case workNotSaid
    /// It refused every connection for a while: more clients wait than it takes at once.
    case busy

    public var description: String {
        switch self {
        case .workNotSaid: "it did not say what is running"
        case .busy: "it is busy and refused the connection"
        }
    }

    /// Whether a live service refused the connection itself.
    public static func isBusy(_ error: any Error) -> Bool {
        if case EngineClientError.notAccepting? = error as? EngineClientError { true } else { false }
    }
}

/// Why a switch did not happen.
public enum EngineSwitchError: Error, CustomStringConvertible {
    /// The live service did not take the hold, so its work could not be waited for; nothing was switched.
    case notHeld(any Error)
    case install(any Error)

    public var description: String {
        switch self {
        case .notHeld(let error): "the engine service was not held for the switch (\(error)); nothing was switched"
        case .install(let error): "\(error)"
        }
    }

    /// What `brahma engine <command>` says when its wait could not begin. A busy engine is tried again, not interrupted.
    public func told(command: String) -> String {
        if case .notHeld(EngineDrainError.busy) = self {
            return "the engine is busy (it refused the connection); nothing was changed. Try again in a moment"
        }
        return "\(self), as its running work could not be waited for; 'brahma engine \(command) --now' goes ahead without waiting and interrupts it"
    }
}

extension OwnerStopMarker {
    /// Removes the marker (none there: nothing to do): the service as it starts, and whoever stopped it for a switch of its
    /// program, so a stop the owner did not ask for never reads as one.
    public static func clear(_ paths: BrahmaPaths) throws {
        let run = try EngineFiles.openAnchored(paths.runDir)
        guard run.status(of: name) != nil else { return }
        try BoundedRemoval.check(paths.runDir.appending(path: name), strictlyUnder: paths.runDir)
        try run.remove(name)
    }
}
