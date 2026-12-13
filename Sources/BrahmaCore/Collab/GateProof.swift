import CryptoKit
import Foundation

/// Security fix (gate proof) to Ruling 48. Every turn's `brahma mcp` (and the concierge's) shares the company database, so
/// a `gateRequest` keyed only by a turn id could be written by any other turn's process under a victim's live turn, and its
/// answer read back by any of them. So:
/// - a request carries `proof = HMAC-SHA256(proofKey, requestId | op | argsDigest)`, `proofKey` HKDF-derived from `token`,
///   the per-turn credential the engine issued to that turn's MCP server (never the raw token as the HMAC key: a key longer
///   than a block would be hashed to SHA-256(token), the stored `tokenHash`) (only its SHA-256 is in the database; the engine keeps the raw token in
///   memory for the turn's life, `GateTokenRing`). The engine verifies it (constant time) before it reads anything, serves
///   each proven request id once (a replayed row is refused), and answers an unproven request with a bare `refused`.
/// - every proven request is answered with one constant status, `answered`, and the answer itself (done, refused or
///   unavailable, with its bytes, verdict or text) sealed with ChaChaPoly under another key HKDF-derived from the token,
///   `requestId | op | argsDigest` as authenticated data. Another process reading the row learns none of the answer's
///   content, and can't swap in an answer of its own: the requester accepts only an answer that opens under its token,
///   bound to its request and its arguments. The seal is not padded, so its length shows the answer's size (a refusal is
///   short; a clean answer is about the size of the bytes, which the request's `expectedSize` already shows in the clear).
enum GateProof {
    static let op = "gate"
    /// The one status of every proven request's row; the outcome is inside the seal.
    static let answered = "answered"

    /// The digest of everything the engine acts on, each field length-prefixed (no field can run into the next).
    static func argsDigest(companyId: String, agentId: String, turnId: String, purpose: String, ref: String,
                           expectedSize: Int, expectedSha256: String) -> String {
        let fields = [companyId, agentId, turnId, purpose, ref, String(expectedSize), expectedSha256]
        return BrahmaCore.SHA256.hex(fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "|"))
    }

    /// What the proof covers and the seal authenticates: `requestId | op | argsDigest`.
    static func bound(requestId: String, op: String, argsDigest: String) -> Data { Data("\(requestId)|\(op)|\(argsDigest)".utf8) }

    /// HKDF-SHA256 of the token for one use (`info`): the proof's key and the answer's key never coincide with each other,
    /// with the token, or with its stored SHA-256.
    static func key(_ token: String, info: String) -> SymmetricKey {
        HKDF<CryptoKit.SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(token.utf8)), salt: Data("brahma.gate".utf8),
                                         info: Data(info.utf8), outputByteCount: 32)
    }

    static func proofKey(_ token: String) -> SymmetricKey { key(token, info: "brahma.gate.proof.v1") }
    static func answerKey(_ token: String) -> SymmetricKey { key(token, info: "brahma.gate.answer.v1") }

    /// Hex HMAC-SHA256 under the token's proof key of `requestId | op | argsDigest`.
    static func proof(token: String, requestId: String, op: String = GateProof.op, argsDigest: String) -> String {
        let mac = HMAC<CryptoKit.SHA256>.authenticationCode(for: bound(requestId: requestId, op: op, argsDigest: argsDigest),
                                                             using: proofKey(token))
        return BrahmaCore.SHA256.hex(digest: Array(mac))
    }

    /// Constant time: CryptoKit's `isValidAuthenticationCode`.
    static func verify(token: String, requestId: String, op: String = GateProof.op, argsDigest: String, proof: String?) -> Bool {
        guard let proof, let code = hexBytes(proof), code.count == 32 else { return false }
        return HMAC<CryptoKit.SHA256>.isValidAuthenticationCode(code, authenticating: bound(requestId: requestId, op: op, argsDigest: argsDigest),
                                                                using: proofKey(token))
    }

    /// ChaChaPoly's combined box (`nonce | ciphertext | tag`, a fresh random nonce), `requestId | op | argsDigest`
    /// authenticated.
    static func seal(_ plaintext: Data, token: String, requestId: String, op: String = GateProof.op, argsDigest: String) throws -> Data {
        try ChaChaPoly.seal(plaintext, using: answerKey(token), authenticating: bound(requestId: requestId, op: op, argsDigest: argsDigest)).combined
    }

    /// Nil unless `sealed` was sealed under this token for this request and these arguments, whole and unaltered.
    static func open(_ sealed: Data, token: String, requestId: String, op: String = GateProof.op, argsDigest: String) -> Data? {
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed) else { return nil }
        return try? ChaChaPoly.open(box, using: answerKey(token), authenticating: bound(requestId: requestId, op: op, argsDigest: argsDigest))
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

/// What the engine answers a proven request, sealed under the requester's token (`GateProof.seal`).
struct GateAnswer: Codable, Equatable {
    var status: String          // done|refused|unavailable
    var message: String?
    var result: Data?
    var ext: String?
    var verdict: String?
}

/// The engine's in-memory map of live credentials' raw tokens (a turn's, keyed `turn:<id>`, or a concierge run's, keyed
/// `concierge:<requestId>`), recorded when the engine issues them. Never written to disk: a turn doesn't outlive the engine
/// that started it, and an engine that doesn't hold a request's token refuses it (fail closed).
final class GateTokenRing: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    /// The request ids already served under each entry: a proven request is served once (round 1, replay).
    private var served: [String: Set<String>] = [:]

    static func turnKey(_ turnId: String) -> String { "turn:\(turnId)" }
    static func conciergeKey(_ requestId: String) -> String { "concierge:\(requestId)" }

    func record(_ key: String, token: String) {
        lock.withLock {
            if tokens[key] != token { served[key] = nil }
            tokens[key] = token
        }
    }

    /// Takes `requestId` under `key`: false when it was already served (a replay).
    /// Takes nothing for a key that holds no token.
    func claim(_ key: String, requestId: String) -> Bool {
        lock.withLock {
            guard tokens[key] != nil else { return false }
            return served[key, default: []].insert(requestId).inserted
        }
    }

    private var sealHook: (@Sendable () throws -> Void)?
    /// Tests only: runs before each answer is sealed (a failure there must still close the row).
    var beforeSeal: (@Sendable () throws -> Void)? { lock.withLock { sealHook } }
    func setBeforeSeal(_ hook: (@Sendable () throws -> Void)?) { lock.withLock { sealHook = hook } }

    func token(_ key: String) -> String? { lock.withLock { tokens[key] } }

    /// Drops every entry `isLive` says has ended (its credential can never be proven again).
    func prune(isLive: (String) -> Bool) {
        let keys = lock.withLock { Array(tokens.keys) }
        let dead = keys.filter { !isLive($0) }
        lock.withLock { for k in dead { tokens[k] = nil; served[k] = nil } }
    }
}
