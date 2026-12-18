import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `brahma` as the owner runs it, with the test home's file stores (never the Keychain).
private func issuesCLI(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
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

/// `brahma issues <company> trust|untrust|list` (Plan X8 Task 6, decision 18): the owner's trust list, owner shell only, and
/// no agent tool anywhere near it.
@Suite(.scratch) struct IssuesTrustCommandTests {
    /// An owner home with one company.
    static func home() throws -> (owner: OwnerTestHome, store: Store, company: Company) {
        let owner = try OwnerTestHome()
        let paths = ownerPaths(owner.url)
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        return (owner, store, company)
    }

    /// The owner trusts, lists and untrusts (logins normalized, `web-flow` refused); the same commands from an agent's shell or
    /// without the owner key are refused and write nothing; and the MCP tool catalogue has no tool that reads or edits the list.
    @Test(.tags(.process)) func ownerOnlyAndNoAgentTool() throws {
        let (owner, store, company) = try Self.home()
        let trusted = try issuesCLI(["issues", "Acme", "trust", "Alice", "bob"], home: owner.url)
        #expect(trusted.status == 0, "\(trusted.stderr)")
        #expect(trusted.stdout.contains("trusted alice, bob") && trusted.stdout.contains("2 trusted logins"), "\(trusted.stdout)")
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["alice", "bob"])
        #expect(try store.trustedLogins(companyId: company.id).allSatisfy { $0.addedBy == Sender.owner.id }, "by: .owner")
        let listed = try issuesCLI(["issues", "Acme", "list"], home: owner.url)
        #expect(listed.status == 0 && listed.stdout.contains("  alice") && listed.stdout.contains("  bob")
                && listed.stdout.contains("linked trackers: none"), "\(listed.stdout)")
        let byDefault = try issuesCLI(["issues", "Acme"], home: owner.url)
        #expect(byDefault.status == 0 && byDefault.stdout == listed.stdout, "\(byDefault.stdout)")
        // A linked tracker shows up in the list.
        try store.setIssueLink(IssueLink(companyId: company.id, provider: .github, target: "acme/app", label: "brahma"), owner: OwnerPrincipal.test)
        let withLink = try issuesCLI(["issues", "Acme", "list"], home: owner.url)
        #expect(withLink.stdout.contains("  github: acme/app · label brahma"), "\(withLink.stdout)")
        // Untrust in any case.
        let untrusted = try issuesCLI(["issues", "Acme", "untrust", "ALICE"], home: owner.url)
        #expect(untrusted.status == 0 && untrusted.stdout.contains("no longer trusts alice") && untrusted.stdout.contains("1 trusted login"), "\(untrusted.stdout)")
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["bob"])
        let unknown = try issuesCLI(["issues", "Acme", "untrust", "nobody"], home: owner.url)
        #expect(unknown.status == 1 && unknown.stderr.contains("no trusted login"), "\(unknown.stderr)")
        // web-flow is GitHub's own committer, never a login to trust (Ruling 38); a non-ASCII login and anything outside
        // GitHub's login syntax is refused.
        for bad in ["web-flow", "Web-Flow", "ali\u{212A}e", "bad_login", "a.b", String(repeating: "a", count: 40)] {
            let r = try issuesCLI(["issues", "Acme", "trust", bad], home: owner.url)
            #expect(r.status == 1, "\(bad): \(r.stdout)")
        }
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["bob"])
        // Fix round 1: every login is checked before any is written.
        let partial = try issuesCLI(["issues", "Acme", "trust", "carol", "web-flow", "dave"], home: owner.url)
        #expect(partial.status == 1 && partial.stderr.contains("nothing was trusted"), "\(partial.stderr)")
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["bob"], "carol was not added")
        let partialUntrust = try issuesCLI(["issues", "Acme", "untrust", "bob", "nobody"], home: owner.url)
        #expect(partialUntrust.status == 1 && partialUntrust.stderr.contains("nothing was changed"), "\(partialUntrust.stderr)")
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["bob"], "bob was not removed")
        // No login named: refused by the parser.
        #expect(try issuesCLI(["issues", "Acme", "trust"], home: owner.url).status != 0)
        // Without the owner key: refused, nothing written.
        let nokey = try OwnerTestHome(initOwner: false)
        let paths = ownerPaths(nokey.url)
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        let other = try Store(path: paths.database.path, migrations: .apply)
        let c2 = try other.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        for args in [["issues", "Acme", "trust", "alice"], ["issues", "Acme", "untrust", "alice"], ["issues", "Acme", "list"]] {
            let r = try issuesCLI(args, home: nokey.url)
            #expect(r.status == 1 && r.stderr.contains("owner key missing or invalid"), "\(args): \(r.stderr)")
        }
        #expect(try other.trustedLogins(companyId: c2.id).isEmpty)
        // No MCP tool reads or edits the trust list: the catalogue every agent server lists names nothing of it.
        let specs = CompanyTools.allToolSpecs()
        #expect(specs.count > 20, "the scan reads the real catalogue")
        for spec in specs {
            let text = (spec.name + " " + spec.description + " " + "\(spec.inputSchema)").lowercased()
            #expect(!spec.name.lowercased().contains("trust"), "\(spec.name)")
            for phrase in ["trusted login", "trust list", "trusted logins", "untrust", "trust_login", "trusted_login", "trustedlogin"] {
                #expect(!text.contains(phrase), "\(spec.name) mentions \(phrase)")
            }
        }
        // The CLI's help lists the group; the group's help its three commands.
        let help = try issuesCLI(["issues", "--help"], home: owner.url)
        #expect(help.stdout.contains("trust") && help.stdout.contains("untrust") && help.stdout.contains("list"), "\(help.stdout)")
        #expect(try issuesCLI(["--help"], home: owner.url).stdout.contains("issues"))
    }

    /// From an agent's shell (the engine sets `BRAHMA_AGENT_ID` for every turn) every `issues` command is refused before any
    /// read or write — the list is neither shown nor changed.
    @Test(.tags(.process)) func refusedInsideAgentTurn() throws {
        let (owner, store, company) = try Self.home()
        try store.addTrustedLogin("alice", companyId: company.id, owner: OwnerPrincipal.test)
        for args in [["issues", "Acme", "trust", "mallory"], ["issues", "Acme", "untrust", "alice"], ["issues", "Acme", "list"], ["issues", "Acme"]] {
            let r = try issuesCLI(args, home: owner.url, env: ["BRAHMA_AGENT_ID": "eng-1"])
            #expect(r.status == 1, "\(args): \(r.stdout)")
            #expect(r.stderr.contains("owner commands can't run inside an agent turn"), "\(args): \(r.stderr)")
            #expect(!r.stdout.contains("alice"), "the list leaked to an agent: \(r.stdout)")
        }
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["alice"], "nothing changed")
    }
}
