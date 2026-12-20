import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// SVC-10: what a restore says and leaves behind when its process dies after the swap. The process itself is killed in
/// `RestoreKillTests` (BrahmaCLITests); here the database is copied at that moment and put back afterwards, which is the same
/// file (it holds no log then).
@Suite(.scratch) struct UnfinishedRestoreTests {
    final class Kept: @unchecked Sendable { var files: [URL: Data] = [:] }

    /// Runs `plan`'s restore and undoes what it did after `point`: the files of `keep` come back as they were there, the marker
    /// goes.
    func dieAfterTheSwap(_ env: BackupEnv, _ service: BackupService, _ plan: RestorePlan) throws {
        var service = service
        let database = env.paths.database, kept = Kept()
        service.restoreFault = { if $0 == .swapped { kept.files[database] = try? Data(contentsOf: database) } }
        _ = try service.restore(plan)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + suffix) }
        try #require(kept.files[database]).write(to: database)
        try? FileManager.default.removeItem(at: BackupService.restoreMarker(paths: env.paths))
    }

    func open(_ env: BackupEnv) throws -> Store {
        try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
    }

    func alert(_ store: Store, _ company: Company) throws -> Ask {
        try #require(try store.asks(companyId: company.id).first { $0.subjectId == Store.engineAlertKey(RestoreCarry.restoreAlertReason) })
    }

    @Test func untilItIsDoneTheStopAndTheAlertsSayThatItIsNot() throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let dead = try open(env)
        let restore = try #require(try dead.unfinishedRestore())
        #expect(restore.sentence.hasPrefix("The restore of \(snapshot.lastPathComponent) has not finished."), "\(restore.sentence)")
        #expect(restore.sentence.hasSuffix("brahma restore \(SecretGate.shellQuoted(snapshot.path))"), "\(restore.sentence)")
        #expect(try alert(dead, acme).summary.hasPrefix(restore.sentence))
        // The owner stops on top of it: the same stop stands, with what it says.
        try dead.emergencyStop(note: "again", by: "cli", now: Date())
        #expect(try dead.unfinishedRestore() == restore)
        #expect(try dead.events(afterId: 0, limit: 500).contains { $0.text.hasPrefix(restore.sentence) })
        try dead.close()

        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let done = try open(env)
        #expect(try done.unfinishedRestore() == nil && done.engineStopped()?.by == "restore")
        #expect(try done.engineStopped()?.note?.hasPrefix("restored from \(snapshot.lastPathComponent): ") == true)
        #expect(try alert(done, acme).summary.hasPrefix("Brahma was restored from \(snapshot.lastPathComponent) and is stopped."))
        #expect(try alert(done, acme).title.hasPrefix("Brahma was restored from"))
        let texts = try done.events(afterId: 0, limit: 500).map(\.text)
        #expect(!texts.contains { $0.contains("has not finished") }, "\(texts)")
        #expect(texts.contains { $0.hasPrefix("Brahma was restored from") })
    }

    @Test func theCommandNamesTheSnapshotAndTheOptions() throws {
        let file = URL(fileURLWithPath: "/a b/brahma-x.sqlite"), date = Date(timeIntervalSince1970: 1_781_107_200.25)
        let plan = RestorePlan(snapshot: file, snapshotDate: date, reposAhead: [])
        let files = UnfinishedRestore.sentence(plan, rebuilt: false, withFiles: true)
        #expect(files.hasSuffix("brahma restore '/a b/brahma-x.sqlite' --with-files") && files.contains("files you purged may be back"), "\(files)")
        let rebuilt = UnfinishedRestore.sentence(plan, rebuilt: true, withFiles: false)
        #expect(rebuilt.hasSuffix("brahma restore --at 2026-06-10T16:00:00.250Z") && !rebuilt.contains("sqlite"), "\(rebuilt)")
    }

    /// The last step replaces the restore's own words only.
    @Test(arguments: [true, false]) func anOwnersStopMadeMeanwhileStays(stopsAgain: Bool) throws {
        let env = try BackupEnv(), acme = try env.company("Acme")
        var service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        let database = env.paths.database
        service.searchRebuild = { db in
            try db.execute(sql: "DELETE FROM engineStop")
            if stopsAgain { try EngineStopRow(since: Date(), by: "cli", note: "mine").insert(db) }
            try db.execute(sql: "UPDATE ask SET status = 'answered'")
        }
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        #expect(FileManager.default.fileExists(atPath: database.path))
        let store = try open(env)
        let stop = try store.engineStopped()
        #expect(stop?.by == (stopsAgain ? "cli" : nil) && stop?.note == (stopsAgain ? "mine" : nil))
        #expect(try alert(store, acme).summary.contains("has not finished"), "an answered alert is history")
    }

    /// A put-back that fails leaves the restore unfinished.
    @Test func aRestoreThatFailsAfterTheSwapStaysUnfinished() throws {
        let env = try BackupEnv()
        _ = try env.company("Acme")
        var service = env.service()
        _ = try HomeSnapshot.take(paths: env.paths, now: Date(timeIntervalSince1970: 1_781_107_000))
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        service.homeRestore = { _, _, _ in throw RestoreError.failed("disk full") }
        #expect(throws: RestoreError.self) { _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true) }
        #expect(try open(env).unfinishedRestore()?.sentence.hasSuffix("--with-files") == true)
    }

    /// The repeated restore compares with a database the first one already rolled back; the owner is still told of all of it.
    @Test func theRepeatedRestoreStillTellsWhatWasRolledBack() throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        let eng = try env.store.hire(companyId: acme.id, name: "eng-1", role: "engineer", model: "sonnet")
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.writer.write { db in try db.execute(sql: "UPDATE agent SET state = 'killed' WHERE id = ?", arguments: [eng.id]) }
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let removed = "@eng-1 (Acme), removed after the snapshot, is back"
        #expect(outcome.warnings.filter { $0.contains(removed) }.count == 1, "\(outcome.warnings)")
        #expect(try open(env).engineStopped()?.note?.contains(removed) == true)
    }

    /// The restore dies after the files were put back, before the purged ones were removed again: the repeated one removes them.
    @Test func theRepeatedRestoreRemovesPurgedFilesThatCameBack() throws {
        let env = try BackupEnv(), acme = try env.company("Acme")
        var service = env.service()
        let now = Date(timeIntervalSince1970: 1_781_107_000), store = env.store
        let content = ContentVault(paths: env.paths), vault = Vault(paths: env.paths, companyId: acme.id, content: content)
        let written = try vault.write(Data("the pelican bytes\n".utf8), area: .resources, name: "F-1.md")
        let onDisk = vault.root.appending(path: written.path)
        let r = Resource(companyId: acme.id, number: 1, kind: .file, displayName: "notes.md", ext: "md", fileKind: ArtifactKind.from(ext: "md")?.rawValue,
                         bytes: 18, sha256: written.sha256, vaultPath: written.path, scopeKind: "company", scopeId: nil, readerSet: nil,
                         provenance: Provenance.owner.raw, tainted: false, taintReason: nil, secretScan: .none, addedVia: "library", createdAt: now, updatedAt: now)
        try store.writer.write { db in try r.insert(db) }
        _ = try HomeSnapshot.take(paths: env.paths, now: now.addingTimeInterval(60))
        let snapshot = try service.snapshot(reason: .manual)
        _ = try store.purgeResource(companyId: acme.id, number: 1, backups: [], contentVault: content, paths: env.paths, now: now.addingTimeInterval(400), owner: .test)
        try store.close()
        let database = env.paths.database, kept = Kept()
        service.homeRestore = { snapshot, paths, now in
            let result = try HomeSnapshot.restore(snapshot, paths: paths, now: now)
            for url in [database, onDisk] { kept.files[url] = try Data(contentsOf: url) }
            return result
        }
        _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true)
        #expect(!FileManager.default.fileExists(atPath: onDisk.path))
        for (url, data) in kept.files { try data.write(to: url) }      // as the dead restore left them
        #expect(kept.files.count == 2)
        let dead = try open(env)
        #expect(try dead.unfinishedRestore()?.sentence.contains("files you purged may be back") == true)
        try dead.close()

        service.homeRestore = { try HomeSnapshot.restore($0, paths: $1, now: $2) }
        _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true)
        #expect(!FileManager.default.fileExists(atPath: onDisk.path), "the purged bytes are gone again")
        #expect(try open(env).unfinishedRestore() == nil)
    }

    /// What an engine does with `main` on a database that has no restore event: nothing while it is stopped; after a resume all the
    /// same it puts `main` back to the snapshot's record and keeps the newer commits under a ref, as for any move outside Brahma.
    @Test func mainIsLeftAloneUntilTheResume() async throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        let recorded = try env.mainHead(acme)
        let snapshot = try service.snapshot(reason: .manual)
        let landed = try env.commit(acme, file: "later.txt", text: "x")
        try env.store.recordMainCommit(companyId: acme.id, commit: landed)
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let store = try open(env)
        #expect(try store.company(id: acme.id)?.mainCommit == recorded)
        let orchestrator = Orchestrator(store: store, runner: FakeTurnRunner(), paths: env.paths, mcpExecutable: "/usr/local/bin/brahma",
                                        clock: TestClock().function, vault: MemoryVault())
        await orchestrator.tick()
        try await orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(try env.mainHead(acme) == landed)
        try store.resumeAfterStop(now: Date())
        await orchestrator.tick()
        try await orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(try env.mainHead(acme) == recorded)
        let kept = try GitFixture(existing: URL(fileURLWithPath: acme.workspacePath, isDirectory: true))
            .git(["for-each-ref", "--format=%(objectname)", "refs/brahma/foreign"])
        #expect(kept == landed)
        await orchestrator.shutdown()
    }

    /// The snapshot to repeat the restore from stays: the restore's own pre-restore copy does not push it out, and nothing is
    /// pruned while the note stands.
    @Test func theSnapshotOfAnUnfinishedRestoreIsNotPruned() throws {
        let env = try BackupEnv(), service = env.service()
        _ = try env.company("Acme")
        let oldest = try service.snapshot(reason: .preRestore)
        for _ in 1..<(try #require(BackupService.keep[.preRestore])) { _ = try service.snapshot(reason: .preRestore) }
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: oldest))
        #expect(FileManager.default.fileExists(atPath: oldest.path), "a restore does not prune what it restores")
        let dead = try open(env)
        let again = env.service(store: dead)
        for _ in 0..<3 { _ = try again.snapshot(reason: .preRestore) }
        #expect(FileManager.default.fileExists(atPath: oldest.path))
        try dead.resumeAfterStop(now: Date())
        _ = try again.snapshot(reason: .preRestore)
        #expect(again.list().filter { $0.reason == .preRestore }.count == BackupService.keep[.preRestore])
    }
}

private extension BackupEnv {
    func service(store: Store) -> BackupService {
        var service = BackupService(paths: paths, writer: store.writer)
        let clock = StepClock(Date(timeIntervalSince1970: 1_781_207_200))
        service.now = { clock.next() }
        return service
    }
}
