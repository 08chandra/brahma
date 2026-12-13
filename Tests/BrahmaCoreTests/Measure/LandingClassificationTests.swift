import Testing
import Foundation
import GRDB
@testable import BrahmaCore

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

    @Test func ownerAcceptClassified() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let (adopted, accepted, engine) = (sha("a"), sha("c"), sha("e"))
        for text in ["main adopted at \(adopted.prefix(7)) by the owner",
                     "the owner accepted refs/brahma/quarantine/x (\(sha("9").prefix(12))) into main at \(accepted.prefix(7))",
                     "main adopted at \(engine.prefix(7)) by the engine"] {
            try f.exec("INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES (?, 'merge', ?, ?)", [c, text, MeasureFixtures.now])
        }
        let records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        let result = LandingAudit.classify([commit(accepted), commit(adopted), commit(engine)], records: records)
        #expect(result.ownerAccepted == [String(accepted.prefix(12)), String(adopted.prefix(12))])
        // The engine's re-affirmation is not the owner's acceptance.
        #expect(result.unverified.count == 1)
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
        #expect(result.summary.contains("stopped at 2 commits (the audit's bound); older history not read"))
        #expect(result.summary.first == "landings verified: 100.0% (2/2); owner-accepted 0; imported 0")
    }
}
