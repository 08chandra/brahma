import Testing
import Foundation
@testable import BrahmaCore
import BrahmaService

/// SVC-10: `brahma restore` killed around its swap, with an engine service running. The restore holds still there
/// (`BRAHMA_TEST_RESTORE_HOLD`) until this test kills it; the service, the restore and the data home are the test's own.
@Suite(.scratch, .processTier, .serialized, .timeLimit(.minutes(5)))
struct RestoreKillTests {
    struct Rig {
        let owner: OwnerTestHome, paths: BrahmaPaths, env: [String: String], snapshot: URL, serve: ServeProcess, role: URL

        /// Acme and a file before the snapshots, Later and a changed file after them; an hourly backup that is due.
        init() async throws {
            owner = try OwnerTestHome(short: true, stopped: true)
            paths = ownerPaths(owner.url)
            var env = cliEnvironment(home: owner.url)
            env["BRAHMA_CLAUDE"] = try FakeTools.script("claude", "exit 1").path
            self.env = env
            func create(_ name: String) throws {
                let made = try runBrahma(["company", "create", name, "--goal", "g", "--agents", "0"], env: env)
                try #require(made.status == 0, "\(made.stderr)")
            }
            try create("Acme")
            role = paths.home.appending(path: "roles/test-card.md")
            try FileManager.default.createDirectory(at: role.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("before\n".utf8).write(to: role)
            let store = try Store(path: paths.database.path, backupsDir: paths.backupsDir, migrations: .apply)
            try SystemTimers.ensure(store: store, now: Date().addingTimeInterval(-7200), digestTime: store.ownerPrefs().digestHourMinute)
            _ = try HomeSnapshot.take(paths: paths)
            snapshot = try BackupService(paths: paths, writer: store.writer).snapshot(reason: .manual)
            try store.close()
            try create("Later")
            try Data("after\n".utf8).write(to: role)
            serve = try ServeProcess(["engine", "serve", "--unmanaged", "--skip-doctor"], env: env, scratch: try tempDir())
            try #require(await runs(within: .seconds(60)), "the service never ran: \(serve.output())")
        }

        func runs(within limit: Duration) async -> Bool {
            await eventually(within: limit) { await serviceStatus(paths, within: .seconds(1))?.state == .running }
        }

        /// A restore, killed at `point`, seen by the service.
        func restoreKilled(at point: RestoreFaultPoint, _ options: [String] = []) async throws {
            let scratch = try tempDir(), mark = scratch.appending(path: "mark")
            var held = env
            held["BRAHMA_TEST_RESTORE_HOLD"] = "\(point.rawValue):\(mark.path)"
            let restore = try ServeProcess(["restore", snapshot.path] + options, env: held, scratch: scratch)
            defer { restore.kill() }
            let there = await eventually(within: .seconds(50)) { FileManager.default.fileExists(atPath: mark.path) || !restore.process.isRunning }
            try #require(there && restore.process.isRunning, "the restore never held: \(restore.output())")
            #expect(try String(contentsOf: mark, encoding: .utf8) == "\(restore.pid)")
            if case .suspended? = await serviceStatus(paths, within: .seconds(5))?.state {} else { Issue.record("the engine is not suspended") }
            restore.kill()
            #expect(await runs(within: .seconds(60)), "the engine came back by itself: \(serve.output())")
        }

        func stop() async throws {
            #expect(try runBrahma(["engine", "stop"], env: env).status == 0)
            #expect(await serve.exitCode(within: .seconds(30)) == 0, "\(serve.output())")
        }

        func companies() throws -> [String] {
            let store = try Store(path: paths.database.path, migrations: .refuseIfPending)
            defer { try? store.close() }
            return try store.companies().map(\.name).sorted()
        }
        var staging: URL { paths.home.appending(path: paths.database.lastPathComponent + ".restoring") }
        func snapshots(_ reason: BackupReason) -> Int { BackupService(paths: paths).list().filter { $0.reason == reason }.count }
    }

