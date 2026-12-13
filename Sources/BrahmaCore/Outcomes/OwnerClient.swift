import Foundation
import GRDB

// Plan O Task O2 (spec §6.1.1, §6.1.3–6.1.5; second review items 2 and 4): the owner's own MCP clients. A client is paired
// at the owner's shell; its token lives only in the Keychain (`OwnerClientKeyStore`), and the database keeps only its
// verifier (SHA-256). `brahma owner-mcp serve --client <name>` runs as `ProcessRole.ownerClient` and acts only through an
// `OwnerClientPrincipal`, which three proposal APIs take and nothing else does.

/// One paired client. Never holds the token.
public struct OwnerClient: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "ownerClient"

    public var id: String
    public var name: String
    /// The verifier: lowercase hex SHA-256 of the token's UTF-8 bytes (`OwnerClientToken.verifier`).
    public var tokenHash: String
    public var createdAt: Date
    public var revokedAt: Date? = nil
    public var lastUsedAt: Date? = nil
    /// The company-active day the counters count (`yyyy-MM-dd` in the owner's zone), nil before the first call.
    public var day: String? = nil
    public var itemsToday: Int = 0
    public var commentsToday: Int = 0
    public var asksToday: Int = 0
    public var readsToday: Int = 0
}

/// The client token: 32 random bytes as 64 lowercase hex characters.
public enum OwnerClientToken {
    public static let byteCount = 32

    public static func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<byteCount).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }

    public static func isWellFormed(_ token: String) -> Bool {
        token.utf8.count == byteCount * 2 && token.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// What the database stores and `mint` compares against (second review item 2).
    public static func verifier(_ token: String) -> String { SHA256.hex(token) }
}

/// Per client, per company-active day (owner decision 4). Unconfirmed proposals count; a confirm never refunds.
public enum OwnerClientQuota {
    public static let items = 20
    public static let comments = 40
    public static let asks = 5
    public static let reads = 600
    public static let commentMax = 4_000
}

/// One tool call of a client's server (spec §7): engine words only (the tool name, the outcome, the created ref).
public struct OwnerClientCall: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "ownerClientCall"
    /// Rows older than this are pruned.
    public static let retention: TimeInterval = 30 * 86_400

    public enum Outcome: String, Codable, Sendable, DatabaseValueConvertible { case ok, refused, error }

    public var id: Int64?
    public var clientId: String
    public var companyId: String?
    public var tool: String
    public var outcome: Outcome
    public var ref: String?
    public var createdAt: Date

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public enum OwnerClientKeyError: Error, Equatable, CustomStringConvertible {
    /// The Keychain would release the item only after a prompt (the `brahma` binary changed since pairing).
    case interactionRequired
    case cannotWrite(String)
    case cannotRead(String)
    public var description: String {
        switch self {
        case .interactionRequired: "the Keychain would release the client token only after a prompt"
        case .cannotWrite(let why): "the client token could not be stored: \(why)"
        case .cannotRead(let why): "the client token could not be read: \(why)"
        }
    }
}

/// Where client tokens live: the Keychain (`BrahmaKeychain`), a 0600 file for temp homes only, or memory in tests. Keyed by the
/// data home and the client id. A read never prompts; a read that would need one throws `.interactionRequired`.
public protocol OwnerClientKeyStore: Sendable {
    func token(clientId: String, paths: BrahmaPaths) throws -> String?
    func setToken(_ token: String, clientId: String, paths: BrahmaPaths) throws
    func remove(clientId: String, paths: BrahmaPaths)
}

