import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `EngineNameLandingTests`, with a git that fails or hangs (`CheckPinTests.standIn`; process tier).
@Suite(.scratch, .processTier) struct EngineNameLandingProcessTests {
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

    /// git that fails once over the repository's config says nothing about it: that call is refused, and the next one asks again. Taken for
    /// a verdict about the file, it would refuse every git of the company until the engine starts again.
    @Test func aGitThatFailsOverTheConfigIsAskedAgain() throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), head = try t.main(m), seen = try tempDir().appending(path: "seen").path
        let config = m.root.appending(path: ".git/config")
        // (Another file for the guard than the one it knows.)
        try (String(contentsOf: config, encoding: .utf8) + "\n").write(to: config, atomically: true, encoding: .utf8)
        let dir = try CheckPinTests.standIn(cases: "*\" config --file \"*\" --list \"*) echo x >> '\(seen)'; "
            + "[ \"$(/usr/bin/wc -l < '\(seen)')\" -gt 1 ] || { echo 'fatal: stand-in' >&2; exit 128; };;")
        let then = try CheckPinTests().with(git: dir, m) { () throws -> [String?] in
            #expect(throws: GitError.self) { try m.ws.head(of: GitWorkspace.mainRef) }
            return try [m.ws.head(of: GitWorkspace.mainRef), m.ws.head(of: GitWorkspace.mainRef)]
        }
        #expect(then == [head, head])
        #expect(try String(contentsOfFile: seen, encoding: .utf8) == "x\nx\n", "a good answer is remembered")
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
