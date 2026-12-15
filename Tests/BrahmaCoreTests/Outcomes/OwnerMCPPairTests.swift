import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O2 (spec §6.1.1, §8): `brahma owner-mcp pair | list | revoke | allow-weak-profiles`, run as the CLI. The token
/// is never printed and never in the config line. (These homes use `BRAHMA_OWNER_KEY_STORE=file`, so the token lives in the
/// dev-only `<home>/owner/clients/<id>` file; the scan below excludes exactly that file.)
@Suite(.scratch) struct OwnerMCPPairTests {
    static let hex64 = try! NSRegularExpression(pattern: "[0-9a-f]{64}")

    static func holdsToken(_ text: String) -> Bool {
        hex64.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func home() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
        try #require(made.status == 0, "\(made.stderr)")
        return owner
    }

    @Test func pairRefusesOutsideTheOwnerShell() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(r.status != 0)
        #expect(r.stderr.contains("owner commands can't run inside an agent turn"), "\(r.stderr)")
        #expect(r.stdout.isEmpty)
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        #expect(try store.ownerClients().isEmpty)
    }

    @Test func pairPrintsOnlyTheConfigLine() throws {
        let owner = try Self.home()
        let r = try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        let lines = r.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains("  claude mcp add --scope user brahma-owner -- brahma owner-mcp serve --client laptop"), "\(r.stdout)")
        #expect(!r.stdout.contains(" -e "), "no environment in the config line")
        #expect(!Self.holdsToken(r.stdout) && !Self.holdsToken(r.stderr), "the token was printed")
        // The token is in the key store, its verifier in the database, and nowhere else under the home.
        let paths = ownerPaths(owner.url)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let client = try #require(try store.ownerClient(name: "laptop"))
        let token = try #require(try HomeFileOwnerClientKeyStore().token(clientId: client.id, paths: paths))
        #expect(client.tokenHash == OwnerClientToken.verifier(token))
        #expect(!(try dumpDatabase(store)).contains(token))
        let keyFile = paths.home.appending(path: "owner/clients/\(client.id)").standardizedFileURL.path
        for case let file as URL in try #require(FileManager.default.enumerator(at: paths.home, includingPropertiesForKeys: nil))
        where file.standardizedFileURL.path != keyFile {
            guard let data = try? Data(contentsOf: file) else { continue }
            #expect(data.range(of: Data(token.utf8)) == nil, "\(file.path) holds the token")
        }
    }

    @Test func listNeverPrintsATokenAndRevokeWorks() throws {
        let owner = try Self.home()
        #expect(try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url).status == 0)
        let list = try planOBrahma(["owner-mcp", "list", "--calls"], home: owner.url)
        #expect(list.status == 0, "\(list.stderr)")
        #expect(list.stdout.contains("laptop  active  never used"), "\(list.stdout)")
        #expect(!Self.holdsToken(list.stdout))
        let revoked = try planOBrahma(["owner-mcp", "revoke", "laptop"], home: owner.url)
        #expect(revoked.status == 0, "\(revoked.stderr)")
        #expect(try planOBrahma(["owner-mcp", "list"], home: owner.url).stdout.contains("laptop  revoked"))
        let paths = ownerPaths(owner.url)
        let client = try #require(try Store(path: paths.database.path, migrations: .apply).ownerClient(name: "laptop"))
        #expect(try HomeFileOwnerClientKeyStore().token(clientId: client.id, paths: paths) == nil)
    }

    @Test func pairRefusedOnWeakProfileUntilTheOwnerOptsIn() throws {
        let owner = try OwnerTestHome()
        #expect(try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "5"], home: owner.url).status == 0)
        let paths = ownerPaths(owner.url)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try #require(try store.companies().first)
        try store.updateSandbox(companyId: company.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
        let refused = try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url)
        #expect(refused.status != 0)
        #expect(refused.stderr.contains("Workspace or Full profile"), "\(refused.stderr)")
        #expect(try planOBrahma(["owner-mcp", "allow-weak-profiles", "on"], home: owner.url).status == 0)
        #expect(try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url).status == 0)
        // The opt-in is owner-only.
        let agent = try planOBrahma(["owner-mcp", "allow-weak-profiles", "off"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(agent.status != 0)
        #expect(try store.ownerClientOnWeakProfiles())
    }
}
