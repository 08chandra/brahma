import CryptoKit
import Foundation

/// Plan S Task S10a (Ruling S10a-R1): the proof and the sealed answer of an engine request, with the primitives branch
/// `fix-gate-proof` uses for Ruling 48's `gateRequest` (CryptoKit: HMAC-SHA256 proof, HKDF-SHA256 key, ChaChaPoly seal), so
/// the two can be unified once that lands. Every turn's `brahma mcp` shares the company database, so:
/// - a request carries `proof = HMAC-SHA256(proofKey, requestId | op | argsDigest)`, `proofKey` HKDF-derived from its turn's
///   raw token (S10a fix round 1: never the raw token itself, and domain-separated from the seal key, as `GateProof`), which
///   only the engine (in memory, `EngineTokenRing`) and that turn's MCP server hold; the database has only its SHA-256. The engine
///   verifies it in constant time before it reads anything, and serves each proven request id once;
/// - the answer (its outcome, text and result) is sealed under another key HKDF-derived from the token, `requestId | op |
///   argsDigest` as authenticated data, and the row's status is the one constant `answered`: another turn reading the row learns nothing
///   of it and cannot put an answer of its own in its place.
enum EngineProof {
    /// The one status of every proven request's row; the outcome is inside the seal.
    static let answered = "answered"

    /// The digest of everything the engine acts on, each field length-prefixed (no field can run into the next).
    static func argsDigest(companyId: String, agentId: String, turnId: String, op: String, args: String) -> String {
        let fields = [companyId, agentId, turnId, op, args]
        return BrahmaSafety.SHA256.hex(fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "|"))
    }

    /// A key HKDF-SHA256-derived from the token for one use (`info`).
    static func key(_ token: String, info: String) -> SymmetricKey {
        HKDF<CryptoKit.SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(token.utf8)), salt: Data("brahma.engine".utf8),
                                         info: Data(info.utf8), outputByteCount: 32)
    }

    /// The proof's key (S10a fix round 1), distinct from the answer's.
    static func proofKey(_ token: String) -> SymmetricKey { key(token, info: "brahma.engine.proof.v1") }

    /// The answer's key.
    static func answerKey(_ token: String) -> SymmetricKey { key(token, info: "brahma.engine.answer.v1") }

    static func message(requestId: String, op: String, argsDigest: String) -> Data {
        Data("\(requestId.utf8.count):\(requestId)|\(op.utf8.count):\(op)|\(argsDigest)".utf8)
    }

    /// Hex HMAC-SHA256 under `proofKey(token)` of `requestId | op | argsDigest`.
    static func proof(token: String, requestId: String, op: String, argsDigest: String) -> String {
        let mac = HMAC<CryptoKit.SHA256>.authenticationCode(for: message(requestId: requestId, op: op, argsDigest: argsDigest), using: proofKey(token))
        return BrahmaSafety.SHA256.hex(digest: Array(mac))
    }

    /// Constant time (CryptoKit's `isValidAuthenticationCode`).
    static func verify(token: String, requestId: String, op: String, argsDigest: String, proof: String?) -> Bool {
        guard let proof, let code = hexBytes(proof), code.count == 32 else { return false }
        return HMAC<CryptoKit.SHA256>.isValidAuthenticationCode(code, authenticating: message(requestId: requestId, op: op, argsDigest: argsDigest),
                                                                using: proofKey(token))
    }

    /// ChaChaPoly's combined box (`nonce | ciphertext | tag`, a fresh random nonce), `requestId | op | argsDigest` authenticated.
    static func seal(_ plaintext: Data, token: String, requestId: String, op: String, argsDigest: String) throws -> Data {
        try ChaChaPoly.seal(plaintext, using: answerKey(token), authenticating: message(requestId: requestId, op: op, argsDigest: argsDigest)).combined
    }

    /// Nil unless `sealed` was sealed under this token for this request, whole and unaltered.
    static func unseal(_ sealed: Data, token: String, requestId: String, op: String, argsDigest: String) -> Data? {
        let box: ChaChaPoly.SealedBox
        do { box = try ChaChaPoly.SealedBox(combined: sealed) } catch { return nil }
        do { return try ChaChaPoly.open(box, using: answerKey(token), authenticating: message(requestId: requestId, op: op, argsDigest: argsDigest)) } catch { return nil }
    }

    private static func hexBytes(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(b); i += 2
        }
        return out
    }
}

/// The engine's in-memory raw tokens of live turn credentials, recorded when it issues them (`Store.issueTurnCredential`).
/// Never written to disk: a turn doesn't outlive the engine that started it, and an engine that doesn't hold a request's
/// token refuses it (fail closed). Also the request ids served under each turn (served once) and, per turn, the artifacts
/// its publish requests made (Ruling S10a-R3: deduped within the turn).
final class EngineTokenRing: @unchecked Sendable {
    private let lock = NSLock()
    /// The turn's credential as the engine issued it: the raw token and the company and agent it was issued for (S10a fix
    /// round 1: a request's company and agent are these, never the row's or the database's).
    struct Issued: Equatable, Sendable { var token: String; var companyId: String; var agentId: String }
    private var tokens: [String: Issued] = [:]
    private var served: [String: Set<String>] = [:]
    private var published: [String: [String: Int]] = [:]

    func record(turnId: String, token: String, companyId: String, agentId: String) {
        let issued = Issued(token: token, companyId: companyId, agentId: agentId)
        lock.withLock {
            if tokens[turnId] != issued { served[turnId] = nil; published[turnId] = nil }
            tokens[turnId] = issued
        }
    }

    func issued(turnId: String) -> Issued? { lock.withLock { tokens[turnId] } }
    func token(turnId: String) -> String? { issued(turnId: turnId)?.token }

    /// Takes `requestId` under `turnId`: false when it was already served (a replay).
    func claim(turnId: String, requestId: String) -> Bool {
        lock.withLock { served[turnId, default: []].insert(requestId).inserted }
    }

    /// The artifact a publish of this turn already made under `key`, if any.
    func publishedArtifact(turnId: String, key: String) -> Int? { lock.withLock { published[turnId]?[key] } }

    func notePublished(turnId: String, key: String, number: Int) { lock.withLock { published[turnId, default: [:]][key] = number } }

    private var seen: [String: UInt64] = [:]
    private var nextSequence: UInt64 = 0

    /// S10a re-review: this engine's order of the pending request ids it is shown: one seen before keeps its number, a new one
    /// gets the next (in the order given); ids no longer shown are forgotten.
    func sequence(_ ids: [String]) -> [String: UInt64] {
        lock.withLock {
            var now: [String: UInt64] = [:]
            for id in ids {
                if let n = seen[id] { now[id] = n } else { nextSequence += 1; now[id] = nextSequence }
            }
            seen = now
            return now
        }
    }

    /// Drops every turn `isLive` says has ended (its credential can never be proven again).
    func prune(isLive: (String) throws -> Bool) rethrows {
        let keys = lock.withLock { Array(tokens.keys) }
        let dead = try keys.filter { try !isLive($0) }
        lock.withLock { for k in dead { tokens[k] = nil; served[k] = nil; published[k] = nil } }
    }
}
