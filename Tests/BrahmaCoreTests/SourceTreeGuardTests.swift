import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S step 0: the workspaces folder and the data home are never a source tree (the default `~/Brahma` is the source checkout
/// `~/brahma` on a case-insensitive volume). Refused, named, and never created. Fix round 1: a home that is itself a checkout
/// (dotfiles) refuses nothing below it; an unlisted checkout below the workspaces folder is a warning, and `createCompany` never
/// adopts a folder already there; the engine's reset/clean runs only on a Brahma company root.
@Suite(.scratch) struct SourceTreeGuardTests {
    private func checkout(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.appending(path: ".git"), withIntermediateDirectories: true)
        return url
    }

    private func refusal(_ root: URL, home: String = "/nonexistent-home") -> String? {
        SourceTreeGuard.refusal(root: root, what: "the workspaces folder", variable: "BRAHMA_WORKSPACES", home: home)
    }

    @Test func checkoutAsWorkspacesRootRefused() throws {
        let repo = try checkout(try tempDir().appending(path: "brahma"))
        let why = try #require(refusal(repo))
        #expect(why.contains(repo.path))
        #expect(why.contains("BRAHMA_WORKSPACES"))
    }

    @Test func worktreeFileCountsAsCheckout() throws {
        let wt = try tempDir().appending(path: "wt")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try Data("gitdir: /somewhere/.git/worktrees/wt\n".utf8).write(to: wt.appending(path: ".git"))
        #expect(refusal(wt) != nil)
    }

    @Test func folderInsideCheckoutRefusedAndNotCreated() throws {
        let repo = try checkout(try tempDir().appending(path: "src"))
        let root = repo.appending(path: "nested/workspaces")
        let why = try #require(refusal(root))
        #expect(why.contains(repo.path))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func packageSwiftRefused() throws {
        let root = try tempDir()
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: root.appending(path: "Package.swift"))
        #expect(try #require(refusal(root)).contains("Package.swift"))
    }

    /// MUST 1: a home that is a checkout (a dotfiles repository) refuses nothing below it; `~/Brahma` that is a source checkout
    /// (or its case variant `~/brahma`) is still refused.
    @Test func homeThatIsACheckoutStillWorks() throws {
        let home = try checkout(try tempDir().appending(path: "home"))
        #expect(refusal(home.appending(path: "Brahma"), home: home.path) == nil)
        #expect(refusal(home.appending(path: "Library/Application Support/Brahma"), home: home.path) == nil)
        let paths = BrahmaPaths(home: home.appending(path: "Library/Application Support/Brahma"), workspaces: home.appending(path: "Brahma"))
        try SourceTreeGuard.validate(paths: paths, workspacePaths: [], home: home.path)
        // The source checkout at ~/brahma: ~/Brahma is it (case variant, on a case-insensitive volume) and is refused.
        _ = try checkout(home.appending(path: "brahma"))
        #expect(refusal(home.appending(path: "brahma"), home: home.path) != nil)
        if pathconf(home.path, _PC_CASE_SENSITIVE) == 0 {
            #expect(refusal(home.appending(path: "Brahma"), home: home.path) != nil)
        }
    }

    /// MUST 2: an unlisted checkout below the workspaces folder does not refuse it (a fresh database, a reset home, a restore);
    /// it is a warning, and a listed one is not.
    @Test func unlistedChildCheckoutIsAWarningNotARefusal() throws {
        let root = try tempDir()
        let company = try checkout(root.appending(path: "acme"))
        _ = try checkout(root.appending(path: RepoImport.stagingDirName))
        #expect(refusal(root) == nil)
        #expect(SourceTreeGuard.warnings(workspaces: root, managed: [company.path]).isEmpty)
        let other = try checkout(root.appending(path: "brahma"))
        let warnings = SourceTreeGuard.warnings(workspaces: root, managed: [company.path])
        #expect(warnings.count == 1 && warnings[0].contains(other.path))
        #expect(refusal(root) == nil)
    }

    /// MUST 2: `createCompany` never adopts a folder that is already there with something in it (an empty one is fine).
    @Test func createCompanyRefusesAnExistingFolder() throws {
        let dir = try tempDir()
        let ws = dir.appending(path: "ws")
        let store = try Store(path: try tempDir().appending(path: "db.sqlite").path, migrations: .apply)
        _ = try checkout(ws.appending(path: "acme"))
        try Data("keep\n".utf8).write(to: ws.appending(path: "acme/README"))
        #expect { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: ws) } throws: { error in
            error is WorkspaceFolderExists && "\(error)".contains(ws.appending(path: "acme").path)
        }
        #expect(try store.companies().isEmpty)
        #expect(FileManager.default.fileExists(atPath: ws.appending(path: "acme/README").path))
        try FileManager.default.createDirectory(at: ws.appending(path: "beta"), withIntermediateDirectories: true)
        _ = try store.createCompany(name: "Beta", goal: "g", workspacesRoot: ws)
        // A repository Brahma made (its exclude lists `.brahma/`) is taken back: the workspace of a company whose row is gone.
        let gamma = GitFixture(existing: ws.appending(path: "gamma"))
        try FileManager.default.createDirectory(at: gamma.root, withIntermediateDirectories: true)
        try gamma.ws.ensureRepo()
        _ = try store.createCompany(name: "Gamma", goal: "g", workspacesRoot: ws)
    }

    @Test func emptyOrMissingFolderAllowed() throws {
        let root = try tempDir()
        #expect(refusal(root) == nil)
        #expect(refusal(root.appending(path: "later")) == nil)
        try SourceTreeGuard.validate(paths: BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws")),
                                     workspacePaths: [])
    }

    /// The default paths (an empty environment) are judged like any others: `~/Brahma` and the data home under `~/Library`.
    @Test func defaultPathsFromAnEmptyEnvironment() throws {
        let d = BrahmaPaths.from(environment: [:])
        let home = FileManager.default.homeDirectoryForCurrentUser.path   // raw-temp-api: read-only, the default paths sit under it
        #expect(d.workspaces.path == home + "/Brahma" || d.workspaces.path == home + "Brahma")
        let expected = SourceTree.isCheckout(d.workspaces.path) || SourceTree.holdsPackage(d.workspaces.path)
            || SourceTree.ancestors(of: d.workspaces.path).contains(where: SourceTree.isCheckout)
        #expect((SourceTreeGuard.refusal(root: d.workspaces, what: "w", variable: "BRAHMA_WORKSPACES") != nil) == expected)
    }

    @Test func linkToCheckoutRefused() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "repo"))
        let link = dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        #expect(refusal(link) != nil)
    }

    @Test func dataHomeInCheckoutRefusedNamingBrahmaHome() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "repo"))
        let paths = BrahmaPaths(home: repo.appending(path: "home"), workspaces: dir.appending(path: "ws"))
        #expect { try SourceTreeGuard.validate(paths: paths, workspacePaths: []) } throws: { error in
            "\(error)".contains("BRAHMA_HOME") && "\(error)".contains(paths.home.path)
        }
    }

    @Test func createCompanyRefusesCheckoutRootAndCreatesNothing() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "brahma"))
        let store = try Store(path: try tempDir().appending(path: "db.sqlite").path, migrations: .apply)
        #expect(throws: SourceTreeError.self) { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: repo) }
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: "acme").path))
        #expect(try store.companies().isEmpty)
        let ws = dir.appending(path: "ws")
        _ = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: ws)
        _ = try store.createCompany(name: "Beta", goal: "g", workspacesRoot: ws)
    }

    /// End to end: the CLI refuses a workspaces folder that is a checkout, and a data home inside one, naming the path and the
    /// variable, and creates neither.
    @Test func cliRefusesASourceTree() throws {
        let dir = try tempDir()
        let repo = try checkout(dir.appending(path: "brahma"))
        func run(_ env: [String: String]) throws -> (Int32, String) {
            let p = Process()
            p.executableURL = brahmaExecutableURL()
            p.arguments = ["status"]
            var e = cliEnvironment(home: dir)
            e.merge(env) { _, new in new }
            p.environment = e
            let err = Pipe()
            p.standardError = err; p.standardOutput = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try p.run()
            let r = err.fileHandleForReading.readDataToEndOfFile()
            TestReap.wait(p, limit: TestReap.runLimit)
            return (p.terminationStatus, String(decoding: r, as: UTF8.self))
        }
        let (status, stderr) = try run(["BRAHMA_WORKSPACES": repo.path])
        #expect(status != 0 && stderr.contains(repo.path) && stderr.contains("BRAHMA_WORKSPACES"), "\(stderr)")
        let home = repo.appending(path: "home")
        let (status2, stderr2) = try run(["BRAHMA_HOME": home.path])
        #expect(status2 != 0 && stderr2.contains("BRAHMA_HOME"), "\(stderr2)")
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }

    // MARK: MUST 4: the company-root check before reset/clean

    /// A company's own repository passes; a source checkout (no `.brahma/` in its exclude), a worktree, `/`, the home, a
    /// root in a source tree, all refuse.
    @Test func companyRootCheck() throws {
        let fx = try GitFixture(files: ["a.txt": "a\n"])
        #expect(GitWorkspace.companyRootRefusal(fx.root.path) == nil)
        let dir = try tempDir()
        let source = dir.appending(path: "ws/brahma")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q"], in: source)
        #expect(try #require(GitWorkspace.companyRootRefusal(source.path)).contains("not a Brahma company repository"))
        #expect(GitWorkspace.companyRootRefusal("/") != nil)
        #expect(GitWorkspace.companyRootRefusal(dir.path, home: dir.path) != nil)
        let wt = dir.appending(path: "ws/wt")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try Data("gitdir: \(fx.root.path)/.git/worktrees/wt\n".utf8).write(to: wt.appending(path: ".git"))
        #expect(try #require(GitWorkspace.companyRootRefusal(wt.path)).contains(".git is not a real directory"))
        // A company repository whose workspaces folder lies in a source checkout.
        let inside = try checkout(dir.appending(path: "src")).appending(path: "ws/acme")
        try FileManager.default.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fx.root, to: inside)
        #expect(GitWorkspace.companyRootRefusal(inside.path, home: "/nonexistent-home") != nil)
    }

    // MARK: Re-review minors

    /// With the engine's workspaces folder known, a company root must be a folder of exactly it.
    @Test func companyRootMustBeAFolderOfTheWorkspaces() throws {
        let fx = try GitFixture(files: ["a.txt": "a\n"])
        let ws = fx.root.deletingLastPathComponent()
        #expect(GitWorkspace.companyRootRefusal(fx.root.path, workspaces: ws) == nil)
        #expect(GitWorkspace.companyRootRefusal(fx.root.path, workspaces: try tempDir()) != nil)
        #expect(GitWorkspace.companyRootRefusal(ws.path, workspaces: ws) != nil)
    }

    /// The tree checked out by force and cleaned is `<merge>-wt`: a checkout there refuses.
    @Test func mergeTreeCheckIsOnTheWorktreePath() throws {
        let dir = try tempDir()
        let fx = try GitFixture(files: ["a.txt": "a\n"])
        let ws = GitWorkspace(root: fx.root, mergeDirectory: dir.appending(path: "merge"))
        try ws.requireEngineMergeTree(command: "x")
        _ = try checkout(dir.appending(path: "merge-wt"))
        #expect(throws: GitError.self) { try ws.requireEngineMergeTree(command: "x") }
    }

    /// A refused root moves no ref: `main` stays where it was.
    @Test func refusedAdoptMovesNoRef() throws {
        let source = try tempDir().appending(path: "ws/brahma")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q", "-b", "main"], in: source)
        for n in ["one", "two"] {
            try Data("\(n)\n".utf8).write(to: source.appending(path: "a.txt"))
            try GitFixture.plainGit(["add", "a.txt"], in: source)
            try GitFixture.plainGit(["commit", "-q", "-m", n], in: source)
        }
        func rev(_ r: String) throws -> String {
            try GitFixture.plainGit(["rev-parse", r], in: source).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let (first, second) = (try rev("HEAD~1"), try rev("HEAD"))
        let ws = GitWorkspace(root: source)
        #expect(throws: GitError.self) { _ = try ws.swapMainLocked(to: first, expecting: second, recorded: second) }
        #expect(try rev("refs/heads/main") == second)
    }

    /// A link at `<ws>/<slug>` is never taken back, even to a Brahma repository.
    @Test func createCompanyRefusesALinkedFolder() throws {
        let dir = try tempDir()
        let ws = dir.appending(path: "ws")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let fx = try GitFixture(files: ["a.txt": "a\n"])
        try FileManager.default.createSymbolicLink(at: ws.appending(path: "acme"), withDestinationURL: fx.root)
        let store = try Store(path: try tempDir().appending(path: "db.sqlite").path, migrations: .apply)
        #expect(throws: WorkspaceFolderExists.self) { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: ws) }
    }

    /// Plan S combine (should-fix 9): `createCompany` judges the workspaces root first, on its owner-canonical spelling,
    /// before the root is made: a root reached through the owner's link into a source checkout is refused, and nothing is
    /// created inside the checkout (no row either).
    @Test func createCompanyJudgesTheCanonicalRootBeforeMakingIt() throws {
        let dir = try tempDir()
        let source = try checkout(dir.appending(path: "src"))
        let link = dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let root = link.appending(path: "companies/ws")
        #expect(BrahmaPaths.ownerCanonical(root).path.hasSuffix("/src/companies/ws"), "\(BrahmaPaths.ownerCanonical(root).path)")
        let store = try Store(path: try tempDir().appending(path: "db.sqlite").path, migrations: .apply)
        #expect(throws: SourceTreeError.self) { try store.createCompany(name: "Acme", goal: "g", workspacesRoot: root) }
        #expect(!FileManager.default.fileExists(atPath: source.appending(path: "companies").path), "nothing was made in the checkout")
        #expect(try store.companies().isEmpty)
        // Judged before the name: a bad name over a refused root is refused for the root.
        #expect(throws: SourceTreeError.self) { try store.createCompany(name: String(repeating: "x", count: 10_000), goal: "g", workspacesRoot: root) }
    }

    /// The attributes marker counts only when it is the engine's override, whole.
    @Test func attributesMarkerComparedWhole() throws {
        let repo = try checkout(try tempDir().appending(path: "r"))
        try FileManager.default.createDirectory(at: repo.appending(path: ".git/info"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appending(path: ".brahma"), withIntermediateDirectories: true)
        try Data("* -filter=evil\n".utf8).write(to: repo.appending(path: ".git/info/attributes"))
        #expect(!SourceTree.isBrahmaManaged(repo.path))
        try Data(SourceTree.engineAttributes.utf8).write(to: repo.appending(path: ".git/info/attributes"))
        #expect(SourceTree.isBrahmaManaged(repo.path))
    }

    /// The engine's reset of a root checkout refuses (and changes nothing) in a repository that is not Brahma's.
    @Test func resetHardRefusesASourceCheckout() throws {
        let dir = try tempDir()
        let source = dir.appending(path: "ws/brahma")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q", "-b", "main"], in: source)
        try Data("tracked\n".utf8).write(to: source.appending(path: "a.txt"))
        try GitFixture.plainGit(["add", "a.txt"], in: source)
        try GitFixture.plainGit(["commit", "-q", "-m", "one"], in: source)
        let head = try GitFixture.plainGit(["rev-parse", "HEAD"], in: source).trimmingCharacters(in: .whitespacesAndNewlines)
        try Data("untracked\n".utf8).write(to: source.appending(path: "keep.txt"))
        let ws = GitWorkspace(root: source)
        #expect(throws: GitError.self) { try ws.resetHard(in: source, to: head) }
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "keep.txt").path))
    }
}
