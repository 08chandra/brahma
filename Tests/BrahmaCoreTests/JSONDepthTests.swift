import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `JSONDepth`: what is asked of foreign bytes before anything decodes them.
@Suite(.scratch) struct JSONDepthTests {
    static func nested(_ n: Int) -> String { String(repeating: "[", count: n) + String(repeating: "]", count: n) }

    @Test func countsBracketsOutsideStrings() {
        #expect(JSONDepth.refusal(Self.nested(64)) == nil); #expect(JSONDepth.refusal(Self.nested(65)) == .tooDeep)
        #expect(JSONDepth.refusal(Data(Self.nested(64).utf8)) == nil); #expect(JSONDepth.refusal(Data(Self.nested(65).utf8)) == .tooDeep)
        #expect(JSONDepth.refusal(String(repeating: #"{"a":"#, count: 65)) == .tooDeep, "unfinished too")
        #expect(JSONDepth.refusal(Self.nested(1_000_000)) == .tooDeep)
        // Side by side is not deep.
        #expect(JSONDepth.refusal("[" + String(repeating: "[],{},", count: 1000) + "1]") == nil)
        // Closing brackets with nothing open buy no room.
        #expect(JSONDepth.refusal("]]]]" + Self.nested(65)) == .tooDeep)
        // In a string, after an escaped quote too; and one that ends with an escaped backslash has ended.
        let many = String(repeating: "[", count: 99)
        #expect(JSONDepth.refusal("[\"\(many)\"]") == nil); #expect(JSONDepth.refusal("[\"\\\"\(many)\"]") == nil)
        #expect(JSONDepth.refusal("[\"\\\\\",\(Self.nested(64))]") == .tooDeep)
        #expect(JSONDepth.refusal("") == nil); #expect(JSONDepth.refusal(Data()) == nil)
    }

    /// The decoders also read UTF-16 and UTF-32, where the quote this scan sees is half a letter: those hold zero bytes.
    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf16, .utf32LittleEndian, .utf32BigEndian])
    func aZeroByteIsRefused(encoding: String.Encoding) throws {
        let hidden = "[\"\u{2222}\"," + Self.nested(100) + "]"
        #expect(JSONDepth.refusal(try #require(hidden.data(using: encoding))) == .zeroByte)
        #expect(JSONDepth.refusal("[\"a\0\"]") == .zeroByte)
    }

    /// A slice of a larger buffer is read as itself.
    @Test func aSlice() {
        let data = Data((Self.nested(65) + "[1]").utf8)
        #expect(JSONDepth.refusal(data.suffix(3)) == nil); #expect(JSONDepth.refusal(data.prefix(130)) == .tooDeep)
    }

    /// What it lets through fits the smallest stack the engine decodes on (512 KiB), in this build: each decoder and encoder the
    /// engine uses, at the limit.
    @Test(arguments: [true, false]) func theLimitFitsTheSmallestStack(objects: Bool) throws {
        let limit = JSONDepth.limit
        let text = objects ? String(repeating: #"{"a":"#, count: limit) + "1" + String(repeating: "}", count: limit) : Self.nested(limit)
        #expect(JSONDepth.refusal(text) == nil)
        final class Box: @unchecked Sendable { var done: [String] = [] }
        let box = Box(), ended = DispatchSemaphore(value: 0)
        let thread = Thread {
            defer { ended.signal() }
            let data = Data(text.utf8)
            if let any = try? JSONSerialization.jsonObject(with: data) {
                box.done.append("jsonObject")
                if (try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys])) != nil { box.done.append("data") }
                if !StreamParser.digest(of: ["content": any]).isEmpty, JSONValue.from(any) != .null { box.done.append("digest") }
            }
            if let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                box.done.append("decoder")
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                if (try? encoder.encode(value)) != nil { box.done.append("encoder") }
            }
        }
        thread.stackSize = 512 << 10
        thread.start()
        ended.wait()
        #expect(box.done == ["jsonObject", "data", "digest", "decoder", "encoder"])
    }
}
