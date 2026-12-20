import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `EngineNameLandingTests`, with a git that fails or hangs (`CheckPinTests.standIn`; process tier).
@Suite(.scratch, .processTier) struct EngineNameLandingProcessTests {
    /// The lines of the owner's alert, as a shell runs them in the main checkout, in its order: no hook runs, and the planted
    /// files are gone. `path`: what `main` tracks. The adopt is the store's, with the arguments the line has.
    @Test(arguments: [".brahma/hooks/pre-commit", ".BRAHMA/hooks/post-checkout", ".bra\u{200C}hma/hooks/post-checkout"])
    func theAlertsLinesTakeItOut(_ path: String) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let old = try t.landedByAnOlderEngine(m, path: path), name = try #require(path.split(separator: "/").first.map(String.init))
        let file = m.root.appending(path: path)
        m.store.alertMainTracksEngineNames(try m.ws.engineNames(trackedBy: old), commit: old, company: m.company, now: m.now)
        let alert = try #require(try t.alerts(m).first { $0.contains("main at \(old.prefix(7)) has ") })
        let lines = alert.split(separator: "\n").map(String.init).filter { $0.hasPrefix("git ") || $0.hasPrefix("brahma ") }
        let word = name == ".brahma" || name == ".BRAHMA" ? name : "'\(name)'"
        #expect(lines.prefix(2) == ["git -c core.hooksPath=/dev/null switch -c take-out", "git -c core.hooksPath=/dev/null rm -r --cached -- \(word)"])
        #expect(lines.suffix(2) == ["brahma merge adopt-main \(m.company.slug) take-out", "git -c core.hooksPath=/dev/null switch main"] && lines.count == 5, "\(lines)")
        // Hooks that would run as the owner, where the repository's config says; the engine itself is only run without them.
        let ran = try tempDir().appending(path: "ran")
        let hooks = try FakeTools.bin(Dictionary(uniqueKeysWithValues: ["post-checkout", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
                                                                        "post-index-change", "reference-transaction"].map { ($0, "echo \($0) >> '\(ran.path)'") }))
        for line in lines {
            if line.hasPrefix("brahma ") {
                let words = line.split(separator: " ").map(String.init)
                #expect(Array(words.prefix(4)) == ["brahma", "merge", "adopt-main", m.company.slug])
                try m.store.adoptMain(companyId: m.company.id, commit: words[4], now: m.now, owner: .test)
                continue
            }
            // Through an alias: a real shell reads the line, in the checkout, with the fixture's identity and nothing of the user's.
            try f.git(["config", "core.hooksPath", hooks.path])
            try GitFixture.plainGit(["-c", "alias.line=!\(line)", "line"], in: m.root)
            try f.git(["config", "--unset", "core.hooksPath"])
        }
        #expect(!FileManager.default.fileExists(atPath: ran.path), "a hook ran")
        #expect(try t.main(m) != old && f.git(["rev-parse", "main"]) == f.git(["rev-parse", "HEAD"]))
        if path.hasSuffix("pre-commit") {
            #expect(try String(contentsOf: file, encoding: .utf8) == CompanyHooks.preCommit)
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        let left = try m.ws.engineNames(trackedBy: t.main(m))
        #expect(try left.isEmpty && !m.ws.isDirty(in: m.root))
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
