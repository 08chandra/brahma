import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaKeychain

/// Plan O Task O2 (spec §6.1.1, §6.1.4 checks 1, 3, 4, 7; M3, M9; second review item 2): pairing, the Keychain-only token with
/// its database verifier, and every refusal of `OwnerClientPrincipal.mint`.
@Suite(.scratch) struct OwnerClientTests {
    struct Rig {
        let paths: BrahmaPaths
        let store: Store
        let keys = InMemoryOwnerClientKeyStore()
        let company: Company
        init() throws {
            let dir = try tempDir()
            paths = BrahmaPaths(home: dir.appending(path: "home"), workspaces: dir.appending(path: "ws"))
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            store = try Store(path: paths.database.path, migrations: .apply)
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
            try store.updateSandbox(companyId: company.id, SandboxPatch(profile: .sandboxed), userHome: try tempDir())
        }
        @discardableResult
        func pair(_ name: String = "laptop") throws -> (OwnerClient, token: String) {
            try store.pairOwnerClient(name: name, owner: .test, keys: keys, paths: paths)
        }
        func mint(_ name: String = "laptop", env: [String: String] = [:], ancestors: [Int32] = [4242], running: Set<Int32> = [])
            throws -> OwnerClientPrincipal {
            try OwnerClientPrincipal.mint(clientName: name, environment: env, ancestors: ancestors, runningTurnPids: running,
                                          paths: paths, store: store, keys: keys)
        }
        /// `mint` in the owner-client role; the refusal text, or nil when it minted.
        func refusal(_ body: () throws -> OwnerClientPrincipal) -> String? {
            OwnerPrincipal.simulatingOwnerClientProcess {
                do { _ = try body(); return nil } catch { return "\(error)" }
            }
        }
    }

    @Test func pairStoresTheTokenInTheKeyStoreAndOnlyItsVerifier() throws {
        let r = try Rig()
        let (client, token) = try r.pair()
        #expect(OwnerClientToken.isWellFormed(token))
        #expect(try r.keys.token(clientId: client.id, paths: r.paths) == token)
        #expect(client.tokenHash == OwnerClientToken.verifier(token))
        #expect(client.tokenHash != token)
    }

