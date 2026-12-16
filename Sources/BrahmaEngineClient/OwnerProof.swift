import Foundation
import BrahmaSafety
import BrahmaFoundation

/// The owner proof on a request that drives the engine (Plan R Task 14, ruling 19):
/// `HMAC-SHA256(ownerKey, nonce ‖ type ‖ id ‖ SHA256(body))`, each field length-prefixed (4 bytes, big-endian). On the
/// kernel's own `SHA256`, no CryptoKit. The nonce is the connection's (`Welcome.nonce`, at least `minNonceBytes` from
/// the system CSPRNG); the server refuses a repeated or lower request id on a connection, so a proof is good for one request.
/// Proofs are never logged: `Envelope`'s descriptions leave them out.
public enum OwnerProof {
    public static let minNonceBytes = 16
    /// The nonce length the service sends.
    public static let nonceBytes = 32
    static let blockSize = 64

    public static func make(key: Data, nonce: Data, type: String, id: UInt64, body: Data) -> Data {
        Data(hmac(key: Array(key), message: message(nonce: nonce, type: type, id: id, body: body)))
    }

    /// Whether `proof` is the proof of that request. False for a nonce shorter than `minNonceBytes`. The comparison reads
    /// every byte whatever differs (`constantTimeEqual`).
    public static func verify(proof: Data, key: Data, nonce: Data, type: String, id: UInt64, body: Data) -> Bool {
        guard nonce.count >= minNonceBytes else { return false }
        return constantTimeEqual(Array(proof), Array(make(key: key, nonce: nonce, type: type, id: id, body: body)))
    }

    /// A fresh connection nonce from the system CSPRNG (`SystemRandomNumberGenerator`: `arc4random_buf` on Darwin,
    /// `getrandom` on Linux; Swift's module for Darwin does not export `getentropy`), as `GatewayToken` draws its tokens.
    public static func newNonce() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<nonceBytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func message(nonce: Data, type: String, id: UInt64, body: Data) -> [UInt8] {
        var out: [UInt8] = []
        func field(_ bytes: [UInt8]) {
            let n = UInt32(bytes.count)
            out += [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]
            out += bytes
        }
        field(Array(nonce))
        field(Array(type.utf8))
        field((0..<8).map { UInt8(id >> (56 - 8 * UInt64($0)) & 0xff) })
        field(SHA256.hash(body))
        return out
    }

    /// HMAC-SHA256 (RFC 2104).
    static func hmac(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var k = key.count > blockSize ? SHA256.hash(Data(key)) : key
        k += [UInt8](repeating: 0, count: blockSize - k.count)
        let inner = SHA256.hash(Data(k.map { $0 ^ 0x36 } + message))
        return SHA256.hash(Data(k.map { $0 ^ 0x5c } + inner))
    }

    /// Equal lengths and equal bytes, reading every byte: no return inside the loop (`WireTests.verifyIsConstantTime`).
    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in 0..<a.count { difference |= a[i] ^ b[i] }
        return difference == 0
    }
}

/// The key an owner proof is made with (Plan R Task 15): the text of `<home>/owner.key` (its 64 hex characters, surrounding
/// white space dropped) as UTF-8, and only when its SHA-256 is the hash the owner-key store holds for this home, as
/// `OwnerKey.verify` checks it. The service verifies with it; the app and the CLI sign with it. Read without following a
/// link; nil when the file is missing, is not this user's plain file, or does not verify.
public enum OwnerProofKey {
    public static func load(paths: BrahmaPaths, store: any OwnerKeyStore) -> Data? {
        guard let data = EngineFiles.readNoFollow(OwnerKey.url(paths: paths), under: paths.home, limit: 4096),
              let text = String(data: data, encoding: .utf8),
              let stored = store.hash(for: paths) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, OwnerKey.constantTimeEqual(SHA256.hex(key), stored.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return Data(key.utf8)
    }

    /// The key a suspending command signs with (Plan R Task 16): the text of `<home>/owner.key`, read without following a link,
    /// not checked against the owner-key store here (that store may be the Keychain, which a lock-taking command does not
    /// open): the service checks every proof with its verified key, so a wrong file only makes the proof fail. Throws
    /// `EngineSuspensionError.noOwnerKey` when there is no key to read.
    public static func fromFile(paths: BrahmaPaths) throws -> Data {
        guard let data = EngineFiles.readNoFollow(OwnerKey.url(paths: paths), under: paths.home, limit: 4096),
              let text = String(data: data, encoding: .utf8) else { throw EngineSuspensionError.noOwnerKey }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw EngineSuspensionError.noOwnerKey }
        return Data(key.utf8)
    }
}