/// Tests: process-local. `readError` makes every read throw (the headless-prompt leg).
public final class InMemoryOwnerClientKeyStore: OwnerClientKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    public var readError: OwnerClientKeyError?
    public init() {}
    private func key(_ id: String, _ paths: BrahmaPaths) -> String { paths.canonicalHomePath + "\n" + id }
    public func token(clientId: String, paths: BrahmaPaths) throws -> String? {
        try lock.withLock {
            if let readError { throw readError }
            return tokens[key(clientId, paths)]
        }
    }
    public func setToken(_ token: String, clientId: String, paths: BrahmaPaths) throws { lock.withLock { tokens[key(clientId, paths)] = token } }
    public func remove(clientId: String, paths: BrahmaPaths) { lock.withLock { tokens[key(clientId, paths)] = nil } }
    /// Tests: plants an item as another process of the same user could.
    public func plant(_ token: String, clientId: String, paths: BrahmaPaths) { lock.withLock { tokens[key(clientId, paths)] = token } }
}

/// Dev/demo/test homes only (`BRAHMA_OWNER_KEY_STORE=file`, refused for the default home by the platform resolver): a 0600
/// file `<home>/owner/clients/<id>` in 0700 directories.
public struct HomeFileOwnerClientKeyStore: OwnerClientKeyStore {
    public init() {}
    func directory(_ paths: BrahmaPaths) -> URL { paths.home.appending(path: "owner/clients", directoryHint: .isDirectory) }
    func file(_ id: String, _ paths: BrahmaPaths) -> URL { directory(paths).appending(path: id) }

    public func token(clientId: String, paths: BrahmaPaths) throws -> String? {
        guard OwnerClientNames.isValidId(clientId) else { return nil }
        return (try? String(contentsOf: file(clientId, paths), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setToken(_ token: String, clientId: String, paths: BrahmaPaths) throws {
        guard OwnerClientNames.isValidId(clientId) else { throw OwnerClientKeyError.cannotWrite("bad client id") }
        let dir = directory(paths)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.deletingLastPathComponent().path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let url = file(clientId, paths)
        try? FileManager.default.removeItem(at: url)
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw OwnerClientKeyError.cannotWrite("open failed (errno \(errno))") }
        defer { close(fd) }
        let bytes = Array((token + "\n").utf8)
        guard write(fd, bytes, bytes.count) == bytes.count else { throw OwnerClientKeyError.cannotWrite("short write") }
    }

    public func remove(clientId: String, paths: BrahmaPaths) {
        guard OwnerClientNames.isValidId(clientId) else { return }
        try? FileManager.default.removeItem(at: file(clientId, paths))
    }
}

/// Client names and ids.
public enum OwnerClientNames {
    /// 1–32 characters: lowercase letters, digits and `-`, starting with a letter. The name goes into the client's own config
    /// line (`--client <name>`), so it is a plain token.
    public static func isValidName(_ name: String) -> Bool {
        guard (1...32).contains(name.count), let first = name.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// A client id is a lowercase UUID.
    public static func isValidId(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && id == id.lowercased()
    }
}

/// Why minting an owner-client principal or pairing was refused. One line for stderr.
public struct OwnerClientRefusal: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }

    /// The headless-Keychain refusal (second review item 2): the owner re-pairs.
    public static func keychain(_ name: String) -> OwnerClientRefusal {
        OwnerClientRefusal("the Keychain did not release the token for client \(name) without a prompt (was brahma rebuilt?); "
            + "re-pair it in Terminal: brahma owner-mcp pair --client \(name) --replace")
    }

    public static let weakProfiles = OwnerClientRefusal(
        "an agent runs on the Workspace or Full profile, whose shell is not sandboxed and could start this server itself; "
            + "switch those companies to the Sandboxed profile, or allow it knowingly with: brahma owner-mcp allow-weak-profiles on")
}

/// Plan O (spec §6.1.3): the principal the three proposal APIs take, and nothing else. No public initializer: minted only by
/// `mint`, inside `brahma owner-mcp serve`, after every §6.1.4 check.
public struct OwnerClientPrincipal: Sendable, Equatable {
    public let clientId: String
    public let name: String
    /// The owner allowed clients while an agent runs on a weak profile, and one does: every row this principal files is
    /// labelled "unauthenticated client" (second review item 2).
    public let unauthenticated: Bool

    private init(clientId: String, name: String, unauthenticated: Bool) {
        self.clientId = clientId; self.name = name; self.unauthenticated = unauthenticated
    }

