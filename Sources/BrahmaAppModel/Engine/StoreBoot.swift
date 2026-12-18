import Foundation
import Observation
import BrahmaCore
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

    public private(set) var phase: Phase = .starting
    /// The store, or why there is none; nil until the open ends.
    public private(set) var outcome: Result<Store, BootError>?

    /// The open (`ClientStore.openForBoot` with this boot's paths), called off the main actor; `progress` may be called on
    /// any thread.
    @ObservationIgnored let open: @Sendable (_ progress: @escaping @Sendable (ClientStore.Progress) -> Void) throws -> ClientStore.Outcome
    /// Re-points the LaunchAgent at this app's `brahma` (`ServiceInstaller.install`), off the main actor.
    @ObservationIgnored let repoint: @Sendable () throws -> Void
    /// Asks the live service to restart on this version (`RestartForUpgrade`), off the main actor.
    @ObservationIgnored let restartOnThisVersion: @Sendable () -> Void
    @ObservationIgnored let databasePath: String
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(databasePath: String,
                open: @escaping @Sendable (_ progress: @escaping @Sendable (ClientStore.Progress) -> Void) throws -> ClientStore.Outcome,
                repoint: @escaping @Sendable () throws -> Void, restartOnThisVersion: @escaping @Sendable () -> Void) {
        self.databasePath = databasePath
        self.open = open
        self.repoint = repoint
        self.restartOnThisVersion = restartOnThisVersion
    }

    /// Opens the store (again after a choice) until it opens, fails, or waits on the owner.
    public func run() async {
        phase = .starting
        let open = self.open
        let result: Result<ClientStore.Outcome, any Error> = await Task.detached {
            do {
                return .success(try open { progress in
                    Task { @MainActor [weak self] in self?.show(progress) }
                })
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(.opened(let store)):
            finish(.success(store))
        case .success(.needsRepoint(let recorded)):
            phase = .choice(.repoint(recorded: recorded))
        case .success(.otherBuild(let engine)):
            phase = .choice(.restartOtherBuild(engine))
        case .success(.newerEngine(let engine)):
            finish(.failure(BootError(path: databasePath, message: "\(ClientStoreError.newerEngine(engine))", schemaMismatch: true)))
        case .failure(let error as BootError):
            // The open's own boot errors (a failed integrity check, which offers the restore; a refused workspaces folder).
            finish(.failure(error))
        case .failure(let error as ClientStoreError):
            finish(.failure(BootError(path: databasePath, message: "\(error)", schemaMismatch: true)))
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

    /// The owner's answer to `choice`: `true` takes the offer (re-point the LaunchAgent at this app's engine, or restart the
    /// other build on this version), then the open runs again; `false` declines, and the boot ends with why.
    public func choose(_ takeOffer: Bool) async {
        guard case .choice(let choice) = phase else { return }
        guard takeOffer else {
            finish(.failure(BootError(path: databasePath, message: choice.declined, schemaMismatch: true)))
            return
        }
        phase = .updating
        switch choice {
        case .repoint:
            let repoint = self.repoint
            do { try await Task.detached { try repoint() }.value } catch {
                finish(.failure(BootError(path: databasePath, message: "the login service was not re-pointed: \(error)", schemaMismatch: true)))
                return
            }
        case .restartOtherBuild:
            let restart = restartOnThisVersion
            await Task.detached { restart() }.value
        }
        await run()
    }

    /// Returns once the open ended (tests, the harness).
    public func finished() async {
        if outcome != nil { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func show(_ progress: ClientStore.Progress) {
        guard outcome == nil, !isChoice else { return }
        switch progress {
        case .waitingForUpgrade: phase = .updating
        case .migrating: phase = .migrating
        }
    }

    private var isChoice: Bool { if case .choice = phase { true } else { false } }

    private func finish(_ result: Result<Store, BootError>) {
        outcome = result
        phase = .finished
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

/// What the boot window asks the owner (review B1, B4).
public enum BootChoice: Equatable, Sendable {
    /// The question as drawn: engine words, a program path and a build stamp, read before any store opens, so no stored
    /// value can be in it (the no-values gate, line-capped). Not `BootText`: that gate is the startup error path's only.
    public var shown: Shown { DisplayGate.noStoredValues().line(question, max: 600) }

    /// The LaunchAgent runs another `brahma` (it exists) of an older build: this version's database update waits for the
    /// owner to point the login service at this app's engine.
    case repoint(recorded: URL)
    /// A service of a build whose order against this one cannot be told runs.
    case restartOtherBuild(BuildStamp)

    /// What the boot window asks.
    var question: String {
        switch self {
        case .repoint(let recorded):
            "The engine's login service runs Brahma from \(recorded.path), an older version. This version updates the database "
                + "once the login service runs this app's engine instead. Running work there is interrupted when it switches."
        case .restartOtherBuild(let engine):
            "Another build of Brahma runs the engine (\(engine.version), build \(engine.build)), and Brahma can't tell which is "
                + "newer. Restart it on this version? Its running work finishes first."
        }
    }

    /// Why the boot ended when the owner declined.
    var declined: String {
        switch self {
        case .repoint(let recorded):
            "the login service runs the engine from \(recorded.path), an older Brahma; this version can't open the database "
                + "until its own engine runs. Open Brahma again to choose, or run brahma engine install from this version"
        case .restartOtherBuild(let engine):
            "another build of Brahma runs the engine (\(engine.version), build \(engine.build)); this version can't open the "
                + "database until it restarts on this one"
        }
    }
}
