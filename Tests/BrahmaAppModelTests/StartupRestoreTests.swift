import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Fix round 1, I-3: the app's start-up error restore goes through `StartupRestore`, which hands the restore a redactor built from
/// the app's secret vault; without a vault the restore note says the redacted spelling of purged names was not scrubbed.
@Suite(.scratch) struct StartupRestoreTests {
    struct Rig {
        let paths: BrahmaPaths
        let store: Store
        let company: Company
        let resource: Resource
        init() throws {
            let root = try tempDir()
            paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            store = try Store(path: paths.database.path, backupsDir: paths.backupsDir, migrations: .apply)
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
            let now = Date(timeIntervalSince1970: 1_781_107_000)
            resource = Resource(companyId: company.id, number: 1, kind: .file, displayName: "notes.md", ext: "md", fileKind: ArtifactKind.from(ext: "md")?.rawValue,
                                bytes: 3, sha256: nil, vaultPath: nil, scopeKind: "company", scopeId: nil, readerSet: nil, provenance: Provenance.owner.raw,
                                tainted: false, taintReason: nil, secretScan: .none, addedVia: "library", createdAt: now, updatedAt: now)
            try store.writer.write { db in try resource.insert(db) }
        }

        /// Snapshots, then purges the resource live and closes the store: the restore must redo the purge.
        func snapshotThenPurge() throws {
            _ = try BackupService(paths: paths, writer: store.writer).snapshot(reason: .manual)
            _ = try store.purgeResource(companyId: company.id, number: 1, backups: [], contentVault: ContentVault(paths: paths), paths: paths,
                                        now: Date(timeIntervalSince1970: 1_781_107_400), owner: try OwnerPrincipal.mint())
            try store.close()
        }

        func notes() throws -> String {
            let restored = try Store(path: paths.database.path, backupsDir: paths.backupsDir, migrations: .apply)
            defer { try? restored.close() }
            return try restored.writer.read { db in try String.fetchOne(db, sql: "SELECT notes FROM restoreEvent ORDER BY restoredAt DESC LIMIT 1") } ?? ""
        }
    }

    @Test func restoreWithTheAppVaultScrubsAndWithoutOneSaysSo() throws {
        let withVault = try Rig()
        try withVault.snapshotThenPurge()
        let outcome = try StartupRestore.restoreLatest(paths: withVault.paths, vault: MemoryVault())
        #expect(outcome.redactorBuilt && outcome.snapshotName.hasPrefix("brahma-"))
        #expect(!outcome.warnings.contains { $0.contains("redacted spelling") }, "\(outcome.warnings)")
        #expect(!(try withVault.notes()).contains("redacted spelling"))

        let noVault = try Rig()
        try noVault.snapshotThenPurge()
        let plain = try StartupRestore.restoreLatest(paths: noVault.paths, vault: nil)
        #expect(!plain.redactorBuilt)
        #expect(plain.warnings.contains { $0.contains("redacted spelling") }, "\(plain.warnings)")
        #expect((try noVault.notes()).contains("redacted spelling"))
    }

    @Test func noSnapshotIsAClearFailure() throws {
        let rig = try Rig()
        try rig.store.close()
        #expect(throws: StartupRestoreError.noSnapshot) { try StartupRestore.restoreLatest(paths: rig.paths, vault: MemoryVault()) }
    }

    /// SVC-10: the app has no option for files, so its restore puts them back when the one before it left them half back.
    @Test func theAppsRestorePutsOwedFilesBack() async throws {
        let rig = try Rig(), role = rig.paths.home.appending(path: "roles/card.md")
        try FileManager.default.createDirectory(at: role.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("before\n".utf8).write(to: role)
        _ = try HomeSnapshot.take(paths: rig.paths)
        var service = BackupService(paths: rig.paths, writer: rig.store.writer)
        let snapshot = try service.snapshot(reason: .manual)
        try rig.store.close()
        try Data("after\n".utf8).write(to: role)
        _ = try await AppModel.restoreSuspended(paths: rig.paths, snapshot: snapshot, vault: MemoryVault())
        #expect(try String(contentsOf: role, encoding: .utf8) == "after\n", "an ordinary one leaves the files alone")

        service.homeRestore = { _, _, _ in throw RestoreError.failed("disk full") }
        #expect(throws: RestoreError.self) { _ = try service.restore(try service.planRestore(snapshot: snapshot), withFiles: true) }
        let outcome = try await AppModel.restoreSuspended(paths: rig.paths, snapshot: snapshot, vault: MemoryVault())
        #expect(outcome.unfinished == nil && outcome.filesRestored > 0)
        #expect(try String(contentsOf: role, encoding: .utf8) == "before\n")
        let store = try Store(path: rig.paths.database.path, backupsDir: rig.paths.backupsDir, migrations: .apply)
        #expect(try store.engineStopped()?.by == "restore")
    }
}
