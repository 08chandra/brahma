import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `EngineNameLandingTests`, with a git that fails or hangs (`CheckPinTests.standIn`; process tier).
@Suite(.scratch, .processTier) struct EngineNameLandingProcessTests {
    /// The alert about `main` at `old`, its lines run one after the other as a shell runs them when pasted in the main checkout;
    /// the adopt is the store's, with the arguments the line has. No line may fail, and no hook may run. Returns the lines.
    @discardableResult
    func paste(_ m: MergeFixture, _ old: String) throws -> [String] {
        let t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        m.store.alertMainTracksEngineNames(try m.ws.engineNames(trackedBy: old), commit: old, company: m.company, now: m.now)
        let alert = try #require(try t.alerts(m).first { $0.contains("main at \(old.prefix(7)) has ") })
        let lines = alert.split(separator: "\n").map(String.init).filter { $0.hasPrefix("git ") || $0.hasPrefix("brahma ") }
        // Hooks that would run as the owner, where the repository's config says; the engine itself is only run without them.
        let ran = try tempDir().appending(path: "ran")
        let hooks = try FakeTools.bin(Dictionary(uniqueKeysWithValues: ["post-checkout", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
                                                                        "post-index-change", "reference-transaction"].map { ($0, "echo \($0) >> '\(ran.path)'") }))
        for line in lines {
            if line.hasPrefix("brahma ") {
                let words = line.split(separator: " ").map(String.init)
                try #require(words.count == 5 && Array(words.prefix(4)) == ["brahma", "merge", "adopt-main", m.company.slug], "\(line)")
                try m.store.adoptMain(companyId: m.company.id, commit: words[4], now: m.now, owner: .test)
                continue
            }
            // Through an alias: a real shell reads the line, in the checkout, with the fixture's identity and nothing of the user's.
            try f.git(["config", "core.hooksPath", hooks.path])
            try GitFixture.plainGit(["-c", "alias.line=!\(line)", "line"], in: m.root)
            try f.git(["config", "--unset", "core.hooksPath"])
        }
        #expect(!FileManager.default.fileExists(atPath: ran.path), "a hook ran")
        return lines
    }

