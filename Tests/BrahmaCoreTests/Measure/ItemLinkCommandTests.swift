import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Runs the built `brahma` binary against a throwaway data home.
private func brahma(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// Plan X6a Task 2: `brahma items link <co> <KEY> regression-of|revert-of <TARGET>` (owner only).
@Suite(.scratch) struct ItemLinkCommandTests {
    @Test func linksAndRefusesInsideAgentTurn() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        let home = owner.url
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: home).status == 0)
        for title in ["Login", "Bug", "Revert"] {
            #expect(try brahma(["items", "add", "Acme", "--title", title], home: home).status == 0)
        }
        do {
            let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
            let target = try #require(try store.writer.read { db in try String.fetchOne(db, sql: "SELECT id FROM workItem WHERE key = 'ACME-1'") })
            let company = try #require(try store.writer.read { db in try String.fetchOne(db, sql: "SELECT companyId FROM workItem WHERE key = 'ACME-1'") })
            try MeasureFixtures.queueLand(store, companyId: company, itemId: target)
        }
        let ok = try brahma(["items", "link", "Acme", "ACME-2", "regression-of", "acme-1"], home: home)
        #expect(ok.status == 0, "\(ok.stderr)")
        #expect(ok.stdout == "ACME-2 regression-of ACME-1\n")
        #expect(try brahma(["items", "link", "Acme", "ACME-3", "revert-of", "ACME-1"], home: home).status == 0)
        let unlanded = try brahma(["items", "link", "Acme", "ACME-3", "revert-of", "ACME-2"], home: home)
        #expect(unlanded.status != 0)
        #expect(unlanded.stderr.contains("brahma: ACME-2 has not landed; only landed items can regress or be reverted"))
        let relation = try brahma(["items", "link", "Acme", "ACME-3", "fixes", "ACME-1"], home: home)
        #expect(relation.status != 0); #expect(relation.stderr.contains("unknown relation 'fixes'; use regression-of or revert-of"))
        let inside = try brahma(["items", "link", "Acme", "ACME-3", "regression-of", "ACME-1"], home: home, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(inside.status != 0)
        #expect(inside.stderr.contains("owner commands can't run inside an agent turn"))

        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let all = MeasureWindow(since: Date(timeIntervalSince1970: 0), until: Date().addingTimeInterval(3600))
        let regressions = try store.itemLinks(companyId: c.id, kind: .regressionOf, in: all)
        #expect(regressions.count == 1); #expect(regressions.first?.createdBy == "owner")
        #expect(try store.itemLinks(companyId: c.id, kind: .revertOf, in: all).count == 1)

        // Fix round 1, should-fix 2: the owner removes a link.
        let unlinkInside = try brahma(["items", "unlink", "Acme", "ACME-3", "revert-of", "ACME-1"], home: home, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(unlinkInside.status != 0)
        #expect(unlinkInside.stderr.contains("owner commands can't run inside an agent turn"))
        let unlinked = try brahma(["items", "unlink", "Acme", "ACME-3", "revert-of", "ACME-1"], home: home)
        #expect(unlinked.status == 0, "\(unlinked.stderr)")
        #expect(unlinked.stdout == "ACME-3 no longer revert-of ACME-1\n")
        #expect(try store.itemLinks(companyId: c.id, kind: .revertOf, in: all).isEmpty)
        let again = try brahma(["items", "unlink", "Acme", "ACME-3", "revert-of", "ACME-1"], home: home)
        #expect(again.status != 0); #expect(again.stderr.contains("brahma: no link ACME-3 revert-of ACME-1"))
    }
}
