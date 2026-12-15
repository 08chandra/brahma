import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// X6a fix round 1, should-fix 5: the revert scan's bounds hold at the source. Git's output is read from a pipe and git is
/// killed past the cap; each call and the whole scan have a time limit. Spawns git (the plan's `.processTier`; Ruling X6a-R1).
@Suite(.scratch) struct RevertScanBoundsTests {
    /// A repository whose second commit adds a large file: its diff is megabytes long.
    private func bigRepo() throws -> (ws: GitWorkspace, base: String, big: String) {
        let fixture = try GitFixture(files: ["app.txt": "one\n"])
        let base = try fixture.git(["rev-parse", "HEAD"])
        try fixture.write("big.txt", (0..<200_000).map { "line \($0) of a large generated file\n" }.joined())
        try fixture.git(["add", "-A"]); try fixture.git(["commit", "-q", "-m", "big"])
        return (GitWorkspace(root: fixture.root), base, try fixture.git(["rev-parse", "HEAD"]))
    }

    private func range(_ key: String, _ base: String, _ merged: String) -> LandedRange {
        LandedRange(itemId: key, key: key, base: base, merged: merged, landedAt: Date(timeIntervalSince1970: 1_780_000_000))
    }

    @Test func outputCappedAtTheSource() throws {
        let repo = try bigRepo()
        let out = try repo.ws.main.runBounded(["diff", "--no-ext-diff", "--no-color", "--binary", repo.base, repo.big], maxOutput: 1000, timeout: 10)
        #expect(out.cut, "status \(out.status) bytes \(out.stdout.count) timedOut \(out.timedOut): \(out.stderr)")
        #expect(out.stdout.count == 1000)
        #expect(!out.timedOut)
        let whole = try repo.ws.main.runBounded(["diff", "--stat", "--no-color", repo.base, repo.big], maxOutput: 1 << 20, timeout: 10)
        #expect(!whole.cut); #expect(whole.status == 0); #expect(whole.text.contains("big.txt"))
    }

    @Test func realGitTimeoutStopsTheScan() throws {
        let repo = try bigRepo()
        let quick = RevertDetector.Limits(maxItems: 10, gitTimeout: 0.001, maxOutput: 64 << 20)
        let (pairs, stopped) = try RevertDetector(git: repo.ws, limits: quick).inversePairs([range("L", repo.base, repo.big)])
        #expect(pairs.isEmpty)
        #expect(stopped == "a git call over 0.001 s")
    }

    private struct Instant: PatchIdSource {
        func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? { "p" }
    }

    /// Counts the calls; throws for the pairs in `fail`.
    private final class Counting: PatchIdSource, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls = 0
        var fail: Set<String> = []
        var calls: Int { lock.withLock { _calls } }
        func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? {
            lock.withLock { _calls += 1 }
            if fail.contains("\(from)>\(to)") { throw RevertScanStop(bound: "a diff over 1 byte") }
            return to == from ? nil : "p-\(from.prefix(4))-\(to.prefix(4))"
        }
    }

    /// X6a final review should-fix 4: a second scan of the same landings (the panel's reload) runs no git. Only full commit
    /// ids are cached, and a stop is never cached.
    @Test func patchIdsCachedByCommitPair() throws {
        let sha = { (c: Character) in String(repeating: c, count: 40) }
        let ranges = [range("A", sha("a"), sha("b")), range("B", sha("b"), sha("c"))]
        let source = Counting(), cache = PatchIdCache()
        let detector = RevertDetector(source: CachedPatchIdSource(source: source, cache: cache))
        _ = try detector.inversePairs(ranges)
        #expect(source.calls == 4)
        #expect(cache.count == 4)
        _ = try detector.inversePairs(ranges)
        #expect(source.calls == 4, "the reload ran git again")
        // A short ref (it could move) is asked every time.
        _ = try detector.inversePairs([range("S", "main", sha("c"))])
        _ = try detector.inversePairs([range("S", "main", sha("c"))])
        #expect(source.calls == 8)
        // A stop is not cached: the next scan meets the bound again.
        source.fail = ["\(sha("d"))>\(sha("e"))"]
        let (_, first) = try detector.inversePairs([range("D", sha("d"), sha("e"))])
        let (_, second) = try detector.inversePairs([range("D", sha("d"), sha("e"))])
        #expect(first == "a diff over 1 byte"); #expect(second == "a diff over 1 byte")
        // Full at capacity: it starts over.
        let small = PatchIdCache(capacity: 2)
        small.insert("x", "1"); small.insert("y", "2"); small.insert("z", "3")
        #expect(small.count == 1)
    }

    @Test func totalBudgetStopsTheScan() throws {
        let ranges = [range("A", "a0", "a1"), range("B", "b0", "b1")]
        let spent = RevertDetector(source: Instant(), limits: .init(maxItems: 10, gitTimeout: 10, maxOutput: 1 << 20, totalTime: 0))
        let (pairs, stopped) = try spent.inversePairs(ranges)
        #expect(pairs.isEmpty)
        #expect(stopped == "the scan's 0 s budget")
        let (_, unbounded) = try RevertDetector(source: Instant()).inversePairs(ranges)
        #expect(unbounded == nil)
    }

    /// X6a re-review minor 3: once git has exited, what it wrote and nobody read yet is drained in full (one final read to end
    /// of file), never dropped; the cap still holds.
    @Test func finalDrainKeepsWhatGitWroteBeforeExiting() throws {
        let pipe = Pipe()
        let bytes = Data((0..<10_000).map { UInt8($0 % 251) })
        try pipe.fileHandleForWriting.write(contentsOf: bytes)
        try pipe.fileHandleForWriting.close()
        var data = Data("ab".utf8)
        let cut = GitCommand.drainRemaining(pipe.fileHandleForReading.fileDescriptor, into: &data, maxOutput: 1 << 20)
        #expect(!cut); #expect(data == Data("ab".utf8) + bytes)
        let capped = Pipe()
        try capped.fileHandleForWriting.write(contentsOf: bytes)
        try capped.fileHandleForWriting.close()
        var some = Data()
        #expect(GitCommand.drainRemaining(capped.fileHandleForReading.fileDescriptor, into: &some, maxOutput: 4000))
        #expect(some == bytes.prefix(4000))
        // Through git: a quick command's whole output, every time.
        let repo = try bigRepo()
        let whole = try repo.ws.main.runBounded(["diff", "--stat", "--no-color", repo.base, repo.big], maxOutput: 1 << 20, timeout: 10)
        for _ in 0..<20 {
            let again = try repo.ws.main.runBounded(["diff", "--stat", "--no-color", repo.base, repo.big], maxOutput: 1 << 20, timeout: 10)
            #expect(again.stdout == whole.stdout)
        }
    }
}
