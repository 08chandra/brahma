import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O0: the existing CLI output is frozen. `brahma status`, `brahma replay <co> INITE-1` and `brahma inbox <co>`
/// are pinned byte-for-byte against checked-in fixtures; `brahma doctor` is prefix-preserving (every fixture line still
/// present, in order; added lines allowed, O5's new items). The home is seeded through the CLI (as `seed-demo.sh` does for
/// Initech), then every stored time is pinned and the owner's time zone fixed, so the bytes do not depend on the clock.
/// `BRAHMA_UPDATE_FROZEN=1` rewrites the fixtures (only ever from `main`).
@Suite(.scratch) struct FrozenOutputGoldenTests {
    static let fixtures = planORepoRoot().appending(path: "Tests/BrahmaCoreTests/Fixtures/frozen")
    static let update = ProcessInfo.processInfo.environment["BRAHMA_UPDATE_FROZEN"] == "1"
    /// The fixed clock: every stored time becomes this instant plus the row's rowid in seconds.
    static let epoch = "2026-12-07 09:00:00"
    static let env = ["TZ": "UTC", "LANG": "en_US.UTF-8"]

    /// The seeded home, pinned. The returned URL is the test's temp root (`ownerPaths` gives the data home).
    static func seededHome() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let home = owner.url
        func run(_ args: [String], dev: Bool = false) throws {
            var e = env
            if dev { e["BRAHMA_DEV"] = "1" }
            let r = try planOBrahma(args, home: home, env: e)
            try #require(r.status == 0, "\(args): \(r.stderr)")
        }
        try run(["company", "create", "Initech", "--goal", "Build a habit tracker", "--agents", "12"])
        try run(["items", "add", "Initech", "--type", "epic", "--title", "Streaks", "--description", "Daily streak tracking"])
        try run(["items", "add", "Initech", "--type", "task", "--title", "Streak counter", "--parent", "INITE-1", "--tier", "s",
                 "--priority", "1", "--check", "test -f streak.txt", "--path", "streak.txt", "--description", "Count consecutive days"])
        try run(["items", "edit", "Initech", "INITE-1", "--status", "ready"])
        try run(["dev", "propose", "Initech", "--by", "cto", "--kind", "other", "--category", "pricing", "--title", "Freemium tier",
                 "--summary", "Free up to 3 habits"], dev: true)
        try run(["dev", "decide", "Initech", "A-1", "--by", "ceo", "--approve"], dev: true)
        try run(["dev", "propose", "Initech", "--by", "cto", "--kind", "architecture", "--title", "Stack: SwiftUI",
                 "--summary", "One app target"], dev: true)
        try pin(ownerPaths(home))
        return owner
    }

    /// Every `createdAt`, `updatedAt`, `at` and `startedAt` column becomes `epoch + rowid` seconds; the owner's zone is UTC.
    static func pin(_ paths: BrahmaPaths) throws {
        let queue = try DatabaseQueue(path: paths.database.path)
        try queue.write { db in
            for table in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'") {
                let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\"\(table)\")").map { $0["name"] as String }
                for column in columns where ["createdAt", "updatedAt", "at", "startedAt", "decidedAt", "proposedAt"].contains(column) {
                    try? db.execute(sql: """
                        UPDATE "\(table)" SET "\(column)" = strftime('%Y-%m-%d %H:%M:%f', '\(epoch)', '+' || rowid || ' seconds')
                        WHERE "\(column)" IS NOT NULL
                        """)
                }
            }
            try db.execute(sql: "UPDATE ownerSettings SET timeZone = 'UTC'")
        }
    }

    static func fixture(_ name: String) throws -> String {
        try String(contentsOf: fixtures.appending(path: name), encoding: .utf8)
    }

    static func record(_ name: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: fixtures.appending(path: name))
    }

    /// The output of `args` against the seeded home, compared byte for byte with `name` (or recorded).
    static func pinned(_ args: [String], _ name: String, home: URL) throws {
        let r = try planOBrahma(args, home: home, env: env)
        let text = "exit \(r.status)\n" + r.stdout
        if update { try record(name, text); return }
        let golden = try fixture(name)
        #expect(text == golden, "\(args) changed:\n--- golden\n\(golden)\n--- now\n\(text)")
    }

    @Test func statusIsByteIdentical() throws {
        let owner = try Self.seededHome()
        try Self.pinned(["status"], "status.txt", home: owner.url)
    }

    @Test func itemReplayIsByteIdentical() throws {
        let owner = try Self.seededHome()
        try Self.pinned(["replay", "Initech", "INITE-1"], "replay-INITE-1.txt", home: owner.url)
    }

    @Test func inboxIsByteIdentical() throws {
        let owner = try Self.seededHome()
        try Self.pinned(["inbox", "Initech"], "inbox.txt", home: owner.url)
        try Self.pinned(["inbox", "Initech", "--all"], "inbox-all.txt", home: owner.url)
    }

    /// Doctor may only add lines: every fixture line is still there, in order. The temp home's path is the one value that
    /// differs per run; it is written as `<home>` in the fixture (the only substitution).
    @Test func doctorKeepsEveryLineInOrder() throws {
        let owner = try Self.seededHome()
        let r = try planOBrahma(["doctor"], home: owner.url, env: Self.env)
        let home = ownerPaths(owner.url).home.path
        let text = "exit \(r.status)\n" + r.stdout.replacingOccurrences(of: home, with: "<home>")
            .replacingOccurrences(of: owner.url.path, with: "<root>")
        if Self.update { try Self.record("doctor.txt", text); return }
        let golden = try Self.fixture("doctor.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let now = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var at = 0
        for line in golden where !line.isEmpty {
            guard let found = now[at...].firstIndex(of: line) else {
                Issue.record("doctor lost or reordered the line: \(line)\n--- now\n\(text)")
                return
            }
            at = found + 1
        }
    }
}
