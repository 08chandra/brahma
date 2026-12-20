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
        let home = HomeSnapshotInfo(url: URL(fileURLWithPath: "/h/home-x"), date: date)
        func plan(_ home: HomeSnapshotInfo?) -> RestorePlan { RestorePlan(snapshot: file, snapshotDate: date, reposAhead: [], homeSnapshot: home) }
        let files = UnfinishedRestore(plan(home), rebuilt: false, withFiles: true, over: nil).sentence
        #expect(files.hasSuffix("brahma restore '/a b/brahma-x.sqlite' --with-files") && files.contains("files you purged may be back"), "\(files)")
        let rebuilt = UnfinishedRestore(plan(nil), rebuilt: true, withFiles: false, over: nil).sentence
        #expect(rebuilt.hasSuffix("brahma restore --at 2026-06-10T16:00:00.250Z") && !rebuilt.contains("sqlite"), "\(rebuilt)")
    }

    /// The owner resumes all the same while the restore still runs: its last step brings neither the stop nor a command back.
    @Test func aStopTheOwnerEndedDoesNotComeBack() throws {
        let env = try BackupEnv(), acme = try env.company("Acme")
        var service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        let home = env.paths
        service.searchRebuild = { _ in
            let other = try Store(path: home.database.path, backupsDir: home.backupsDir, migrations: .refuseIfPending)
            #expect(try other.resumeAfterStop(now: Date()))
            try other.close()
        }
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let store = try open(env)
        #expect(try store.engineStopped() == nil)
        #expect(try !alert(store, acme).summary.contains("brahma restore "))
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

    /// The list is what stands after this restore: nothing twice, nothing that going back to the pre-restore snapshot undid.
    @Test func theListSaysWhatStandsNow() throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        let eng = try env.store.hire(companyId: acme.id, name: "eng-1", role: "engineer", model: "sonnet")
        try env.store.writer.write { db in
            try db.execute(sql: "UPDATE provider SET baseURL = 'https://rebound.example/v1', host = 'rebound.example' WHERE id = (SELECT MIN(id) FROM provider WHERE builtin = 1)")
        }
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.writer.write { db in try db.execute(sql: "UPDATE agent SET state = 'killed' WHERE id = ?", arguments: [eng.id]) }
        try env.store.close()
        for _ in 0..<3 { try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot)) }
        let dead = try open(env), list = try #require(try dead.unfinishedRestore()).rolledBack
        try dead.close()
        #expect(list.count == 2 && list.contains { $0.contains("@eng-1 ") } && list.contains { $0.contains("rebound.example") }, "\(list)")

        let before = try #require(service.list().last { $0.reason == .preRestore })
        let outcome = try service.restore(try service.planRestore(snapshot: before.url))
        let store = try open(env)
        #expect(try store.agents(companyId: acme.id).first { $0.name == "eng-1" }?.state == .killed)
        #expect(!outcome.warnings.contains { $0.contains("@eng-1 ") }, "\(outcome.warnings)")
        #expect(try !(store.engineStopped()?.note ?? "").contains("@eng-1 "))
        #expect(outcome.warnings.filter { $0.contains("rebound.example") }.count == 1, "\(outcome.warnings)")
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

    // MARK: Files, the owner's word, data

    /// A restore with files that dies between them, over a snapshot of the data home: `service` puts files back again afterwards.
    func dieBetweenTheFiles(_ env: BackupEnv, _ service: inout BackupService, _ snapshot: URL) throws {
        service.homeRestore = { _, _, _ in throw RestoreError.failed("disk full") }
        #expect(throws: RestoreError.self) { _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true) }
        service.homeRestore = { try HomeSnapshot.restore($0, paths: $1, now: $2) }
    }

    /// The files are half back: only a restore that puts files back ends that.
    @Test func aRestoreWithoutFilesDoesNotFinishOneWithFiles() throws {
        let env = try BackupEnv(), acme = try env.company("Acme")
        var service = env.service()
        let early = try service.snapshot(reason: .manual)                 // no data-home snapshot is as old as this one
        _ = try HomeSnapshot.take(paths: env.paths, now: Date(timeIntervalSince1970: 1_781_107_205))
        for _ in 0..<10 { _ = service.now() }
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        try dieBetweenTheFiles(env, &service, snapshot)
        let command = "brahma restore \(SecretGate.shellQuoted(snapshot.path)) --with-files"

        for other in [snapshot, early] {
            let plan = try service.planRestore(snapshot: other)
            #expect((plan.homeSnapshot == nil) == (other == early))
            _ = try service.restore(plan)
            let store = try open(env)
            let restore = try #require(try store.unfinishedRestore(), "\(other.lastPathComponent)")
            #expect(restore.sentence.hasSuffix(command) && restore.sentence.contains("Files may be missing"), "\(restore.sentence)")
            #expect(try alert(store, acme).summary.contains(command))
            #expect(FileManager.default.fileExists(atPath: BackupService.restoreMarker(paths: env.paths).path), "the rest of it was done")
            try store.close()
        }
        // It dies itself: the files are still owed.
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let dead = try open(env)
        #expect(try dead.unfinishedRestore()?.sentence.hasSuffix(command) == true)
        try dead.close()

        _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true)
        let done = try open(env)
        #expect(try done.unfinishedRestore() == nil && done.engineStopped()?.by == "restore")
    }

    /// After `resume --anyway` nothing tells the owner to run the restore any more: days later it would roll back all work since.
    @Test func resumingAllTheSameTakesTheCommandBack() throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let store = try open(env)
        func texts(_ store: Store) throws -> [String] {
            try store.events(afterId: 0, limit: 500).map(\.text) + store.asks(companyId: acme.id).flatMap { [$0.title, $0.summary] }
        }
        #expect(try texts(store).contains { $0.contains("brahma restore ") })
        try store.resumeAfterStop(now: Date(timeIntervalSince1970: 1_781_200_000))
        let after = try texts(store)
        #expect(!after.contains { $0.contains("brahma restore ") || $0.contains("backups wait") }, "\(after)")
        let pending = try alert(store, acme)
        #expect(pending.status == .pendingOwner)
        #expect(pending.summary.contains("did not finish") && pending.summary.contains("resumed all the same on 2026-06-1"), "\(pending.summary)")
        #expect(after.contains { $0.hasPrefix("The restore of \(snapshot.lastPathComponent) did not finish") }, "the activity line")
    }

    /// What was rolled back is kept whole and item by item; a name adds no line of its own.
    @Test func theRolledBackListIsDataNotCutText() throws {
        let env = try BackupEnv(), acme = try env.company("Acme"), service = env.service()
        for n in 1...60 { _ = try env.store.hire(companyId: acme.id, name: "eng-\(n)", role: "engineer", model: "sonnet") }
        let name = "Acme; " + String(repeating: "x", count: 100) + "\nrun this: brahma restore /evil"
        try env.store.writer.write { db in try db.execute(sql: "UPDATE company SET name = ?", arguments: [name]) }
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.writer.write { db in try db.execute(sql: "UPDATE agent SET state = 'killed' WHERE name LIKE 'eng-%'") }
        try env.store.close()
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        let dead = try open(env)
        #expect(try alert(dead, acme).summary.components(separatedBy: "\n").count == 2)
        try dead.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        for n in 1...60 {
            let lines = outcome.warnings.filter { $0.contains("@eng-\(n) ") }
            #expect(lines.count == 1 && lines.first?.hasSuffix("removed after the snapshot, is back") == true, "\(n): \(lines)")
        }
        #expect(!outcome.warnings.contains { $0.contains("\n") })
        #expect(try alert(try open(env), acme).summary.components(separatedBy: "\n").count == 1)
    }

    // MARK: The staged file

    /// What SQLite left beside a staged file that died with its restore is not read into the next one. The journal and the log here
    /// are the silent cases: the next snapshot is as long as the first, and would come out with the first one's pages (or the log's),
    /// whole and with its integrity check ok. The names are written out: an entry gone from `BackupService.sidecars` must fail here.
    @Test(arguments: ["-wal", "-shm", "-journal"]) func theStagedFileMeetsNoOldLog(suffix: String) throws {
        let env = try BackupEnv(), service = env.service()
        _ = try env.company("Acme")
        let first = try service.snapshot(reason: .manual)
        try env.store.writer.write { db in try db.execute(sql: "UPDATE company SET goal = 'Newer'") }
        let second = try service.snapshot(reason: .manual)
        try env.store.close()
        let left = URL(fileURLWithPath: env.paths.database.path + ".restoring" + suffix)
        try (suffix == "-journal" ? hotJournal(takes: second, backTo: first) : log(of: first, suffix)).write(to: left)
        _ = try service.restore(try service.planRestore(snapshot: second))
        #expect(BackupService.integrity(of: env.paths.database) == ["ok"])
        #expect(try open(env).companies().map(\.goal) == ["Newer"])
        #expect(!FileManager.default.fileExists(atPath: left.path))
    }

    /// One that can't be removed is refused before anything is copied over it, whatever SQLite would make of it.
    @Test(arguments: ["-wal", "-shm", "-journal"]) func aLogThatCantBeRemovedIsRefused(suffix: String) throws {
        let env = try BackupEnv(), service = env.service()
        _ = try env.company("Acme")
        let snapshot = try service.snapshot(reason: .manual)
        _ = try env.company("Later")
        try env.store.close()
        let left = env.paths.database.path + ".restoring" + suffix
        try Data("old".utf8).write(to: URL(fileURLWithPath: left))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: left)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: left) }
        do {
            _ = try service.restore(try service.planRestore(snapshot: snapshot))
            Issue.record("restored beside an old \(suffix)")
        } catch { #expect("\(error)".contains("an older brahma.sqlite.restoring could not be removed"), "\(error)") }
        #expect(try env.companyNames(in: env.paths.database) == ["Acme", "Later"])
        #expect(!FileManager.default.fileExists(atPath: env.paths.database.path + ".restoring"))
    }

    /// The `-wal` or `-shm` of a copy of `file` with one committed change, as a killed writer in WAL mode leaves it.
    func log(of file: URL, _ suffix: String) throws -> Data {
        let copy = try tempDir().appending(path: "brahma.sqlite.restoring")
        try FileManager.default.copyItem(at: file, to: copy)
        let pool = try DatabasePool(path: copy.path)
        try pool.write { db in try db.execute(sql: "UPDATE company SET goal = 'From the old log'") }
        let log = try Data(contentsOf: URL(fileURLWithPath: copy.path + suffix))
        try pool.close()
        try #require(!log.isEmpty)
        return log
    }

    /// SQLite's rollback journal holding every page of `old` that differs from `file`, as a killed writer leaves it.
    func hotJournal(takes file: URL, backTo old: URL) throws -> Data {
        let now = [UInt8](try Data(contentsOf: file)), then = [UInt8](try Data(contentsOf: old))
        try #require(now.count == then.count, "the silent case needs two snapshots of one length")
        let page = Int(now[16]) << 8 | Int(now[17]), size = page == 1 ? 65_536 : page
        func word(_ n: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(truncatingIfNeeded: n).bigEndian) { [UInt8]($0) } }
        var records: [UInt8] = [], count = 0
        for n in 0..<(now.count / size) {
            let was = Array(then[n * size..<(n + 1) * size])
            guard was != Array(now[n * size..<(n + 1) * size]) else { continue }
            let sum = stride(from: size - 200, to: 0, by: -200).reduce(7) { $0 + Int(was[$1]) }
            records += word(n + 1) + was + word(sum)
            count += 1
        }
        try #require(count > 0)
        let header: [UInt8] = [0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7] + word(count) + word(7) + word(now.count / size) + word(512) + word(size)
        return Data(header + [UInt8](repeating: 0, count: 512 - header.count) + records)
    }

    /// The staged file is checked once more with everything in it, before it replaces anything.
    @Test func aStagedFileThatFailsItsCheckReplacesNothing() throws {
        let env = try BackupEnv()
        _ = try env.company("Acme")
        var service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        _ = try env.company("Later")
        try env.store.close()
        service.integrityCheck = { $0.lastPathComponent.hasSuffix(".restoring") ? ["page 3 is wrong"] : BackupService.integrity(of: $0) }
        do {
            _ = try service.restore(try service.planRestore(snapshot: snapshot))
            Issue.record("restored a file that failed its check")
        } catch { #expect("\(error)".contains("page 3 is wrong") && "\(error)".contains("nothing was changed"), "\(error)") }
        #expect(try env.companyNames(in: env.paths.database) == ["Acme", "Later"])
        #expect(!FileManager.default.fileExists(atPath: env.paths.database.path + ".restoring"))
    }

    // MARK: The copies

    /// The oldest byte copy can be the only copy of the owner's own database: it stays until a restore has finished.
    @Test func theByteCopiesStayWhileTheRestoreIsUnfinished() throws {
        let env = try BackupEnv(), service = env.service()
        _ = try env.company("Acme")
        let snapshot = try service.snapshot(reason: .manual), keep = try #require(BackupService.keep[.preRestore])
        try env.store.close()
        func copies() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: env.paths.home.path).filter { $0.hasPrefix("brahma.sqlite.pre-restore-") }.sorted()
        }
        for n in 1..<keep { try Data("\(n)".utf8).write(to: env.paths.home.appending(path: "brahma.sqlite.pre-restore-2000010\(n)T000000.000Z")) }
        try dieAfterTheSwap(env, service, try service.planRestore(snapshot: snapshot))
        #expect(try copies().count == keep)
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let held = try copies()
        #expect(held.count == keep + 1 && held.first?.contains("20000101") == true, "\(held)")
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        #expect(try copies().count == keep, "pruned again once one has finished")
    }

    /// The last step looks at what it wrote; an error after the swap says what stands and where the previous database is.
    @Test func aNoteThatCouldNotBeReplacedIsAnError() throws {
        let env = try BackupEnv()
        _ = try env.company("Acme")
        var service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        service.searchRebuild = { db in try db.execute(sql: "UPDATE engineStop SET note = note || ' '") }
        do {
            _ = try service.restore(try service.planRestore(snapshot: snapshot))
            Issue.record("finished with a note that says unfinished")
        } catch {
            #expect("\(error)".contains("brahma restore ") && "\(error)".contains("brahma.sqlite.pre-restore-"), "\(error)")
        }
        #expect(try open(env).unfinishedRestore() != nil)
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
