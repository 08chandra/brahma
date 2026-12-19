import Foundation
import BrahmaCore
import BrahmaEngineClient
import BrahmaService

/// The app's Store open in service mode (Plan R Task 19, ruling 8): the engine service is the only migrator. The database is
/// opened `.refuseIfPending`; one that still needs migrations is
/// - migrated here when no service runs or the one that runs is this build, with the engine suspended and its lock held
///   (`EngineSuspension.withEngineSuspended`, `requireBuild`: a service of another build found inside the session, the one
///   paused or one that started since, stops the migration; review B1);
/// - waited for while an older service runs: first the LaunchAgent is checked (`ensureCurrent`): when it names another
///   `brahma` that still exists, asking would only restart that old program, so the owner chooses (`needsRepoint`, the boot
///   window's choice); otherwise the service is asked once per launch to restart on this build (`RestartForUpgrade`,
///   `UpgradeAsks`, shared with `EngineConnection`) and the new one migrates; `updatePending` past `wait`;
/// - never touched under a newer service (`newerEngine`: this app needs updating, review B4), nor one whose order cannot be
///   told (`otherBuild`: the owner restarts it on this version).
/// A database of a newer schema under a newer service is `newerEngine` too; `.newerSchema` otherwise, and every other open
/// error, is thrown as it is.
public enum ClientStore {
    /// What answers on the engine socket.
    public enum Service: Equatable, Sendable {
        case none
        case build(BuildStamp)
        /// `service.lock` names a live service that did not answer.
        case unresponsive
    }

    /// What the open came to.
    public enum Outcome: Sendable {
        case opened(Store)
        /// The LaunchAgent runs another `brahma` that exists: the owner chooses (ruling 9) before anything else happens.
        case needsRepoint(recorded: URL)
        /// A newer engine service runs: update this app.
        case newerEngine(BuildStamp)
        /// A service of another build runs whose order cannot be told: the owner may restart it on this version.
        case otherBuild(BuildStamp)
    }

    /// What the boot window says meanwhile.
    public enum Progress: Equatable, Sendable {
        /// An older service is finishing its work before it restarts on this version.
        case waitingForUpgrade
        /// The database is being migrated for this version (the engine paused).
        case migrating
    }

    /// How long the store reopen after a restore waits for an upgrade (the boot window waits `bootWait`, showing it).
    public static let upgradeWait: Duration = .seconds(30)
    public static let bootWait: Duration = .seconds(600)

    /// The boot's open (review B2: off the main actor; `progress` is called on the caller's thread). `installer` reads the
    /// LaunchAgent (`ensureCurrent` for this app's `brahma`), nil when there is none to read (unmanaged, no program).
    public static func openForBoot(path: String, catalog: PackCatalog, backupsDir: URL, paths: BrahmaPaths, build: BuildStamp,
                                   installer: (@Sendable () -> EnsureOutcome?)?, wait: Duration = bootWait,
                                   asks: UpgradeAsks = .shared, cancelled: @escaping () -> Bool = { false },
                                   progress: @escaping (Progress) -> Void = { _ in }) throws -> Outcome {
        try open(build: build,
                 store: { try Store(path: path, catalog: catalog, backupsDir: backupsDir, migrations: $0) },
                 service: { probe(paths: paths, build: build) },
                 installer: { installer?() },
                 askUpgrade: { askUpgrade(paths: paths, build: build) },
                 migrate: { try migrate(path: path, catalog: catalog, backupsDir: backupsDir, paths: paths, build: build) },
                 asks: asks, progress: progress, cancelled: cancelled, wait: wait)
    }

    /// The reopen after a restore: the Store, or the outcome as an error.
    public static func open(path: String, catalog: PackCatalog, backupsDir: URL, paths: BrahmaPaths, build: BuildStamp) throws -> Store {
        let outcome = try open(build: build,
                               store: { try Store(path: path, catalog: catalog, backupsDir: backupsDir, migrations: $0) },
                               service: { probe(paths: paths, build: build) },
                               installer: { nil },
                               askUpgrade: { askUpgrade(paths: paths, build: build) },
                               migrate: { try migrate(path: path, catalog: catalog, backupsDir: backupsDir, paths: paths, build: build) })
        switch outcome {
        case .opened(let store): return store
        case .needsRepoint: throw ClientStoreError.updatePending
        case .newerEngine(let engine): throw ClientStoreError.newerEngine(engine)
        case .otherBuild(let engine): throw ClientStoreError.otherBuild(engine)
        }
    }

    /// The migration, with the engine paused and its lock held, refused under a service of another build (review B1).
    static func migrate(path: String, catalog: PackCatalog, backupsDir: URL, paths: BrahmaPaths, build: BuildStamp) throws -> Store {
        try EngineSuspension.withEngineSuspended(paths: paths, reason: "migrate the database for this version of Brahma",
                                                 ownerKey: { try OwnerProofKey.fromFile(paths: paths) }, requireBuild: build) { _ in
            try Store(path: path, catalog: catalog, backupsDir: backupsDir, migrations: .apply)
        }
    }

