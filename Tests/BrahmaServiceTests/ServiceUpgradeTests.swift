import Testing
import Foundation
import GRDB
import BrahmaModel
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan R Task 16 (spec §6.4.7): `RestartForUpgrade` drains and exits 75 (clean: launchd restarts it from the new build), and
/// the restarted engine meets the database the old one left: newer (refused), or older (snapshotted, then migrated).
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct ServiceUpgradeTests {
    @Test func drainThenExit75() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let app = h.client()
        #expect(try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey) == Accepted(deferredUntilResume: false))
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode)
        #expect(try h.starts.allSatisfy(\.clean), "exit 75 is an orderly exit")
        #expect(!FileManager.default.fileExists(atPath: h.paths.serviceSocket.path))
        await app.close()
    }

    /// A turn that does not finish within the drain's bound is interrupted (recorded as such), and the service still exits 75.
    @Test func drainTimeoutInterrupts() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        var config = ServiceHarness.fast
        config.drainTimeout = .milliseconds(300)
        h.start(h.deps(runner: StubRunner(mode: .hangUntilCancelled)), config: config)
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        let app = h.client()
        _ = try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey)
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode)
        #expect(try h.store.lastTurn(agentId: ceo.id)?.outcome == .interrupted)
        #expect(try h.store.pendingInbox(agentId: ceo.id).count == 1, "the message is kept for the restarted engine")
        #expect(try h.starts.allSatisfy(\.clean))
        await app.close()
    }

    @Test func olderEngineRefusesNewerSchema() async throws {
        let h = try ServiceHarness()
        try await h.store.writer.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('vZZ-from-a-newer-build')") }
        let opened = Counter()
        var deps = h.deps()
        let make = deps.makeOrchestrator
        deps.makeOrchestrator = { store, tools, hold in
            opened.next()
            return make(store, tools, hold)
        }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        #expect(await h.service.state == .failed("database is newer than this engine (build \(h.build.build))"))
        #expect(opened.value == 0)
        #expect(EngineLock.recordedHolder(paths: h.paths) == nil, "failed holds no lock")
        #expect(try await h.stop() == 0)
    }

    /// Replaces the harness's database with one migrated only up to `last` (the schema an older build left).
    static func olderDatabase(_ h: ServiceHarness, upTo last: String, seed: (Database) throws -> Void = { _ in }) throws {
        try h.store.close()
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: h.paths.database.path + suffix)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        let queue = try DatabaseQueue(path: h.paths.database.path)
        try Migrations.migrator().migrate(queue, upTo: last)
        try queue.write(seed)
        try queue.close()
    }

    static func preMigrationSnapshots(_ h: ServiceHarness) throws -> [BackupInfo] {
        BackupService(paths: h.paths).list().filter { $0.reason == .preMigration }
    }

    /// A database one migration behind: the service snapshots it (verified, in `<home>/backups`) before migrating, under the
    /// lock, and reaches `running`.
    @Test func preMigrationSnapshotTaken() async throws {
        let h = try ServiceHarness()
        let all = Migrations.migrator().migrations
        try Self.olderDatabase(h, upTo: all[all.count - 2])
        #expect(try Self.preMigrationSnapshots(h).isEmpty)
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(try Self.preMigrationSnapshots(h).count == 1)
        // Fully migrated: a store that refuses pending migrations opens it.
        try Store(path: h.paths.database.path, migrations: .refuseIfPending).close()
        #expect(try await h.stop() == 0)
    }

    /// DB1-carry: a database as the last build before DB-1 left it (built here, migration by migration, up to the last one
    /// before `vDB1-hot-indexes`, with a company in it) opens under the service: snapshotted first, migrated, `running`.
    @Test func preDB1FixtureUpgrades() async throws {
        let h = try ServiceHarness()
        let all = Migrations.migrator().migrations
        let firstDB1 = try #require(all.firstIndex(of: "vDB1-hot-indexes"))
        try Self.olderDatabase(h, upTo: all[firstDB1 - 1]) { db in
            try db.execute(sql: """
                INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt)
                VALUES ('c-old', 'Old', 'old', 'g', ?, 'running', 'balanced', 1, ?)
                """,
                           arguments: [h.paths.workspaces.appending(path: "old").path, Date()])
        }
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(try Self.preMigrationSnapshots(h).count == 1)
        let store = try Store(path: h.paths.database.path, migrations: .refuseIfPending)
        #expect(try store.companies().map(\.name) == ["Old"], "the old rows survive the migration")
        try store.close()
        #expect(try await h.stop() == 0)
    }
}
