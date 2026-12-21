import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A working clone of the "GitHub" side of a test: commits made with plain git, pushed to the loopback server's bare repository.
final class Upstream {
    let bare: URL
    let work: URL

    init(bare: URL) throws {
        self.bare = bare
        work = try tempDir().appending(path: "upstream", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try git(["init", "-q", "--template=", "--initial-branch=main"])
        try git(["fetch", "-q", bare.path, "main"])
        try git(["reset", "-q", "--hard", "FETCH_HEAD"])
    }

    @discardableResult
    func git(_ args: [String], env: [String: String] = [:]) throws -> String { try GitFixture.plainGit(args, in: work, env: env) }

    /// A commit of `files` on the current HEAD; returns its sha.
    @discardableResult
    func commit(_ files: [String: String], message: String = "teammate", date: String? = nil) throws -> String {
        for (path, text) in files {
            let url = work.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try git(["add", "-A"])
        let env = date.map { ["GIT_COMMITTER_DATE": $0, "GIT_AUTHOR_DATE": $0] } ?? [:]
        try git(["commit", "-q", "--allow-empty", "-m", message], env: env)
        return try git(["rev-parse", "HEAD"])
    }

    func push(_ rev: String = "HEAD", force: Bool = false) throws {
        try git(["push", "-q"] + (force ? ["--force"] : []) + [bare.path, "\(rev):refs/heads/main"])
    }
}

/// The remote `main` coming back (Plan X8 Task 6, spec §8.5.3, decision 18), end to end over a loopback `git http-backend`:
/// the hardened fetch, each new commit judged by the owner's trust list, the company marked `import: github` for anything
/// untrusted or a rewritten main, the owner told once, local `main` following through the merge queue's own path.
@Suite(.scratch, .serialized) struct RemoteMainTests {
    static let repo = GitHubRepoRef(owner: "acme", name: "app")

    struct Env {
        let store: Store
        let paths: BrahmaPaths
        let company: Company
        let fx: GitFixture
        let base: String
        let server: LoopbackGitServer
        let upstream: Upstream
        let github: FakeGitHub
        let token: String
        var gitDir: URL { fx.root.appending(path: ".git", directoryHint: .isDirectory) }

        init(_ name: String = "Acme") throws {
            let home = try tempDir()
            paths = BrahmaPaths(home: home.appending(path: "home"), workspaces: home.appending(path: "ws"))
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
            store = try Store(path: paths.database.path, migrations: .apply)
            company = try store.createCompany(name: name, goal: "g", workspacesRoot: paths.workspaces)
            fx = GitFixture(existing: URL(fileURLWithPath: company.workspacePath, isDirectory: true))
            try fx.ws.ensureRepo()
            try fx.write("README.md", "hello\n")
            try fx.git(["add", "-A"]); try fx.git(["commit", "-q", "-m", "base"])
            base = try fx.git(["rev-parse", "HEAD"])
            try store.recordMainCommit(companyId: company.id, commit: base)
            token = ["remote", "main", UUID().uuidString.prefix(8).lowercased()].joined(separator: "-")
            server = try LoopbackGitServer(token: token)
            let bare = try server.bare(RemoteMainTests.repo)
            try fx.git(["push", "-q", bare.path, "main:refs/heads/main"])
            upstream = try Upstream(bare: bare)
            github = FakeGitHub(RemoteMainTests.repo)
        }

        func remoteMain(engineEnvironment: [String: String]? = nil, maxGrowth: Int64? = nil) throws -> RemoteMain {
            var fetcher = GitFetch(runner: LivePushRunner(), tempRoot: paths.home.appending(path: "tmp"))
            fetcher.loopbackRemote = server.base
            if let engineEnvironment { fetcher.engineEnvironment = engineEnvironment }
            if let maxGrowth { fetcher.maxGrowth = maxGrowth }
            let value = token
            return RemoteMain(store: store, paths: paths, github: github, repo: { _ in RemoteMainTests.repo },
                              token: { _ in
                                  guard let handle = TokenHandle(value: value) else { throw SecretError.notFound }
                                  return handle
                              }, fetcher: fetcher, blocking: Blocking())
        }

        /// GitHub's word on a commit.
        func says(_ sha: String, author: String?, verified: Bool, committer: String? = nil) {
            github.update(RemoteMainTests.repo) { $0.commits[sha] = FakeGitHub.Commit(sha: sha, authorLogin: author, verified: verified, committerLogin: committer) }
        }

        var main: String { get throws { try fx.git(["rev-parse", "refs/heads/main"]) } }
        /// The judged remote ref as `for-each-ref` shows it (empty before the first judged fetch).
        var remoteRef: String { get throws { try fx.git(["for-each-ref", "refs/brahma/remote/"]) } }
        var mark: String? { get throws { try store.importTaint(companyId: company.id) } }
        func alerts() throws -> [Ask] { try store.asks(companyId: company.id).filter { $0.kind == .engineAlert } }
    }

    // MARK: Brahma's own folders

    /// `main` tracks the folder here and there (an older engine landed it), and the remote takes it out: the local `main`
    /// follows at the next fetch, the planted file goes, and nobody is told of a rewritten `main`.
    @Test func theRemotesMendReachesTheLocalMain() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let hook = env.fx.root.appending(path: ".brahma/hooks/post-checkout")
        let old = try env.upstream.commit([".brahma/hooks/post-checkout": "#!/bin/sh\necho planted\n"])
        try env.upstream.push()
        try env.fx.git(["pull", "-q", "--ff-only", env.upstream.bare.path, "main"])
        try env.store.recordMainCommit(companyId: env.company.id, commit: old)
        try env.store.setLanding(.pr, engineMerge: false, companyId: env.company.id, owner: OwnerPrincipal.test)
        #expect(FileManager.default.fileExists(atPath: hook.path), "the fixture holds")
        try env.upstream.git(["rm", "-r", "-q", "--cached", "--ignore-unmatch", "--", ".brahma"])
        try FileManager.default.removeItem(at: env.upstream.work.appending(path: ".brahma"))
        let mended = try env.upstream.commit([:])
        env.says(mended, author: "alice", verified: true)
        try env.upstream.push()
        let fetched = try await env.remoteMain().fetch(companyId: env.company.id)
        #expect(try !fetched.rewound && env.main == mended && env.mark == nil && env.alerts().isEmpty)
        #expect(try env.store.company(id: env.company.id)?.mainCommit == mended && !FileManager.default.fileExists(atPath: hook.path))
    }

    /// A remote `main` that tracks `.brahma` is not followed, trusted author or not: the owner reads once what to take out
    /// there, the local `main`, the judged remote ref and the mark stay, and the fetch after the removal goes on.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func aRemoteMainWithAnEngineFolderIsNotFollowed() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        let bad = try env.upstream.commit([".brahma/hooks/post-checkout": "#!/bin/sh\necho planted\n"])
        env.says(bad, author: "alice", verified: true)
        try env.upstream.push()
        for _ in 0..<2 {
            do { _ = try await rm.fetch(companyId: env.company.id); Issue.record("followed") } catch let held as RemoteMain.Held {
                #expect(held.reason == "acme/app's main has .brahma among its files, which is Brahma's own folder")
            }
        }
        #expect(try env.main == env.base && env.remoteRef.isEmpty && env.mark == nil)
        #expect(!FileManager.default.fileExists(atPath: env.fx.root.appending(path: ".brahma/hooks/post-checkout").path))
        let told = try env.alerts().map(\.summary)
        #expect(told.count == 1 && told.first?.contains("Run brahma merge take-out \(env.company.slug) \(bad): it prints the line that pushes") == true
                && told.first?.contains("The local main stays at") == true && told.first?.contains("git rm") == false, "\(told)")
        // It does, for the remote's tip that was fetched, and nothing local moves. (No record here names the repository.)
        var said: [String] = []
        try env.store.setLanding(.pr, engineMerge: false, companyId: env.company.id, owner: .test)
        guard case .kept(let ref, let commit) = try env.store.takeOutOfMain(companyId: env.company.id, ref: bad, owner: .test, told: { said.append($0) }) else { Issue.record("moved"); return }
        #expect(try env.main == env.base && env.fx.git(["rev-parse", "\(ref)^"]) == bad && env.fx.git(["ls-tree", "--name-only", commit]) == env.fx.git(["ls-tree", "--name-only", env.base]))
        #expect(said.contains { $0.contains(" push https://github.com/OWNER/REPOSITORY.git \(ref):refs/heads/") }, "\(said)")
        try env.upstream.git(["rm", "-r", "-q", "--", ".brahma"])
        try env.upstream.git(["commit", "-q", "-m", "take it out"])
        let good = try env.upstream.git(["rev-parse", "HEAD"])
        env.says(good, author: "alice", verified: true)
        try env.upstream.push()
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.main == good)
    }

    /// A local `main` that an older engine let follow such a commit: the remote's removal is followed although the engine has
    /// written its own hook over the planted one. What blocks the way otherwise is told.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func theRemotesRemovalIsFollowedAndABlockIsTold() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        let bad = try env.upstream.commit([".brahma/hooks/pre-commit": "#!/bin/sh\necho planted\n"])
        try env.upstream.push()
        try env.fx.git(["pull", "-q", "--ff-only", env.upstream.bare.path, "main"])
        try env.store.recordMainCommit(companyId: env.company.id, commit: bad)
        try env.fx.write(".brahma/hooks/pre-commit", CompanyHooks.preCommit)
        try env.upstream.git(["rm", "-r", "-q", "--", ".brahma"])
        let good = try env.upstream.commit(["new.txt": "theirs\n"])
        env.says(good, author: "alice", verified: true)
        try env.upstream.push()
        let mine = try env.fx.write("new.txt", "the owner's\n")
        for _ in 0..<2 { _ = try await rm.fetch(companyId: env.company.id) }
        #expect(try env.main == bad, "the owner's file is in the way")
        let told = try env.alerts().map(\.summary)
        #expect(told.count == 1 && told.first?.contains("the local main cannot follow the remote main to \(good.prefix(12))") == true, "\(told)")
        try FileManager.default.removeItem(at: mine)
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.main == good)
        #expect(try String(contentsOf: env.fx.root.appending(path: ".brahma/hooks/pre-commit"), encoding: .utf8) == CompanyHooks.preCommit)
    }

    // MARK: Rewound (Review Focus 1)

    /// The remote `main` was force-pushed past the trusted tip: the company is marked `import: github (main rewritten at <tip>)`,
    /// the owner told once, local `main` held; the owner's `trust-import` resets `main` to that tip and ends the mark.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func rewoundMainHoldsAndMarks() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        // A trusted commit first: main follows, nothing marked.
        let good = try env.upstream.commit(["a.txt": "1\n"])
        env.says(good, author: "alice", verified: true)
        try env.upstream.push()
        let first = try await rm.fetch(companyId: env.company.id)
        #expect(first == FetchResult(newTip: good, commits: [good], rewound: false))
        #expect(try env.main == good && env.mark == nil)
        #expect(try env.store.company(id: env.company.id)?.mainCommit == good)
        // Rewritten: a commit that does not contain the trusted tip.
        try env.upstream.git(["reset", "-q", "--hard", env.base])
        let other = try env.upstream.commit(["b.txt": "rewrite\n"])
        try env.upstream.push(force: true)
        let second = try await rm.fetch(companyId: env.company.id)
        #expect(second.rewound && second.newTip == other)
        #expect(try env.mark == "import: github (main rewritten at \(other) from \(good))", "Ruling X8-42: the mark names the held head")
        #expect(try env.main == good, "local main held")
        #expect(try env.store.company(id: env.company.id)?.importedFrom == nil, "importedFrom untouched")
        #expect(try env.alerts().count == 1)
        // Again: no second alert, still held.
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.alerts().count == 1 && env.main == good)
        // The owner's trust-import resets main to the rewritten tip, then ends the mark.
        try env.store.setLanding(.pr, engineMerge: false, companyId: env.company.id, owner: OwnerPrincipal.test)
        let source = try RepoImport.trust(store: env.store, paths: env.paths, companyId: env.company.id, owner: .test)
        #expect(source == "import: github (main rewritten at \(other) from \(good))")
        #expect(try env.main == other && env.mark == nil)
        // What the rewritten main does not contain is kept, and the owner reads where.
        let kept = try env.fx.git(["for-each-ref", "--format=%(refname)", "--points-at", good, "refs/brahma/foreign/"])
        #expect(try !kept.isEmpty && env.alerts().contains { $0.summary.contains("left main") && $0.summary.contains(kept) }, "\(kept)")
        let after = try await rm.fetch(companyId: env.company.id)
        #expect(!after.rewound && after.commits.isEmpty)
    }

    /// Ruling X8-42: the hold names the local head it was taken against; after main moved legitimately (a landing), the owner's
    /// `trust-import` refuses and changes nothing — the mark, main, the hold's alert all stand. With main unmoved it resets.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func trustImportResetsOnlyFromTheHeldHead() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.setLanding(.pr, engineMerge: false, companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        try env.upstream.git(["reset", "-q", "--hard", env.base])
        try env.upstream.git(["commit", "-q", "--allow-empty", "--amend", "-m", "rewritten base"])
        let rewritten = try env.upstream.git(["rev-parse", "HEAD"])
        try env.upstream.push(force: true)
        let held = try await rm.fetch(companyId: env.company.id)
        #expect(try held.rewound && env.mark == "import: github (main rewritten at \(rewritten) from \(env.base))")
        // A legitimate landing moves local main (the merge queue's own record follows).
        try env.fx.write("landed.txt", "landed\n")
        try env.fx.git(["add", "-A"]); try env.fx.git(["commit", "-q", "-m", "landed locally"])
        let moved = try env.main
        try env.store.recordMainCommit(companyId: env.company.id, commit: moved)
        #expect(moved != env.base)
        do {
            _ = try RepoImport.trust(store: env.store, paths: env.paths, companyId: env.company.id, owner: .test)
            Issue.record("trust-import reset a main that had moved")
        } catch let refused as LabProvenance.ClearRefused {
            #expect(refused.message.contains("main moved since this import was held") && refused.message.contains("fetch again"), "\(refused.message)")
        }
        #expect(try env.main == moved, "nothing destructive")
        #expect(try env.mark == "import: github (main rewritten at \(rewritten) from \(env.base))", "the mark stands")
        #expect(try env.store.company(id: env.company.id)?.mainCommit == moved)
        // Main put back where the hold was taken (the owner's own adopt-main): the reset happens as before.
        _ = try env.store.adoptMain(companyId: env.company.id, commit: env.base, owner: .test)
        #expect(try RepoImport.trust(store: env.store, paths: env.paths, companyId: env.company.id, owner: .test)
                == "import: github (main rewritten at \(rewritten) from \(env.base))")
        #expect(try env.main == rewritten && env.mark == nil)
    }

    /// Ruling X8-42: the remote main is rewritten (held), then made to contain local main again with an untrusted commit on top:
    /// the fetch is not rewound, main follows, the plain mark replaces the hold, and the owner hears once per untrusted commit
    /// that arrived under it. A rewritten hold with only trusted commits after it ends into the plain mark too.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func untrustedCommitUnderARewrittenHoldAlertsOncePerCommit() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        // Held: a rewritten remote main.
        try env.upstream.git(["commit", "-q", "--allow-empty", "--amend", "-m", "rewritten"])
        try env.upstream.push(force: true)
        #expect(try await rm.fetch(companyId: env.company.id).rewound)
        #expect(try env.alerts().count == 1 && env.main == env.base)
        // The remote restored on top of the local main, with two untrusted commits and one trusted.
        try env.upstream.git(["reset", "-q", "--hard", env.base])
        let bad1 = try env.upstream.commit(["m1.txt": "1\n"], message: "mallory 1")
        let bad2 = try env.upstream.commit(["m2.txt": "2\n"], message: "mallory 2")
        let good = try env.upstream.commit(["a.txt": "a\n"])
        env.says(good, author: "alice", verified: true)
        try env.upstream.push(force: true)
        let fetched = try await rm.fetch(companyId: env.company.id)
        #expect(!fetched.rewound && fetched.newTip == good)
        #expect(try env.main == good && env.mark == "import: github", "the plain mark replaced the hold")
        let alerts = try env.alerts()
        #expect(alerts.count == 3, "the hold's alert and one per untrusted commit: \(alerts.map(\.summary))")
        for sha in [bad1, bad2] {
            #expect(alerts.filter { $0.summary.contains(String(sha.prefix(12))) && $0.summary.contains("rewritten-main hold stood") }.count == 1, "\(sha)")
        }
        // Again: nothing new to tell.
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.alerts().count == 3 && env.mark == "import: github")
        // trust-import now simply ends the plain mark (nothing to reset).
        try env.store.setLanding(.pr, engineMerge: false, companyId: env.company.id, owner: OwnerPrincipal.test)
        #expect(try RepoImport.trust(store: env.store, paths: env.paths, companyId: env.company.id, owner: .test) == "import: github")
        #expect(try env.mark == nil && env.main == good)

        // A hold followed by only trusted commits: the hold ends into the plain mark, no commit alerts.
        let quiet = try Env("Quiet")
        defer { quiet.server.stop() }
        try quiet.store.addTrustedLogin("alice", companyId: quiet.company.id, owner: OwnerPrincipal.test)
        let qrm = try quiet.remoteMain()
        try quiet.upstream.git(["commit", "-q", "--allow-empty", "--amend", "-m", "rewritten"])
        try quiet.upstream.push(force: true)
        #expect(try await qrm.fetch(companyId: quiet.company.id).rewound)
        try quiet.upstream.git(["reset", "-q", "--hard", quiet.base])
        let fine = try quiet.upstream.commit(["f.txt": "f\n"])
        quiet.says(fine, author: "alice", verified: true)
        try quiet.upstream.push(force: true)
        _ = try await qrm.fetch(companyId: quiet.company.id)
        #expect(try quiet.main == fine && quiet.mark == "import: github" && quiet.alerts().count == 1)
    }

    // MARK: Caps

    /// More than `maxCommits` new commits: nothing judged, marked or advanced; the owner told once. A fetch past the size cap is
    /// killed, nothing kept, the owner told once too.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func overCapNotifiesOwner() async throws {
        let env = try Env()
        defer { env.server.stop() }
        let tip = try Self.manyCommits(env, from: env.base)
        try env.upstream.push("refs/heads/main")
        let rm = try env.remoteMain()
        for _ in 0..<2 {
            do {
                _ = try await rm.fetch(companyId: env.company.id)
                Issue.record("judged over the commit cap")
            } catch let held as RemoteMain.Held {
                #expect(held.reason.contains("more than 500 new commits"), "\(held.reason)")
            }
        }
        #expect(try env.alerts().count == 1, "told once")
        #expect(try env.mark == nil && env.main == env.base, "nothing marked or advanced")
        #expect(try env.remoteRef.isEmpty, "Ruling 42: the hold leaves refs/brahma/remote/main where it was")
        #expect(!env.github.requests.contains { $0.contains("/commits/") }, "nothing judged")
        _ = tip

        // The size cap (a fresh company): killed, nothing kept or advanced, the owner told once.
        let big = try Env("Bigco")
        defer { big.server.stop() }
        var noise = Data(count: 3 << 20)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }   // incompressible
        try noise.write(to: big.upstream.work.appending(path: "big.bin"))
        try big.upstream.commit([:])
        try big.upstream.push()
        let small = try big.remoteMain(maxGrowth: 256 << 10)
        for _ in 0..<2 {
            do { _ = try await small.fetch(companyId: big.company.id); Issue.record("fetched past the size cap") } catch is RemoteMain.Held {}
        }
        #expect(try big.alerts().count == 1 && big.main == big.base && big.mark == nil)
        #expect(try big.fx.git(["for-each-ref", "refs/brahma/remote/"]).isEmpty)
    }

    /// 501 commits on the upstream's main in one fast-import stream, from `from`; returns the new tip.
    static func manyCommits(_ env: Env, from: String) throws -> String {
        var stream = ""
        for i in 0...RemoteMain.maxCommits {
            let message = "c\(i)"
            stream += "commit refs/heads/main\ncommitter T <t@example.com> \(1_800_000_000 + i) +0000\ndata \(message.utf8.count)\n\(message)\n"
            if i == 0 { stream += "from \(from)\n" }
            stream += "M 644 inline n.txt\ndata \(String(i).utf8.count)\n\(i)\n\n"
        }
        let input = try tempDir().appending(path: "stream")
        try stream.write(to: input, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-C", env.upstream.work.path, "fast-import", "--quiet", "--force"]
        var e = ProcessInfo.processInfo.environment
        e["GIT_CONFIG_GLOBAL"] = "/dev/null"
        p.environment = e
        p.standardInput = try FileHandle(forReadingFrom: input)
        try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
        #expect(p.terminationStatus == 0)
        return try env.upstream.git(["rev-parse", "refs/heads/main"])
    }

    /// Fix round 1: a rewritten remote main that also brings more than `maxCommits` commits is still marked and the owner told —
    /// the rewrite is judged before the cap; the remote ref and local main stay.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func rewoundPastTheCapStillMarks() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.upstream.git(["commit", "-q", "--allow-empty", "--amend", "-m", "rewritten"])
        let rewritten = try env.upstream.git(["rev-parse", "HEAD"])
        let tip = try Self.manyCommits(env, from: rewritten)
        try env.upstream.push("refs/heads/main", force: true)
        let rm = try env.remoteMain()
        let fetched = try await rm.fetch(companyId: env.company.id)
        #expect(fetched.rewound && fetched.newTip == tip && fetched.commits.isEmpty)
        #expect(try env.mark == "import: github (main rewritten at \(tip) from \(env.base))", "marked although over the cap")
        #expect(try env.alerts().count == 1 && env.alerts().first?.summary.contains("was rewritten") == true)
        #expect(try env.main == env.base && env.remoteRef.isEmpty)
    }

    /// Ruling X8-39: past the absolute cap on the repository's objects the fetch refuses before git starts; the owner is told once.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func repositoryFullRefusesAndAlertsOnce() async throws {
        let env = try Env()
        defer { env.server.stop() }
        var fetcher = GitFetch(runner: LivePushRunner(), tempRoot: env.paths.home.appending(path: "tmp"))
        fetcher.loopbackRemote = env.server.base
        fetcher.maxRepositoryBytes = 1
        let value = env.token
        let rm = RemoteMain(store: env.store, paths: env.paths, github: env.github, repo: { _ in Self.repo },
                            token: { _ in try #require(TokenHandle(value: value)) }, fetcher: fetcher, blocking: Blocking())
        for _ in 0..<2 {
            do { _ = try await rm.fetch(companyId: env.company.id); Issue.record("fetched past the absolute cap") } catch let held as RemoteMain.Held {
                #expect(held.reason.contains("Brahma fetches no more"))
            }
        }
        #expect(try env.alerts().count == 1)
        #expect(env.server.counts.authorized == 0, "no request reached the server")
        // Fix round 1: once the owner has settled the card, a recurrence alerts again.
        let settled = try #require(try env.alerts().first)
        _ = try env.store.acknowledge(askId: settled.id, owner: .test)
        do { _ = try await rm.fetch(companyId: env.company.id); Issue.record("fetched past the absolute cap") } catch is RemoteMain.Held {}
        #expect(try env.alerts().count == 2, "told again after the owner settled the first")
    }

    // MARK: Inert content (S)

    /// A fetched `.gitattributes` naming a filter and a `.gitmodules` with a submodule never run anything — not in the fetch
    /// (even with an engine environment whose home config defines the filter and recursion), not when local `main` and its root
    /// checkout follow, not in a verification checkout. Positive control: plain git with that home runs both.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func fetchedAttributesAndModulesInert() async throws {
        let env = try Env()
        defer { env.server.stop() }
        let marks = try tempDir()
        let marker = marks.appending(path: "filter-ran")
        let filter = try FakeTools.script("brahma-test-evil-filter-\(UUID().uuidString.prefix(8))", "#!/bin/sh\necho ran >> '\(marker.path)'\ncat\n")
        // The submodule's source: a local repository.
        let sub = try tempDir().appending(path: "subsrc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try GitFixture.plainGit(["init", "-q", "--template=", "--initial-branch=main"], in: sub)
        try "inside\n".write(to: sub.appending(path: "inside.txt"), atomically: true, encoding: .utf8)
        try GitFixture.plainGit(["add", "-A"], in: sub); try GitFixture.plainGit(["commit", "-q", "-m", "sub"], in: sub)
        let subSHA = try GitFixture.plainGit(["rev-parse", "HEAD"], in: sub)
        // The planted commit: a real gitlink (the submodule checked out in the upstream's work tree, so `add -A` records it at
        // `subSHA`; a bare `update-index --cacheinfo` entry would be dropped by `add -A` as a path that is not there).
        _ = try GitFixture.plainGit(["clone", "-q", sub.path, env.upstream.work.appending(path: "sub").path], in: env.upstream.work)
        let tip = try env.upstream.commit([".gitattributes": "* filter=evil\n", ".gitmodules": "[submodule \"sub\"]\n\tpath = sub\n\turl = \(sub.path)\n",
                                           "code.txt": "data\n"])
        #expect(try env.upstream.git(["ls-tree", tip, "sub"]).hasPrefix("160000 commit \(subSHA)"), "the gitlink is in the planted commit")
        try env.upstream.push()
        // A hostile home: its config defines the filter and asks for submodule recursion over any protocol.
        let home = try tempDir().appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let config = "[filter \"evil\"]\n\tsmudge = \(filter.path)\n\tclean = \(filter.path)\n\trequired = true\n"
            + "[submodule]\n\trecurse = true\n[protocol]\n\tallow = always\n[protocol \"file\"]\n\tallow = always\n[core]\n\tattributesFile = \(home.path)/attrs\n"
        try config.write(to: home.appending(path: ".gitconfig"), atomically: true, encoding: .utf8)
        try "* filter=evil\n".write(to: home.appending(path: "attrs"), atomically: true, encoding: .utf8)
        let hostile = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin", "HOME": home.path, "XDG_CONFIG_HOME": home.path,
                       "GIT_CONFIG_GLOBAL": home.appending(path: ".gitconfig").path]
        let rm = try env.remoteMain(engineEnvironment: hostile)
        let fetched = try await rm.fetch(companyId: env.company.id)
        #expect(fetched.newTip == tip && !fetched.rewound)
        #expect(try env.main == tip, "local main and its root checkout followed")
        #expect(FileManager.default.fileExists(atPath: env.fx.root.appending(path: "code.txt").path))
        // Verification: a run checkout of the fetched main.
        let run = try env.fx.ws.addRunWorktree(runId: "verify-\(UUID().uuidString.prefix(6))", commit: tip)
        #expect(FileManager.default.fileExists(atPath: run.appending(path: "code.txt").path))
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a filter ran")
        for dir in [env.fx.root, run] {
            let inside = dir.appending(path: "sub/inside.txt")
            #expect(!FileManager.default.fileExists(atPath: inside.path), "a submodule was cloned into \(dir.path)")
        }
        // Positive control: plain git with the hostile home runs the filter and recurses into the submodule.
        let control = try tempDir().appending(path: "control", directoryHint: .isDirectory)
        _ = try GitFixture.plainGit(["clone", "-q", "--recurse-submodules", env.upstream.bare.path, control.path], in: try tempDir(),
                                    env: ["HOME": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CONFIG_GLOBAL": home.appending(path: ".gitconfig").path])
        #expect(FileManager.default.fileExists(atPath: marker.path), "positive control: the filter runs for plain git")
        #expect(FileManager.default.fileExists(atPath: control.appending(path: "sub/inside.txt").path), "positive control: recursion")
    }

    // MARK: Judging

    /// Ruling 39: commits are judged parents first (`--topo-order --reverse`), never by the dates their authors set: a clean
    /// merge whose second parent is a commit signed by a listed login is trusted through (d) though its date is older.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func judgedParentsFirstNotByDate() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        try env.upstream.git(["checkout", "-q", "-b", "side"])
        let signed = try env.upstream.commit(["s.txt": "s\n"], date: "2040-01-01T00:00:00Z")
        env.says(signed, author: "alice", verified: true)
        try env.upstream.git(["checkout", "-q", "main"])
        try env.upstream.git(["merge", "-q", "--no-ff", "--no-edit", signed], env: ["GIT_COMMITTER_DATE": "2001-01-01T00:00:00Z"])
        let merge = try env.upstream.git(["rev-parse", "HEAD"])
        try env.upstream.push()
        let rm = try env.remoteMain()
        let fetched = try await rm.fetch(companyId: env.company.id)
        #expect(fetched.newTip == merge && Set(fetched.commits) == [merge, signed])
        #expect(try env.mark == nil, "the merge of the trusted tip and a trusted commit is trusted")
        #expect(try env.main == merge)
    }

    /// Route (b) end to end, scoped: only the associated PR's reviews and timeline are read; an approval at the merged head by a
    /// listed login trusts the PR's commits; the PR's unknown timeline event holds the fetch and tells the owner once; an
    /// unreadable timeline withholds trust (marked); another company's engine-landed head is no trust here.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func prRouteReadsOnlyItsPRAndFailsClosed() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        // A PR branch from the trusted tip, approved by alice at its head, merged with a merge commit.
        try env.upstream.git(["checkout", "-q", "-b", "feature"])
        let c1 = try env.upstream.commit(["f.txt": "1\n"], message: "mallory 1")
        let head = try env.upstream.commit(["f.txt": "2\n"], message: "mallory 2")
        try env.upstream.git(["checkout", "-q", "main"])
        try env.upstream.git(["merge", "-q", "--no-ff", "--no-edit", head])
        let merge = try env.upstream.git(["rev-parse", "HEAD"])
        try env.upstream.push()
        env.github.update(Self.repo) { r in
            r.pulls.append(FakeGitHub.PullRequest(number: 7, head: "feature", headSHA: head, base: "main", baseSHA: env.base, state: "closed",
                                                  merged: true, reviews: [FakeGitHub.Review(user: "Alice", state: "APPROVED", commitId: head)],
                                                  mergeCommitSHA: merge, mergedAt: Date(), commits: [c1, head]))
            // Another PR the commits are not in.
            r.pulls.append(FakeGitHub.PullRequest(number: 8, head: "other", headSHA: String(repeating: "9", count: 40), base: "main", baseSHA: env.base))
        }
        // Another company's merged landing whose pushed commit is this head: no trust here.
        let other = try env.store.createCompany(name: "Other", goal: "g", workspacesRoot: env.paths.workspaces)
        let item = try env.store.createWorkItem(companyId: other.id, by: .owner, draft: WorkItemDraft(type: .task, title: "x"))
        try env.store.upsertPRLanding(PRLanding(itemId: item.id, companyId: other.id, branch: "brahma/x", pushedSHA: head, state: .merged,
                                                updatedAt: Date()))
        #expect(try env.store.engineLandings(companyId: env.company.id).isEmpty)
        // The timeline holds an event Brahma does not know: held, told once, nothing marked or advanced — even for a commit
        // route (a) trusts by itself (the PR's head here, signed by alice).
        env.says(head, author: "alice", verified: true)
        env.github.update(Self.repo) { r in r.pulls[0].timelineEvents = [GitHubTimelineEvent(event: "brand_new_event", createdAt: Date())] }
        let rm = try env.remoteMain()
        for _ in 0..<2 {
            do { _ = try await rm.fetch(companyId: env.company.id); Issue.record("an unknown event did not hold") } catch let held as RemoteMain.Held {
                #expect(held.reason.contains("brand_new_event"))
            }
        }
        #expect(try env.alerts().count == 1 && env.mark == nil && env.main == env.base)
        #expect(try env.remoteRef.isEmpty, "Ruling 42: the hold leaves refs/brahma/remote/main where it was")
        // Known events only: trusted through the approval.
        env.github.update(Self.repo) { r in r.pulls[0].timelineEvents = [GitHubTimelineEvent(event: "reviewed", createdAt: Date())] }
        let ok = try await rm.fetch(companyId: env.company.id)
        #expect(try ok.newTip == merge && env.mark == nil && env.main == merge)
        #expect(try env.remoteRef.hasPrefix(merge), "judged: the remote ref follows")
        let reads = env.github.requests.filter { $0.contains("/reviews") || $0.contains("/timeline") }
        #expect(!reads.isEmpty && reads.allSatisfy { $0.contains("/pulls/7/") || $0.contains("/issues/7/") }, "\(reads)")

        // A second PR the same way, but its timeline cannot be read: no approval counts, the company is marked.
        try env.upstream.git(["checkout", "-q", "-b", "feature2"])
        let head2 = try env.upstream.commit(["g.txt": "1\n"], message: "mallory 3")
        try env.upstream.git(["checkout", "-q", "main"])
        try env.upstream.git(["merge", "-q", "--no-ff", "--no-edit", head2])
        let merge2 = try env.upstream.git(["rev-parse", "HEAD"])
        try env.upstream.push()
        env.github.update(Self.repo) { r in
            r.pulls.append(FakeGitHub.PullRequest(number: 9, head: "feature2", headSHA: head2, base: "main", baseSHA: merge, state: "closed",
                                                  merged: true, reviews: [FakeGitHub.Review(user: "alice", state: "APPROVED", commitId: head2)],
                                                  mergeCommitSHA: merge2, mergedAt: Date(), commits: [head2]))
        }
        env.github.timelineUnreadable = true
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.mark == "import: github", "an unreadable timeline is no approval")
        #expect(try env.main == merge2, "the import's rule: main follows, the company marked")
    }

    /// One fetch per company at a time: a second `fetch` while one is in flight throws `Held` at once (callers retry), and the
    /// first finishes normally.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func oneFetchPerCompanyAtATime() async throws {
        let env = try Env()
        defer { env.server.stop() }
        let next = try env.upstream.commit(["n.txt": "n\n"])
        try env.upstream.push()
        let rm = try env.remoteMain()
        // The first fetch parks inside its GitHub read (logged before the hook runs) until released.
        let release = DispatchSemaphore(value: 0)
        let github = env.github
        github.onRequest { line in
            guard line == "GET /repos/acme/app" else { return }
            github.onRequest(nil)
            release.wait()
        }
        let companyId = env.company.id
        let first = Task { try await rm.fetch(companyId: companyId) }
        while !github.requests.contains("GET /repos/acme/app") { try await Task.sleep(for: .milliseconds(10)) }
        do {
            _ = try await rm.fetch(companyId: env.company.id)
            Issue.record("a second fetch ran alongside the first")
        } catch let held as RemoteMain.Held {
            #expect(held.reason.contains("already running"), "\(held.reason)")
        }
        release.signal()
        let fetched = try await first.value
        #expect(fetched.newTip == next && !fetched.rewound)
        // Done: the next fetch runs.
        let again = try await rm.fetch(companyId: env.company.id)
        #expect(again.commits.isEmpty && again.newTip == next)
    }

    /// Ruling 42 (I1), isolated: ONE commit, signed by a listed login (route (a) trusts it by itself), whose merged PR has a
    /// timeline event Brahma does not know — the fetch holds, the owner is told once, and `refs/brahma/remote/main` and local
    /// main stay where they were; the commit's objects are in the store but no ref names them.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func unknownEventHoldsARouteASignedCommitAndLeavesTheRef() async throws {
        let env = try Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        // A first judged fetch so the remote ref has a value to keep.
        let first = try env.upstream.commit(["a.txt": "a\n"])
        env.says(first, author: "alice", verified: true)
        try env.upstream.push()
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.remoteRef.hasPrefix(first) && env.main == first)
        // The signed commit, pushed straight to main, and a merged PR GitHub associates with it carrying an unknown event.
        let signed = try env.upstream.commit(["b.txt": "b\n"])
        env.says(signed, author: "alice", verified: true)
        try env.upstream.push()
        env.github.update(Self.repo) { r in
            r.pulls.append(FakeGitHub.PullRequest(number: 3, head: "feature", headSHA: signed, base: "main", baseSHA: first, state: "closed",
                                                  merged: true, mergeCommitSHA: signed, timelineEvents: [GitHubTimelineEvent(event: "never_seen_before", createdAt: Date())],
                                                  mergedAt: Date(), commits: [signed]))
        }
        for _ in 0..<2 {
            do { _ = try await rm.fetch(companyId: env.company.id); Issue.record("a route (a) commit under an unknown event advanced") } catch let held as RemoteMain.Held {
                #expect(held.reason.contains("never_seen_before"), "\(held.reason)")
            }
        }
        #expect(try env.alerts().count == 1 && env.mark == nil)
        #expect(try env.main == first && env.remoteRef.hasPrefix(first), "nothing moved")
        #expect(try env.fx.git(["cat-file", "-t", signed]) == "commit", "the objects came, unreferenced")
        #expect(try env.fx.git(["rev-list", "--all"]).split(separator: "\n").map(String.init).contains(signed) == false, "no ref reaches it")
    }

    /// Ruling 42 (I2): route (c) is this company's landing of exactly the PR's number whose pushed commit is the PR's head — in
    /// any state but abandoned/closedUpstream (the machine records `merged` only at its next poll): a landing still `open` in
    /// the database trusts the engine's own merged PR (an unverified author, no approval); a landing whose pushed commit is not
    /// the head trusts nothing.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func engineLandedRouteMatchesThisCompanysLandingByNumberAndHead() async throws {
        for matches in [true, false] {
            let env = try Env(matches ? "Match" : "Mismatch")
            defer { env.server.stop() }
            try env.upstream.git(["checkout", "-q", "-b", "brahma/x"])
            let head = try env.upstream.commit(["x.txt": "x\n"], message: "the engine's commit")
            try env.upstream.git(["checkout", "-q", "main"])
            try env.upstream.git(["merge", "-q", "--no-ff", "--no-edit", head])
            let merge = try env.upstream.git(["rev-parse", "HEAD"])
            try env.upstream.push()
            env.says(head, author: "mallory", verified: false)
            env.github.update(Self.repo) { r in
                r.pulls.append(FakeGitHub.PullRequest(number: 7, head: "brahma/x", headSHA: head, base: "main", baseSHA: env.base, state: "closed",
                                                      merged: true, mergeCommitSHA: merge, mergedAt: Date(), commits: [head]))
            }
            let item = try env.store.createWorkItem(companyId: env.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "x"))
            try env.store.upsertPRLanding(PRLanding(itemId: item.id, companyId: env.company.id, branch: "brahma/x",
                                                    pushedSHA: matches ? head : String(repeating: "f", count: 40), prNumber: 7, state: .open,
                                                    updatedAt: Date()))
            let rm = try env.remoteMain()
            let fetched = try await rm.fetch(companyId: env.company.id)
            #expect(fetched.newTip == merge)
            #expect(try env.mark == (matches ? nil : "import: github"), "matches \(matches)")
            #expect(try env.main == merge)
        }
    }

    // MARK: The completion proof's questions

    /// Task 5's seam: `isAncestor` answers false for a commit the repository does not have (never a throw); `parents` throws
    /// for one.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func ancestryAnswersForTheCompletionProof() async throws {
        let env = try Env()
        defer { env.server.stop() }
        let next = try env.upstream.commit(["n.txt": "n\n"])
        try env.upstream.push()
        let rm = try env.remoteMain()
        _ = try await rm.fetch(companyId: env.company.id)
        let missing = String(repeating: "e", count: 40)
        #expect(try await rm.isAncestor(env.base, of: next, companyId: env.company.id))
        #expect(try await !rm.isAncestor(next, of: env.base, companyId: env.company.id))
        #expect(try await !rm.isAncestor(missing, of: next, companyId: env.company.id))
        #expect(try await !rm.isAncestor(next, of: missing, companyId: env.company.id))
        #expect(try await !rm.isAncestor("HEAD", of: next, companyId: env.company.id), "only full SHAs")
        #expect(try await rm.parents(of: next, companyId: env.company.id) == [env.base])
        await #expect(throws: GitError.self) { _ = try await rm.parents(of: missing, companyId: env.company.id) }
    }
}

