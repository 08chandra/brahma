import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O post-merge ruling O-R1 (spec §18): what a restore does with Plan O's tables. The live pairing state wins (a revoked or
/// unpaired client never comes back); the call log, session taint and setting log are carried forward; the "what next" counter
/// keeps the higher count; the client-config acknowledgement stays the snapshot's (an older one only warns more).
@Suite(.scratch) struct OwnerClientRestoreTests {
    static func pair(_ store: Store, _ id: String, _ name: String, hash: String = String(repeating: "0", count: 64)) throws {
        try store.writer.write { db in
            try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES (?, ?, ?, CURRENT_TIMESTAMP)",
                           arguments: [id, name, hash])
        }
    }

    @Test func clientRevokedAfterSnapshotStaysRevokedAfterRestore() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        let service = env.service()
        try Self.pair(env.store, "a", "laptop")
        try Self.pair(env.store, "c", "old-phone")
        try env.store.writer.write { db in
            try db.execute(sql: "INSERT INTO nextRequestDay (companyId, day, count) VALUES (?, '2026-12-12', 2)", arguments: [acme.id])
            try db.execute(sql: "INSERT INTO clientConfigReview (companyId, reviewedCommit, reviewedAt) VALUES (?, 'old', CURRENT_TIMESTAMP)",
                           arguments: [acme.id])
        }
        let snapshot = try service.snapshot(reason: .manual)
        // Live, after the snapshot: `laptop` revoked, `old-phone` unpaired, `tablet` paired (its key-store token is live only),
        // a tainted session, calls, a setting change, more "what next" requests, a newer acknowledgement.
        try env.store.writer.write { db in
            try db.execute(sql: "UPDATE ownerClient SET revokedAt = CURRENT_TIMESTAMP, readsToday = 9 WHERE id = 'a'")
            try db.execute(sql: "DELETE FROM ownerClient WHERE id = 'c'")
        }
        try Self.pair(env.store, "b", "tablet", hash: String(repeating: "1", count: 64))
        try env.store.writer.write { db in
            try db.execute(sql: "INSERT INTO ownerClientSession (clientId, pid, startedAt, tainted, taintSource) VALUES ('b', 7, CURRENT_TIMESTAMP, 1, 'read agent text')")
            try db.execute(sql: "INSERT INTO ownerClientCall (clientId, companyId, tool, outcome, createdAt) VALUES ('a', ?, 'status', 'ok', CURRENT_TIMESTAMP)",
                           arguments: [acme.id])
            try db.execute(sql: "INSERT INTO ownerSettingChange (companyId, kind, fromValue, toValue, createdAt) VALUES (?, 'autonomy', 'auto', 'ask', CURRENT_TIMESTAMP)",
                           arguments: [acme.id])
            try db.execute(sql: "UPDATE nextRequestDay SET count = 5 WHERE companyId = ?", arguments: [acme.id])
            try db.execute(sql: "UPDATE clientConfigReview SET reviewedCommit = 'new' WHERE companyId = ?", arguments: [acme.id])
        }
        try env.store.close()
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        try restored.writer.read { db in
            let clients = try Row.fetchAll(db, sql: "SELECT id, revokedAt, tokenHash, readsToday FROM ownerClient ORDER BY id")
            #expect(clients.map { $0["id"] as String } == ["a", "b"], "an unpaired client came back, or a new pairing was lost")
            #expect((clients[0]["revokedAt"] as Date?) != nil, "a client revoked after the snapshot is paired again")
            #expect(clients[0]["readsToday"] as Int == 9)
            #expect(clients[1]["tokenHash"] as String == String(repeating: "1", count: 64))
            #expect(try Bool.fetchOne(db, sql: "SELECT tainted FROM ownerClientSession WHERE clientId = 'b'") == true)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerClientCall WHERE clientId = 'a'") == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerSettingChange WHERE companyId = ?", arguments: [acme.id]) == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT count FROM nextRequestDay WHERE companyId = ?", arguments: [acme.id]) == 5)
            #expect(try String.fetchOne(db, sql: "SELECT reviewedCommit FROM clientConfigReview WHERE companyId = ?", arguments: [acme.id]) == "old",
                    "the acknowledgement is the snapshot's: an older one only warns more")
        }
    }

    /// The live database unreadable: no pairing can be checked, so every client is revoked and every session marked tainted.
    @Test func unreadableLiveRevokesEveryClient() throws {
        let queue = try DatabaseQueue()
        try Migrations.migrator().migrate(queue)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES ('a', 'laptop', ?, CURRENT_TIMESTAMP)",
                           arguments: [String(repeating: "0", count: 64)])
            try db.execute(sql: "INSERT INTO ownerClientSession (clientId, pid, startedAt) VALUES ('a', 1, CURRENT_TIMESTAMP)")
            _ = try RestoreCarry.apply(.unreadable("corrupt"), to: db, snapshot: "s", now: Date())
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerClient WHERE revokedAt IS NULL") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerClientSession WHERE tainted = 0") == 0)
        }
    }
}
