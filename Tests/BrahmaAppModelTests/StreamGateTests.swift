import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G1 (spec §6.6.2): a value cut by a chunk boundary is always seen whole in one window.
@Suite(.scratch) struct StreamGateTests {
    static let value = "Qz" + "7Kp9Lm2Xw4"

    @Test func everyBoundaryOffset() {
        let gate = DisplayGate(knownValues: [("K", Self.value)])
        let forms = EncodedForms.expand([("K", Self.value)]).map(\.value)
        #expect(forms.count > 5)
        var misses: [String] = []
        for form in forms {
            for size in 8...64 {
                for k in 1..<form.count {
                    // The first boundary (after `size` characters) falls `k` characters into the form.
                    let lead = ((size - k) % size + size) % size
                    let text = String(repeating: "x", count: lead) + form + String(repeating: "y", count: size)
                    if !StreamGate.holds(text, gate: gate, chunk: size) { misses.append("\(form) size \(size) k \(k)") }
                }
            }
        }
        #expect(misses.isEmpty, Comment(rawValue: misses.prefix(10).joined(separator: "\n")))
    }

    /// The overlap is smaller than a large chunk, and a value across that boundary is still found.
    @Test func largeChunksKeepTheOverlap() throws {
        let gate = DisplayGate(knownValues: [("K", Self.value)])
        let overlap = try #require(StreamGate.overlap(for: gate))
        #expect(overlap < 1024)
        for k in 1..<Self.value.count {
            let text = String(repeating: "x", count: 1024 - k) + Self.value + String(repeating: "y", count: 2000)
            #expect(StreamGate.holds(text, gate: gate, chunk: 1024), Comment(rawValue: "k \(k)"))
        }
        #expect(!StreamGate.holds(String(repeating: "clean text ", count: 500), gate: gate, chunk: 1024))
    }

    @Test func unreadAndUnknownFormsFailClosedOrScanWhole() {
        #expect(StreamGate.scan(chunks: ["clean"], gate: .unread))
        let bare = DisplayGate(textGate: GlobalSearch.TextGate(knownValues: [("K", Self.value)]))
        #expect(StreamGate.overlap(for: bare) == nil)
        #expect(StreamGate.scan(chunks: ["aa Qz7Kp9", "Lm2Xw4 bb"], gate: bare), "scanned whole")
    }

    /// G fix round 1 (minor): a value spelled with many hidden characters between its characters (more than the overlap's
    /// 3 per character) is still seen across a chunk boundary.
    @Test func manyHiddenCharactersPerValueCharacter() throws {
        let gate = DisplayGate(knownValues: [("K", Self.value)])
        let overlap = try #require(StreamGate.overlap(for: gate))
        let spelled = Self.value.map { String($0) + String(repeating: "\u{200B}", count: 40) }.joined()
        #expect(spelled.count > overlap)
        #expect(gate.holds(spelled))
        for k in stride(from: 1, to: spelled.count, by: 37) {
            let text = String(repeating: "x", count: 1024 - k) + spelled + String(repeating: "y", count: 2000)
            #expect(StreamGate.holds(text, gate: gate, chunk: 1024), Comment(rawValue: "k \(k)"))
        }
    }
}
