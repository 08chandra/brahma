import Foundation
import GRDB

/// Plan S Task S10a: the engine route for helper work asked for from inside a turn. `brahma mcp` runs inside the turn's
/// Seatbelt sandbox and cannot start the helper (Ruling 48's precedent, S10-R2), so an agent's worktree diffs and status
/// checks, its commits (submit, release; S10b), its publishes (S11) and its worktree removals go to the engine through a
/// request queue (`engineRequest`) that generalizes Ruling 48's `gateRequest`:
/// - the request names the op and its arguments only (never a path the engine acts on unchecked, never bytes), under the
///   turn's id, with the HMAC proof of the turn's token (`EngineProof`);
/// - the engine (`Store.serveEngineRequests`, its request pump) verifies the proof, that the turn holds its live credential,
///   and derives the agent from the credential row; every op re-checks what the agent may do (a live diff's readers, the
///   lease holder, an item in progress), and computes taint, commit messages and bases itself;
/// - the answer is sealed under the token; the tool waits at most `QueuedEngineRoute.defaultTimeout` of awake time, then
///   withdraws and refuses ("unavailable"): never an empty diff, never "clean", never "no changes".
public enum EngineOp: String, Codable, Sendable, CaseIterable {
    case worktreeDiff, worktreeStatus, commitWorktree, publishArtifact, removeWorktree

    /// Ops whose requester does not wait for an answer (Ruling S10a-R5): the engine deletes the row once it is served.
    var fireAndForget: Bool { self == .removeWorktree }
}

/// `worktreeDiff`: item `key`'s live diff against `base` (a full commit id; the engine checks it is reachable from the item's
/// branch or `main`), with the caller's patch options.
struct EngineDiffArgs: Codable, Sendable, Equatable {
    var key: String
    var base: String
    var patchSkipOver: Int?
    var context: Int?
}

/// One changed path of an answered diff.
struct EngineDiffFile: Codable, Sendable, Equatable {
    var path: String, status: String, added: Int?, removed: Int?, bytes: Int, mtime: Double?
}

struct EngineDiffResult: Codable, Sendable, Equatable {
    var files: [EngineDiffFile]
    var patch: String
    var truncated: Bool
    var skipped: [String]

    init(_ d: SafeGit.WorktreeDiff) {
        files = d.files.map { EngineDiffFile(path: $0.path, status: $0.status, added: $0.added, removed: $0.removed, bytes: $0.bytes,
                                             mtime: $0.mtime?.timeIntervalSince1970) }
        patch = d.patch; truncated = d.truncated; skipped = d.skipped
    }

    var diff: SafeGit.WorktreeDiff {
        SafeGit.WorktreeDiff(files: files.map { ($0.path, $0.status, $0.added, $0.removed, $0.bytes, $0.mtime.map { Date(timeIntervalSince1970: $0) }) },
                             patch: patch, truncated: truncated, skipped: skipped)
    }
}

/// `worktreeStatus`: item `key`'s checkout, or the company's root checkout (`key` nil). The head is the engine's own.
struct EngineStatusArgs: Codable, Sendable, Equatable {
    var key: String?
}

struct EngineStatusResult: Codable, Sendable, Equatable { var dirty: Bool }

/// `commitWorktree`: what the holder's worktree holds, committed on its item branch by the engine (S10b: staged in the
/// helper). The message is the engine's, from `purpose` and its records.
struct EngineCommitArgs: Codable, Sendable, Equatable {
    enum Purpose: String, Codable, Sendable { case submit, release }
    var key: String
    var purpose: Purpose
}

struct EngineCommitResult: Codable, Sendable, Equatable {
    var parent: String?
    var commit: String?
}

/// `publishArtifact`: `path` relative to the agent's own base (its leased worktree, else the workspace; the engine derives
/// it), `title`, the item named.
struct EnginePublishArgs: Codable, Sendable, Equatable {
    var path: String
    var title: String
    var item: String?
}

struct EnginePublishResult: Codable, Sendable, Equatable { var number: Int }

/// `removeWorktree`: item `key`'s worktree, unless a lease holds it again (fire and forget).
struct EngineRemoveArgs: Codable, Sendable, Equatable { var key: String }

/// What the engine answered, sealed (`EngineProof.seal`) under the requester's token.
struct EngineAnswer: Codable, Sendable, Equatable {
    /// `done`, `refused` (the op's refusal: `code` and `message`) or `unavailable`.
    var status: String
    var code: String?
    var message: String?
    var result: Data?
}

/// Why the engine route gave no result.
public enum EngineRouteError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The engine refused the op (`code` the op's refusal kind, `message` its text for the agent).
    case refused(code: String, message: String)
    /// The engine did not answer in time, is not running, or could not do it.
    case unavailable(String)

    public var description: String {
        switch self {
        case .refused(_, let m): m
        case .unavailable(let why): "unavailable (engine: \(why))"
        }
    }
}