    /// The decision, every effect injected (tests).
    static func open(build: BuildStamp, store: (MigrationPolicy) throws -> Store, service: () -> Service,
                     installer: () -> EnsureOutcome?, askUpgrade: () -> Void, migrate: () throws -> Store,
                     asks: UpgradeAsks = .shared, progress: (Progress) -> Void = { _ in },
                     cancelled: () -> Bool = { false }, wait: Duration = upgradeWait,
                     pause: (Duration) -> Void = { Thread.sleep(forTimeInterval: Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
                     now: () -> Double = { AwakeTime.uptime() }) throws -> Outcome {
        let deadline = now() + Double(wait.components.seconds)
        var installerChecked = false
        /// The LaunchAgent's other `brahma`, read once per open.
        func needsOwner() -> URL? {
            guard !installerChecked else { return nil }
            installerChecked = true
            if case .needsOwner(let recorded)? = installer() { return recorded }
            return nil
        }
        while true {
            if cancelled() { throw ClientStoreError.cancelled }
            do { return .opened(try store(.refuseIfPending)) } catch StoreError.migrationPending {} catch StoreError.newerSchema(let unknown) {
                if case .build(let engine) = service(), engine.isNewer(than: build) { return .newerEngine(engine) }
                throw StoreError.newerSchema(unknown: unknown)
            }
            switch service() {
            case .none:
                progress(.migrating)
                if let opened = try migrated(migrate) { return .opened(opened) }
            case .build(let engine) where !engine.mismatches(build):
                progress(.migrating)
                if let opened = try migrated(migrate) { return .opened(opened) }
            case .build(let engine) where engine.isOlder(than: build):
                // Review B1: a LaunchAgent that names another `brahma` would restart that same old program; the owner chooses.
                if let recorded = needsOwner() { return .needsRepoint(recorded: recorded) }
                if asks.claim() { askUpgrade() }
                progress(.waitingForUpgrade)
            case .build(let engine) where engine.isNewer(than: build):
                return .newerEngine(engine)
            case .build(let engine):
                // Fix-check: "restart it on this version" under a LaunchAgent naming another `brahma` would bring back that
                // program, and the owner would be asked again (a loop); the LaunchAgent is the owner's choice first.
                if let recorded = needsOwner() { return .needsRepoint(recorded: recorded) }
                return .otherBuild(engine)
            case .unresponsive:
                progress(.waitingForUpgrade)
            }
            guard now() < deadline else { throw ClientStoreError.updatePending }
            pause(.milliseconds(500))
        }
    }

    /// `migrate`, or nil when a service of another build turned up inside the suspension (the loop looks again).
    private static func migrated(_ migrate: () throws -> Store) throws -> Store? {
        do { return try migrate() } catch EngineSuspensionError.otherBuild { return nil }
    }

    /// The live service's build (`Hello`, 2 s), or none, or a live one that did not answer.
    static func probe(paths: BrahmaPaths, build: BuildStamp) -> Service {
        guard ServiceLockRecord.live(paths) != nil else { return .none }
        do {
            let client = try SyncEngineClient(paths: paths, role: .app, build: build, timeout: .seconds(2))
            defer { client.close() }
            return .build(client.welcome.build)
        } catch {
            return .unresponsive
        }
    }

    /// `RestartForUpgrade` to the live service (owner proof from `<home>/owner.key`); best effort.
    public static func askUpgrade(paths: BrahmaPaths, build: BuildStamp) {
        do {
            let key = try OwnerProofKey.fromFile(paths: paths)
            let client = try SyncEngineClient(paths: paths, role: .app, build: build, timeout: .seconds(2))
            defer { client.close() }
            _ = try client.send(RestartForUpgrade(), ownerKey: key, timeout: .seconds(5))
        } catch {
            FileHandle.standardError.write(Data("brahma: the engine service was not asked to restart on this version: \(TerminalText.sanitize("\(error)"))\n".utf8))
        }
    }
}

package enum ClientStoreError: Error, Equatable, CustomStringConvertible {
    /// The database needs this version's migrations and an older engine service still runs.
    case updatePending
    /// A newer engine service runs (review B4).
    case newerEngine(BuildStamp)
    /// A service of another build runs whose order cannot be told.
    case otherBuild(BuildStamp)
    /// The owner asked the boot to look again (Retry): this open ends, a new one starts.
    case cancelled
    package var description: String {
        switch self {
        case .updatePending:
            "the engine service is still on an older version of Brahma and is finishing its work before it restarts on this one; "
                + "the database is updated then. Open Brahma again in a minute, or run brahma engine status"
        case .newerEngine(let engine):
            "a newer Brahma engine is running (\(engine.version), build \(engine.build)): update this app"
        case .otherBuild(let engine):
            "another build of Brahma runs the engine (\(engine.version), build \(engine.build)); restart it on this version "
                + "(brahma engine restart) and open Brahma again"
        case .cancelled:
            "the open was started again"
        }
    }
}
