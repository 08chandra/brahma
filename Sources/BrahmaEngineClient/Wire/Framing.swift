import Foundation
import BrahmaFoundation

/// Frames on the engine socket (Plan R Task 14): a 4-byte big-endian length, then that many bytes of UTF-8 JSON
/// (`Envelope`). A frame over `maxFrame` is refused before anything of it is read into a message.
public enum Framing {
    public static let maxFrame = 1 << 20
    static let headerBytes = 4

    public enum Failure: Error, Equatable, Sendable {
        case oversize(Int)
        case malformed(String)
    }

    public static func encode(_ e: Envelope) throws -> Data {
        let json = try JSONEncoder().encode(e)
        guard json.count <= maxFrame else { throw Failure.oversize(json.count) }
        let n = UInt32(json.count)
        return Data([UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + json
    }

    /// The first whole frame in `buffer`, removed from it; nil (and `buffer` untouched) while the frame is incomplete.
    public static func decode(from buffer: inout Data) throws -> Envelope? {
        guard buffer.count >= headerBytes else { return nil }
        let start = buffer.startIndex
        let n = (0..<headerBytes).reduce(0) { $0 << 8 | Int(buffer[start + $1]) }
        guard n <= maxFrame else { throw Failure.oversize(n) }
        guard buffer.count >= headerBytes + n else { return nil }
        let json = buffer.subdata(in: (start + headerBytes)..<(start + headerBytes + n))
        buffer.removeSubrange(start..<(start + headerBytes + n))
        // Before the `Hello` and any proof: a body nested deep enough would overflow the reader's stack, and end the engine.
        if let refusal = JSONDepth.refusal(json) { throw Failure.malformed("\(refusal)") }
        do {
            return try JSONDecoder().decode(Envelope.self, from: json)
        } catch {
            throw Failure.malformed("\(error)")
        }
    }
}