extension TrustListTests {
    /// Decision 18 end to end: a commit by a listed login with a verified signature is trusted (nothing marked); a commit GitHub
    /// says nothing trusted about marks the company `import: github` (never touching `importedFrom`), and local `main` follows
    /// it (the import's rule); a later trusted commit never lifts the mark.
    @Test(.tags(.process), .enabled(if: LoopbackGitServer.available))
    func untrustedCommitMarksImport() async throws {
        let env = try RemoteMainTests.Env()
        defer { env.server.stop() }
        try env.store.addTrustedLogin("alice", companyId: env.company.id, owner: OwnerPrincipal.test)
        let rm = try env.remoteMain()
        let signed = try env.upstream.commit(["a.txt": "a\n"])
        env.says(signed, author: "alice", verified: true)
        try env.upstream.push()
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.mark == nil && env.main == signed)
        // Forged: the author header says alice, GitHub could not verify it.
        let forged = try env.upstream.commit(["b.txt": "b\n"])
        env.says(forged, author: "alice", verified: false)
        try env.upstream.push()
        let fetched = try await rm.fetch(companyId: env.company.id)
        #expect(fetched.commits == [forged] && !fetched.rewound)
        #expect(try env.mark == "import: github")
        #expect(try env.store.company(id: env.company.id)?.importedFrom == nil)
        #expect(try env.main == forged)
        let later = try env.upstream.commit(["c.txt": "c\n"])
        env.says(later, author: "alice", verified: true)
        try env.upstream.push()
        _ = try await rm.fetch(companyId: env.company.id)
        #expect(try env.mark == "import: github", "only the owner's trust-import ends the mark")
    }
}
