import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a T5–T8 fix round 1 (MUST 1): adopting or accepting `main` records the full commit id in `mainAcceptance`, in the
/// same transaction as the record; the landing audit matches it exactly.
@Suite(.scratch, .serialized) struct MainAcceptanceRecordTests {
    @Test func adoptRecordsTheFullCommit() throws {
        let m = try MergeFixture()
        try m.exec("UPDATE company SET mainCommit = NULL WHERE id = ?", [m.company.id])
        let f = GitFixture(existing: m.root)
        try f.write("owner.txt", "the owner's own fix\n")
        try f.git(["add", "-A", "--", "owner.txt"])
        try f.git(["commit", "--quiet", "-m", "made by the owner"])
        let moved = try f.git(["rev-parse", "refs/heads/main"])
        #expect(try m.store.adoptMain(companyId: m.company.id, now: m.now, owner: .test) == moved)
        let rows = try m.store.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT \"commit\", kind, actor FROM mainAcceptance WHERE companyId = ?", arguments: [m.company.id])
        }
        #expect(rows.count == 1)
        #expect(rows.first?["commit"] as String? == moved)
        #expect(rows.first?["kind"] as String? == "adopted")
        #expect(rows.first?["actor"] as String? == "owner")
        let audit = try LandingAudit.run(store: m.store, git: m.ws, companyId: m.company.id)
        #expect(audit.ownerAccepted.contains(String(moved.prefix(12))))
        #expect(audit.ownerAcceptedShortId.isEmpty)
    }

    /// `brahma main accept <ref>` writes its row beside its activity (by source: the quarantine flow needs an engine ask).
    @Test func acceptRecordsTheFullCommit() throws {
        let text = try String(contentsOf: EngineGitGuardTests.packageRoot.appending(path: "Sources/BrahmaCore/Store/Store+MainGuard.swift"),
                              encoding: .utf8)
        #expect(text.contains("try Self.recordMainAcceptance(db, companyId: companyId, commit: head, kind: \"accepted\", actor: \"owner\", now: now)"))
        #expect(text.contains("try Self.recordMainAcceptance(db, companyId: companyId, commit: target, kind: \"adopted\","))
    }
}