    /// The lines as they stand in the alert, in order, and the planted files are gone after them. `path`: what `main` tracks.
    @Test(arguments: [".brahma/hooks/pre-commit", ".BRAHMA/hooks/post-checkout", ".bra\u{200C}hma/hooks/post-checkout"])
    func theAlertsLinesTakeItOut(_ path: String) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let old = try t.landedByAnOlderEngine(m, path: path), name = try #require(path.split(separator: "/").first.map(String.init))
        let file = m.root.appending(path: path), word = name == ".brahma" || name == ".BRAHMA" ? name : "'\(name)'"
        let git = "git -c core.hooksPath=/dev/null", lines = try paste(m, old)
        #expect(lines == ["\(git) switch -c take-out main", "\(git) rm -r --cached --ignore-unmatch -- \(word)", "\(git) commit -m \"Take \(word == name ? name : Store.flat(name)) out\"",
                          "brahma merge adopt-main \(m.company.slug) take-out", "\(git) switch main"])
        #expect(try t.main(m) != old && f.git(["rev-parse", "main"]) == f.git(["rev-parse", "HEAD"]))
        if path.hasSuffix("pre-commit") {
            #expect(try String(contentsOf: file, encoding: .utf8) == CompanyHooks.preCommit)
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        let left = try m.ws.engineNames(trackedBy: t.main(m))
        #expect(try left.isEmpty && !m.ws.isDirty(in: m.root))
    }

    enum Root: CaseIterable, Sendable { case main, featureTracksIt, featureWithout, detachedWithout }

    /// Wherever the root stands, the lines take the folder out of `main` and nothing else: work that landed later stays in it,
    /// the owner's feature stays out of it.
    @Test(arguments: Root.allCases) func theAlertsLinesKeepLandedWork(_ root: Root) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let base = try t.main(m), bad = try t.landedByAnOlderEngine(m)
        try f.write("landed.txt", "landed later")
        try f.git(["add", "landed.txt"])
        try f.git(["commit", "--quiet", "-m", "landed later"])
        let old = try t.main(m)
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        if root != .main {
            try f.git(["switch", "--quiet", "-c", "feature", root == .featureTracksIt ? bad : base])
            try f.write("mine.txt", "the owner's")
            try f.git(["add", "mine.txt"])
            try f.git(["commit", "--quiet", "-m", "the owner's feature"])
            if root == .detachedWithout { try f.git(["switch", "--quiet", "--detach"]) }
        }
        try paste(m, old)
        let now = try t.main(m), left = try m.ws.engineNames(trackedBy: now)
        #expect(try f.git(["ls-tree", "--name-only", now]) == f.git(["ls-tree", "--name-only", old]).replacingOccurrences(of: ".brahma\n", with: ""))
        #expect(try left.isEmpty && m.ws.isAncestor(old, of: now) && t.company(m).mainCommit == now)
        #expect(try f.git(["ls-tree", "--name-only", now, "landed.txt", "mine.txt"]) == "landed.txt")
        #expect(try root == .main || f.git(["ls-tree", "--name-only", "feature", "mine.txt"]) == "mine.txt")
        #expect(!FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma/hooks/post-checkout").path))
    }

    /// The guard's restore took the names out of the index before the owner pastes the lines.
    @Test func theAlertsLinesWorkAfterARestore() throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let old = try t.landedByAnOlderEngine(m)
        try f.git(["commit", "--quiet", "--allow-empty", "-m", "foreign"])
        guard case .restored = try MainGuardTests().check(m) else { Issue.record("not restored"); return }
        #expect(try f.git(["ls-files", "--", ".brahma"]).isEmpty && t.isPlanted(.forced, m), "the fixture holds")
        try paste(m, old)
        let left = try m.ws.engineNames(trackedBy: t.main(m))
        #expect(try left.isEmpty && !t.isPlanted(.forced, m))
    }

    /// git that fails or hangs over the recorded head says nothing about it: nothing is adopted, and the next adopt finds the file.
    @Test(arguments: CheckPinTests.Fault.allCases, [false, true])
    func anAdoptWaitsForTheRecordedHead(_ fault: CheckPinTests.Fault, another: Bool) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let clean = try t.main(m), old = try t.landedByAnOlderEngine(m), target = another ? clean : nil
        try f.git(["rm", "-r", "--quiet", "--cached", "--", ".brahma"])
        try f.git(["commit", "--quiet", "-m", "mend on main"])
        let head = try t.main(m), seen = try tempDir().appending(path: "seen").path
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        let dir = try CheckPinTests.standIn(cases: "*\"\(old)\"*) echo x >> '\(seen)'; \(act);;")
        #expect(throws: (any Error).self) {
            try CheckPinTests().with(git: dir, m) { try m.store.adoptMain(companyId: m.company.id, commit: target, now: m.now, owner: .test) }
        }
        #expect(FileManager.default.fileExists(atPath: seen), "the fixture holds: git was asked")
        #expect(try t.company(m).mainCommit == old && t.main(m) == head && t.isPlanted(.forced, m))
        try m.store.adoptMain(companyId: m.company.id, commit: target, now: m.now, owner: .test)
        #expect(try !t.isPlanted(.forced, m))
    }

    /// git that fails or hangs over a candidate says nothing about it: its request goes back uncounted, as often as it happens,
    /// and the owner is told at the third. `after`: how many listings of the candidate go well first (the queue's own, then the
    /// two of the landing). In a process of its own: the queue's git runs on other threads.
    @Test(.tags(.process), arguments: CheckPinTests.Fault.allCases, 0...2)
    func aGitThatFailsIsNotTheItemsFault(_ fault: CheckPinTests.Fault, after: Int) async throws {
        await #expect(processExitsWith: .success) { [fault = fault.rawValue as String, after = after as Int] in
            let scope = ScratchScope()
            try await ScratchScope.$current.withValue(scope) {
                try await Self.faultyListing(try #require(CheckPinTests.Fault(rawValue: fault)), after: after)
            }
            await scope.runEndings()
            scope.finish()
        }
    }

    static func faultyListing(_ fault: CheckPinTests.Fault, after: Int) async throws {
        let m = try MergeFixture(), t = EngineNameLandingTests()
        let i = try await m.approved()
        let base = try t.main(m), claimed = try t.company(m), queue = t.queue(m)
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        let seen = try tempDir().appending(path: "seen").path
        let dir = try CheckPinTests.standIn(cases: "*\" ls-tree -z --name-only --full-tree \(base) \"*) ;; *\" ls-tree -z --name-only --full-tree \"*) "
            + "echo x >> '\(seen)'; if [ \"$(/usr/bin/wc -l < '\(seen)')\" -gt \(after) ]; then \(act); fi;;")
        m.store.gitTimeout.seconds = CheckPinTests.bound
        _ = try ToolPaths.install(forbiddenRoots: [], path: "\(dir):\(CheckPinTests.path)").get()
        for n in 1...MergeQueue.maxAttempts {
            try Data().write(to: URL(fileURLWithPath: seen))
            let out = try #require(await queue.runNextBatch(company: claimed))
            let r = try t.request(m, i)
            #expect(try String(contentsOfFile: seen, encoding: .utf8).count == 2 * (after + 1), "the batch got as far as that listing")
            #expect(try t.main(m) == base)
            #expect(out.requeued == [r.id] && out.bounced.isEmpty && out.failed.isEmpty && r.requeues == 0, "batch \(n): \(out)")
        }
        #expect(try t.alerts(m).filter { $0.contains("merges into main are held") }.count == 1)
        m.store.gitTimeout.seconds = GitCommand.timeout
        _ = try ToolPaths.install(forbiddenRoots: [], path: CheckPinTests.path).get()
        let out = try #require(await queue.runNextBatch(company: claimed))
        #expect(try out.merged == [t.request(m, i).id], "\(out)")
    }
}
