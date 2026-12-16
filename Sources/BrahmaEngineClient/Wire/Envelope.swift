import Foundation
import BrahmaModel

/// One message on the engine socket (Plan R Task 14): a request, its response (same `id`), or an event. `body` is the
/// message as JSON (`JSONValue`, the one in BrahmaModel). `proof` is the owner proof of a request that needs one
/// (`OwnerProof`), base64; it is never printed (`description` leaves it out).
public struct Envelope: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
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

    /// The body read as `T`.
    public func decode<T: Decodable>(_: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(body))
    }

    public var description: String { "\(kind) \(type) #\(id)\(proof == nil ? "" : " (proof withheld)")" }
    public var debugDescription: String { description }
}

/// The wire's version; `Hello` and `Welcome` carry it and a difference is `protocolMismatch`.
public enum WireProtocol {
    public static let version = 1
}
