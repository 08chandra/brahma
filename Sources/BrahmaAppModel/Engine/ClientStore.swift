import Foundation
import BrahmaCore
import BrahmaEngineClient

/// The app's Store open in service mode (Plan R Task 19, ruling 8): the engine service is the only migrator. The database is
/// opened `.refuseIfPending`; one that still needs migrations is
/// - waited for while a service of another build runs (it is asked once to restart on this build, `RestartForUpgrade`, and
///   the new one migrates; an older service never sees a database it does not know): `updatePending` when that takes longer
///   than `upgradeWait`;
/// - migrated here when no service runs or the one that runs is this build, with the engine suspended and its lock held
///   (`EngineSuspension.withEngineSuspended`), so no engine has the database open while it changes (`migrate`).
/// `.newerSchema` and every other open error are thrown as they are.
public enum ClientStore {
    /// What answers on the engine socket.
    public enum Service: Equatable, Sendable {
        case none
        case build(BuildStamp)
        /// `service.lock` names a live service that did not answer.
        case unresponsive
    }

    public static let upgradeWait: Duration = .seconds(30)

    /// The app's open: `Store(…, migrations:)` with the catalog and backups directory, the live service asked over the socket.
    public static func open(path: String, catalog: PackCatalog, backupsDir: URL, paths: BrahmaPaths, build: BuildStamp) throws -> Store {
        try open(build: build,
                 store: { try Store(path: path, catalog: catalog, backupsDir: backupsDir, migrations: $0) },
                 service: { probe(paths: paths, build: build) },
                 askUpgrade: { askUpgrade(paths: paths, build: build) },
                 migrate: {
                     try EngineSuspension.withEngineSuspended(paths: paths, reason: "migrate the database for this version of Brahma",
                                                              ownerKey: { try OwnerProofKey.fromFile(paths: paths) }) { _ in
                         try Store(path: path, catalog: catalog, backupsDir: backupsDir, migrations: .apply)
                     }
                 })
    }

    /// The decision, every effect injected (tests).
    static func open(build: BuildStamp, store: (MigrationPolicy) throws -> Store, service: () -> Service,
                     askUpgrade: () -> Void, migrate: () throws -> Store,
                     wait: Duration = upgradeWait, pause: (Duration) -> Void = { Thread.sleep(forTimeInterval: Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) },
                     now: () -> Double = { AwakeTime.uptime() }) throws -> Store {
        let deadline = now() + Double(wait.components.seconds)
        var asked = false
        while true {
            do { return try store(.refuseIfPending) } catch StoreError.migrationPending {}
            switch service() {
            case .none:
                return try migrate()
            case .build(let engine) where !engine.mismatches(build):
                return try migrate()
            case .build, .unresponsive:
                if !asked {
                    asked = true
                    askUpgrade()
                }
                guard now() < deadline else { throw ClientStoreError.updatePending }
                pause(.milliseconds(500))
            }
        }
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
    static func askUpgrade(paths: BrahmaPaths, build: BuildStamp) {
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
    /// The database needs this version's migrations and an engine service of another build still runs.
    case updatePending
    package var description: String {
        switch self {
        case .updatePending:
            "the engine service is still on another version of Brahma and is finishing its work before it restarts on this one; "
                + "the database is updated then. Open Brahma again in a minute, or run brahma engine status"
        }
    }
}
