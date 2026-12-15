import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 4: exact-inverse revert detection over a real repository (git spawns: the plan's `.processTier`; this tree
/// has no tiers, Ruling X6a-R1). Each case has a pure sibling in `PatchIdPairingTests` (PatchIdPairingTests.swift).
@Suite(.scratch) struct RevertDetectorTests {
    /// A repository with a linear history; returns each commit's sha.
    private struct Repo {
        let fixture: GitFixture
        init() throws {
            fixture = try GitFixture(files: ["app.txt": "one\ntwo\nthree\n", "lib.txt": "a\nb\n"])
        }
        @discardableResult
        func commit(_ path: String, _ text: String, _ message: String) throws -> String {
            try fixture.write(path, text)
            try fixture.git(["add", "-A"]); try fixture.git(["commit", "-q", "-m", message])
            return try fixture.git(["rev-parse", "HEAD"])
        }
        func head() throws -> String { try fixture.git(["rev-parse", "HEAD"]) }
        var ws: GitWorkspace { GitWorkspace(root: fixture.root) }
    }

    private func range(_ key: String, _ base: String, _ merged: String, day: Double) -> LandedRange {
        LandedRange(itemId: key, key: key, base: base, merged: merged, landedAt: Date(timeIntervalSince1970: 1_780_000_000 + day * 86_400))
    }

    @Test func exactInverseFound() throws {
        let repo = try Repo()
        let b0 = try repo.head()
        let l = try repo.commit("app.txt", "one\nTWO\nthree\n", "L: change two")
        let other = try repo.commit("lib.txt", "a\nb\nc\n", "unrelated")
        let m = try repo.commit("app.txt", "one\ntwo\nthree\n", "M: revert L")
        let detector = RevertDetector(git: repo.ws)
        let (pairs, stopped) = try detector.inversePairs([range("L", b0, l, day: 0), range("X", l, other, day: 1), range("M", other, m, day: 2)])
        #expect(pairs.map(\.reverted) == ["L"]); #expect(pairs.map(\.by) == ["M"])
        #expect(stopped == nil)
    }

    @Test func partialRevertNotClaimed() throws {
        let repo = try Repo()
        let b0 = try repo.head()
        let l = try repo.commit("app.txt", "one\nTWO\nTHREE\n", "L: change two and three")
        let m = try repo.commit("app.txt", "one\ntwo\nTHREE\n", "M: undo only two")
        let (pairs, _) = try RevertDetector(git: repo.ws).inversePairs([range("L", b0, l, day: 0), range("M", l, m, day: 1)])
        #expect(pairs.isEmpty)
    }

    @Test func outsideFourteenDaysIgnored() throws {
        let repo = try Repo()
        let b0 = try repo.head()
        let l = try repo.commit("app.txt", "one\nTWO\nthree\n", "L")
        let m = try repo.commit("app.txt", "one\ntwo\nthree\n", "M: revert L, too late")
        let (late, _) = try RevertDetector(git: repo.ws).inversePairs([range("L", b0, l, day: 0), range("M", l, m, day: 14.5)])
        #expect(late.isEmpty)
        let (inTime, _) = try RevertDetector(git: repo.ws).inversePairs([range("L", b0, l, day: 0), range("M", l, m, day: 13.9)])
        #expect(inTime.map(\.reverted) == ["L"])
    }

    @Test func diffBoundStopsWithBasis() throws {
        let repo = try Repo()
        let b0 = try repo.head()
        let l = try repo.commit("app.txt", String(repeating: "x\n", count: 5000), "L: big")
        let tiny = RevertDetector.Limits(maxItems: 10, gitTimeout: 10, maxOutput: 1024)
        let (pairs, stopped) = try RevertDetector(git: repo.ws, limits: tiny).inversePairs([range("L", b0, l, day: 0)])
        #expect(pairs.isEmpty)
        #expect(stopped == "a diff over 1024 bytes")
    }

    /// X6a final review should-fix 4: `Measure.report` (what the MEASURE panel reloads) keeps the patch-ids it computed in the
    /// process's cache, by commit pair.
    @Test func reportFillsTheProcessCache() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let repo = try Repo()
        try f.exec("UPDATE company SET workspacePath = ? WHERE id = ?", [repo.fixture.root.path, c])
        let b0 = try repo.head()
        let l = try repo.commit("app.txt", "one\nTWO\nthree\n", "L: cache me \(UUID().uuidString)")
        try f.land(c, [try f.item(c)], at: MeasureFixtures.at(daysAgo: 3), chain: (b0, [l]))
        let key = try #require(PatchIdCache.key(from: b0, to: l))
        #expect(PatchIdCache.shared.lookup(key) == nil)
        let report = try Measure.report(store: f.store, companyId: c, window: MeasureFixtures.window, now: MeasureFixtures.now)
        #expect(try #require(report.metric(.revertRate)).denominator == 1)
        #expect(PatchIdCache.shared.lookup(key) != nil)
        #expect(PatchIdCache.shared.lookup(try #require(PatchIdCache.key(from: l, to: b0))) != nil)
    }
}