    /// Spec §6.1.4 checks 1, 3, 4 and 7, in that order, in an `.ownerClient` process only. The token is read from `keys` inside
    /// this process, never passed in. Any failure throws `OwnerClientRefusal` (one line).
    public static func mint(clientName: String, environment: [String: String], ancestors: [Int32], runningTurnPids: Set<Int32>,
                            paths: BrahmaPaths, store: Store, keys: any OwnerClientKeyStore) throws -> OwnerClientPrincipal {
        guard OwnerPrincipal.processRole == .ownerClient else {
            throw OwnerClientRefusal("this entry point runs only as the owner's client server (brahma owner-mcp serve)")
        }
        if let why = OwnerShellGuard.refusal(environment: environment, ancestors: ancestors, runningTurnPids: runningTurnPids) {
            throw OwnerClientRefusal(why.replacingOccurrences(of: "owner commands", with: "the owner's client server"))
        }
        guard OwnerKey.databaseIsInsideHome(paths: paths) else {
            throw OwnerClientRefusal("the database is a symlink or lies outside the data home; refusing to serve")
        }
        guard OwnerClientNames.isValidName(clientName), let client = try store.ownerClient(name: clientName) else {
            throw OwnerClientRefusal("no paired client named \(Store.flat(clientName, max: 40)); pair it in Terminal: brahma owner-mcp pair --client <name>")
        }
        guard client.revokedAt == nil else { throw OwnerClientRefusal("client \(client.name) was revoked") }
        let token: String?
        do { token = try keys.token(clientId: client.id, paths: paths) } catch {
            throw OwnerClientRefusal.keychain(client.name)
        }
        guard let token, OwnerClientToken.isWellFormed(token) else { throw OwnerClientRefusal.keychain(client.name) }
        guard OwnerKey.constantTimeEqual(OwnerClientToken.verifier(token), client.tokenHash) else {
            throw OwnerClientRefusal("the Keychain token for client \(client.name) does not match its pairing; re-pair it in Terminal: "
                + "brahma owner-mcp pair --client \(client.name) --replace")
        }
        let weak = try store.weakProfileCompanies()
        if !weak.isEmpty, !(try store.ownerClientOnWeakProfiles()) { throw OwnerClientRefusal.weakProfiles }
        return OwnerClientPrincipal(clientId: client.id, name: client.name, unauthenticated: !weak.isEmpty)
    }

    #if DEBUG
    /// Tests only: a principal for the proposal APIs' own tests, in a simulated owner-client process.
    static func testing(clientId: String, name: String, unauthenticated: Bool = false) -> OwnerClientPrincipal {
        OwnerClientPrincipal(clientId: clientId, name: name, unauthenticated: unauthenticated)
    }
    #endif
}

extension Store {
    public func ownerClients() throws -> [OwnerClient] {
        try writer.read { db in try OwnerClient.order(Column("createdAt"), Column("name")).fetchAll(db) }
    }

    public func ownerClient(name: String) throws -> OwnerClient? {
        try writer.read { db in try OwnerClient.filter(Column("name") == name).fetchOne(db) }
    }

    /// The newest `limit` calls of a client, newest first.
    public func ownerClientCalls(clientId: String, limit: Int) throws -> [OwnerClientCall] {
        try writer.read { db in
            try OwnerClientCall.filter(Column("clientId") == clientId).order(Column("id").desc).limit(limit).fetchAll(db)
        }
    }

    /// Records one call (and prunes rows past `OwnerClientCall.retention`), in the caller's transaction.
    static func recordClientCall(db: Database, clientId: String, companyId: String?, tool: String, outcome: OwnerClientCall.Outcome,
                                 ref: String?, now: Date) throws {
        var row = OwnerClientCall(clientId: clientId, companyId: companyId, tool: tool, outcome: outcome, ref: ref, createdAt: now)
        try row.insert(db)
        try db.execute(sql: "DELETE FROM ownerClientCall WHERE createdAt < ?", arguments: [now.addingTimeInterval(-OwnerClientCall.retention)])
    }