    /// M9 (`TokenNeverLeavesKeychain`): after pairing, the token is in no database byte and no file under the data home.
    @Test func TokenNeverLeavesKeychain() throws {
        let r = try Rig()
        let (_, token) = try r.pair()
        #expect(!(try dumpDatabase(r.store)).contains(token))
        try r.store.writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
        var scanned = 0
        for case let file as URL in try #require(FileManager.default.enumerator(at: r.paths.home, includingPropertiesForKeys: nil)) {
            guard let data = try? Data(contentsOf: file) else { continue }
            scanned += 1
            #expect(data.range(of: Data(token.utf8)) == nil, "\(file.lastPathComponent) holds the token")
        }
        #expect(scanned > 0)
    }

    @Test func mintSucceedsInTheOwnerClientRole() throws {
        let r = try Rig()
        try r.pair()
        let principal = try OwnerPrincipal.simulatingOwnerClientProcess { try r.mint() }
        #expect(principal.name == "laptop"); #expect(principal.unauthenticated == false)
    }

    @Test func clientMintRefusals() throws {
        let r = try Rig()
        let (client, _) = try r.pair()
        // The role: the owner's own process (this test process) and an agent's are refused.
        #expect(throws: OwnerClientRefusal.self) { try r.mint() }
        #expect(throws: OwnerClientRefusal.self) { try OwnerPrincipal.simulatingAgentProcess { try r.mint() } }
        // Turn variables, one leg each.
        for name in ["BRAHMA_AGENT_ID", TurnContainment.markerVariable, MCPConfig.tokenVariable] {
            let why = r.refusal { try r.mint(env: [name: "x"]) }
            #expect(why?.contains("\(name) is set") == true, "\(name): \(why ?? "minted")")
        }
        // A running turn among the ancestors.
        #expect(r.refusal { try r.mint(ancestors: [4242, 77, 1], running: [77]) }?.contains("running turn") == true)
        // An unknown client.
        #expect(r.refusal { try r.mint("desktop") }?.contains("no paired client") == true)
        // The Keychain item: missing, malformed, planted (does not match the verifier).
        r.keys.remove(clientId: client.id, paths: r.paths)
        #expect(r.refusal { try r.mint() }?.contains("re-pair") == true)
        r.keys.plant("not-hex", clientId: client.id, paths: r.paths)
        #expect(r.refusal { try r.mint() }?.contains("re-pair") == true)
        r.keys.plant(OwnerClientToken.generate(), clientId: client.id, paths: r.paths)
        #expect(r.refusal { try r.mint() }?.contains("does not match its pairing") == true)
        // A revoked client.
        try r.pair("desk")
        try r.store.revokeOwnerClient(name: "desk", owner: .test, keys: r.keys, paths: r.paths)
        #expect(r.refusal { try r.mint("desk") }?.contains("revoked") == true)
    }

    /// Second review item 2: a read that would prompt fails closed with the re-pair line.
    @Test func keychainPromptFailsClosed() throws {
        let r = try Rig()
        try r.pair()
        r.keys.readError = .interactionRequired
        let why = try #require(r.refusal { try r.mint() })
        #expect(why.contains("did not release the token for client laptop without a prompt"))
        #expect(why.contains("brahma owner-mcp pair --client laptop --replace"))
    }

    /// Second review item 2 (`plantedKeychainItemRefused`): a forged item under the client's account does not authenticate.
    @Test func plantedKeychainItemRefused() throws {
        let r = try Rig()
        let (client, token) = try r.pair()
        r.keys.plant(OwnerClientToken.generate(), clientId: client.id, paths: r.paths)
        #expect(r.refusal { try r.mint() } != nil)
        r.keys.plant(token, clientId: client.id, paths: r.paths)
        #expect(r.refusal { try r.mint() } == nil)
    }

    /// Second review item 2 (`weakProfileRefusesPairAndServe`): refused while an agent runs on Workspace or Full; after the
    /// owner's opt-in it mints, marked unauthenticated.
    @Test func weakProfileRefusesPairAndServe() throws {
        let r = try Rig()
        try r.pair()
        _ = try r.store.hire(companyId: r.company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try r.store.updateSandbox(companyId: r.company.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
        #expect(try r.store.weakProfileCompanies() == [r.company.slug])
        #expect(throws: OwnerClientRefusal.self) { try r.pair("second") }
        #expect(r.refusal { try r.mint() }?.contains("Workspace or Full profile") == true)
        // The opt-in is the owner's alone.
        #expect(throws: (any Error).self) {
            try OwnerPrincipal.simulatingOwnerClientProcess { try r.store.setOwnerClientOnWeakProfiles(true, owner: try OwnerPrincipal.test) }
        }
        try r.store.setOwnerClientOnWeakProfiles(true, owner: .test)
        try r.pair("second")
        let principal = try OwnerPrincipal.simulatingOwnerClientProcess { try r.mint() }
        #expect(principal.unauthenticated)
        // Back on Sandboxed, the same client is authenticated again.
        try r.store.updateSandbox(companyId: r.company.id, SandboxPatch(profile: .sandboxed), userHome: try tempDir())
        #expect(try OwnerPrincipal.simulatingOwnerClientProcess { try r.mint() }.unauthenticated == false)
    }

    @Test func revokeThenMintRefuses() throws {
        let r = try Rig()
        let (client, _) = try r.pair()
        #expect(r.refusal { try r.mint() } == nil)
        try r.store.revokeOwnerClient(name: "laptop", owner: .test, keys: r.keys, paths: r.paths)
        #expect(try r.keys.token(clientId: client.id, paths: r.paths) == nil)
        #expect(r.refusal { try r.mint() } != nil)
        // Re-pairing with --replace makes a new token and un-revokes.
        let (again, token) = try r.store.pairOwnerClient(name: "laptop", replace: true, owner: .test, keys: r.keys, paths: r.paths)
        #expect(again.id == client.id); #expect(again.revokedAt == nil); #expect(again.tokenHash == OwnerClientToken.verifier(token))
        #expect(r.refusal { try r.mint() } == nil)
    }

    @Test func pairRefusesBadNamesAndDuplicates() throws {
        let r = try Rig()
        for bad in ["", "Laptop", "-x", "a b", "a/b", String(repeating: "a", count: 33), "ä"] {
            #expect(throws: OwnerClientRefusal.self) { try r.pair(bad) }
        }
        try r.pair()
        #expect(throws: OwnerClientRefusal.self) { try r.pair() }
    }

    /// M9: the Keychain item is written `WhenUnlockedThisDeviceOnly` and never synchronized (no Keychain call is made here).
    @Test func ownerClientKeychainAttributes() {
        #if canImport(Security)
        #expect(KeychainOwnerClientStore.writesThisDeviceOnly)
        #expect(KeychainOwnerClientStore.service == "brahma.owner-client")
        #endif
    }

    @Test func tokenShape() {
        let a = OwnerClientToken.generate(), b = OwnerClientToken.generate()
        #expect(a != b); #expect(OwnerClientToken.isWellFormed(a))
        #expect(!OwnerClientToken.isWellFormed(a.uppercased())); #expect(!OwnerClientToken.isWellFormed(String(a.dropLast())))
        #expect(OwnerClientToken.verifier(a).count == 64)
    }

    /// The temp-home file store writes 0600 in 0700 directories and refuses a bad id (the Keychain store's attributes are
    /// pinned in `ownerClientKeychainAttributes`).
    @Test func fileStoreIsPrivate() throws {
        let r = try Rig()
        let store = HomeFileOwnerClientKeyStore()
        let id = UUID().uuidString.lowercased()
        try store.setToken("t", clientId: id, paths: r.paths)
        let attrs = try FileManager.default.attributesOfItem(atPath: r.paths.home.appending(path: "owner/clients/\(id)").path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        #expect(try store.token(clientId: id, paths: r.paths) == "t")
        #expect(throws: (any Error).self) { try store.setToken("t", clientId: "../x", paths: r.paths) }
    }
}
