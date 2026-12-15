import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A `GitPushRunning` for the fetch op that runs nothing: it records every call (argv, environment, credential, the size watch,
/// the helper's bytes during the call) and answers `fetch` with `fetchResult` and `rev-parse` with `tip`.
final class RecordingFetchRunner: GitPushRunning, @unchecked Sendable {
    struct Call {
        var args: [String]
        var env: [String: String]
        var hadCredential: Bool
        var timeout: Duration
        var sizeWatch: GitSizeWatch?
        var helperBytes: Data?
        var callDir: URL
    }
    private let lock = NSLock()
    private var recorded: [Call] = []
    var fetchResult = GitPushProcessResult(status: 0, stdout: Data(), stderr: Data(), timedOut: false)
    var tip = String(repeating: "c", count: 40)

    var calls: [Call] { lock.withLock { recorded } }
    var fetches: [Call] { calls.filter { $0.args.contains("fetch") } }

    func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
             outputCap: Int) throws -> GitPushProcessResult {
        try run(args: args, env: env, credential: credential, workingDirectory: workingDirectory, timeout: timeout, outputCap: outputCap,
                sizeWatch: nil)
    }

    func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
             outputCap: Int, sizeWatch: GitSizeWatch?) throws -> GitPushProcessResult {
        var call = Call(args: args, env: env, hadCredential: credential != nil, timeout: timeout, sizeWatch: sizeWatch, callDir: workingDirectory)
        if let path = args.lazy.compactMap(pushHelperPath).first { call.helperBytes = FileManager.default.contents(atPath: path) }
        lock.withLock { recorded.append(call) }
        if args.contains("rev-parse") { return GitPushProcessResult(status: 0, stdout: Data((tip + "\n").utf8), stderr: Data(), timedOut: false) }
        return fetchResult
    }
}

/// The engine-side remote `main` fetch (Plan X8 Task 6, Ruling X8-17): its hardened flags, the token that reaches git only
/// through the one-shot fd-3 helper, and the size cap it sets itself.
@Suite(.scratch, .serialized) struct GitFetchOpTests {
    static let token = ["brahma", "fetch", "token", "Pv4Hs8Ld2Qw6"].joined(separator: "-")
    static let repo = GitHubRepoRef(owner: "acme", name: "app")

    static func workspace() throws -> GitFixture {
        let fx = try GitFixture(files: ["README.md": "hello\n"])
        try fx.git(["add", "-A"]); try fx.git(["commit", "-q", "--allow-empty", "-m", "base"])
        return fx
    }

    static func request(_ fx: GitFixture, url: String = "https://github.com/acme/app.git", branch: String = "main") -> GitFetchRequest {
        GitFetchRequest(gitCommonDir: fx.root.appending(path: ".git", directoryHint: .isDirectory), url: url, branch: branch)
    }

    static func fetch(_ runner: any GitPushRunning, engineEnvironment: [String: String] = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin"]) throws -> GitFetch {
        var f = GitFetch(runner: runner, tempRoot: try tempDir())
        f.engineEnvironment = engineEnvironment
        return f
    }

