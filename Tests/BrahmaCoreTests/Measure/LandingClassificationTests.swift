import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 6 (unit tier): the landing audit's classification of first-parent `main` commits against store records, the
/// commits given as values (no git).
@Suite(.scratch) struct LandingClassificationTests {
    private func commit(_ sha: String, _ subject: String = "work", root: Bool = false) -> LandingAudit.Commit {
        LandingAudit.Commit(sha: sha, isRoot: root, subject: subject)
    }

    private func sha(_ c: Character) -> String { String(repeating: c, count: 40) }

    @Test func batchOfThreeAllVerified() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let (b, x, y, z) = (sha("b"), sha("1"), sha("2"), sha("3"))
        try f.land(c, [try f.item(c), try f.item(c), try f.item(c)], at: MeasureFixtures.at(daysAgo: 2), chain: (b, [x, y, z]))
        // A batch that landed with no passed run verifies nothing.
        let e = sha("e")
        try f.land(c, [try f.item(c)], at: MeasureFixtures.at(daysAgo: 1), mainRun: .none, chain: (z, [e]))
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        #expect(records.verified == [x, y, z])
        let result = LandingAudit.classify([commit(e), commit(z), commit(y), commit(x), commit(b, root: true)], records: records)
        #expect(result.commits == 5)
        #expect(result.verified == 3)
        #expect(result.imported == [String(b.prefix(12))])
        #expect(result.unverified == ["\(e.prefix(12)) work"])
        #expect(result.truncatedAt == nil)
    }

    /// T5–T8 fix round 1 (MUST 1): the owner's acceptances are matched by their full commit id (`mainAcceptance`), never by a
    /// prefix; the engine's re-affirmation is not one.
    @Test func ownerAcceptClassified() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let (adopted, accepted, engine) = (sha("a"), sha("c"), sha("e"))
        for (commit, kind, actor) in [(adopted, "adopted", "owner"), (accepted, "accepted", "owner"), (engine, "adopted", "engine")] {
            try f.exec("INSERT INTO mainAcceptance (companyId, \"commit\", kind, actor, createdAt) VALUES (?, ?, ?, ?, ?)",
                       [c, commit, kind, actor, MeasureFixtures.now])
        }
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        #expect(records.accepted == [adopted, accepted])
        // A commit that only shares the accepted commit's first 7 (or 39) hex digits is not it.
        let lookalike = String(accepted.prefix(39)) + "d"
        let result = LandingAudit.classify([commit(lookalike), commit(accepted), commit(adopted), commit(engine)], records: records)
        #expect(result.ownerAccepted == [String(accepted.prefix(12)), String(adopted.prefix(12))])
        #expect(result.unverified.count == 2)
        #expect(result.unverified.first?.hasPrefix(String(lookalike.prefix(12))) == true)
    }

    /// Activity rows from before `mainAcceptance` (short ids only) count only when owner-written: no agent, no turn, the
    /// writer's kind, the exact text, and older than `linksSince`. Which commit a short id names is `run`'s (git) job.
    @Test func legacyShortIdsOnlyFromOwnerRows() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.exec("UPDATE measureMeta SET value = ? WHERE key = 'linksSince'", [String(MeasureFixtures.now.timeIntervalSince1970)])
        let old = MeasureFixtures.at(daysAgo: 30)
        let rows: [(String, String, String?, Date)] = [
            ("merge", "main adopted at 1111111 by the owner", nil, old),
            ("work", "the owner accepted refs/brahma/quarantine/x (999999999999) into main at 2222222 (A-3 was approved earlier)", nil, old),
            ("merge", "main adopted at 3333333 by the engine", nil, old),
            ("merge", "main adopted at 4444444 by the owner", "a1", old),          // an agent's row
            ("work", "main adopted at 5555555 by the owner", nil, old),            // the wrong kind
            ("merge", "main adopted at 6666666 by the owner", nil, MeasureFixtures.now.addingTimeInterval(60)),   // after the table
        ]
        for (kind, text, agent, at) in rows {
            try f.exec("INSERT INTO activityEvent (companyId, agentId, kind, text, createdAt) VALUES (?, ?, ?, ?, ?)", [c, agent, kind, text, at])
        }
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        #expect(records.legacyShort == ["1111111", "2222222"])
        #expect(records.accepted.isEmpty)
        var resolved = records
        resolved.legacyResolved = [String(repeating: "1", count: 40)]
        let result = LandingAudit.classify([commit(String(repeating: "1", count: 40))], records: resolved)
        #expect(result.ownerAcceptedShortId == [String(repeating: "1", count: 12)])
        #expect(result.summary.first == "landings verified: none to verify (0/0); owner-accepted 1 (1 by short id); imported 0")
    }

    @Test func importCommitClassified() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let imported = sha("f")
        try f.exec("UPDATE company SET importedCommit = ? WHERE id = ?", [imported, c])
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        #expect(records.imported == imported)
        // The walk stops at the imported commit: older history is the import's.
        let result = LandingAudit.classify([commit(sha("1")), commit(imported), commit(sha("0"), root: true)], records: records)
        #expect(result.commits == 2)
        #expect(result.imported == [String(imported.prefix(12))])
        #expect(result.unverified.count == 1)
    }

    @Test func outsideCommitIsUnverified() {
        let records = LandingAudit.Records(verified: [sha("1")], accepted: [], imported: nil, restores: [])
        let result = LandingAudit.classify([commit(sha("2"), "hand-made fix"), commit(sha("1")), commit(sha("0"), root: true)], records: records)
        #expect(result.unverified == ["\(sha("2").prefix(12)) hand-made fix"])
        #expect(result.summary == ["landings verified: 50.0% (1/2); owner-accepted 0; imported 1",
                                   "unverified: \(sha("2").prefix(12)) hand-made fix"])
        #expect(!result.passed)
        #expect(result.exitCode == 1)
    }

    @Test func restoreReported() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.exec("INSERT INTO restoreEpoch (id, companyId, mainCommit, listed, source, createdAt) VALUES ('r1', ?, ?, 1, 'backup', ?)",
                   [c, sha("7"), MeasureFixtures.now])
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        let result = LandingAudit.classify([commit(sha("0"), root: true)], records: records)
        #expect(result.historyChanged == [String(sha("7").prefix(12))])
        #expect(result.summary.contains("history changed by a restore: main moved back to \(sha("7").prefix(12))"))
        #expect(result.passed)
    }

    @Test func boundStated() {
        let records = LandingAudit.Records(verified: [sha("1"), sha("2")], accepted: [], imported: nil, restores: [])
        let result = LandingAudit.classify([commit(sha("2")), commit(sha("1"))], records: records, truncatedAt: 2)
        #expect(result.truncatedAt == 2)
        #expect(result.exitCode == 3, "a truncated walk with nothing unverified is its own status")
        #expect(result.summary.contains("stopped at 2 commits (the audit's bound); older history not read"))
        #expect(result.summary.first == "landings verified: 100.0% (2/2); owner-accepted 0; imported 0")
    }
}