/// How a process reaches the engine for helper work. In the engine (and the owner's CLI, Ruling S10a-R2) the store's own
/// helper does it directly and no route is set; in a turn's `brahma mcp` it is `QueuedEngineRoute`.
public protocol EngineRoute: Sendable {
    /// Sends `op` with JSON `args` and returns the engine's JSON result, or throws `EngineRouteError`. `wait: false` sends
    /// it and returns at once (nil).
    func send(_ op: EngineOp, args: Data, wait: Bool) throws(EngineRouteError) -> Data?
}

extension EngineRoute {
    func call<A: Encodable, R: Decodable>(_ op: EngineOp, _ args: A, as: R.Type) throws(EngineRouteError) -> R {
        let data: Data
        do { data = try EngineRequests.encode(args) } catch { throw .unavailable("the request could not be written") }
        guard let answer = try send(op, args: data, wait: true) else { throw .unavailable("no answer") }
        do { return try JSONDecoder().decode(R.self, from: answer) } catch { throw .unavailable("the answer could not be read") }
    }

    func post<A: Encodable>(_ op: EngineOp, _ args: A) throws(EngineRouteError) {
        let data: Data
        do { data = try EngineRequests.encode(args) } catch { throw .unavailable("the request could not be written") }
        _ = try send(op, args: data, wait: false)
    }
}

enum EngineRequests {
    static func encode<A: Encodable>(_ args: A) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(args)
    }
}

/// A turn's route (`brahma mcp`): an `engineRequest` row under the turn's id with its proof, the engine's sealed answer read
/// back (polled), then the row deleted. No answer within `timeout` (awake time) withdraws the request and refuses.
public struct QueuedEngineRoute: EngineRoute {
    public static let defaultTimeout: Duration = .seconds(120)
    static let pollInterval: useconds_t = 20_000

    let store: Store
    let companyId: String
    let agentId: String
    let turnId: String
    let token: String
    let timeout: Duration

    public init(store: Store, companyId: String, agentId: String, turnId: String, token: String,
                timeout: Duration = QueuedEngineRoute.defaultTimeout) {
        self.store = store; self.companyId = companyId; self.agentId = agentId; self.turnId = turnId; self.token = token
        self.timeout = timeout
    }

    public func send(_ op: EngineOp, args: Data, wait: Bool) throws(EngineRouteError) -> Data? {
        let id = UUID().uuidString
        let json = String(decoding: args, as: UTF8.self)
        let digest = EngineProof.argsDigest(companyId: companyId, agentId: agentId, turnId: turnId, op: op.rawValue, args: json)
        let proof = EngineProof.proof(token: token, requestId: id, op: op.rawValue, argsDigest: digest)
        do {
            try store.writer.write { db in
                try db.execute(sql: """
                    INSERT INTO engineRequest (id, companyId, agentId, turnId, op, args, argsDigest, proof, status, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)
                    """, arguments: [id, companyId, agentId, turnId, op.rawValue, json, digest, proof, Store.now()])
            }
        } catch {
            throw .unavailable("the request could not be queued")
        }
        guard wait else { return nil }
        defer { bestEffort("remove an engine request once answered") { try store.writer.write { db in try db.execute(sql: "DELETE FROM engineRequest WHERE id = ?", arguments: [id]) } } }
        let deadline = AwakeTime.deadline(after: timeout)
        while true {
            let row: (status: String, result: Data?)?
            do {
                row = try store.writer.read { db in
                    try Row.fetchOne(db, sql: "SELECT status, result FROM engineRequest WHERE id = ?", arguments: [id])
                        .map { ($0["status"] as String, $0["result"] as Data?) }
                }
            } catch {
                throw .unavailable("the request could not be read back")
            }
            guard let row else { throw .unavailable("the request is gone") }
            switch row.status {
            case EngineProof.answered:
                guard let sealed = row.result, let plain = EngineProof.unseal(sealed, token: token, requestId: id, op: op.rawValue, argsDigest: digest) else {
                    throw .unavailable("the engine's answer could not be opened")
                }
                let answer: EngineAnswer
                do { answer = try JSONDecoder().decode(EngineAnswer.self, from: plain) } catch {
                    throw .unavailable("the engine's answer could not be read")
                }
                switch answer.status {
                case "done":
                    guard let result = answer.result else { throw .unavailable("the engine's answer is empty") }
                    return result
                case "refused": throw .refused(code: answer.code ?? "", message: answer.message ?? "refused")
                default: throw .unavailable(answer.message ?? "the engine could not do it")
                }
            case "pending", "working":
                if AwakeTime.clock.now >= deadline {
                    // Withdrawn before the engine takes it; one it took is answered into a row deleted here.
                    bestEffort("withdraw an engine request that timed out") {
                        try store.writer.write { db in
                            try db.execute(sql: "UPDATE engineRequest SET status = 'withdrawn' WHERE id = ? AND status = 'pending'", arguments: [id])
                        }
                    }
                    throw .unavailable("the engine didn't answer in time")
                }
                usleep(Self.pollInterval)
            default:
                // An unproven or swept request (`refused`, `unavailable`, unsealed): never a result.
                throw .unavailable("the engine refused or dropped the request")
            }
        }
    }
}
