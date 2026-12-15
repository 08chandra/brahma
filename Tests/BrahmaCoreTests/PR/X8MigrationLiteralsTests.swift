import CryptoKit
import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// DB-1's freeze rule, applied ahead of its lint to the Plan X8 migrations: a registered migration calls no live code (a
/// later change to that code would change what an old migration does on an old database). The X8 migrations use literals
/// and migration-local copies; these tests pin that the rewrite changed nothing a fresh or a legacy database ends up with.
@Suite(.scratch) struct X8MigrationLiteralsTests {
    /// The live names the X8 migrations used to call; none may appear in their code again.
    static let formerLiveCalls = ["LandingMode.", "Store.now", "IssueImport.canonicalOriginURL", "Store.flat"]

    @Test func x8MigrationsCallNoLiveCode() throws {
        let file = try #require(try EngineGitGuardTests.sources(under: "Sources/BrahmaCore/Store")
            .first { $0.path == "Sources/BrahmaCore/Store/Migrations+PR.swift" })
        let code = EngineGitGuardTests.code(file.text)
        for name in Self.formerLiveCalls {
            #expect(!code.contains(name), "Migrations+PR.swift still calls \(name)")
        }
    }

    /// The whole schema of a fresh database migrated through `"vX5-pr-14"`, and every row its migrations seed (the
    /// `grdb_migrations` list included), digested; pinned from the tree before the rewrite (later migrations add to it, so the
    /// pin stops at the last one rewritten).
    @Test func freshDatabaseSchemaAndRowsUnchanged() throws {
        let queue = try DatabaseQueue()
        try Migrations.migrator().migrate(queue, upTo: "vX5-pr-14")
        let dump = try queue.read { db -> String in
            var out = ""
            for row in try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name") {
                out += "\(row["type"] as String? ?? "")|\(row["name"] as String? ?? "")|\(row["tbl_name"] as String? ?? "")|\(row["sql"] as String? ?? "")\n"
            }
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
            for table in tables {
                out += "== \(table)\n"
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").map({ "\($0)" }).sorted() { out += row + "\n" }
            }
            return out
        }
        let digest = SHA256.hash(data: Data(dump.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.pinnedFreshDigest, "fresh database digest \(digest)")
    }
    /// Re-pinned at the merge of `main` (X8 final wave): DB-1's migrations (`vDB1-hot-indexes` and the lanes before it) now
    /// register before X8's (DB1-R16), so a database migrated up to `"vX5-pr-14"` also has them; `Migrations+PR.swift` itself
    /// is unchanged by the merge, and the schema golden's diff from `main` is the vX5-pr* objects only.
    static let pinnedFreshDigest = "539ab7c79d74a023f8407b0c11ec0bc28e60e069d202cb52cb2a2ebc264f08b5"

    /// The migration-local copies give exactly what the live functions gave when `"vX5-pr-9"` shipped.
    @Test func migrationLocalCopiesMatchTheLiveFunctions() {
        let urls = [
            "https://github.com/Acme/Repo/issues/7", "HTTPS://GitHub.com/acme/repo/issues/7", "https://github.com/a/b/issues/7#x",
            "https://linear.app/Acme/issue/ENG-1/Title", "not a url", "", "a:/b", "https://github.com", "x://", "https:/github.com/A/B",
            "https://GITHUB.com/Ü/Ö/issues/1", "file:///A/B/C",
        ]
        for url in urls { #expect(Migrations.x8CanonicalOriginURL(url) == IssueImport.canonicalOriginURL(url), "\(url)") }
        let texts = [
            "plain", "  two\nlines\r\nthree  ", "\u{1B}[31mred\u{07}", String(repeating: "é", count: 400), "tab\there\u{85}c1",
            String(repeating: "x", count: 300), String(repeating: "x", count: 301), "\u{7F}\u{9F}\u{A0}kept",
        ]
        for text in texts {
            #expect(Migrations.x8Flat(text, max: 300) == Store.flat(text, max: 300), "\(text)")
        }
        let now = Migrations.x8Now()
        #expect(Date.fromDatabaseValue(now.databaseValue) == now)
    }
}
