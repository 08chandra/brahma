import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S10b, step 1: the commit-staging parity matrix (spec §10.3 "Commit"), captured from the in-engine walker before
/// the helper takes the staging over. `captureParity` records each case's tree sha (or "nothing", or its refusal text) into
/// `Fixtures/commit-parity/trees.json` with `BRAHMA_RECORD_GOLDENS=1`; without it, it checks the current staging against
/// the recorded file.
@Suite(.scratch, .serialized) struct WorktreeCommitHelperTests {
    static let goldenPath = "Tests/BrahmaCoreTests/Fixtures/commit-parity/trees.json"
    static let key = "ENG-1"
    /// Fixed dates, so a nested repository's commit (and so its gitlink) is the same on every run.
    static let fixedDates = ["GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z"]

    struct Case: Sendable {
        let name: String
        let apply: @Sendable (GitFixture, URL) throws -> Void
    }

    static let cases: [Case] = [
        Case(name: "regular") { f, wt in try f.write("src/new.txt", "hello\n", in: wt) },
        Case(name: "modified") { f, wt in
            try f.write("src/a.txt", "one\n", in: wt)
            try f.git(["add", "src/a.txt"], in: wt)
            try f.git(["commit", "-q", "-m", "a"], in: wt, env: fixedDates)
            try f.write("src/a.txt", "one\ntwo\n", in: wt)
        },
        Case(name: "executable") { f, wt in
            let url = try f.write("run.sh", "#!/bin/sh\necho hi\n", in: wt)
            try FakeTools.fixtureMode(0o755, at: url)   // exec-bit fixture: the executable mode is what the commit records
        },
        Case(name: "symlinkInside") { f, wt in
            try f.write("target.txt", "t\n", in: wt)
            try FileManager.default.createSymbolicLink(atPath: wt.appending(path: "link").path, withDestinationPath: "target.txt")
        },
        Case(name: "symlinkOutside") { _, wt in
            try FileManager.default.createSymbolicLink(atPath: wt.appending(path: "leak").path, withDestinationPath: "/etc/hosts")
        },
        Case(name: "deleted") { f, wt in
            try f.write("gone.txt", "bye\n", in: wt)
            try f.git(["add", "gone.txt"], in: wt)
            try f.git(["commit", "-q", "-m", "gone"], in: wt, env: fixedDates)
            try FileManager.default.removeItem(at: wt.appending(path: "gone.txt"))
        },
        Case(name: "gitignored") { f, wt in
            try f.write(".gitignore", "*.log\nbuild/\n", in: wt)
            try f.write("debug.log", "x\n", in: wt)
            try f.write("build/out.o", "x\n", in: wt)
            try f.write("kept.txt", "k\n", in: wt)
        },
        Case(name: "brahmaOnly") { f, wt in try f.write(".brahma/notes.txt", "engine\n", in: wt) },
        Case(name: "nestedRepo") { f, wt in
            try f.git(["init", "-q", "nested"], in: wt)
            try f.write("nested/inner.txt", "inner\n", in: wt)
            try f.git(["add", "inner.txt"], in: wt.appending(path: "nested"))
            try f.git(["commit", "-q", "-m", "inner"], in: wt.appending(path: "nested"), env: fixedDates)
        },
        // APFS refuses a name that is not UTF-8 (EILSEQ), so the odd-name case is the next hardest: a tab, a newline, a
        // decomposed accent and a leading dash, each needing git's quoting or NUL separation.
        Case(name: "oddNames") { f, wt in
            for name in ["tab\there.txt", "new\nline.txt", "cafe\u{0301}.txt", "-dash.txt", "sp ace.txt"] { try f.write(name, "odd\n", in: wt) }
        },
        Case(name: "hardLinkedSkipped") { f, wt in
            let outside = try tempDir().appending(path: "secret.txt")
            try "secret\n".write(to: outside, atomically: true, encoding: .utf8)
            try FileManager.default.linkItem(at: outside, to: wt.appending(path: "linked.txt"))
            try f.write("plain.txt", "plain\n", in: wt)
        },
        Case(name: "nothingToCommit") { _, _ in },
    ]