    /// Fix round 1: the sweep removes only quarantines older than `GitFetch.timeout` (by the directory's modification time) — a
    /// young one may belong to a fetch still running elsewhere in this engine.
    @Test func sweepRemovesOnlyOldQuarantines() throws {
        let fx = try Self.workspace()
        let gitDir = fx.root.appending(path: ".git", directoryHint: .isDirectory)
        let fm = FileManager.default
        let old = gitDir.appending(path: "\(GitFetch.quarantinePrefix)old", directoryHint: .isDirectory)
        let young = gitDir.appending(path: "\(GitFetch.quarantinePrefix)young", directoryHint: .isDirectory)
        let foreign = gitDir.appending(path: "someone-elses", directoryHint: .isDirectory)
        for dir in [old, young, foreign] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-SafeGit.seconds(GitFetch.timeout) - 60)], ofItemAtPath: old.path)
        GitFetch.sweep(gitDir)
        #expect(!fm.fileExists(atPath: old.path), "the old quarantine is swept")
        #expect(fm.fileExists(atPath: young.path), "a young quarantine stays")
        #expect(fm.fileExists(atPath: foreign.path), "only the engine's own names")
        // Later, it too is old.
        GitFetch.sweep(gitDir, now: Date().addingTimeInterval(SafeGit.seconds(GitFetch.timeout) + 60))
        #expect(!fm.fileExists(atPath: young.path))
    }

    @Test func hardenedFlagsPinned() throws {
        let fx = try Self.workspace()
        let runner = RecordingFetchRunner()
        let fetch = try Self.fetch(runner)
        let token = try #require(TokenHandle(value: Self.token))
        // Refused before any git: another host or shape of URL, a branch that is no branch.
        for bad in [Self.request(fx, url: "https://gitlab.com/acme/app.git"), Self.request(fx, url: "http://github.com/acme/app.git"),
                    Self.request(fx, url: "https://x:y@github.com/acme/app.git"), Self.request(fx, url: "file:///tmp/app.git"),
                    Self.request(fx, branch: ""), Self.request(fx, branch: "HEAD"), Self.request(fx, branch: "main:refs/heads/x"),
                    Self.request(fx, branch: "-q"), Self.request(fx, branch: "a..b"), Self.request(fx, branch: "*")] {
            guard case .refused = try fetch.run(bad, token: token) else { Issue.record("accepted \(bad)"); continue }
        }
        #expect(runner.calls.isEmpty)

        #expect(try fetch.run(Self.request(fx), token: token) == .fetched(tip: runner.tip))
        let call = try #require(runner.fetches.first)
        let tail = Array(call.args.drop { $0 != "fetch" })
        #expect(tail == ["fetch"] + RepoImport.hardenedFetchOptions + ["https://github.com/acme/app.git", "+refs/heads/main:refs/brahma/remote/fetching"], "\(tail)")
        #expect(RepoImport.hardenedFetchOptions == ["--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", "--no-auto-gc"])
        let head = Array(call.args.prefix { $0 != "fetch" })
        for flag in ["fetch.fsckObjects=true", "transfer.fsckObjects=true", "http.followRedirects=false", "core.hooksPath=/dev/null",
                     "protocol.allow=never", "protocol.https.allow=always", "submodule.recurse=false", "core.attributesFile=/dev/null",
                     "credential.useHttpPath=false", "fetch.unpackLimit=1", "transfer.unpackLimit=1"] {
            #expect(head.contains(flag), "\(flag)")
        }
        #expect(call.args.contains { $0.hasPrefix("--attr-source=") }, "attributes from the empty tree, never the fetched ones")
        #expect(!call.args.contains("origin") && !call.args.contains("--tags") && !call.args.contains("--recurse-submodules"))
        // The environment: exactly the hardened base, with its config entries.
        #expect(Set(call.env.keys) == GitFetchEnvironment.names, "\(Set(call.env.keys).symmetricDifference(GitFetchEnvironment.names))")
        var config: [String: String] = [:]
        for i in 0..<(Int(call.env["GIT_CONFIG_COUNT"] ?? "") ?? 0) { config[call.env["GIT_CONFIG_KEY_\(i)"] ?? ""] = call.env["GIT_CONFIG_VALUE_\(i)"] }
        #expect(config == ["core.hooksPath": "/dev/null", "http.followRedirects": "false", "fetch.recurseSubmodules": "false",
                           "submodule.recurse": "false", "fetch.fsckObjects": "true", "transfer.fsckObjects": "true"], "\(config)")
        // Its own bounds: 300 s, and a watch on the repository's objects capped at the import's size limit.
        #expect(call.timeout == .seconds(300) && GitFetch.timeout == .seconds(300))
        // Rulings X8-39, 40: git fetches into a temporary bare repository of its own in the engine-only git dir (its objects the
        // quarantine, the store its alternate); the watch measures it; it is gone afterwards.
        let gitDir = fx.root.appending(path: ".git", directoryHint: .isDirectory).path
        let temp = try #require(call.env["GIT_DIR"])
        #expect(temp.hasPrefix(gitDir + "/brahma-incoming-") && call.env["GIT_OBJECT_DIRECTORY"] == nil)
        #expect(call.sizeWatch?.directory.path == temp && call.sizeWatch?.limit == RepoImport.maxBytes)
        #expect(!FileManager.default.fileExists(atPath: temp), "the temporary repository is gone afterwards")
        // Ruling 42: the fetch, then the tip read in the temporary repository — and no shared ref moves here (RemoteMain moves
        // `refs/brahma/remote/main` after judging).
        #expect(runner.calls.map { $0.args.drop { !["fetch", "rev-parse", "update-ref"].contains($0) }.first ?? "" } == ["fetch", "rev-parse"])
        #expect(runner.calls[0].env["GIT_DIR"] == temp && runner.calls[1].env["GIT_DIR"] == temp)
        #expect(!runner.calls.contains { $0.args.contains("update-ref") }, "GitFetch never touches the shared refs")
        _ = gitDir
        // The tip is read back without the credential.
        #expect(runner.calls.filter { $0.args.contains("rev-parse") }.allSatisfy { !$0.hadCredential } && call.hadCredential)
        // A runner that cannot watch size refuses the fetch rather than run it unbounded.
        #expect(throws: GitError.self) {
            _ = try RecordingPushRunner().run(args: ["fetch"], env: [:], credential: nil, workingDirectory: fx.root, timeout: .seconds(1),
                                              outputCap: 1, sizeWatch: GitSizeWatch(directory: fx.root, limit: 1))
        }

        // The repository's config cannot redirect it: refused before git starts.
        for (key, value) in [("url.https://evil.example/.insteadOf", "https://github.com/"), ("remote.origin.url", "https://evil.example/x.git"),
                             ("http.proxy", "http://evil.example:8080"), ("credential.helper", "!cat ~/.ssh/id_rsa")] {
            let planted = try Self.workspace()
            try planted.git(["config", "--file", planted.root.appending(path: ".git/config").path, key, value])
            let r = RecordingFetchRunner()
            guard case .refused(let why) = try Self.fetch(r).run(Self.request(planted), token: token) else { Issue.record("\(key): fetched"); continue }
            #expect(why.contains(GitCommand.refusalPrefix), "\(key): \(why)")
            #expect(r.fetches.isEmpty)
        }
        // Outcomes: over the cap, timed out, flooded, failed — never fetched.
        runner.fetchResult = GitPushProcessResult(status: -1, stdout: Data(), stderr: Data(), timedOut: false, oversize: true)
        guard case .overCap = try fetch.run(Self.request(fx), token: token) else { Issue.record("oversize not over the cap"); return }
        runner.fetchResult = GitPushProcessResult(status: -1, stdout: Data(), stderr: Data(), timedOut: true)
        guard case .failed = try fetch.run(Self.request(fx), token: token) else { Issue.record("timeout"); return }
        runner.fetchResult = GitPushProcessResult(status: -1, stdout: Data(), stderr: Data(), timedOut: false, flooded: true)
        guard case .failed = try fetch.run(Self.request(fx), token: token) else { Issue.record("flood"); return }
        runner.fetchResult = GitPushProcessResult(status: 128, stdout: Data(), stderr: Data("fatal: \(Self.token) /Users/owner/x\n".utf8), timedOut: false)
        guard case .failed(let why) = try fetch.run(Self.request(fx), token: token) else { Issue.record("failure"); return }
        #expect(!why.contains(Self.token) && !why.contains("/Users/owner"), "\(why)")
    }

    /// X8-17 for the fetch (the brief's `tokenOnlyInChildEnv`, renamed): the token reaches git only through the fd-3 helper —
    /// in no argv, no environment (even when the engine's own environment holds it), no file; the call dir is gone afterwards.
    @Test func tokenNeverInArgvEnvOrFiles() throws {
        let fx = try Self.workspace()
        let runner = RecordingFetchRunner()
        let hostile = ["PATH": "/usr/bin:/bin", "GITHUB_PUSH_TOKEN": Self.token, "GH_TOKEN": Self.token, "GIT_CONFIG_COUNT": "1",
                       "GIT_CONFIG_KEY_0": "http.extraheader", "GIT_CONFIG_VALUE_0": "AUTHORIZATION: basic \(Self.token)",
                       "GIT_TRACE": "/tmp/trace", "HOME": "/Users/owner", "HTTPS_PROXY": "http://proxy.invalid:1"]
        let fetch = try Self.fetch(runner, engineEnvironment: hostile)
        _ = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: Self.token)))
        #expect(runner.calls.count == 2, "the fetch, the tip read (Ruling 42: no shared ref is set here)")
        for call in runner.calls {
            for arg in call.args { #expect(!arg.contains(Self.token), "argv: \(arg)") }
            for (name, value) in call.env { #expect(!value.contains(Self.token) && !name.contains(Self.token), "env \(name)") }
            #expect(call.env["HOME"] != "/Users/owner" && call.env["GIT_TRACE"] == nil && call.env["HTTPS_PROXY"] == nil)
            #expect(!FileManager.default.fileExists(atPath: call.callDir.path), "the call dir is gone")
        }
        let fetchCall = try #require(runner.fetches.first)
        let helper = String(decoding: try #require(fetchCall.helperBytes), as: UTF8.self)
        #expect(!helper.contains(Self.token) && helper.contains("<&3") && helper.contains("'github.com'"))
        let helpers = fetchCall.args.filter { $0.hasPrefix("credential.helper=") }
        #expect(helpers.count == 2 && helpers.first == "credential.helper=", "the hardened reset first, the one-shot helper last")
    }

    /// The real fetch over a loopback `git http-backend` that answers only the right Basic credential: the tip arrives, and the
    /// token is in no spawned argv or environment, in no process git started (its trace), in no output and in no file.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func realFetchCarriesTheTokenOnlyByTheHelper() throws {
        let token = ["loop", "back", "fetch", "Wm3Jk7Rt"].joined(separator: "-")
        let server = try LoopbackGitServer(token: token)
        defer { server.stop() }
        let bare = try server.bare(Self.repo)
        let upstream = try RemoteFixture.seed(bare, files: ["a.txt": "1\n"])
        let fx = try Self.workspace()
        let trace = try tempDir().appending(path: "trace.log")
        var live = LivePushRunner()
        live.traceEnvironment = ["GIT_TRACE": trace.path]
        let spawns = SpawnLog()
        live.spawnObserver = { exe, argv, env in spawns.add(argv.joined(separator: " ") + "\n" + env.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")) }
        let callRoot = try tempDir().appending(path: "Application Support/it's fetch", directoryHint: .isDirectory)
        var fetch = GitFetch(runner: live, tempRoot: callRoot)
        fetch.loopbackRemote = server.base
        let outcome = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token)))
        #expect(outcome == .fetched(tip: upstream), "\(outcome)")
        #expect(try fx.git(["cat-file", "-t", upstream]) == "commit", "the objects are in the store")
        #expect(try fx.git(["for-each-ref", "refs/brahma/"]).isEmpty, "Ruling 42: no shared ref moved; RemoteMain moves it after judging")
        #expect(server.counts.authorized >= 1)
        let trail = String(decoding: FileManager.default.contents(atPath: trace.path) ?? Data(), as: UTF8.self)
        #expect(trail.contains("credential-helper") && trail.contains("remote-http"), "\(trail.prefix(300))")
        var texts = [("trace", trail), ("outcome", "\(outcome)")]
        for (i, s) in spawns.all.enumerated() { texts.append(("spawn \(i)", s)) }
        let dirs = [callRoot, fx.root.appending(path: ".git")]
        let found = try GitFetchOpTests.leaks(of: token, dirs: dirs, texts: texts)
        #expect(found.isEmpty, "the token leaked to \(found)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: callRoot.path).isEmpty)
        // Positive control: the scan finds a planted copy.
        try "x \(token)".write(to: callRoot.appending(path: "stray"), atomically: true, encoding: .utf8)
        #expect(try !GitFetchOpTests.leaks(of: token, dirs: [callRoot], texts: []).isEmpty)
        // A wrong token: GitHub's 401, a failure, never a tip; the ref did not move.
        guard case .failed = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: "not-the-token-2"))) else {
            Issue.record("fetched with a wrong token"); return
        }
    }

    /// The self-imposed size cap: a fetch that would add more than `maxGrowth` bytes is killed and nothing is advanced.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func fetchPastTheSizeCapIsKilled() throws {
        let token = ["size", "cap", "Tn5Bv1Xc"].joined(separator: "-")
        let server = try LoopbackGitServer(token: token)
        defer { server.stop() }
        let bare = try server.bare(Self.repo)
        var noise = Data(count: 3 << 20)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }   // incompressible
        _ = try RemoteFixture.seed(bare, files: ["a.txt": "1\n"], binary: ["big.bin": noise])
        let fx = try Self.workspace()
        var fetch = GitFetch(runner: LivePushRunner(), tempRoot: try tempDir())
        fetch.loopbackRemote = server.base
        fetch.maxGrowth = 256 << 10
        let outcome = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token)))
        guard case .overCap = outcome else { Issue.record("not stopped: \(outcome)"); return }
        #expect(try fx.git(["rev-parse", "--verify", "--quiet", GitFetch.remoteRef], allowFailure: true).isEmpty, "nothing advanced")
        // With an earlier fetch on record, an over-cap one leaves the ref where it was.
        let other = try Self.workspace()
        let earlier = try other.git(["rev-parse", "HEAD"])
        try other.git(["update-ref", GitFetch.remoteRef, earlier])
        let again = try fetch.run(Self.request(other), token: try #require(TokenHandle(value: token)))
        guard case .overCap = again else { Issue.record("not stopped: \(again)"); return }
        #expect(try other.git(["rev-parse", GitFetch.remoteRef]) == earlier)
        // The same fetch under the real cap lands.
        fetch.maxGrowth = GitFetch.maxGrowth
        guard case .fetched = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token))) else { Issue.record("not fetched"); return }
    }

    /// Ruling X8-39: past the absolute cap on the repository's objects, no git starts.
    @Test func absoluteCapRefusesBeforeGit() throws {
        let fx = try Self.workspace()
        let runner = RecordingFetchRunner()
        var fetch = try Self.fetch(runner)
        fetch.maxRepositoryBytes = 1
        guard case .repositoryFull = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: Self.token))) else {
            Issue.record("fetched past the absolute cap"); return
        }
        #expect(runner.calls.isEmpty)
        #expect(GitFetch.maxRepositoryBytes == 2 * RepoImport.maxBytes)
    }

    /// Ruling X8-39: an oversized fetch keeps nothing under objects/ — three in a row do not grow it — and a failed fetch
    /// sweeps the temporary packs and quarantines an earlier one left.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func oversizedFetchesLeaveNothing() throws {
        let token = ["quarantine", "Fz2Kp9Wd"].joined(separator: "-")
        let server = try LoopbackGitServer(token: token)
        defer { server.stop() }
        let bare = try server.bare(Self.repo)
        var noise = Data(count: 3 << 20)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }   // incompressible
        _ = try RemoteFixture.seed(bare, files: ["a.txt": "1\n"], binary: ["big.bin": noise])
        let fx = try Self.workspace()
        let objects = fx.root.appending(path: ".git/objects", directoryHint: .isDirectory)
        func listing() -> Set<String> {
            Set((FileManager.default.enumerator(atPath: objects.path)?.allObjects as? [String]) ?? [])
        }
        let before = listing(), bytes = try EngineFiles.treeBytes(objects)
        var fetch = GitFetch(runner: LivePushRunner(), tempRoot: try tempDir())
        fetch.loopbackRemote = server.base
        fetch.maxGrowth = 256 << 10
        for round in 1...3 {
            let outcome = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token)))
            guard case .overCap = outcome else { Issue.record("round \(round): \(outcome)"); return }
            #expect(listing() == before, "round \(round): \(listing().subtracting(before))")
            #expect(try EngineFiles.treeBytes(objects) == bytes)
            #expect(try fx.git(["for-each-ref", "refs/brahma/"]).isEmpty, "no engine ref moved")
        }
        // The temporary repository a crashed fetch left: swept by the next one (this engine's names only).
        let gitDir = fx.root.appending(path: ".git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: gitDir.appending(path: "brahma-incoming-old/objects/pack"), withIntermediateDirectories: true)
        try Data(count: 1024).write(to: gitDir.appending(path: "brahma-incoming-old/objects/pack/tmp_pack_x1"))
        // Older than a fetch can live (fix round 1: the sweep leaves younger quarantines alone).
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-SafeGit.seconds(GitFetch.timeout) - 60)],
                                              ofItemAtPath: gitDir.appending(path: "brahma-incoming-old").path)
        try FileManager.default.createDirectory(at: gitDir.appending(path: "someone-elses"), withIntermediateDirectories: true)
        guard case .overCap = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token))) else { Issue.record("not stopped"); return }
        #expect(listing() == before, "\(listing().subtracting(before))")
        let left = try FileManager.default.contentsOfDirectory(atPath: gitDir.path)
        #expect(!left.contains { $0.hasPrefix("brahma-incoming-") } && left.contains("someone-elses"))
        // Within the cap the objects are kept (no ref moves here: Ruling 42).
        fetch.maxGrowth = GitFetch.maxGrowth
        guard case .fetched(let tip) = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token))) else { Issue.record("not fetched"); return }
        #expect(try fx.git(["cat-file", "-t", tip]) == "commit")
        #expect(try fx.git(["for-each-ref", "--format=%(refname)", "refs/brahma/"]).isEmpty)
        #expect(try fx.git(["fsck", "--connectivity-only", "--no-dangling"], allowFailure: false).isEmpty)
        #expect(try !FileManager.default.contentsOfDirectory(atPath: gitDir.path).contains { $0.hasPrefix("brahma-incoming-") })
    }

    /// Ruling X8-41: a store whose `objects/<xx>` or `objects/pack` is a link is refused before git starts, and nothing is
    /// written where the link points; the migration moves by descriptor, never over an existing object, never a link.
    @Test func linkedStoreRefusedAndMigrationNeverFollows() throws {
        let token = try #require(TokenHandle(value: Self.token))
        for name in ["ab", "pack", "info"] {
            let fx = try Self.workspace()
            let objects = fx.root.appending(path: ".git/objects", directoryHint: .isDirectory)
            let outside = try tempDir().appending(path: "outside", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            let link = objects.appending(path: name)
            if FileManager.default.fileExists(atPath: link.path) { try FileManager.default.removeItem(at: link) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let runner = RecordingFetchRunner()
            guard case .refused(let why) = try Self.fetch(runner).run(Self.request(fx), token: token) else { Issue.record("\(name): fetched"); continue }
            #expect(why.contains("objects/\(name)"), "\(why)")
            #expect(runner.calls.isEmpty, "\(name): no git started")
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty, "\(name): nothing written outside")
            #expect(!(try FileManager.default.contentsOfDirectory(atPath: fx.root.appending(path: ".git").path)).contains { $0.hasPrefix("brahma-incoming-") })
        }
        // A normal migration: loose objects and packs move in; an object already there stays as it was.
        let fx = try Self.workspace()
        let git = fx.root.appending(path: ".git", directoryHint: .isDirectory)
        let q = "brahma-incoming-test"
        let fm = FileManager.default
        try fm.createDirectory(at: git.appending(path: "\(q)/objects/pack"), withIntermediateDirectories: true)
        try fm.createDirectory(at: git.appending(path: "\(q)/objects/ab"), withIntermediateDirectories: true)
        try Data("loose".utf8).write(to: git.appending(path: "\(q)/objects/ab/cdef"))
        for ext in ["pack", "rev", "idx"] { try Data(ext.utf8).write(to: git.appending(path: "\(q)/objects/pack/pack-1.\(ext)")) }
        try fm.createDirectory(at: git.appending(path: "objects/pack"), withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: git.appending(path: "objects/pack/pack-1.idx"))
        try GitFetch.migrate(q, gitCommonDir: git)
        #expect(fm.contents(atPath: git.appending(path: "objects/ab/cdef").path) == Data("loose".utf8))
        #expect(fm.contents(atPath: git.appending(path: "objects/pack/pack-1.pack").path) == Data("pack".utf8))
        #expect(fm.contents(atPath: git.appending(path: "objects/pack/pack-1.idx").path) == Data("theirs".utf8), "never overwritten")
        // A link inside the quarantine is never moved in.
        try fm.createSymbolicLink(at: git.appending(path: "\(q)/objects/pack/pack-2.pack"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: UnsafeEngineFile.self) { try GitFetch.migrate(q, gitCommonDir: git) }
        #expect(!fm.fileExists(atPath: git.appending(path: "objects/pack/pack-2.pack").path))
        // A loose-object directory that is a link: the migration refuses it.
        let outside = try tempDir()
        try fm.createDirectory(at: git.appending(path: "\(q)/objects/cd"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: git.appending(path: "\(q)/objects/cd/ef"))
        try fm.removeItem(at: git.appending(path: "\(q)/objects/pack/pack-2.pack"))
        try fm.createSymbolicLink(at: git.appending(path: "objects/cd"), withDestinationURL: outside)
        #expect(throws: UnsafeEngineFile.self) { try GitFetch.migrate(q, gitCommonDir: git) }
        #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    /// The live runner, with a hook run before and after the fetch itself (what a concurrent writer could do meanwhile).
    final class HookedRunner: GitPushRunning, @unchecked Sendable {
        let live = LivePushRunner()
        var beforeFetch: (@Sendable (_ env: [String: String]) throws -> Void)?
        var afterFetch: (@Sendable (_ env: [String: String]) throws -> Void)?
        func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
                 outputCap: Int) throws -> GitPushProcessResult {
            try run(args: args, env: env, credential: credential, workingDirectory: workingDirectory, timeout: timeout, outputCap: outputCap, sizeWatch: nil)
        }
        func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
                 outputCap: Int, sizeWatch: GitSizeWatch?) throws -> GitPushProcessResult {
            let fetching = args.contains("fetch")
            if fetching { try beforeFetch?(env) }
            let r = try live.run(args: args, env: env, credential: credential, workingDirectory: workingDirectory, timeout: timeout,
                                 outputCap: outputCap, sizeWatch: sizeWatch)
            if fetching { try afterFetch?(env) }
            return r
        }
    }

    /// Ruling 40 (I1): the temporary repository is held by descriptor; one replaced by a link while git ran is refused —
    /// nothing kept, no ref moved, the store unchanged, the cap not read through the link.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func replacedQuarantineIsRefused() throws {
        let token = ["swap", "Kd3Pq8Lm"].joined(separator: "-")
        let server = try LoopbackGitServer(token: token)
        defer { server.stop() }
        let bare = try server.bare(Self.repo)
        _ = try RemoteFixture.seed(bare, files: ["a.txt": "1\n"])
        let fx = try Self.workspace()
        let objects = fx.root.appending(path: ".git/objects", directoryHint: .isDirectory)
        let before = Set((FileManager.default.enumerator(atPath: objects.path)?.allObjects as? [String]) ?? [])
        let outside = try tempDir().appending(path: "elsewhere", directoryHint: .isDirectory)
        let runner = HookedRunner()
        runner.beforeFetch = { env in
            // Moved away and replaced by a link to a copy elsewhere: git follows the link.
            let temp = URL(fileURLWithPath: env["GIT_DIR"] ?? "/nonexistent")
            try FileManager.default.moveItem(at: temp, to: outside)
            try FileManager.default.createSymbolicLink(at: temp, withDestinationURL: outside)
        }
        var fetch = GitFetch(runner: runner, tempRoot: try tempDir())
        fetch.loopbackRemote = server.base
        let outcome = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token)))
        guard case .refused(let why) = outcome else { Issue.record("kept: \(outcome)"); return }
        #expect(why.contains("replaced"), "\(why)")
        #expect(try fx.git(["for-each-ref", "refs/brahma/"]).isEmpty, "no ref moved")
        #expect(Set((FileManager.default.enumerator(atPath: objects.path)?.allObjects as? [String]) ?? []) == before, "the store unchanged")
        #expect(try !FileManager.default.contentsOfDirectory(atPath: fx.root.appending(path: ".git").path).contains { $0.hasPrefix("brahma-incoming-") })
    }

    /// Ruling 40 (I2): the fetched tip's ref lives in the temporary repository only; a failure after the fetch (here the
    /// store's pack directory turned into a link before the objects move in) leaves the repository's refs and objects as they
    /// were: `rev-list --all` and `fsck` stay clean.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func failedMigrationLeavesTheRepositoryClean() throws {
        let token = ["migrate", "Rt6Hy2Bn"].joined(separator: "-")
        let server = try LoopbackGitServer(token: token)
        defer { server.stop() }
        let bare = try server.bare(Self.repo)
        _ = try RemoteFixture.seed(bare, files: ["a.txt": "1\n"])
        let fx = try Self.workspace()
        let pack = fx.root.appending(path: ".git/objects/pack", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        let aside = try tempDir().appending(path: "pack-aside", directoryHint: .isDirectory)
        let runner = HookedRunner()
        runner.afterFetch = { _ in
            try FileManager.default.moveItem(at: pack, to: aside)
            try FileManager.default.createSymbolicLink(at: pack, withDestinationURL: aside)
        }
        var fetch = GitFetch(runner: runner, tempRoot: try tempDir())
        fetch.loopbackRemote = server.base
        guard case .refused = try fetch.run(Self.request(fx), token: try #require(TokenHandle(value: token))) else { Issue.record("kept"); return }
        try FileManager.default.removeItem(at: pack)
        try FileManager.default.moveItem(at: aside, to: pack)
        #expect(try fx.git(["for-each-ref", "refs/brahma/"]).isEmpty)
        _ = try fx.git(["rev-list", "--all"])
        _ = try fx.git(["fsck", "--no-dangling"])
        #expect(try fx.git(["count-objects", "-v"]).contains("count: "))
    }

    /// Where a leaked token could be: files under `dirs`, and the given texts.
    static func leaks(of token: String, dirs: [URL], texts: [(String, String)]) throws -> [String] {
        var found: [String] = []
        let needle = Data(token.utf8)
        for dir in dirs {
            guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker {
                if let data = FileManager.default.contents(atPath: url.path), data.range(of: needle) != nil { found.append(url.path) }
            }
        }
        for (label, text) in texts where text.contains(token) { found.append(label) }
        return found
    }
}

