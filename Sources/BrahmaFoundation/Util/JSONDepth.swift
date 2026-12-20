import Foundation

/// Asked of JSON from outside the engine (an agent, a model, a repository, the network) before anything decodes it. Foundation's
/// decoders and encoders recurse once per level and more, on a thread whose stack may be 512 KiB: some 150 nested objects, less
/// than a kilobyte, overflow it, and that ends the whole process. This scan neither recurses nor decodes.
package enum JSONDepth {
    /// Deeper than any honest tool call, message or manifest; `JSONDepthTests` shows that the decoders have room for it.
    package static let limit = 64

    package enum Refusal: Error, Equatable, Sendable { case tooDeep, zeroByte }

    /// Nil: no deeper than `limit` levels. Counts the brackets outside strings, in one pass; whether the rest is JSON is the decoder's
    /// to say. A zero byte is refused: no JSON in UTF-8 holds one, the decoders also read UTF-16 and UTF-32, and there the bytes of
    /// a letter would pass for a quote here and hide what follows.
    package static func refusal(_ data: Data) -> Refusal? { data.withUnsafeBytes { scan($0) } }

    package static func refusal(_ text: String) -> Refusal? {
        var text = text
        return text.withUTF8 { scan(UnsafeRawBufferPointer($0)) }
    }

    /// `JSONSerialization.jsonObject` for such JSON: throws the refusal before anything is decoded.
    package static func jsonObject(_ data: Data) throws -> Any {
        if let refusal = refusal(data) { throw refusal }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func scan(_ bytes: UnsafeRawBufferPointer) -> Refusal? {
        var depth = 0, inString = false, escaped = false
        for byte in bytes {
            if byte == 0 { return .zeroByte }
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                if depth > limit { return .tooDeep }
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth = max(0, depth - 1)
            default: break
            }
        }
        return nil
    }
}
