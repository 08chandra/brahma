import Foundation
import BrahmaCore
import BrahmaSafety

/// The service's doctor runs (final review F3): what the app's in-process engine did before the engine moved here.
public enum ServiceDoctor {
    /// The start's doctor, as `Doctor.ensure`: the stored report when it passed, is recent and was made by the same `claude`
    /// (one `claude --version`, no live probe); else a full run under the owner's hold on claude updates, saved.
    ///
    /// The engine lock is not held yet, so the database is read as a client reads it (`.refuseIfPending`: nothing is
    /// migrated, and a missing database is not made here). When it cannot be opened that way (none yet, a pending
    /// migration, another version's), a full run without it and `saved: false`: the service saves that report once its own
    /// Store is open (`EngineService.saveStartReport`).
    public static func atStart(claudePath: String, paths: BrahmaPaths, runner: (any TurnRunning)? = nil,
                               exec: Doctor.Exec? = nil, now: Date = .now) async -> StartDoctor {
        let runner = runner ?? ClaudeProcessRunner(claudePath: claudePath)
        var opened: Store?
        let database = paths.database
        // A data home that cannot be read has no database to open here: the full run below, saved later.
        let there: Bool
        do { there = try EngineFiles.openAnchored(database.deletingLastPathComponent()).status(of: database.lastPathComponent) != nil } catch {
            there = false
        }
        if there {
            do { opened = try Store(path: paths.database.path, migrations: .refuseIfPending) } catch { opened = nil }
        }
        guard let store = opened else {
            return StartDoctor(report: await Doctor.run(claudePath: claudePath, runner: runner, exec: exec ?? Doctor.defaultExec, now: now),
                               saved: false)
        }
        let report = await Doctor.ensure(store: store, claudePath: claudePath, runner: runner, exec: exec, now: now)
        let saved: Bool
        do { saved = try store.latestProbe() == report } catch { saved = false }
        do { try store.close() } catch {
            FileHandle.standardError.write(Data("brahma engine: the database opened for the doctor did not close\n".utf8))
        }
        return StartDoctor(report: report, saved: saved)
    }

    /// `Recheck`'s doctor while the engine runs: always a full run, under the open Store's hold on claude updates.
    public static func fresh(claudePath: String, store: Store, runner: (any TurnRunning)? = nil,
                             exec: Doctor.Exec? = nil, now: Date = .now) async -> DoctorReport {
        let held = store.holdClaudeUpdatesForSpawn()
        return await Doctor.run(claudePath: claudePath, runner: runner ?? ClaudeProcessRunner(claudePath: claudePath),
                                exec: exec ?? Doctor.exec(holdClaudeUpdates: held), now: now, holdClaudeUpdates: held)
    }
}