    public func ownerClient(id: String) throws -> OwnerClient? {
        try writer.read { db in try OwnerClient.fetchOne(db, key: id) }
    }

    /// The companies with a live agent (not killed) whose turns run on the Workspace or Full profile, by slug: an agent's
    /// unsandboxed shell there could leave its turn's process tree and start `owner-mcp serve` (second review item 2).
    public func weakProfileCompanies() throws -> [String] {
        try writer.read { db in
            var out: [String] = []
            for company in try Company.fetchAll(db) {
                let agents = try Agent.filter(Column("companyId") == company.id).fetchAll(db).filter { $0.state != .killed }
                if agents.contains(where: { company.profile(forRole: $0.role) != .sandboxed }) { out.append(company.slug) }
            }
            return out.sorted()
        }
    }

    public func ownerClientOnWeakProfiles() throws -> Bool {
        try writer.read { db in try Bool.fetchOne(db, sql: "SELECT ownerClientOnWeakProfiles FROM ownerSettings WHERE id = 1") ?? false }
    }

    /// The owner's opt-in to owner clients while an agent runs on a weak profile. Owner only.
    public func setOwnerClientOnWeakProfiles(_ on: Bool, owner: OwnerPrincipal) throws {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET ownerClientOnWeakProfiles = ? WHERE id = 1", arguments: [on])
        }
    }

    /// Pairs a client (owner only): a fresh token goes to `keys` (the Keychain) and its verifier to the database. `replace`
    /// re-pairs an existing name with a new token (and un-revokes it). Refused while an agent runs on a weak profile unless the
    /// owner opted in. Returns the client and the token (for the caller's own checks only; the CLI never prints it).
    @discardableResult
    public func pairOwnerClient(name: String, replace: Bool = false, owner: OwnerPrincipal, keys: any OwnerClientKeyStore,
                                paths: BrahmaPaths, now: Date = Store.now()) throws -> (OwnerClient, token: String) {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        guard OwnerClientNames.isValidName(name) else {
            throw OwnerClientRefusal("a client name is 1–32 lowercase letters, digits and '-', starting with a letter")
        }
        if !(try weakProfileCompanies()).isEmpty, !(try ownerClientOnWeakProfiles()) { throw OwnerClientRefusal.weakProfiles }
        let existing = try ownerClient(name: name)
        if existing != nil, !replace { throw OwnerClientRefusal("a client named \(name) is already paired; use --replace to re-pair it") }
        let token = OwnerClientToken.generate()
        var client = existing ?? OwnerClient(id: UUID().uuidString.lowercased(), name: name, tokenHash: "", createdAt: now)
        client.tokenHash = OwnerClientToken.verifier(token)
        client.revokedAt = nil
        do { try keys.setToken(token, clientId: client.id, paths: paths) } catch {
            throw OwnerClientRefusal("the token could not be stored in the Keychain: \(error)")
        }
        do {
            try writer.write { db in
                if existing == nil { try client.insert(db) } else { try client.update(db) }
            }
        } catch {
            if existing == nil { keys.remove(clientId: client.id, paths: paths) }
            throw error
        }
        return (client, token)
    }

    /// Revokes a client (owner only): `revokedAt` is set and its Keychain item removed. The next tool call of a running server
    /// is refused (the per-call re-check).
    @discardableResult
    public func revokeOwnerClient(name: String, owner: OwnerPrincipal, keys: any OwnerClientKeyStore, paths: BrahmaPaths,
                                  now: Date = Store.now()) throws -> OwnerClient {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        guard var client = try ownerClient(name: name) else { throw OwnerClientRefusal("no paired client named \(Store.flat(name, max: 40))") }
        if client.revokedAt == nil {
            client.revokedAt = now
            try writer.write { db in try client.update(db) }
        }
        keys.remove(clientId: client.id, paths: paths)
        return client
    }
}
