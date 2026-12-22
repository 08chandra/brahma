import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `SafeGit`: every call hardened through `GitCommand`, revs verified by shape and reachability, sizes checked before reads,
/// worktree diffs built from bytes `SafeFS` checked.
@Suite(.scratch) struct SafeGitTests {
    /// Records every call; answers from `respond`, or with a plausible default per subcommand.
    final class RecordingRunner: GitProcessRunning, @unchecked Sendable {
        struct Call { let args: [String]; let env: [String: String]; let stdin: Data?; let timeout: Duration; let outputCap: Int }
        private let lock = NSLock()
        private var recorded: [Call] = []
        var calls: [Call] { lock.withLock { recorded } }
        var respond: (@Sendable ([String]) throws -> (status: Int32, stdout: Data, stderr: Data))?
        /// How long each call takes; past the timeout the runner reports a kill, as the live one does.
        var delay: TimeInterval = 0
        static let sha = String(repeating: "a", count: 40)

        func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int) throws -> (status: Int32, stdout: Data, stderr: Data) {
            lock.withLock { recorded.append(Call(args: args, env: env, stdin: stdin, timeout: timeout, outputCap: outputCap)) }
            let limit = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            if delay > 0 { Thread.sleep(forTimeInterval: min(delay, limit)) }
            if delay > limit { throw SafeGitError.timedOut }
            if let respond { return try respond(args) }
            let sub = args.first(where: { !$0.hasPrefix("-") && $0 != "git" && $0 != "." && !$0.hasPrefix("/") && !$0.contains("=") }) ?? ""
            let text: String
            switch sub {
            case "rev-parse": text = Self.sha + "\n"
            case "cat-file": text = args.contains("--batch-check") ? Self.sha + " missing\n" : args.contains("-s") ? "5\n" : "hello"
            case "log", "rev-list", "merge-base": text = Self.sha + "\n"
            case "hash-object":
                let paths = stdin.map { $0.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).count } ?? 1
                text = String(repeating: Self.sha + "\n", count: max(1, paths))
            case "check-ignore": return (1, Data(), Data())
            default: text = ""
            }
            return (0, Data(text.utf8), Data())
        }
    }

    /// A real workspace repository with one commit on `main` and the item worktree `ENG-1`.
    struct Repo {
        let f: GitFixture
        let wt: URL
        let fs: SafeFS
        var root: URL { f.root }
        init() throws {
            f = try GitFixture(files: ["README.md": "hello\n", "src/a.txt": "one\n"])
            wt = try f.ws.addWorktree(key: "ENG-1")
            fs = try SafeFS(workspace: f.root, ownHandle: "eng-1")
        }
        func head(_ ref: String) throws -> String { try f.git(["rev-parse", "--verify", ref + "^{commit}"]) }
    }

    @Test func everyCallIsHardened() throws {
        let r = try Repo()
        let runner = RecordingRunner()
        let git = SafeGit(workspace: r.root, runner: runner)
        let sha = RecordingRunner.sha
        let verified = try git.verifyRev(sha, reachableFrom: ["main"])
        #expect(verified == sha)
        _ = try git.head("main")
        _ = try git.mergeBase("main", "item/ENG-1")
        _ = try git.isAncestor(sha, of: sha)
        _ = try git.blobSize(rev: sha, path: "src/a.txt")
        _ = try git.catFile(rev: sha, path: "src/a.txt", binary: false)
        _ = try git.lsTree(rev: sha, cap: 10)
        _ = try git.diff(base: sha, head: sha, path: "src/a.txt")
        _ = try git.show(commit: sha)
        _ = try git.revList(sha, sha)
        _ = try git.logShas(range: "\(sha)..\(sha)", path: "src/a.txt")
        _ = try git.recentPaths(rev: sha, commits: 5)
        try git.updateShareRef("m1", to: sha)
        try git.deleteShareRef("m1")
        try git.expireAndPrune(purged: [sha])
        // Plan S Task S10: worktree diffs are the helper's (`WorktreeDiffHelperTests`); every call here is in the workspace.
        let calls = runner.calls
        #expect(calls.count >= 14)
        for call in calls {
            #expect(call.env["GIT_WORK_TREE"] != r.wt.path && call.env["GIT_WORK_TREE"] != "." && call.args[1] != r.wt.path, "\(call.args.prefix(3))")
        }
        let gitDir = r.root.appending(path: ".git").path
        for call in calls {
            let a = call.args, env = call.env
            #expect(env["GIT_DIR"] == gitDir, "\(a)")
            #expect(env["GIT_CONFIG_NOSYSTEM"] == "1" && env["GIT_CONFIG_GLOBAL"] == "/dev/null", "\(a)")
            #expect(env["GIT_LITERAL_PATHSPECS"] == "1" && env["GIT_TERMINAL_PROMPT"] == "0", "\(a)")
            #expect(env["GIT_COMMON_DIR"] == gitDir, "\(a)")
            for flag in ["core.attributesFile=/dev/null", "core.fsmonitor=false", "core.hooksPath=/dev/null", "diff.external=",
                         "core.untrackedCache=false"] {
                if let i = a.firstIndex(of: flag) { #expect(i > 0 && a[i - 1] == "-c", "\(a)") } else { Issue.record("\(flag) missing from \(a)") }
            }
            let sub = a.first(where: { !$0.hasPrefix("-") && $0 != "git" && !$0.hasPrefix("/") && !$0.contains("=") }) ?? ""
            if ["diff", "show", "log"].contains(sub) {
                #expect(a.contains("--no-textconv") && a.contains("--no-ext-diff"), "\(a)")
            }
            // Every rev follows `--end-of-options`; every path follows `--`.
            if let revIndex = a.firstIndex(where: { $0.contains(sha) }) {
                let end = a.firstIndex(of: "--end-of-options")
                #expect(end != nil && end! < revIndex, "\(a)")
            }
            if let pathIndex = a.firstIndex(of: "src/a.txt") {
                let dashes = a.firstIndex(of: "--")
                #expect(dashes != nil && dashes! < pathIndex, "\(a)")
            }
            #expect(call.outputCap == SafeGit.outputCap && call.timeout <= SafeGit.timeout)
        }
        #expect(calls.contains { $0.args.contains("update-ref") && $0.args.contains("refs/brahma/shares/m1") })
        func has(_ parts: [String]) -> Bool { calls.contains { c in parts.allSatisfy(c.args.contains) } }
        #expect(calls.contains { $0.args.contains("repack") && $0.args.contains("-a") && $0.args.contains("-d") })
        // C2b R1-1: only the share refs' reflogs are expired, never `--all`.
        #expect(has(["for-each-ref", "refs/brahma/shares/"]))
        #expect(!calls.contains { $0.args.contains("reflog") && $0.args.contains("--all") })
        #expect(calls.contains { $0.args.contains("--batch-check") && $0.stdin == Data((sha + "\n").utf8) }, "the purge did not verify its objects")
    }

    /// The live runner maps `GitCommand`'s timeout kill to `.timedOut`: the engine's git blocked opening a FIFO no one writes
    /// (Plan S S5: a `git` planted on the child's PATH is never the one started, so the hang is the real git's), a short
    /// injected timeout, and no bound on how late the kill comes (only that it does).
    @Test func liveRunnerMapsTimeoutKill() throws {
        let r = try Repo()
        let fifo = try tempDir().appending(path: "never-written")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        let env = ["PATH": "/usr/bin:/bin", "GIT_DIR": r.root.appending(path: ".git").path, "GIT_WORK_TREE": r.root.path]
        #expect(throws: SafeGitError.timedOut) {
            try LiveGitRunner().run(args: ["hash-object", fifo.path], env: env, stdin: nil, timeout: .milliseconds(200), outputCap: 1 << 20)
        }
        // An anchored command line without its descriptor is refused, never run in this process's directory.
        #expect(throws: SafeGitError.self) {
            try LiveGitRunner().run(args: ["-C", ".", "status"], env: ["GIT_DIR": env["GIT_DIR"]!, "GIT_WORK_TREE": "."], stdin: nil, timeout: .seconds(1), outputCap: 1 << 20)
        }
    }

    /// M3: a caller's `extraConfig` is added before `configFlags`, so a hardened flag always wins.
    @Test func extraConfigCannotOverrideHardening() throws {
        var g = GitCommand(gitDir: URL(fileURLWithPath: "/x/.git"), workTree: URL(fileURLWithPath: "/x"), commonDir: nil)
        g.extraConfig = ["-c", "core.hooksPath=/evil", "-c", "core.untrackedCache=false"]
        let a = g.arguments(["status"], attrSource: nil)
        let evil = a.firstIndex(of: "core.hooksPath=/evil"), hard = a.lastIndex(of: "core.hooksPath=/dev/null")
        #expect(evil != nil && hard != nil && evil! < hard!, "\(a)")
    }

    @Test func craftedAttributesFilterAndTextconvNotRun() throws {
        let r = try Repo()
        let marker = try tempDir().appending(path: "ran")
        try r.f.git(["config", "filter.evil.clean", "touch \(marker.path)"])
        try r.f.git(["config", "filter.evil.smudge", "touch \(marker.path)"])
        try r.f.git(["config", "diff.evil.textconv", "touch \(marker.path)"])
        try r.f.write(".gitattributes", "* filter=evil diff=evil\n", in: r.wt)
        try r.f.write("src/a.txt", "two\n", in: r.wt)
        let git = SafeGit(workspace: r.root)
        let main = try r.head("main")
        var threw = 0
        func attempt(_ body: () throws -> Void) { do { try body() } catch { threw += 1 } }
        attempt { _ = try git.diff(base: main, head: main, path: nil) }
        attempt { _ = try git.show(commit: main) }
        attempt { _ = try git.catFile(rev: main, path: "src/a.txt", binary: false) }
        attempt { _ = try git.hashObject(from: try r.fs.open("src/a.txt", inWorktree: "ENG-1", maxBytes: 1 << 20)) }
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a repository-named program ran")
        // The repository's config names programs: `GitCommand` refuses every call (3a), none runs with them. (Plan S Task S10:
        // the worktree diff's case is `WorktreeDiffHelperTests.repositoryProgramsNeverRun`.)
        #expect(threw == 4)
    }

    /// C7b: a company workspace whose config names the engine's own hooks directory (`CompanyHooks`, Task 5a), or the one an older
    /// engine had, is read as `GitWorkspace` reads it; any other `core.hooksPath` is still refused.
    @Test func engineHooksPathAdmitted() throws {
        let r = try Repo()
        let git = SafeGit(workspace: r.root)
        for own in [".git/hooks/brahma", ".brahma/hooks"] {
            try r.f.git(["config", "core.hooksPath", r.root.appending(path: own).path])
            #expect(try git.head("main") == (try r.head("main")))
        }
        try r.f.git(["config", "core.hooksPath", r.root.appending(path: "hooks").path])
        #expect(throws: SafeGitError.self) { try git.head("main") }
    }

    @Test(arguments: ["HEAD", "main", "--output=/tmp/x", "a1b2c3", "a1b2c3d^", "A1B2C3D", "a1b2c3d~1", "", "a1b2c3d e", "refs/heads/main"])
    func nonHexRevRefused(_ rev: String) throws {
        let ws = try tempDir()
        let runner = RecordingRunner()
        let git = SafeGit(workspace: ws, runner: runner)
        #expect(throws: SafeGitError.badRev) { try git.verifyRev(rev, reachableFrom: ["main"]) }
        #expect(throws: SafeGitError.badRev) { try git.catFile(rev: rev, path: "x", binary: false) }
        #expect(throws: SafeGitError.badRev) { try git.lsTree(rev: rev, cap: 10) }
        #expect(runner.calls.isEmpty, "git ran for a rev that is not a sha")
    }

    @Test func unreachableShaRefused() throws {
        let r = try Repo()
        let git = SafeGit(workspace: r.root)
        let main = try r.head("main")
        let tree = try r.f.git(["rev-parse", "\(main)^{tree}"])
        let dangling = try r.f.git(["commit-tree", tree, "-m", "dangling"])
        #expect(throws: SafeGitError.unreachable) { try git.verifyRev(dangling, reachableFrom: ["main", "item/ENG-1"]) }
        #expect(try git.verifyRev(main, reachableFrom: ["main"]) == main)
        #expect(try git.verifyRev(String(main.prefix(12)), reachableFrom: ["item/ENG-1"]) == main)
        try r.f.git(["update-ref", "refs/heads/item/ENG-1", dangling])
        #expect(try git.verifyRev(dangling, reachableFrom: ["main", "item/ENG-1"]) == dangling)
        let other = try r.f.git(["commit-tree", tree, "-m", "pinned"])
        try r.f.git(["update-ref", "refs/brahma/shares/x", other])
        #expect(throws: SafeGitError.unreachable) { try git.verifyRev(other, reachableFrom: ["main"]) }
        #expect(try git.verifyRev(other, reachableFrom: ["refs/brahma/shares/x"]) == other)
        // A sha that is no commit, and a ref name that is not an engine record's shape.
        #expect(throws: SafeGitError.badRev) { try git.verifyRev(tree, reachableFrom: ["main"]) }
        #expect(throws: SafeGitError.badRef) { try git.verifyRev(main, reachableFrom: ["--all"]) }
        #expect(try git.head("item/ENG-1") == dangling)
        #expect(try git.isAncestor(main, of: main) == true)
        #expect(try git.isAncestor(dangling, of: main) == false)
        let tree2 = try git.lsTree(rev: main, cap: 10)
        #expect(tree2.entries.map(\.path) == ["README.md", "src/a.txt"] && tree2.truncated == false)
        #expect(tree2.entries.first?.size == 6 && tree2.entries.first?.mode == "100644")
        #expect(try git.lsTree(rev: main, cap: 1).truncated == true)
        #expect(try git.blobSize(rev: main, path: "src/a.txt") == 4)
        #expect(try git.catFile(rev: main, path: "src/a.txt", binary: false) == Data("one\n".utf8))
        let shown = try git.show(commit: main)
        #expect(shown.subject == "Import existing files" && shown.author == "Brahma")
        #expect(shown.diff.stat.map(\.path) == ["README.md", "src/a.txt"] && shown.diff.patch.contains("+hello"))
    }

    @Test func sizeCheckedBeforeRead() throws {
        let ws = try tempDir()
        let runner = RecordingRunner()
        runner.respond = { args in
            if args.contains("cat-file"), args.contains("-s") { return (0, Data("3145728\n".utf8), Data()) }
            Issue.record("unexpected call \(args)")
            return (1, Data(), Data())
        }
        let git = SafeGit(workspace: ws, runner: runner)
        let sha = RecordingRunner.sha
        #expect(throws: SafeGitError.tooLarge(3_145_728)) { try git.catFile(rev: sha, path: "big.txt", binary: false) }
        #expect(runner.calls.count == 1 && runner.calls[0].args.contains("-s") && !runner.calls[0].args.contains("-p"))
        // The binary cap is larger: the same blob is read as binary.
        runner.respond = { args in
            if args.contains("-s") { return (0, Data("3145728\n".utf8), Data()) }
            return (0, Data(repeating: 0, count: 3_145_728), Data())
        }
        #expect(try git.catFile(rev: sha, path: "big.bin", binary: true).count == 3_145_728)
    }

    @Test func timeoutKillsAndCapsOutput() throws {
        let ws = try tempDir()
        let runner = RecordingRunner()
        runner.delay = 1
        let git = SafeGit(workspace: ws, runner: runner, timeout: .milliseconds(200))
        let started = Date()
        #expect(throws: SafeGitError.timedOut) { try git.head("main") }
        #expect(Date().timeIntervalSince(started) < 0.9)
        #expect(runner.calls.first?.timeout == .milliseconds(200))
        runner.delay = 0
        runner.respond = { _ in (0, Data(repeating: UInt8(ascii: "a"), count: 9 << 20), Data()) }
        #expect(throws: SafeGitError.outputTooLarge) { try git.head("main") }
        // The live runner's kill is `GitCommand`'s timer (3a's tests); under the full suite's load that dispatch timer can be
        // starved for longer than any sleeping alias here, so no live leg: the seam's mapping is what this test owns.
    }

    @Test func onlyShareRefsWritable() throws {
        let r = try Repo()
        let git = SafeGit(workspace: r.root)
        let main = try r.head("main")
        #expect(throws: SafeGitError.badRef) { try git.updateShareRef("x/../../heads/main", to: main) }
        #expect(throws: SafeGitError.badRef) { try git.updateShareRef("../heads/main", to: main) }
        #expect(throws: SafeGitError.badRef) { try git.updateShareRef("-x", to: main) }
        #expect(throws: SafeGitError.badRef) { try git.deleteShareRef("a/b") }
        #expect(throws: SafeGitError.badRev) { try git.updateShareRef("ok", to: "main") }
        #expect(throws: SafeGitError.badRev, "an abbreviation is not a verified id") { try git.updateShareRef("ok", to: String(main.prefix(12))) }
        try git.updateShareRef("ok", to: main)
        #expect(try r.f.git(["rev-parse", "refs/brahma/shares/ok"]) == main)
        #expect(try r.head("main") == main)
        try git.deleteShareRef("ok")
        #expect(try r.f.git(["rev-parse", "--verify", "-q", "refs/brahma/shares/ok"], allowFailure: true) == "")
        // A purged share's objects are gone at once: a commit only the share ref kept is pruned by `expireAndPrune`.
        let tree = try r.f.git(["rev-parse", "\(main)^{tree}"])
        let secret = try r.f.git(["commit-tree", tree, "-m", "secret"])
        try git.updateShareRef("s", to: secret)
        try r.f.git(["repack", "-a", "-d", "-q"])     // an agent's gc may have packed it: a packed copy must die too
        #expect(throws: SafeGitError.purgeIncomplete(remaining: 1), "still pinned by the share ref: the purge must say so") {
            try git.expireAndPrune(purged: [secret])
        }
        #expect(try r.f.git(["cat-file", "-e", secret]) == "", "still reachable through the share ref")
        let item = try r.head("item/ENG-1")
        try git.deleteShareRef("s")
        try git.expireAndPrune(purged: [secret])
        #expect(try r.head("item/ENG-1") == item && (try r.head("main")) == main, "a branch moved")
        #expect(throws: SafeGitError.badRev) { try git.expireAndPrune(purged: [String(main.prefix(12))]) }
        #expect(try r.f.git(["cat-file", "-e", secret], allowFailure: true) == "")
        #expect(throws: (any Error).self, "the purged object is still in the repository") { try r.f.git(["cat-file", "-e", secret]) }
        #expect(try r.f.git(["cat-file", "-e", main]) == "", "a reachable commit survived")
    }

    /// R1: a purged blob that only reflogs reach (the item branch's, moved back; the worktree's `HEAD`; a moved share ref's
    /// with `core.logAllRefUpdates=always`) is gone after the purge, or the purge says it is incomplete. C2b R1-1: only the
    /// share refs' reflogs are expired, so what a branch's or a worktree's reflog keeps is reported (incomplete), never
    /// silently kept, and that reflog is left as it was.
    @Test func purgeIsFailClosed() throws {
        let r = try Repo()
        let git = SafeGit(workspace: r.root)
        try r.f.git(["config", "core.logAllRefUpdates", "always"])
        let before = try r.head("item/ENG-1")
        try r.f.write("secret.txt", "the secret\n", in: r.wt)
        try r.f.git(["add", "secret.txt"], in: r.wt)
        try r.f.git(["commit", "-q", "-m", "secret"], in: r.wt)
        let commit = try r.head("item/ENG-1")
        let blob = try r.f.git(["rev-parse", "\(commit):secret.txt"])
        // Only reflogs reach them now: the branch moved back (its reflog and the worktree HEAD's keep the commit), and a share
        // ref moved off it (its own reflog keeps it).
        try r.f.git(["reset", "-q", "--hard", before], in: r.wt)
        try git.updateShareRef("p", to: commit)
        try git.updateShareRef("p", to: before)
        #expect(try r.f.git(["reflog", "show", "refs/brahma/shares/p"]).contains(String(commit.prefix(7))))
        #expect(try r.f.git(["cat-file", "-e", blob]) == "" && (try r.f.git(["cat-file", "-e", commit])) == "")
        let branchLog = try r.f.git(["reflog", "show", "item/ENG-1"])
        #expect(throws: SafeGitError.purgeIncomplete(remaining: 2), "the branch's and the worktree's reflogs still reach them") {
            try git.expireAndPrune(purged: [blob, commit])
        }
        #expect(try r.f.git(["reflog", "show", "item/ENG-1"]) == branchLog, "a branch's reflog was expired")
        #expect(try r.f.git(["reflog", "show", "refs/brahma/shares/p"]).isEmpty, "the share ref's reflog was kept")
        // Once the owner clears those reflogs, the purge completes.
        try r.f.git(["reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all"])
        try git.expireAndPrune(purged: [blob, commit])
        #expect(throws: (any Error).self, "the purged blob is still in the repository") { try r.f.git(["cat-file", "-e", blob]) }
        #expect(throws: (any Error).self, "the purged commit is still in the repository") { try r.f.git(["cat-file", "-e", commit]) }
        #expect(try r.head("item/ENG-1") == before && (try r.f.git(["rev-parse", "refs/brahma/shares/p"])) == before)
        // An object a branch still reaches is reported, never silently kept.
        #expect(throws: SafeGitError.purgeIncomplete(remaining: 1)) { try git.expireAndPrune(purged: [before]) }
    }

    /// C2b R1-1: a share purge leaves every other reflog alone (an unrelated branch's, a worktree's `HEAD`).
    @Test func sharePurgeKeepsOtherReflogs() throws {
        let r = try Repo()
        let git = SafeGit(workspace: r.root)
        try r.f.git(["config", "core.logAllRefUpdates", "always"])
        try r.f.git(["branch", "side"])
        try r.f.write("side.txt", "side\n")
        try r.f.git(["checkout", "-q", "side"])
        try r.f.git(["add", "side.txt"]); try r.f.git(["commit", "-q", "-m", "side"])
        try r.f.git(["checkout", "-q", "main"])
        try r.f.write("wt.txt", "wt\n", in: r.wt)
        try r.f.git(["add", "wt.txt"], in: r.wt); try r.f.git(["commit", "-q", "-m", "wt"], in: r.wt)
        let side = try r.f.git(["reflog", "show", "side"]), head = try r.f.git(["reflog", "show", "HEAD"], in: r.wt)
        #expect(!side.isEmpty && !head.isEmpty)
        let main = try r.head("main")
        let tree = try r.f.git(["rev-parse", "\(main)^{tree}"])
        let pinned = try r.f.git(["commit-tree", tree, "-m", "pinned"])
        try git.updateShareRef("gone", to: pinned)
        try git.updateShareRef("kept", to: main)
        try git.updateShareRef("kept", to: pinned)
        try git.updateShareRef("kept", to: main)
        try git.deleteShareRef("gone")
        try git.expireAndPrune(purged: [pinned])
        #expect(try r.f.git(["reflog", "show", "side"]) == side)
        #expect(try r.f.git(["reflog", "show", "HEAD"], in: r.wt) == head)
        #expect(try r.f.git(["reflog", "show", "refs/brahma/shares/kept"]).isEmpty, "a share ref's reflog is expired")
        #expect(throws: (any Error).self) { try r.f.git(["cat-file", "-e", pinned]) }
    }

    /// R2: an anchored process runs inside the descriptor's directory, whatever path it was given: `rev-parse --show-toplevel`
    /// names the held directory, not the path's target.
    @Test func anchoredGitRunsInTheDescriptor() throws {
        let r = try Repo()
        let fd = open(r.wt.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        let elsewhere = try tempDir()
        var g = GitCommand(gitDir: r.root.appending(path: ".git"), workTree: elsewhere, commonDir: nil)
        g.workTreeDescriptor = fd
        let top = try g.run(["rev-parse", "--show-toplevel"]).text
        let real = realpath(r.wt.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? r.wt.path
        #expect(top == real, "\(top)")
        #expect(g.arguments(["x"], attrSource: nil).prefix(2) == ["-C", "."] && g.environment()["GIT_WORK_TREE"] == ".")
    }

    /// The engine's blob ids are git's: SHA-1 vectors and git's own ids, a multi-chunk (> 64 KiB) file through `SafeFS` and a
    /// link's target against `git hash-object` in a SHA-1 repository and in a real `--object-format=sha256` one.
    @Test func blobIdsMatchGit() throws {
        var sha1 = SHA1()
        sha1.update(Data("abc".utf8))
        #expect(SHA1.hex(digest: sha1.finalize()) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        var long = SHA1()
        for _ in 0..<1000 { long.update(Data(String(repeating: "a", count: 1000).utf8)) }
        #expect(SHA1.hex(digest: long.finalize()) == "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
        var split = SHA1()                                                   // unaligned pieces across block boundaries
        for piece in ["a", String(repeating: "b", count: 63), String(repeating: "c", count: 65), "", "d"] { split.update(Data(piece.utf8)) }
        var whole = SHA1()
        whole.update(Data(("a" + String(repeating: "b", count: 63) + String(repeating: "c", count: 65) + "d").utf8))
        #expect(SHA1.hex(digest: split.finalize()) == SHA1.hex(digest: whole.finalize()))
        var bytes = Data(count: 200_003)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 7) }
        // SHA-1: the item worktree's repository.
        let r = try Repo()
        try bytes.write(to: r.wt.appending(path: "multi.bin"))
        let file = try r.fs.open("multi.bin", inWorktree: "ENG-1", maxBytes: 1 << 20)
        #expect(try SafeGit.blobId(of: file, sha256: false) == (try r.f.git(["hash-object", "multi.bin"], in: r.wt)))
        // SHA-256: a real repository in that object format.
        let repo = try tempDir().appending(path: "s256", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q", "--object-format=sha256"], in: repo)
        try bytes.write(to: repo.appending(path: "multi.bin"))
        let gitId = try GitFixture.plainGit(["hash-object", "multi.bin"], in: repo)
        #expect(gitId.count == 64)
        #expect(try SafeGit.blobId(of: file, sha256: true) == gitId)
    }
}
