import Foundation
import BrahmaCore
import BrahmaEngineClient

/// How many turns the live service runs, as far as it says.
public enum RunningTurns: Equatable, Sendable {
    /// This many (0: none, or no service runs).
    case count(Int)
    /// A service is live but did not say.
    case unknown

    /// Whether stopping the service now may interrupt a turn.
    public var mayRun: Bool { self != .count(0) }

    /// What the owner is asked before a switch, or nil when nothing can be interrupted.
    public var question: String? {
        switch self {
        case .count(0): nil
        case .count(let n): "\(n) turn\(n == 1 ? " is" : "s are") running: wait for \(n == 1 ? "it" : "them") to finish, or interrupt \(n == 1 ? "it" : "them")."
        case .unknown: "The engine did not say whether turns are running: wait for them to finish, or interrupt them."
        }
    }
}

/// Fix-check after the SVC-9 review: a switch of the engine's program (Settings › Engine › Install, the repoint, the boot's
/// repoint choice, `brahma engine install`) never interrupts running turns silently. The default waits for them: the engine is
/// held (`HoldForUpgrade`: nothing new starts) until none runs, as `RestartForUpgrade`'s drain, and only then switched. These
/// are the blocking forms (the boot's, off the main actor, and the CLI's); `EngineConnection` does the same over its client.
public enum EngineDrain {
    /// How long a wait for running turns may take (the upgrade drain's bound).
    public static let limit: Duration = EngineServiceConfig.upgradeDrain
    /// The hold's lease: renewed at every look, so a waiter that dies leaves the engine held at most this long.
    public static let leaseSeconds = 60
    /// How long a service that took the hold may fail to answer (it is stopping, or busy) before the wait gives up.
    static let silence: Double = 20

    /// How a wait or a switch ended.
    public enum Outcome: Equatable, Sendable {
        /// No turn runs (the wait; the engine is still held), or the program was switched.
        case done
        /// The turns did not finish within the limit: nothing was switched, the hold was released.
        case unfinished
        /// The owner ended the wait: nothing was switched, the hold was released.
        case cancelled
    }

    /// The live service's status, or nil when no service answers.
    public static func status(paths: BrahmaPaths, build: BuildStamp? = nil) -> EngineStatusReport? {
        guard ServiceLockRecord.live(paths) != nil else { return nil }
        do {
            let client = try SyncEngineClient(paths: paths, role: .cli, build: build, timeout: .seconds(2))
            defer { client.close() }
            return try client.send(StatusRequest(), timeout: .seconds(5))
        } catch {
            return nil
        }
    }

    /// The turns the live service runs; `.count(0)` without a service.
    @Sendable public static func running(paths: BrahmaPaths) -> RunningTurns {
        if let report = status(paths: paths) { return .count(report.runningTurns) }
        return ServiceLockRecord.live(paths) == nil ? .count(0) : .unknown
    }

    /// Runs `install` (which stops the live service). With `waitForTurns`, once none of its turns runs; otherwise, and only
    /// when the owner chose to interrupt them, at once. When `install` throws, the hold is released: a service it did not
    /// stop goes on working. Throws what the hold or `install` threw.
    public static func switchProgram(paths: BrahmaPaths, build: BuildStamp?, waitForTurns: Bool, limit: Duration = limit,
                                     cancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in },
                                     install: () throws -> Void) throws -> Outcome {
        if waitForTurns {
            let waited = try self.waitForTurns(paths: paths, build: build, limit: limit, cancelled: cancelled, progress: progress)
            guard waited == .done else { return waited }
        }
        do { try install() } catch {
            if waitForTurns { release(paths: paths, build: build) }
            throw EngineSwitchError.install(error)
        }
        return .done
    }

    /// Holds the live service (nothing new starts) and waits until no turn runs, at most `limit` of awake time; `progress`
    /// gets the count at every look. `.done` when none runs, or no service does (any more); the hold then stands for the
    /// caller's switch. Throws when the service does not take the hold.
    static func waitForTurns(paths: BrahmaPaths, build: BuildStamp?, limit: Duration = limit,
                             cancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in },
                             pause: (Duration) -> Void = { Thread.sleep(forTimeInterval: Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
                             now: () -> Double = { AwakeTime.uptime() }) throws -> Outcome {
        let deadline = now() + Double(limit.components.seconds)
        var answered: Double?
        while true {
            guard ServiceLockRecord.live(paths) != nil else { return .done }
            do {
                let held = try send(HoldForUpgrade(leaseSeconds: leaseSeconds), paths: paths, build: build)
                answered = now()
                let running = held.runningByCompany.values.reduce(0, +)
                progress(running)
                if running == 0 { return .done }
            } catch {
                // One that took the hold and now does not answer may be stopping: looked at again, for a while.
                guard let answered, now() - answered < silence else {
                    guard ServiceLockRecord.live(paths) != nil else { return .done }
                    throw EngineSwitchError.notHeld(error)
                }
            }
            let end: Outcome? = cancelled() ? .cancelled : now() >= deadline ? .unfinished : nil
            if let end {
                release(paths: paths, build: build)
                return end
            }
            pause(.seconds(1))
        }
    }

    /// Releases the hold. One that is not released ends with its lease: said, not thrown.
    static func release(paths: BrahmaPaths, build: BuildStamp?) {
        guard ServiceLockRecord.live(paths) != nil else { return }
        do { _ = try send(ReleaseHold(), paths: paths, build: build) } catch {
            FileHandle.standardError.write(Data(("brahma: the engine's hold was not released (\(TerminalText.sanitize("\(error)"))); "
                                                 + "it ends by itself within \(leaseSeconds) s\n").utf8))
        }
    }

    /// Stops the live service now (`Shutdown(now)`: running turns are interrupted), owner proof from `<home>/owner.key`.
    public static func stopNow(paths: BrahmaPaths, build: BuildStamp) throws {
        _ = try send(Shutdown(mode: .now), paths: paths, build: build, timeout: .seconds(15))
    }

    private static func send<R: OwnerRequest>(_ request: R, paths: BrahmaPaths, build: BuildStamp?,
                                              timeout: Duration = .seconds(5)) throws -> R.Response {
        let key = try OwnerProofKey.fromFile(paths: paths)
        let client = try SyncEngineClient(paths: paths, role: .cli, build: build, timeout: .seconds(2))
        defer { client.close() }
        return try client.send(request, ownerKey: key, timeout: timeout)
    }
}

/// Why a switch did not happen.
public enum EngineSwitchError: Error, CustomStringConvertible {
    /// The live service did not take the hold, so its turns could not be waited for; nothing was switched.
    case notHeld(any Error)
    case install(any Error)

    public var description: String {
        switch self {
        case .notHeld(let error): "the engine service was not held for the switch (\(error)); nothing was switched"
        case .install(let error): "\(error)"
        }
    }
}

extension EngineStatusReport {
    /// The turns running now, over every company.
    public var runningTurns: Int { runningByCompany.values.reduce(0, +) }
}
