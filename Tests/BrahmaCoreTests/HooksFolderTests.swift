import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// Where git looks for hooks in a company workspace: `.git/hooks/brahma`, which no commit can name. An older engine had it at
/// `.brahma/hooks`, where a landed file ran as the owner. `core.hooksPath` is set here as the product sets it, and the git that must
/// run nothing is plain git with the repository's own config, as the owner's terminal has it.
@Suite(.scratch, .serialized) struct HooksFolderTests {
    static let names = ["post-checkout", "post-index-change", "reference-transaction", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"]
    static let older = ".brahma/hooks", folder = ".git/hooks/brahma"
    let t = EngineNameLandingTests()

    struct Fixture {
        let m: MergeFixture
        let layout: SandboxLayout
        let log: URL
        var root: URL { m.root }

        init() throws {
            m = try MergeFixture()
            layout = SandboxLayout(paths: m.world.paths, company: m.company, agentHandle: "engine")
            log = try tempDir().appending(path: "ran")
        }

        @discardableResult func install() throws -> Bool { try CompanyHooks.install(layout: layout, git: m.ws) }
        func at(_ path: String) -> URL { root.appending(path: path) }
        func text(_ path: String) -> String? { try? String(contentsOf: at(path), encoding: .utf8) }
        func exists(_ path: String) -> Bool { SandboxPath.kind(at(path).path) != .missing }
        /// What git itself goes by there.
        func hooksPath() throws -> String { try GitFixture.plainGit(["config", "--get", "core.hooksPath"], in: root) }
        /// git with every hook off: the fixture's own hand.
        @discardableResult func quiet(_ arguments: String..., env: [String: String] = [:]) throws -> String {
            try GitFixture.plainGit(["-c", "core.hooksPath=/dev/null"] + arguments, in: root, env: env)
        }
        func hook(_ name: String) -> String { "#!/bin/sh\necho \(name) >> '\(log.path)'\n" }
        func plant(_ path: String) throws {
            try m.write(path, hook(String(path.split(separator: "/").last!)), in: root)
            try FakeTools.fixtureMode(0o755, at: at(path))
        }

        /// Every hook git has, landed in the older folder by an older engine. Returns `main` then.
        func land() throws -> String {
            let old = try quiet("rev-parse", "refs/heads/main"), index = ["GIT_INDEX_FILE": try tempDir().appending(path: "index").path]
            try quiet("read-tree", old, env: index)
            for name in HooksFolderTests.names {
                let file = try tempDir().appending(path: "blob")
                try hook(name).write(to: file, atomically: true, encoding: .utf8)
                try quiet("update-index", "--add", "--cacheinfo", "100755,\(quiet("hash-object", "-w", file.path)),\(HooksFolderTests.older)/\(name)", env: index)
            }
            let bad = try quiet("commit-tree", quiet("write-tree", env: index), "-p", old, "-m", "landed")
            try quiet("update-ref", "refs/heads/main", bad)
            try quiet("read-tree", "-m", "-u", old, bad)
            for name in HooksFolderTests.names { #expect(text("\(HooksFolderTests.older)/\(name)") == hook(name), "the fixture holds: \(name)") }
            return bad
        }

        /// What the owner does in the main checkout; returns the planted hooks that ran.
        func ownersGit() throws -> Set<String> {
            let n = UUID().uuidString.prefix(6)
            for command in [["status"], ["branch", "b\(n)"], ["commit", "--quiet", "--allow-empty", "-m", "the owner's"], ["switch", "--quiet", "b\(n)"],
                            ["switch", "--quiet", "main"]] {
                _ = try GitFixture.plainGit(command, in: root, allowFailure: true)
            }
            defer { try? FileManager.default.removeItem(at: log) }
            return Set((try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [])
        }

        /// Whether the engine's own hook stops a commit of the owner's or an agent's that adds a key.
        func theHookStopsAKey() throws -> Bool {
            let before = try quiet("rev-parse", "HEAD")
            try m.write("leak.txt", "key = AKIAABCDEFGHIJKLMNOP\n", in: root)
            try quiet("add", "leak.txt")
            _ = try GitFixture.plainGit(["commit", "--quiet", "-m", "leak"], in: root, allowFailure: true)
            let stopped = try quiet("rev-parse", "HEAD") == before
            try quiet("rm", "--quiet", "-f", "leak.txt")
            return stopped
        }

        /// As an older engine's install left a workspace, with `planted` beside its script.
        func olderInstall(planted: [String] = []) throws {
            try m.write("\(HooksFolderTests.older)/pre-commit", CompanyHooks.preCommit, in: root)
            try FakeTools.fixtureMode(0o755, at: at("\(HooksFolderTests.older)/pre-commit"))
            for name in planted { try plant("\(HooksFolderTests.older)/\(name)") }
            try quiet("config", "core.hooksPath", at(HooksFolderTests.older).path)
        }

        /// Every engine git that reads the repository's config first.
        func engineGitWorks() throws {
            let head = try quiet("rev-parse", "refs/heads/main")
            #expect(try m.ws.head(of: GitWorkspace.mainRef) == head)
            #expect(try SafeGit(workspace: root).head("main") == head)
            #expect(try m.ws.isAncestor(head, of: head))
            let call = try GitCredentialCall(gitCommonDir: at(".git"), tempRoot: tempDir(), engineEnvironment: ProcessInfo.processInfo.environment,
                                             timeout: .seconds(60), prefix: "brahma-test")
            defer { call.close() }
            #expect(try call.git.run(["rev-parse", "refs/heads/main"]).text == head)
        }
    }

    /// Every hook git has, landed by an older engine in a workspace this engine has set up: none of them runs, and Brahma's own does.
    @Test func aLandedHookNeverRuns() throws {
        let f = try Fixture()
        try f.install()
        _ = try f.land()
        #expect(try f.ownersGit() == [])
        #expect(try f.theHookStopsAKey())
        #expect(try f.hooksPath() == f.at(Self.folder).path)
    }

    /// A workspace of an older engine, moved by this engine's own start: before it the planted hooks run and engine git works, after
    /// it none runs, engine git works and Brahma's hook stops a key. Its unchanged script leaves the older folder; the rest stays.
    @Test func theNextStartMovesAnOlderWorkspace() async throws {
        let f = try Fixture(), planted = ["post-commit", "reference-transaction", "post-checkout"]
        try f.olderInstall(planted: planted)
        try f.m.write("\(Self.older)/notes.txt", "the owner's", in: f.root)
        try f.engineGitWorks()
        #expect(try f.ownersGit() == Set(planted), "the fixture holds")
        try f.m.store.recordMainCommit(companyId: f.m.company.id, commit: t.main(f.m))
        try await f.m.world.orchestrator.startForTest()
        #expect(try f.hooksPath() == f.at(Self.folder).path)
        #expect(try f.ownersGit() == [])
        try f.engineGitWorks()
        #expect(try f.theHookStopsAKey())
        #expect(!f.exists("\(Self.older)/pre-commit") && f.text("\(Self.older)/notes.txt") == "the owner's")
        for name in planted { #expect(f.text("\(Self.older)/\(name)") == f.hook(name)) }
        #expect(try !f.install(), "nothing is left to do")
        #expect(try t.alerts(f.m).isEmpty)
    }

    /// The whole way of an older workspace whose `main` tracks planted hooks: the engine's start and the owner's take-out, in either order.
    /// No planted hook is left to run or to be found, Brahma's own runs from its new folder, and nobody is told of a file that is gone.
    @Test(arguments: [false, true]) func anOlderWorkspaceIsMovedAndMended(takeOutFirst: Bool) async throws {
        let f = try Fixture(), old = try f.land(), m = f.m
        try f.olderInstall()   // (Its script went over the planted one of that name.)
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        func start() async throws {
            try await m.world.orchestrator.startForTest()
            #expect(try f.hooksPath() == f.at(Self.folder).path)
            _ = try GitFixture.plainGit(["switch", "--quiet", "--detach"], in: f.root)
            _ = try GitFixture.plainGit(["switch", "--quiet", "main"], in: f.root)
            #expect(!FileManager.default.fileExists(atPath: f.log.path), "a planted hook ran")
        }
        if !takeOutFirst { try await start() }
        #expect(try MainGuardTests().check(m) == .ok)
        let alert = try #require(try t.alerts(m).first { $0.contains("main at \(old.prefix(7)) has .brahma") })
        #expect(try t.runCommand(of: alert, m) == .adopted(head: t.main(m)))
        #expect(try m.ws.engineNames(trackedBy: t.main(m)).isEmpty)
        if takeOutFirst {
            #expect(f.text("\(Self.older)/pre-commit") == CompanyHooks.preCommit, "git still uses it")
            try await start()
        }
        for name in Self.names { #expect(!f.exists("\(Self.older)/\(name)"), "\(name)") }
        #expect(try f.ownersGit() == [] && f.theHookStopsAKey())
        let open = try m.store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert && $0.status == .pendingOwner }.map(\.summary)
        #expect(open.isEmpty, "\(open)")
    }

    enum Older: CaseIterable, Sendable { case edited, link, linkedFolder, linkedDot, none }

    /// Only the script as Brahma wrote it leaves the older folder. Nothing is followed there, and the folder is not made.
    @Test(arguments: Older.allCases) func onlyTheUnchangedScriptLeavesTheOlderFolder(_ older: Older) throws {
        let f = try Fixture(), fm = FileManager.default, outside = try tempDir().appending(path: "outside")
        try f.m.write("hooks/pre-commit", CompanyHooks.preCommit, in: outside)
        let script = outside.appending(path: "hooks/pre-commit")
        if older != .none { try f.olderInstall() }
        switch older {
        case .edited: try (CompanyHooks.preCommit + "# mine\n").write(to: f.at("\(Self.older)/pre-commit"), atomically: true, encoding: .utf8)
        case .link:
            try fm.removeItem(at: f.at("\(Self.older)/pre-commit"))
            try fm.createSymbolicLink(at: f.at("\(Self.older)/pre-commit"), withDestinationURL: script)
        case .linkedFolder:
            try fm.removeItem(at: f.at(Self.older))
            try fm.createSymbolicLink(at: f.at(Self.older), withDestinationURL: outside.appending(path: "hooks"))
        case .linkedDot:
            try fm.removeItem(at: f.at(".brahma"))
            try fm.createSymbolicLink(at: f.at(".brahma"), withDestinationURL: outside)
        case .none: break
        }
        #expect(try f.install())
        #expect(try f.hooksPath() == f.at(Self.folder).path && f.theHookStopsAKey())
        #expect(try String(contentsOf: script, encoding: .utf8) == CompanyHooks.preCommit)
        switch older {
        case .edited: #expect(f.text("\(Self.older)/pre-commit") == CompanyHooks.preCommit + "# mine\n")
        case .link: #expect(SandboxPath.kind(f.at("\(Self.older)/pre-commit").path) == .link)
        case .linkedFolder: #expect(SandboxPath.kind(f.at(Self.older).path) == .link)
        case .linkedDot: #expect(SandboxPath.kind(f.at(".brahma").path) == .link)
        case .none: #expect(!f.exists(Self.older))
        }
        #expect(try !f.install())
    }

    /// The owner's own hooks in `.git/hooks` stay as they are and, as ever in a company workspace, do not run.
    @Test func theOwnersOwnHooksStayAndDoNotRun() throws {
        let f = try Fixture()
        #expect(!f.exists(".git/hooks"), "Brahma's own repositories have none")
        for name in ["pre-commit", "post-commit"] { try f.plant(".git/hooks/\(name)") }
        #expect(try f.ownersGit() == ["pre-commit", "post-commit"], "the fixture holds")
        try f.install()
        #expect(try f.ownersGit() == [] && f.theHookStopsAKey())
        for name in ["pre-commit", "post-commit"] { #expect(f.text(".git/hooks/\(name)") == f.hook(name)) }
        try f.engineGitWorks()
    }

    enum NoFolder: String, CaseIterable, Sendable {
        case linkedHooks, fileHooks, linkedFolder, fileFolder
        var path: String { self == .linkedHooks || self == .fileHooks ? ".git/hooks" : HooksFolderTests.folder }
    }

    /// Something of the owner's stands where the folder would be. It is not touched or followed, and git is not left at the older
    /// folder, where a planted hook would run on: it runs no hook at all until the folder can be made. Engine git goes on.
    @Test(arguments: NoFolder.allCases) func whereTheFolderCannotBeMadeNoHookRuns(_ stands: NoFolder) throws {
        let f = try Fixture(), fm = FileManager.default, place = f.at(stands.path)
        try f.olderInstall(planted: ["post-commit"])
        for path in ["githooks/post-commit", "githooks/brahma/post-commit"] { try f.plant(path) }
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch stands {
        case .linkedHooks: try fm.createSymbolicLink(atPath: place.path, withDestinationPath: "../githooks")
        case .linkedFolder: try fm.createSymbolicLink(atPath: place.path, withDestinationPath: "../../githooks/brahma")
        case .fileHooks, .fileFolder: try f.m.write(stands.path, "the owner's", in: f.root)
        }
        for _ in 0..<2 {
            #expect(throws: UnsafeEngineFile.self) { try f.install() }
            #expect(try f.hooksPath() == "/dev/null" && f.ownersGit() == [])
        }
        try f.engineGitWorks()
        if stands == .linkedHooks || stands == .linkedFolder {
            #expect(SandboxPath.kind(place.path) == .link)
        } else {
            #expect(f.text(stands.path) == "the owner's")
        }
        #expect(try fm.contentsOfDirectory(atPath: f.at("githooks").path).sorted() == ["brahma", "post-commit"])
        #expect(try fm.contentsOfDirectory(atPath: f.at("githooks/brahma").path) == ["post-commit"])
        try fm.removeItem(at: place)
        #expect(try f.install() && f.hooksPath() == f.at(Self.folder).path && f.ownersGit() == [] && f.theHookStopsAKey())
    }

    /// A `.git` that is a file or a link names another repository: neither that one's config nor its hooks are touched.
    @Test(arguments: [false, true]) func aGitThatIsNoFolderIsLeftAlone(link: Bool) throws {
        let f = try Fixture(), fm = FileManager.default, other = try tempDir().appending(path: "other.git")
        try fm.moveItem(at: f.at(".git"), to: other)
        if link {
            try fm.createSymbolicLink(at: f.at(".git"), withDestinationURL: other)
        } else {
            try "gitdir: \(other.path)\n".write(to: f.at(".git"), atomically: true, encoding: .utf8)
        }
        let config = try Data(contentsOf: other.appending(path: "config")), before = try fm.contentsOfDirectory(atPath: other.path).sorted()
        #expect(throws: UnsafeEngineFile.self) { try f.install() }
        #expect(try Data(contentsOf: other.appending(path: "config")) == config)
        #expect(try fm.contentsOfDirectory(atPath: other.path).sorted() == before)
        #expect(!f.exists(Self.older) && (link || f.text(".git") == "gitdir: \(other.path)\n"))
    }

    /// The config guard takes this workspace's folder, the older one until it is moved, and no hooks at all; nothing else.
    @Test func theGuardTakesThisWorkspacesFoldersOnly() throws {
        let f = try Fixture(), root = f.root.path
        for good in ["\(root)/\(Self.folder)", "\(root)/\(Self.older)", "/dev/null"] {
            try f.quiet("config", "core.hooksPath", good)
            try f.engineGitWorks()
        }
        let elsewhere = try tempDir().path
        for bad in ["\(root)/.git/hooks", "\(root)/.brahma", "\(root)/\(Self.folder)/sub", "\(root)/\(Self.older)/", Self.folder, Self.older, "\(elsewhere)/\(Self.folder)",
                    "\(elsewhere)/\(Self.older)", "\(root)/githooks", "/dev/null/x", "/dev"] {
            try f.quiet("config", "core.hooksPath", bad)
            #expect(throws: GitError.self, "\(bad)") { try f.m.ws.head(of: GitWorkspace.mainRef) }
            #expect(throws: SafeGitError.self, "\(bad)") { try SafeGit(workspace: f.root).head("main") }
        }
        #expect(GitWorkspace.engineHooksPath(root: f.at(".brahma/labs/eng-1")) == nil, "an agent's lab names none")
        #expect(!RepoConfigGuard.isAllowed("core.hookspath", value: "/dev/null"))
        for path in [Self.folder, Self.older] {
            #expect(RepoConfigGuard.isAllowed("core.hookspath", value: "/w/caf\u{E9}/\(path)", hooksPath: "/w/cafe\u{301}/\(Self.folder)"), "as git composes it")
        }
    }

    /// A workspace whose config cannot be changed keeps the older folder, and what is in it runs: the owner reads that, once.
    @Test func aMoveThatFailsIsTold() async throws {
        let f = try Fixture()
        try f.olderInstall(planted: ["post-commit"])
        try f.m.write(".git/config.lock", "", in: f.root)
        for _ in 0..<2 { try await f.m.world.orchestrator.startForTest() }
        #expect(try f.hooksPath() == f.at(Self.older).path, "the fixture holds")
        #expect(f.exists("\(Self.older)/pre-commit"), "the hook git still uses stays")
        let alerts = try t.alerts(f.m), told = alerts.filter { $0.contains("git may still run what is in \"\(f.at(Self.older).path)\" as you") }
        #expect(told.count == 1, "\(alerts)")
    }

    // MARK: The turns

    /// Every sandboxed turn the engine can compile, and a trial's: the settings it runs under deny writes to `.git/hooks`, the parent
    /// of the folder, by the sandbox and by the file tools, no writable place holds it or lies in it, and the hook can be read.
    @Test func everyTurnsSettingsDenyTheFolder() throws {
        let w = try GoldenWorld(), hooks = w.ws.appending(path: ".git/hooks").path
        try CompanyHooks.install(layout: w.layout, git: GitWorkspace(root: w.ws))
        #expect(PathBytes.hasPrefix(w.layout.hooksDir.path, hooks + "/"))
        let cells = ParityShapes.enumerate().filter { $0.profile == .sandboxed }
        #expect(cells.count >= 30 && Set(cells.map(\.kind)) == Set(TurnKind.allCases))
        for cell in cells {
            let settings = try #require(try capture(name: cell.name, world: w).settings as? [String: Any], "\(cell.name)")
            let files = try #require((settings["sandbox"] as? [String: Any])?["filesystem"] as? [String: [String]], "\(cell.name)")
            let denied = try #require((settings["permissions"] as? [String: Any])?["deny"] as? [String])
            try judge(cell.name, write: #require(files["allowWrite"]), denyWrite: #require(files["denyWrite"]), read: #require(files["allowRead"]), hooks, w.layout)
            for tool in ["Edit", "Write"] { #expect(denied.contains("\(tool)(/\(hooks))") && denied.contains("\(tool)(/\(hooks)/**)"), "\(cell.name) \(tool)") }
        }
        let trial = SandboxLayout(paths: w.paths, company: w.company, agentHandle: "try-1", trialRoot: ".brahma/ext-try/T-1")
        try trial.ensure()
        for kind in TurnKind.allCases {
            let s = try SandboxScope.forTurn(layout: trial, paths: w.paths, otherWorkspaces: [], backupTargets: [], kind: kind, item: nil, company: w.company,
                                             grants: GrantInputs(), darwinUserTemp: w.userTemp, userHome: w.userHome)
            judge("trial \(kind)", write: ([s.cwd] + s.writable).map(\.path), denyWrite: s.denyWrite.map(\.path), read: s.readable.map(\.path), hooks, trial)
        }
    }

    private func judge(_ turn: String, write: [String], denyWrite: [String], read: [String], _ hooks: String, _ layout: SandboxLayout) {
        #expect(denyWrite.contains(hooks), "\(turn)")
        for place in write { #expect(!SandboxPath.isInside(hooks, place) && !SandboxPath.isInside(place, hooks), "\(turn) writes \(place)") }
        #expect(read.contains { SandboxPath.isInside(layout.hooksDir.path, $0) }, "\(turn) cannot read its hook")
    }
}