    /// One case's outcome: `tree <sha>`, `nothing`, or `refused <text>`.
    static func outcome(_ c: Case) throws -> String {
        let f = try GitFixture()
        let wt = try f.ws.addWorktree(key: key)
        try c.apply(f, wt)
        do {
            guard let commit = try f.ws.commitAll(in: wt, message: "\(key): parity") else { return "nothing" }
            return "tree " + (try f.git(["rev-parse", "\(commit)^{tree}"]))
        } catch {
            var text = "\(error)"
            for path in [SandboxPath.resolve(f.root.path), f.root.path] { text = text.replacingOccurrences(of: path, with: "<ws>") }
            return "refused " + text
        }
    }

    static func goldens() throws -> [String: String] {
        let url = EngineGitGuardTests.packageRoot.appending(path: goldenPath)
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    @Test func captureParity() throws {
        var got: [String: String] = [:]
        for c in Self.cases { got[c.name] = try Self.outcome(c) }
        if ProcessInfo.processInfo.environment["BRAHMA_RECORD_GOLDENS"] == "1" {
            let url = EngineGitGuardTests.packageRoot.appending(path: Self.goldenPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(got).write(to: url)
            print("recorded \(got.count) commit-parity cases to \(url.path)")
            return
        }
        let expected = try Self.goldens()
        for c in Self.cases { #expect(got[c.name] == expected[c.name], "\(c.name): \(got[c.name] ?? "-") vs \(expected[c.name] ?? "-")") }
    }

    // MARK: S10b, step 2: the helper's staging

    /// Every fixture of the matrix gives the walker's tree sha (or its "nothing"), now staged by the helper.
    @Test func treeShasMatchParity() throws {
        let expected = try Self.goldens()
        for c in Self.cases { #expect(try Self.outcome(c) == expected[c.name], "\(c.name)") }
    }

    /// The agent's index is never read: a modified file the worktree's own index marks unchanged is still committed.
    @Test func agentIndexNeverRead() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        let wt = try f.ws.addWorktree(key: Self.key)
        try f.write("a.txt", "one\nchanged\n", in: wt)
        try f.git(["update-index", "--assume-unchanged", "a.txt"], in: wt)
        #expect(try f.git(["status", "--porcelain"], in: wt) == "", "the forged index hides the change from git status")
        let commit = try #require(try f.ws.commitAll(in: wt, message: "\(Self.key): work"))
        #expect(try f.git(["show", "\(commit):a.txt"]) == "one\nchanged")
    }

    /// A commit and pack built outside the helper (plain git, in a separate object directory, so the repository has none of
    /// its objects until an import), for a stager that lies.
    struct Forged { var commit: String; var tree: String; var pack: Data }

    static func forge(_ f: GitFixture, parent: String, add: [String: String], message: String) throws -> Forged {
        let scratch = try tempDir()
        let objects = scratch.appending(path: "objects")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        let env = ["GIT_INDEX_FILE": scratch.appending(path: "index").path, "GIT_OBJECT_DIRECTORY": objects.path,
                   "GIT_ALTERNATE_OBJECT_DIRECTORIES": f.root.appending(path: ".git/objects").path,
                   "GIT_AUTHOR_NAME": "Brahma", "GIT_AUTHOR_EMAIL": "engine@brahma.local",
                   "GIT_COMMITTER_NAME": "Brahma", "GIT_COMMITTER_EMAIL": "engine@brahma.local"]
        try f.git(["read-tree", parent], env: env)
        for (path, text) in add {
            let file = scratch.appending(path: "blob")
            try text.write(to: file, atomically: true, encoding: .utf8)
            let blob = try f.git(["hash-object", "-w", file.path], env: env)
            try f.git(["update-index", "--add", "--cacheinfo", "100644,\(blob),\(path)"], env: env)
        }
        let tree = try f.git(["write-tree"], env: env)
        let commit = try f.git(["commit-tree", tree, "-p", parent, "-m", message], env: env)
        let packFile = scratch.appending(path: "p.pack")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "git rev-list --objects \(commit) --not \(parent) | git pack-objects --stdout -q > '\(packFile.path)'"]
        p.currentDirectoryURL = f.root
        var e = ProcessInfo.processInfo.environment
        e["GIT_CONFIG_GLOBAL"] = "/dev/null"
        for (k, v) in env { e[k] = v }
        p.environment = e
        try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
        return Forged(commit: commit, tree: tree, pack: try Data(contentsOf: packFile))
    }

    static func lyingStager(_ forged: Forged) -> CommitStager {
        { _, _, _, _, _ in HelperStagedCommit(commit: forged.commit, tree: forged.tree, pack: forged.pack, problems: [], problemCount: 0) }
    }

    /// A helper whose commit is not on the tip (here: on the tip's parent) is refused after the import, and no ref moves.
    @Test func forgedPackRejected() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        var ws = f.ws
        let wt = try ws.addWorktree(key: Self.key)
        let old = try f.git(["rev-parse", "HEAD"])
        try f.write("b.txt", "two\n", in: wt)
        _ = try #require(try ws.commitAll(in: wt, message: "\(Self.key): first"))
        let tip = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        let message = "\(Self.key): work"
        ws.commitStager = Self.lyingStager(try Self.forge(f, parent: old, add: ["c.txt": "x"], message: message))
        try f.write("c.txt", "x", in: wt)
        let error = try #require(throws: GitError.self) { try ws.commitAll(in: wt, message: message) }
        #expect("\(error)".contains("only parent"), "\(error)")
        #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == tip)
        // Another identity, or another message, is refused too.
        ws.commitStager = Self.lyingStager(try Self.forge(f, parent: tip, add: ["c.txt": "x"], message: "something else"))
        #expect(throws: GitError.self) { try ws.commitAll(in: wt, message: message) }
        #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == tip)
    }

    /// A pack whose commit adds a path under an engine directory (by folded name) is refused; no ref moves. (Git itself refuses
    /// to index a `.git` path, so that check is the backstop.)
    @Test func packWithBrahmaPathRejected() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        var ws = f.ws
        let wt = try ws.addWorktree(key: Self.key)
        let tip = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        let message = "\(Self.key): work"
        for path in [".brahma/notes.txt", ".BRAHMA/x", ".brahma-tmp/y"] {
            ws.commitStager = Self.lyingStager(try Self.forge(f, parent: tip, add: [path: "planted"], message: message))
            try f.write("c.txt", path, in: wt)
            let error = try #require(throws: GitError.self) { try ws.commitAll(in: wt, message: message) }
            #expect("\(error)".contains("engine directory"), "\(path): \(error)")
            #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == tip)
        }
    }