    @Test func killedBeforeTheSwapTheOldDatabaseRunsOn() async throws {
        let r = try await Rig()
        defer { r.serve.kill() }
        try await r.restoreKilled(at: .beforeSwap)
        #expect(try r.companies() == ["Acme", "Later"], "the old database")
        #expect(BackupService.integrity(of: r.paths.database) == ["ok"])
        let names = try FileManager.default.contentsOfDirectory(atPath: r.paths.home.path)
        #expect(names.contains { $0.hasPrefix("brahma.sqlite.pre-restore-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }, "\(names)")
        #expect(r.snapshots(.preRestore) == 1)
        let mode = try FileManager.default.attributesOfItem(atPath: r.staging.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(!BackupService(paths: r.paths).list().contains { $0.name.contains("restoring") })
        let resumed = try runBrahma(["status"], env: r.env)
        #expect(resumed.status == 0 && !resumed.stdout.contains("has not finished"), "nothing was replaced: \(resumed.stdout)")

        let again = try runBrahma(["restore", r.snapshot.path], env: r.env)
        #expect(again.status == 0, "\(again.stderr)")
        #expect(!FileManager.default.fileExists(atPath: r.staging.path))
        #expect(try r.companies() == ["Acme"])
        #expect(await r.runs(within: .seconds(60)))
        try await r.stop()
    }

    @Test func killedAfterTheSwapItIsSaidAndHeldUntilTheRestoreIsRepeated() async throws {
        let r = try await Rig()
        defer { r.serve.kill() }
        // The engine ran the due hourly backup when it started.
        #expect(await eventually(within: .seconds(30)) { r.snapshots(.hourly) == 1 })
        try await r.restoreKilled(at: .swapped, ["--with-files"])
        #expect(try r.companies() == ["Acme"], "the snapshot")
        #expect(try String(contentsOf: r.role, encoding: .utf8) == "after\n", "the files were not put back")
        #expect(!FileManager.default.fileExists(atPath: BackupService.restoreMarker(paths: r.paths).path))

        let command = "brahma restore \(r.snapshot.path) --with-files"
        let status = try runBrahma(["status"], env: r.env)
        #expect(status.stdout.hasPrefix("STOPPED") && status.stdout.contains("has not finished") && status.stdout.contains(command), "\(status.stdout)")
        let refused = try runBrahma(["resume"], env: r.env)
        #expect(refused.status != 0 && refused.stderr.contains(command) && refused.stderr.contains("--anyway"), "\(refused.stderr)")
        let backup = try runBrahma(["backup", "now"], env: r.env)
        #expect(backup.status == 0 && backup.stdout.contains(command), "\(backup.stdout)")
        // The snapshot's hourly backup is due again: not while half a restore stands.
        try await Task.sleep(for: .seconds(8))
        #expect(r.snapshots(.hourly) == 1)

        // Without files it is not done, and says so.
        let half = try runBrahma(["restore", r.snapshot.path], env: r.env)
        #expect(half.status == 0 && half.stdout.contains(command) && !half.stdout.contains("then 'brahma resume'"), "\(half)")
        #expect(try runBrahma(["status"], env: r.env).stdout.contains(command))
        #expect(await r.runs(within: .seconds(60)))

        let again = try runBrahma(["restore", r.snapshot.path, "--with-files"], env: r.env)
        #expect(again.status == 0, "\(again.stderr)")
        #expect(try String(contentsOf: r.role, encoding: .utf8) == "before\n")
        #expect(await r.runs(within: .seconds(60)))
        #expect(await eventually(within: .seconds(30)) { r.snapshots(.hourly) == 2 }, "the backup that waited")
        #expect(try !runBrahma(["status"], env: r.env).stdout.contains("has not finished"))
        #expect(try runBrahma(["resume"], env: r.env).status == 0)
        try await r.stop()
    }

    @Test func anOwnerMayResumeAllTheSame() async throws {
        let r = try await Rig()
        defer { r.serve.kill() }
        try await r.restoreKilled(at: .swapped)
        #expect(try runBrahma(["resume"], env: r.env).status != 0)
        let anyway = try runBrahma(["resume", "--anyway"], env: r.env)
        #expect(anyway.status == 0 && anyway.stdout.contains("Resumed"), "\(anyway.stderr)")
        #expect(try !runBrahma(["status"], env: r.env).stdout.contains("STOPPED"))
        try await r.stop()
    }
}
