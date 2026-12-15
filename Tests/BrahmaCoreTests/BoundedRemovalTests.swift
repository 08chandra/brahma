import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S step 0 (audit): every recursive removal names its root and stays strictly below it; anything else is refused and
/// nothing is removed.
@Suite(.scratch) struct BoundedRemovalTests {
    private func tree(_ dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir.appending(path: "a/b"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appending(path: "a/b/f.txt"))
        return dir
    }

    @Test func strictlyBelowIsRemoved() throws {
        let root = try tempDir()
        _ = try tree(root.appending(path: "victim"))
        try BoundedRemoval.remove(root.appending(path: "victim"), strictlyUnder: root)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "victim").path))
        #expect(FileManager.default.fileExists(atPath: root.path))
    }

    @Test func rootItselfIsRefused() throws {
        let root = try tree(try tempDir())
        for target in [root, URL(fileURLWithPath: root.path + "/"), root.appending(path: "a/..")] {
            #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(target, strictlyUnder: root) }
        }
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "a/b/f.txt").path))
    }

    @Test func outsideOrDotDotIsRefused() throws {
        let dir = try tempDir()
        let root = dir.appending(path: "root"), other = try tree(dir.appending(path: "other"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(other, strictlyUnder: root) }
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(root.appending(path: "../other"), strictlyUnder: root) }
        // A sibling whose name only starts like the root.
        _ = try tree(dir.appending(path: "rootx"))
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(dir.appending(path: "rootx/a"), strictlyUnder: root) }
        #expect(FileManager.default.fileExists(atPath: other.appending(path: "a/b/f.txt").path))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "rootx/a/b/f.txt").path))
    }

    @Test func slashRootIsRefused() throws {
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.check(URL(fileURLWithPath: "/tmp"), strictlyUnder: URL(fileURLWithPath: "/")) }
    }

    /// Plan S final minors (5): `/`, the owner's home folder and every folder that holds it are refused as roots, by
    /// BoundedRemoval itself (nothing is opened below them); a root strictly inside the home is judged as any other.
    @Test func homeAndItsAncestorsAreRefusedAsRoots() throws {
        let home = try #require(getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) })
        var roots = [home]
        var up = URL(fileURLWithPath: home).deletingLastPathComponent()
        while up.path != "/" { roots.append(up.path); up = up.deletingLastPathComponent() }
        if let env = ProcessInfo.processInfo.environment["HOME"] { roots.append(env) }
        for root in roots {
            let target = URL(fileURLWithPath: root).appending(path: "brahma-bounded-removal-probe-\(UUID().uuidString)")
            do {
                try BoundedRemoval.check(target, strictlyUnder: URL(fileURLWithPath: root))
                Issue.record("\(root) was accepted as a removal root")
            } catch let e as BoundedRemovalError {
                #expect(e.reason == BoundedRemoval.homeRefusal, "\(root): \(e.reason)")
            }
        }
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.check(URL(fileURLWithPath: "/x"), strictlyUnder: URL(fileURLWithPath: "/")) }
        // A root below the home (missing here: nothing to open) is not refused for the home.
        let below = URL(fileURLWithPath: home).appending(path: "brahma-bounded-removal-missing-\(UUID().uuidString)")
        try BoundedRemoval.check(below.appending(path: "x"), strictlyUnder: below)
    }

    /// Plan S final minors (4): a company create that fails after its folder was made, under a workspaces root behind the
    /// owner's link, leaves no folder behind: the rollback removes under the canonical root the folder was made from.
    @Test func failedCreateBehindALinkIsCleanedUp() throws {
        let dir = try tempDir()
        let real = dir.appending(path: "real"), link = dir.appending(path: "link"), home = dir.appending(path: "home")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = try Store(path: home.appending(path: "brahma.sqlite").path, migrations: .apply)
        // The engine's git temp folder (`<home>/tmp`) is a file: the create's first git fails after the folder was made.
        try Data("x".utf8).write(to: home.appending(path: "tmp"))
        #expect(throws: StoreError.self) { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: link) }
        #expect(!FileManager.default.fileExists(atPath: real.appending(path: "acme").path), "the made folder was left behind")
        #expect(try store.companies().isEmpty)
    }

    /// A root inside a checkout (a scratch build is a worktree of the source repository) refuses every removal under it.
    @Test func rootInsideCheckoutIsRefused() throws {
        let repo = try tempDir().appending(path: "brahma")
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let root = repo.appending(path: "ws")
        _ = try tree(root.appending(path: "acme"))
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(root.appending(path: "acme"), strictlyUnder: root) }
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "acme/a/b/f.txt").path))
    }

    /// Fix round 1: paths are split on bytes, not Characters. A "/" followed by a combining mark is one Character, which would
    /// hide a `..` part (`../\u{301}y`) or turn `link/\u{301}y` into one part; both still refuse what they must.
    @Test func combiningMarkAfterASlashHidesNothing() throws {
        let dir = try tempDir()
        let root = dir.appending(path: "root")
        _ = try tree(root.appending(path: "victim"))
        let outside = try tree(dir.appending(path: "outside"))
        let escape = URL(fileURLWithPath: root.path + "/../\u{301}y")
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.check(escape, strictlyUnder: root) }
        #expect(BoundedRemoval.parts(root.path + "/../\u{301}y") == nil)
        let viaLink = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: viaLink, withDestinationURL: outside)
        let throughLink = URL(fileURLWithPath: root.path + "/link/\u{301}y")
        #expect(try #require(BoundedRemoval.parts(throughLink.path)).count == (try #require(BoundedRemoval.parts(root.path))).count + 2)
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(throughLink, strictlyUnder: root) }
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "a/b/f.txt").path))
        #expect(BoundedRemoval.parts("/a/\u{0}b") == nil)
        #expect(BoundedRemoval.parts("/a/./b") == nil)
    }

    /// Fix round 1: a target spelled with other case than its root is not below it (compared exactly; fail closed).
    @Test func caseVariantTargetIsRefused() throws {
        let dir = try tempDir()
        let root = dir.appending(path: "root")
        _ = try tree(root.appending(path: "victim"))
        let variant = URL(fileURLWithPath: dir.path + "/ROOT/victim")
        #expect(throws: BoundedRemovalError.self) { try BoundedRemoval.remove(variant, strictlyUnder: root) }
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "victim/a/b/f.txt").path))
    }

    /// Below a company's own repository (its exclude lists `.brahma/`) a removal goes; below a checkout that is not Brahma's
    /// the engine's own descriptor removal refuses a whole directory too.
    @Test func managedRootAllowedUnmanagedRefusedInEngineFiles() throws {
        let fx = try GitFixture(files: ["a.txt": "a\n"])
        _ = try tree(fx.root.appending(path: ".brahma/scratch"))
        try BoundedRemoval.remove(fx.root.appending(path: ".brahma/scratch"), strictlyUnder: fx.root)
        #expect(!FileManager.default.fileExists(atPath: fx.root.appending(path: ".brahma/scratch").path))
        let source = try tempDir().appending(path: "brahma")
        try FileManager.default.createDirectory(at: source.appending(path: ".git"), withIntermediateDirectories: true)
        _ = try tree(source.appending(path: "Sources"))
        #expect(throws: UnsafeEngineFile.self) { try EngineFiles.removeNoFollow(source.appending(path: "Sources"), under: source) }
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "Sources/a/b/f.txt").path))
    }

    /// A link on the way is never followed: what it points at stays.
    @Test func linkOnTheWayIsNotFollowed() throws {
        let dir = try tempDir()
        let root = dir.appending(path: "root"), outside = try tree(dir.appending(path: "outside"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
        _ = try? BoundedRemoval.remove(root.appending(path: "link/a"), strictlyUnder: root)
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "a/b/f.txt").path))
    }

    /// `Staged.discard` removes only a folder inside the import staging area.
    @Test func stagedDiscardOutsideTheStagingAreaDoesNothing() throws {
        let dir = try tree(try tempDir().appending(path: "not-staging"))
        let staged = RepoImport.Staged(source: try RepoSource.parse("https://example.com/a/b.git"), directory: dir, head: "", branch: "main",
                                       upstreamHead: "", shallow: true, commits: 1)
        staged.discard()
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "a/b/f.txt").path))
        let area = try tempDir().appending(path: RepoImport.stagingDirName)
        let inArea = try tree(area.appending(path: UUID().uuidString))
        RepoImport.Staged(source: staged.source, directory: inArea, head: "", branch: "main", upstreamHead: "", shallow: true, commits: 1).discard()
        #expect(!FileManager.default.fileExists(atPath: inArea.path))
        #expect(FileManager.default.fileExists(atPath: area.path))
    }

    /// A backup folder spelled with other case than the workspaces folder is still inside Brahma's data.
    @Test func backupTargetContainmentIgnoresCase() {
        #expect(BackupTargets.contains(URL(fileURLWithPath: "/Users/x/Brahma"), URL(fileURLWithPath: "/Users/x/brahma/mirror")))
        #expect(BackupTargets.contains(URL(fileURLWithPath: "/Users/x/brahma/mirror"), URL(fileURLWithPath: "/Users/x/BRAHMA/mirror")))
        #expect(!BackupTargets.contains(URL(fileURLWithPath: "/Users/x/Brahma"), URL(fileURLWithPath: "/Users/x/brahma-scratch")))
    }
}
