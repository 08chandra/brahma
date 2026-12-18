import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaSafety

private func brahma(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// Ruling S15-R6: the owner's workspaces root may sit behind the owner's own link. It is canonicalised (realpath) where the
/// owner configures it (company creation, the engine's start), the slug appended after; the leaf is never resolved, nothing
/// canonicalises at turn time, and `EngineFiles.openRealPath` is unchanged, so a link put on the way later still refuses.
@Suite(.scratch) struct WorkspacePathTests {
    /// A real base (no system link on the way) with `real/` and the owner's link `linked -> real`.
    struct Fixture {
        let base: URL, real: URL, linked: URL
        init() throws {
            base = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
            real = base.appending(path: "real", directoryHint: .isDirectory)
            linked = base.appending(path: "linked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            #expect(symlink(real.path, linked.path) == 0)
        }
    }

    static func planTurnStarts(_ workspace: String) throws {
        let git = GitWorkspace(root: URL(fileURLWithPath: workspace, isDirectory: true))
        let wt = try git.addWorktree(key: "ACME-1")
        _ = try git.planBarrier(key: "ACME-1", in: wt)
    }

    static func refusesAsALink(_ body: () throws -> Void) -> Bool {
        do { try body(); return false } catch { return "\(error)".contains("the path goes through a link") }
    }

    @Test func aSymlinkedWorkspacesRootWorksForPlanTurns() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let c = try s.createCompany(name: "Acme", goal: "g", workspacesRoot: f.linked)
        #expect(c.workspacePath == f.real.appending(path: "acme").path, "the root is stored canonical")
        try Self.planTurnStarts(c.workspacePath)
    }

    /// Only the root is canonical: a leaf that is a link is not resolved (the folder named for the company is the one made).
    @Test func theLeafIsNeverResolved() throws {
        let f = try Fixture()
        let elsewhere = f.base.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        #expect(symlink(elsewhere.path, f.real.appending(path: "acme").path) == 0)
        let s = try Store.inMemory()
        let c = try? s.createCompany(name: "Acme", goal: "g", workspacesRoot: f.linked)
        #expect(c == nil || c?.workspacePath == f.real.appending(path: "acme").path)
    }

    @Test func aLinkAddedLaterStillRefuses() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let c = try s.createCompany(name: "Acme", goal: "g", workspacesRoot: f.real)
        // The owner moves the folder and leaves a link at its old name: the stored path now goes through a link.
        let moved = f.base.appending(path: "moved")
        try FileManager.default.moveItem(at: f.real, to: moved)
        #expect(symlink(moved.path, f.real.path) == 0)
        #expect(Self.refusesAsALink { try Self.planTurnStarts(c.workspacePath) })
        #expect(try s.company(id: c.id)?.workspacePath == c.workspacePath, "nothing re-resolved it")
    }

    @Test func aRootInsideAnotherWorkspaceIsRefused() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let a = try s.createCompany(name: "Acme", goal: "g", workspacesRoot: f.real)
        let into = f.base.appending(path: "into-acme")
        #expect(symlink(a.workspacePath, into.path) == 0)
        // Plan S combine: the source-tree guard (the root resolves into Acme's git checkout) may refuse before the overlap check.
        let error = #expect(throws: (any Error).self) { try s.createCompany(name: "Beta", goal: "g", workspacesRoot: into) }
        #expect(error is WorkError || error.map { "\($0)".contains("must not be a source tree") } == true, "\(String(describing: error))")
        #expect(try s.companies().map(\.slug) == ["acme"])
    }

    @Test func aRootInsideTheDataHomeIsRefused() throws {
        let f = try Fixture()
        let home = f.base.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let s = try Store(path: home.appending(path: "brahma.sqlite").path, migrations: .apply)
        let into = f.base.appending(path: "into-home")
        #expect(symlink(home.appending(path: "sub").path, into.path) == 0)
        try FileManager.default.createDirectory(at: home.appending(path: "sub"), withIntermediateDirectories: true)
        #expect(throws: WorkError.self) { try s.createCompany(name: "Beta", goal: "g", workspacesRoot: into) }
        #expect(throws: WorkError.self) { try s.createCompany(name: "Beta", goal: "g", workspacesRoot: home) }
        #expect(try s.companies().isEmpty)
    }

    @Test func theEnginesStartCanonicalisesTheRootOnly() throws {
        let f = try Fixture()
        let paths = BrahmaPaths(home: f.base.appending(path: "home"), workspaces: f.linked).ownerCanonical()
        #expect(paths.workspaces.path == f.real.path)
        // A root missing at boot is not made (the source-tree guard comes first); it is canonical through its nearest existing
        // ancestor, so `paths.workspaces` matches the rows a company creation stores once it has made it.
        let missing = BrahmaPaths(home: f.base, workspaces: f.linked.appending(path: "nope/deeper"))
        let made = missing.ownerCanonical()
        #expect(made.workspaces.path == f.real.appending(path: "nope/deeper").path)
        #expect(!FileManager.default.fileExists(atPath: f.real.appending(path: "nope").path))
        let s = try Store.inMemory()
        let c = try s.createCompany(name: "Acme", goal: "g", workspacesRoot: missing.workspaces)
        #expect(c.workspacePath == made.workspaces.appending(path: "acme", directoryHint: .isDirectory).path)
    }

    /// A part that `lstat` cannot judge (EACCES under a directory the owner cannot search) is not taken for missing: the walk
    /// to the nearest existing ancestor stops and the configured paths are kept, never a canonical spelling guessed past it.
    @Test func anUnjudgeablePartIsNotMissing() throws {
        let f = try Fixture()
        let locked = f.real.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked.appending(path: "ws"), withIntermediateDirectories: true)
        #expect(chmod(locked.path, 0) == 0)
        defer { _ = chmod(locked.path, 0o700) }   // exec-bit fixture: the search bit taken away above, given back
        let configured = BrahmaPaths(home: f.base.appending(path: "home"), workspaces: f.linked.appending(path: "locked/ws/deeper"))
        #expect(configured.ownerCanonical().workspaces.path == configured.workspaces.path)
    }

    /// The owner CLI canonicalises only outside a turn, judged by every variable a turn carries
    /// (`OwnerShellGuard.turnVariables`), not `BRAHMA_AGENT_ID` alone.
    @Test func theOwnerCommandsGateIsEveryTurnVariable() throws {
        let f = try Fixture()
        let owner = ["BRAHMA_HOME": f.base.appending(path: "home").path, "BRAHMA_WORKSPACES": f.linked.path]
        #expect(BrahmaPaths.forOwnerCommand(environment: owner).workspaces.path == f.real.path)
        #expect(!OwnerShellGuard.isTurnEnvironment(owner))
        for name in OwnerShellGuard.turnVariables {
            var turn = owner; turn[name] = "x"
            #expect(OwnerShellGuard.isTurnEnvironment(turn), "\(name)")
            #expect(BrahmaPaths.forOwnerCommand(environment: turn).workspaces.path == f.linked.path, "\(name)")
        }
        // In a turn a missing root is not made either.
        var turn = ["BRAHMA_WORKSPACES": f.base.appending(path: "absent").path]
        turn[TurnContainment.markerVariable] = "1"
        _ = BrahmaPaths.forOwnerCommand(environment: turn)
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: "absent").path))
    }

    /// A workspace is now stored canonical (`/private/var/...` for a temp dir). Foundation's `standardizedFileURL` drops a
    /// leading `/private` only from a path that exists, so the engine's by-descriptor removals compare paths by text alone.
    @Test func removalsUnderACanonicalPrivateRootCompareByText() throws {
        let f = try Fixture()
        #expect(f.base.path.hasPrefix("/private/"))
        #expect(try EngineFiles.removeNoFollow(f.real.appending(path: "gone/x"), under: f.real) == .missing)
        try Data("x".utf8).write(to: f.real.appending(path: "here"))
        #expect(try EngineFiles.removeNoFollow(f.real.appending(path: "here"), under: f.real) == .removed)
        #expect(EngineFiles.readNoFollow(f.real.appending(path: "absent"), under: f.real) == nil)
        let s = try Store.inMemory()
        let c = try s.createCompany(name: "Acme", goal: "g", workspacesRoot: f.linked)
        let ws = URL(fileURLWithPath: c.workspacePath, isDirectory: true)
        #expect(try EngineFiles.removeNoFollow(ws.appending(path: ".git/shallow"), under: ws) == .missing)
    }

    /// A row stored through a link (made before the ruling): the doctor warns, naming the company; a clean row is quiet.
    static func linkedRow(_ s: Store, _ f: Fixture, name: String) throws -> Company {
        let c = try s.createCompany(name: name, goal: "g", workspacesRoot: f.real)
        let old = f.linked.appending(path: c.slug).path
        try s.writer.write { db in try db.execute(sql: "UPDATE company SET workspacePath = ? WHERE id = ?", arguments: [old, c.id]) }
        return try #require(try s.company(id: c.id))
    }

    @Test func doctorWarnsAboutARowThroughALink() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let linked = try Self.linkedRow(s, f, name: "Acme")
        let clean = try s.createCompany(name: "Beta", goal: "g", workspacesRoot: f.real)
        let items = BrahmaCore.Doctor.workspaceLinkItems(companies: [linked, clean])
        #expect(items.count == 1)
        #expect(items.first?.status == .warn)
        #expect(items.first?.name == "workspace-path")
        #expect(items.first?.detail.contains("acme: \(linked.workspacePath)") == true, "\(items)")
        #expect(items.first?.detail.contains("brahma workspaces repair-paths") == true, "\(items)")
    }

    @Test func repairPrintsAndUpdates() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let linked = try Self.linkedRow(s, f, name: "Acme")
        _ = try s.createCompany(name: "Beta", goal: "g", workspacesRoot: f.real)
        let planned = try s.workspacePathRepairs()
        #expect(planned == [Store.WorkspacePathRepair(companyId: linked.id, slug: "acme", old: linked.workspacePath,
                                                      new: f.real.appending(path: "acme").path)])
        #expect(try s.company(id: linked.id)?.workspacePath == linked.workspacePath, "listing changes nothing")
        #expect(Self.refusesAsALink { try Self.planTurnStarts(linked.workspacePath) })
        #expect(try s.repairWorkspacePaths(owner: .test) == planned)
        #expect(try s.company(id: linked.id)?.workspacePath == f.real.appending(path: "acme").path)
        #expect(try s.workspacePathRepairs().isEmpty)
        try Self.planTurnStarts(f.real.appending(path: "acme").path)
    }

    @Test func repairIsRefusedInAnAgentProcess() throws {
        let f = try Fixture()
        let s = try Store.inMemory()
        let linked = try Self.linkedRow(s, f, name: "Acme")
        #expect(throws: (any Error).self) { try OwnerPrincipal.simulatingAgentProcess { try s.repairWorkspacePaths(owner: .test) } }
        #expect(try s.company(id: linked.id)?.workspacePath == linked.workspacePath)
    }

    /// The owner's command: old -> new for each row; nothing changes without --yes.
    @Test func repairPathsCommandPrintsThenStores() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        let home = owner.url
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: home).status == 0)
        let paths = ownerPaths(home)
        let real = URL(fileURLWithPath: SandboxPath.resolve(paths.workspaces.path), isDirectory: true)
        let link = URL(fileURLWithPath: SandboxPath.resolve(home.path)).appending(path: "ws-link")
        #expect(symlink(real.path, link.path) == 0)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        #expect(c.workspacePath == real.appending(path: "acme").path)
        let old = link.appending(path: "acme").path
        try store.writer.write { db in try db.execute(sql: "UPDATE company SET workspacePath = ? WHERE id = ?", arguments: [old, c.id]) }
        let shown = try brahma(["workspaces", "repair-paths"], home: home)
        #expect(shown.status == 0, "\(shown.stderr)")
        #expect(shown.stdout.contains("acme: \(old) -> \(c.workspacePath)\n"), "\(shown.stdout)")
        #expect(shown.stdout.contains("Nothing changed"), "\(shown.stdout)")
        #expect(try store.company(id: c.id)?.workspacePath == old)
        let done = try brahma(["workspaces", "repair-paths", "--yes"], home: home)
        #expect(done.status == 0, "\(done.stderr)")
        #expect(done.stdout.contains("acme: \(old) -> \(c.workspacePath)\n"), "\(done.stdout)")
        #expect(try store.company(id: c.id)?.workspacePath == c.workspacePath)
    }
}
