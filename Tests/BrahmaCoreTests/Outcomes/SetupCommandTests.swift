import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O15 (spec §6.7, decision 9): `brahma setup`, run as the CLI. Six golden lines; --dismiss and --restore are
/// owner-shell only.
@Suite(.scratch) struct SetupCommandTests {
    static func home() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let made = try planOBrahma(["company", "create", "Acme", "--goal", "Build a habit app", "--agents", "0"], home: owner.url)
        try #require(made.status == 0, "\(made.stderr)")
        return owner
    }

    static let golden = """
        [done]   Goal           You                  Goal set
        [done]   Repo           Agents               Main has its first commit
        [next]   Team           You                  Hire the first agent
        [later]  First check    Agents               An agent sets the check
        [later]  First preview  Agents               An agent sets up the preview
        [later]  First deploy   You                  Set up hosting, then approve a deploy

        """

    @Test func sixLinesGolden() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["setup", "Acme"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        #expect(r.stdout == Self.golden, "\(r.stdout)")
    }

    @Test func dismissRestoreOwnerShellOnly() throws {
        let owner = try Self.home()
        for flag in ["--dismiss", "--restore"] {
            let refused = try planOBrahma(["setup", "Acme", flag], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
            #expect(refused.status != 0 && refused.stdout.isEmpty)
            #expect(refused.stderr.contains("owner commands can't run inside an agent turn"), "\(refused.stderr)")
        }
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        #expect(try store.setupCard(companyId: c.id).visibility == .full)
        let d = try planOBrahma(["setup", "Acme", "--dismiss"], home: owner.url)
        #expect(d.status == 0, "\(d.stderr)")
        #expect(d.stdout == "setup checklist hidden for acme; brahma setup acme --restore shows it again\n")
        #expect(try store.setupCard(companyId: c.id).visibility == .hidden)
        let r = try planOBrahma(["setup", "Acme", "--restore"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        #expect(try store.setupCard(companyId: c.id).visibility == .full)
        // The plain listing still prints while dismissed (it is not the card).
        _ = try planOBrahma(["setup", "Acme", "--dismiss"], home: owner.url)
        #expect(try planOBrahma(["setup", "Acme"], home: owner.url).stdout == Self.golden)
    }
}