/// Spawned command lines, collected across threads.
final class SpawnLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ s: String) { lock.withLock { lines.append(s) } }
    var all: [String] { lock.withLock { lines } }
}

/// Builds the "GitHub" side of a fetch test: commits pushed into a bare repository's `main` with plain git.
enum RemoteFixture {
    /// A scratch clone of `bare` (or a fresh repository when it is empty) with `files` committed on top of its `main` and
    /// pushed back. Returns the new tip.
    @discardableResult
    static func seed(_ bare: URL, files: [String: String], binary: [String: Data] = [:], message: String = "upstream",
                     parents: [String]? = nil) throws -> String {
        let work = try tempDir().appending(path: "upstream", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q", "--template=", "--initial-branch=main"], in: work)
        let has = try GitFixture.plainGit(["--git-dir", bare.path, "rev-parse", "--verify", "--quiet", "refs/heads/main"], in: work, allowFailure: true)
        if !has.isEmpty {
            try GitFixture.plainGit(["fetch", "-q", bare.path, "main"], in: work)
            try GitFixture.plainGit(["reset", "-q", "--hard", "FETCH_HEAD"], in: work)
        }
        for (path, text) in files {
            let url = work.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        for (path, data) in binary { try data.write(to: work.appending(path: path)) }
        try GitFixture.plainGit(["add", "-A"], in: work)
        try GitFixture.plainGit(["commit", "-q", "--allow-empty", "-m", message], in: work)
        try GitFixture.plainGit(["push", "-q", "--force", bare.path, "HEAD:refs/heads/main"], in: work)
        return try GitFixture.plainGit(["rev-parse", "HEAD"], in: work)
    }
}