    /// A pack over the cap is refused before anything is imported: none of its objects reach the repository.
    @Test func oversizedPackRefusedBeforeImport() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        var ws = f.ws
        let wt = try ws.addWorktree(key: Self.key)
        let tip = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        let message = "\(Self.key): work"
        let forged = try Self.forge(f, parent: tip, add: ["big.txt": String(repeating: "z", count: 50_000)], message: message)
        ws.commitStager = Self.lyingStager(forged)
        ws.commitCaps.op.maxPackBytes = 64
        try f.write("big.txt", "z", in: wt)
        #expect(throws: GitError.self) { try ws.commitAll(in: wt, message: message) }
        #expect((try? GitFixture.plainGit(["cat-file", "-e", forged.commit], in: f.root)) == nil, "the commit was imported")
        #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == tip)
    }

    /// Unchanged 3a behaviour: the branch moved between the engine's check and the swap fails the swap.
    @Test func branchMovedMeanwhileFailsSwap() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        var ws = f.ws
        let wt = try ws.addWorktree(key: Self.key)
        let main = try f.git(["rev-parse", "refs/heads/main"])
        try f.write("b.txt", "two\n", in: wt)
        _ = try #require(try ws.commitAll(in: wt, message: "\(Self.key): first"))
        let moved = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        ws.testHook = { stage in if stage == "checked" { _ = try? f.git(["update-ref", "refs/heads/item/\(Self.key)", main]) } }
        try f.write("c.txt", "three\n", in: wt)
        #expect(throws: GitError.self) { try ws.commitAll(in: wt, message: "\(Self.key): second") }
        #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == main, "the ref is where the mover put it, not \(moved)")
    }

    /// B11: a helper that is unavailable or refuses makes the commit fail with the B11 text, never "nothing to commit"; no
    /// ref moves. Through the MCP submit, the refusal is the tool's error.
    @Test func failingTransportNeverCommits() throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        var ws = f.ws
        let wt = try ws.addWorktree(key: Self.key)
        let tip = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        try f.write("b.txt", "two\n", in: wt)
        for failure in [HelperError.unavailable("no helper"), .refused(HelperRefusal(code: HelperRefusal.policy, detail: "denied")), .timedOut] {
            ws.commitStager = { _, _, _, _, _ in throw HelperStagedCommit.gitError(failure) }
            let error = try #require(throws: GitError.self) { try ws.commitAll(in: wt, message: "\(Self.key): work") }
            #expect("\(error)".contains("could not stage the worktree ("), "\(error)")
            #expect(try f.git(["rev-parse", "refs/heads/item/\(Self.key)"]) == tip)
        }
    }

    /// The `symlinkOutside` fixture, reconciled (S10b): the commit is right to leave a link pointing outside the checkout out
    /// (3a S11.1 / NB3: it never enters the shared history) and reports it to the owner; the live diff is a view of the checkout,
    /// not a preview of the commit, so it still lists the link (as `A`), and the commit's alert says why it was not committed.
    @Test func symlinkOutsideLeftOutOfTheCommitAndListedInTheDiff() async throws {
        let f = try GitFixture(files: ["a.txt": "one\n"])
        let log = GitWorkspaceTests.TamperLog()
        var ws = f.ws
        ws.onUnsafeEngineFile = { log.add("\($0)") }
        let wt = try ws.addWorktree(key: Self.key)
        let base = try f.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        try FileManager.default.createSymbolicLink(atPath: wt.appending(path: "leak").path, withDestinationPath: "/etc/hosts")
        #expect(try ws.commitAll(in: wt, message: "\(Self.key): parity") == nil)
        #expect(log.all.contains { $0.contains("/leak") && $0.contains("points outside the checkout") && $0.contains("left out of the commit") }, "\(log.all)")
        let root = URL(fileURLWithPath: SandboxPath.resolve(f.root.path), isDirectory: true)
        let common = try GitWorkspace(root: root).helperCommonDir()
        let place = try Place.verify(URL(fileURLWithPath: SandboxPath.resolve(wt.path), isDirectory: true), kind: .directory, under: root)
        let args = WorktreeDiffArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, base: base, caps: WorktreeDiffCaps())
        let reply: HelperReply<WorktreeDiffResult> = try await WorktreeTestHelper.client(WorktreeTestHelper.transport(workspaces: { [:] }))
            .run(.worktreeDiff, args: args, principals: PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed),
                 places: HelperTargets(targets: [place], engine: [common]), network: .none)
        let diff = try Store.worktreeDiff(reply, key: Self.key)
        #expect(diff.files.contains { $0.path == "leak" && $0.status == "A" }, "\(diff.files)")
    }

    /// 3a's swap after the listing (now inside the helper): a listed file swapped for a hard link to a secret, and an ignored
    /// hard link un-ignored, are never committed; the secret's bytes never reach the repository.
    @Test func swapAfterListingNeverCommitsTheSecret() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let log = GitWorkspaceTests.TamperLog()
        var ws = f.ws
        ws.onUnsafeEngineFile = { log.add("\($0)") }
        let secret = try tempDir().appending(path: "secret")
        try "SECRET-BYTES\n".write(to: secret, atomically: true, encoding: .utf8)
        let wt = try ws.addWorktree(key: Self.key)
        try f.write("f.txt", "innocent", in: wt)
        try f.write("ok.txt", "fine", in: wt)
        try f.write(".gitignore", "leak.txt\n", in: wt)
        try FileManager.default.linkItem(at: secret, to: wt.appending(path: "leak.txt"))
        WorktreeCommitOp.afterListing = { _ in
            try? FileManager.default.removeItem(at: wt.appending(path: "f.txt"))
            try? FileManager.default.linkItem(at: secret, to: wt.appending(path: "f.txt"))
            try? "".write(to: wt.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        }
        defer { WorktreeCommitOp.afterListing = nil }
        let commit = try #require(try ws.commitAll(in: wt, message: "\(Self.key): work"))
        let names = try f.git(["ls-tree", "-r", "--name-only", commit]).split(separator: "\n").map(String.init)
        #expect(names.contains("ok.txt") && !names.contains("f.txt") && !names.contains("leak.txt"), "\(names)")
        #expect(!(try f.git(["cat-file", "--batch-all-objects", "--batch"])).contains("SECRET-BYTES"))
        #expect(log.all.contains { $0.contains("f.txt") && $0.contains("hard link") }, "\(log.all)")
    }

    /// 3a fix round 7, in the helper: more refusals than the cap refuse the commit before any blob is written, and the
    /// refusals are still reported.
    @Test func tooManyRefusalsWriteNoBlobAndAreStillReported() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let log = GitWorkspaceTests.TamperLog()
        var ws = f.ws
        ws.onUnsafeEngineFile = { log.add("\($0)") }
        let wt = try ws.addWorktree(key: Self.key)
        let ok = try f.write("ok.txt", "S10B-ACCEPTED-BUT-NEVER-STORED", in: wt)
        try f.write("h1", "linked", in: wt)
        try FileManager.default.linkItem(at: wt.appending(path: "h1"), to: wt.appending(path: "h2"))
        ws.commitCaps.op.maxRefusals = 1
        let error = try #require(throws: GitError.self) { try ws.commitAll(in: wt, message: "\(Self.key): too many") }
        #expect("\(error)".contains("cannot be committed safely") && "\(error)".contains("h1"), "\(error)")
        let id = try f.git(["hash-object", ok.path])
        #expect(try f.git(["cat-file", "-t", id], allowFailure: true) != "blob")
    }

    /// The helper writes nothing into the repository itself: its objects stay in the call until the engine imports the pack
    /// (a "nothing to commit" leaves no object behind).
    @Test func nothingToCommitWritesNothing() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let wt = try f.ws.addWorktree(key: Self.key)
        let before = try f.git(["count-objects", "-v"])
        try f.write("a.txt", "one", in: wt)
        #expect(try f.ws.commitAll(in: wt, message: "\(Self.key): same") == nil)
        #expect(try f.git(["count-objects", "-v"]) == before)
    }

    /// Live (the built helper under Seatbelt, gated like the other live helper tests): the op commits a worktree under its
    /// policy; a worktree root swapped for a link to an outside directory after the engine resolved it is refused, and
    /// nothing from outside is packed.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"), .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func swappedWorktreeRootCommitsNothingOutsideReach() async throws {
        let dataHome = try Scratch.homeDir().resolvedForSandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let fx = try GitFixture(files: ["a.txt": "one\n"])
        let wt = try fx.ws.addWorktree(key: Self.key)
        let tip = try fx.git(["rev-parse", "refs/heads/item/\(Self.key)"])
        try fx.write("b.txt", "two\n", in: wt)
        let root = URL(fileURLWithPath: SandboxPath.resolve(fx.root.path), isDirectory: true)
        let verdict = HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome])
        guard case .success(let tools) = ToolPaths.resolve(path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", forbiddenRoots: [],
                                                         xcrunFind: ToolPaths.systemXcrunFind) else { Issue.record("no engine git"); return }
        let client = HelperClient.live(binary: verdict, tools: tools, home: dataHome, baseline: {
            var b = SeatbeltRunnerTests.baseline(engineHomes: [dataHome])
            b.companyWorkspaces = [root]
            return b
        }, groups: nil, gate: { _ in .allow((), because: "test") })
        let common = try GitWorkspace(root: root).helperCommonDir()
        let place = try Place.verify(URL(fileURLWithPath: SandboxPath.resolve(wt.path), isDirectory: true), kind: .directory, under: root)
        let args = WorktreeCommitArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, tip: tip,
                                      message: "\(Self.key): live", roots: [place.resolvedPath])
        let reply: HelperReply<WorktreeCommitResult> = try await client.run(.worktreeCommit, args: args, principals: HelperLiveTests.engineSet,
                                                                             places: HelperTargets(targets: [place], engine: [common]), network: .none)
        let made = try HelperStagedCommit(reply, caps: WorktreeCommitCaps())
        #expect(!made.nothingToCommit && !made.pack.isEmpty)
        // The swap: the worktree becomes a link to an outside directory holding a secret.
        let outside = try tempDir()
        try "SECRET-OUTSIDE\n".write(to: outside.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: wt, to: wt.deletingLastPathComponent().appending(path: "moved"))
        try FileManager.default.createSymbolicLink(at: wt, withDestinationURL: outside)
        do {
            let swapped: HelperReply<WorktreeCommitResult> = try await client.run(.worktreeCommit, args: args, principals: HelperLiveTests.engineSet,
                                                                                   places: HelperTargets(targets: [place], engine: [common]), network: .none)
            let staged = try HelperStagedCommit(swapped, caps: WorktreeCommitCaps())
            Issue.record("a swapped worktree root was committed: \(staged.commit)")
        } catch let error as HelperError {
            if case .refused = error {} else { Issue.record("expected a refusal, got \(error)") }
        }
    }
}

