import Foundation
import BrahmaCore
import BrahmaSafety

/// The service's doctor runs (final review F3): what the app's in-process engine did before the engine moved here.
public enum ServiceDoctor {
    /// How long the start's look at the database waits for one that is locked elsewhere: short, the start goes on without.
    public static let readWait: TimeInterval = 2

    /// The start's doctor, as `Doctor.ensure`: the stored report when it passed, is recent and was made by the same `claude`
    /// (one `claude --version`, no live probe); else a full run under the owner's hold on claude updates.
    ///
    /// The engine lock is not held yet, so the database is read as a client reads it (`.refuseIfPending`: nothing is
    /// migrated, and a missing database is not made here), for the hold and the last report only, and closed again before
    /// anything runs (review L2: a restore meanwhile must not find this process holding the database, and a database
    /// locked elsewhere holds the start up for `readWait` at most). A report made here is never saved here (`saved:
    /// false`): the service saves it once its own Store is open, under the lock (`EngineService.saveStartReport`).
    public static func atStart(claudePath: String, paths: BrahmaPaths, runner: (any TurnRunning)? = nil,
                               exec: Doctor.Exec? = nil, now: Date = .now) async -> StartDoctor {
        let runner = runner ?? ClaudeProcessRunner(claudePath: claudePath)
        let read = Self.read(paths)
        let exec = exec ?? Doctor.exec(holdClaudeUpdates: read.hold)
        if let last = read.last, Doctor.reusable(last, version: await Doctor.cliVersion(claudePath: claudePath, exec: exec), now: now) {
            return StartDoctor(report: last, saved: true)
        }
        let report = await Doctor.run(claudePath: claudePath, runner: runner, exec: exec, now: now, holdClaudeUpdates: read.hold)
        return StartDoctor(report: report, saved: false)
    }

    /// The owner's hold on claude updates and the last saved report, read and the database closed again. No database: no
    /// hold, no report. One that is there and cannot be read (locked, a pending migration, another version's): no report,
    /// and the hold as if set (nothing is updated under a doctor that could not ask).
    package static func read(_ paths: BrahmaPaths) -> (hold: Bool, last: DoctorReport?) {
        let database = paths.database
        // A data home that cannot be read has no database to open here.
        let there: Bool
        do { there = try EngineFiles.openAnchored(database.deletingLastPathComponent()).status(of: database.lastPathComponent) != nil } catch {
            there = false
        }
        guard there else { return (false, nil) }
        let store: Store
        do { store = try Store(path: database.path, migrations: .refuseIfPending, busyTimeout: readWait) } catch { return (true, nil) }
        let hold = store.holdClaudeUpdatesForSpawn()
        var last: DoctorReport?
        do { last = try store.latestProbe() } catch { last = nil }
        do { try store.close() } catch {
            FileHandle.standardError.write(Data("brahma engine: the database opened for the doctor did not close\n".utf8))
        }
        return (hold, last)
    }

    /// `Recheck`'s doctor while the engine runs: always a full run, under the open Store's hold on claude updates.
    public static func fresh(claudePath: String, store: Store, runner: (any TurnRunning)? = nil,
                             exec: Doctor.Exec? = nil, now: Date = .now) async -> DoctorReport {
        let held = store.holdClaudeUpdatesForSpawn()
        return await Doctor.run(claudePath: claudePath, runner: runner ?? ClaudeProcessRunner(claudePath: claudePath),
                                exec: exec ?? Doctor.exec(holdClaudeUpdates: held), now: now, holdClaudeUpdates: held)
    }
}
