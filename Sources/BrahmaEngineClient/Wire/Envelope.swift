import Foundation
import BrahmaModel

/// One message on the engine socket (Plan R Task 14): a request, its response (same `id`), or an event. `body` is the
/// message as JSON (`JSONValue`, the one in BrahmaModel). `proof` is the owner proof of a request that needs one
/// (`OwnerProof`), base64; it is never printed (`description` leaves it out, and so does its mirror, which `dump` and the
/// test failure messages read).
///
/// Decoding is strict (SVC-4 security review): an envelope with a key it does not know, or whose `v` is not this wire's,
/// does not decode (except the handshake of another version, which decodes with no body so it can be answered with
/// `protocolMismatch`) (`Framing.decode` then refuses the frame and the connection is closed). A request's body is decoded
/// strictly by the service too (`decodeStrict`: a key its type does not know is refused). Responses and events are read
/// laxly (`decode`) on purpose: during an upgrade an app and a service of different builds read each other's `Welcome` and
/// `EngineStatusReport`, and a field one build added must not make the other's status unreadable; a client acts on no
/// field it does not know.
public struct Envelope: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Kind: String, Codable, Sendable { case request, response, event }

    public var v: Int
    public var id: UInt64
    public var kind: Kind
    public var type: String
    public var body: JSONValue
    public var proof: String?

    public init(v: Int = WireProtocol.version, id: UInt64, kind: Kind, type: String, body: JSONValue, proof: String? = nil) {
        self.v = v
        self.id = id
        self.kind = kind
        self.type = type
        self.body = body
        self.proof = proof
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case v, id, kind, type, body, proof }

    /// Unexpected trouble in an envelope (strict decoding).
    package struct Refused: Error, Equatable, Sendable, CustomStringConvertible {
        package var reason: String
        package var description: String { reason }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(Int.self, forKey: .v)
        id = try c.decode(UInt64.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        type = try c.decode(String.self, forKey: .type)
        // The handshake of another wire version (a `Hello`, or its `Welcome`, which carries `Hello`'s type) decodes far
        // enough for its reader to answer or report `protocolMismatch` (`RequestCodec.welcome`, the service's `Hello`):
        // its other keys and its body are that version's business. Any other envelope must be exactly this version's.
        guard v == WireProtocol.version else {
            guard type == Hello.type else { throw Refused(reason: "an envelope of wire version \(v)") }
            body = .null
            proof = nil
            return
        }
        let known = Set(CodingKeys.allCases.map(\.stringValue))
        let any = try decoder.container(keyedBy: AnyKey.self)
        if let unknown = any.allKeys.map(\.stringValue).first(where: { !known.contains($0) }) {
            throw Refused(reason: "an envelope with the unknown key \(String(unknown.prefix(64)))")
        }
        body = try c.decode(JSONValue.self, forKey: .body)
        proof = try c.decodeIfPresent(String.self, forKey: .proof)
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["v": v, "id": id, "kind": kind, "type": type, "body": body,
                                "proof": proof == nil ? "none" : "withheld"], displayStyle: .struct)
    }

    /// The body's canonical bytes (sorted keys), which the owner proof binds.
    public static func canonicalBytes(_ body: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }

    /// `message` as a body.
    public static func bodyOf<T: Encodable>(_ message: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(message))
    }

    /// The body read as `T`, laxly: keys `T` does not know are ignored (responses and events; see the type's comment).
    public func decode<T: Decodable>(_: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(body))
    }

    /// The body read as `T`, strictly (the service's reading of a request): every key in it must be one `T` encodes back
    /// (a key whose value is null may be left out by the encoder), at every depth.
    package func decodeStrict<T: Codable>(_: T.Type) throws -> T {
        let value = try decode(T.self)
        let back = try Self.bodyOf(value)
        if let extra = Self.unknownKey(body, back) {
            throw Refused(reason: "a \(String(type.prefix(64))) with the unknown key \(String(extra.prefix(64)))")
        }
        return value
    }

    /// A key of `given` that `known` (the same value encoded back) does not have, at any depth; nil when there is none.
    static func unknownKey(_ given: JSONValue, _ known: JSONValue) -> String? {
        switch (given, known) {
        case (.object(let g), .object(let k)):
            for (key, value) in g {
                guard let other = k[key] else {
                    if value == .null { continue }
                    return key
                }
                if let deeper = unknownKey(value, other) { return key + "." + deeper }
            }
            return nil
        case (.array(let g), .array(let k)) where g.count == k.count:
            for (a, b) in zip(g, k) { if let deeper = unknownKey(a, b) { return deeper } }
            return nil
        case (.object(let g), _):
            return g.keys.sorted().first
        default:
            return nil
        }
    }

    public var description: String { "\(kind) \(type) #\(id)\(proof == nil ? "" : " (proof withheld)")" }
    public var debugDescription: String { description }
}

/// The wire's version; `Hello` and `Welcome` carry it and a difference is `protocolMismatch`.
public enum WireProtocol {
    public static let version = 1
}
