import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Ruling G-R8: `TextGate.mayHold` is one pass (`NeedleSet`, Aho–Corasick over UTF-16 code units) and answers exactly as the
/// needle-by-needle literal scan it replaced, on fuzzed texts built from the needles' own pieces, unrelated text, surrogate
/// pairs, combining marks and hidden characters.
@Suite(.scratch) struct TextGateMayHoldTests {
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    static let alphabet: [String] = ["a", "b", "A", "Z", "0", "7", "-", "_", " ", "\n", "é", "e\u{301}", "\u{200B}", "\u{FEFF}",
                                     "😀", "👩‍💻", "ｋ", "[", "\"", "/", "+", "="]

    static func values(_ rng: inout Rng) -> [(name: String, value: String)] {
        var out: [(name: String, value: String)] = (0..<(1 + rng.below(6))).map { i in
            let length = 6 + rng.below(20)
            return ("V\(i)", (0..<length).map { _ in alphabet[rng.below(alphabet.count)] }.joined())
        }
        if rng.below(3) == 0 { out += multiLine(&rng) }
        return out
    }

    static let base64: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    /// A multi-line value (PEM-like lines of base64) with the parts the display gate adds for one (`DisplayGate`, G fix
    /// round 1, M1): each line and the stride-16 pieces of its compact text (and its last 16), named as the value.
    static func multiLine(_ rng: inout Rng) -> [(name: String, value: String)] {
        let lines = (0..<(2 + rng.below(4))).map { _ in String((0..<(16 + rng.below(48))).map { _ in base64[rng.below(base64.count)] }) }
        let value = (["-----BEGIN TEST KEY-----"] + lines + ["-----END TEST KEY-----"]).joined(separator: "\n")
        let compact = Array(lines.joined())
        var starts = Array(stride(from: 0, through: compact.count - 16, by: 16))
        if let last = starts.last, last != compact.count - 16 { starts.append(compact.count - 16) }
        return [("PEM", value)] + lines.map { ("PEM", $0) } + starts.map { ("PEM", String(compact[$0..<($0 + 16)])) }
    }

    /// Lone surrogate halves, as raw UTF-16 code units (a Swift `String` built from them would repair them to U+FFFD).
    static let loneSurrogates: [UInt16] = [0xD83D, 0xDE00, 0xDBFF, 0xDC00]

    /// A fuzzed text, built as UTF-16 code units and bridged once (`NSString(characters:length:)`), so a lone surrogate —
    /// a needle cut inside a surrogate pair, or one inserted on its own — reaches both scans as that code unit (both read
    /// the text's UTF-16: `NeedleSet` through `utf16`, the scan through `NSString`).
    static func text(_ rng: inout Rng, from needles: [String]) -> String {
        var out: [UInt16] = []
        for _ in 0..<(1 + rng.below(8)) {
            switch rng.below(5) {
            case 0 where !needles.isEmpty:
                // A needle cut at random UTF-16 offsets (inside a surrogate pair too: the half stays a lone code unit).
                let n = Array(needles[rng.below(needles.count)].utf16)
                let from = rng.below(n.count + 1), to = from + rng.below(n.count - from + 1)
                out += n[from..<to]
            case 1 where !needles.isEmpty:
                out += needles[rng.below(needles.count)].utf16
            case 2:
                out.append(loneSurrogates[rng.below(loneSurrogates.count)])
            default:
                out += (0..<rng.below(12)).map { _ in alphabet[rng.below(alphabet.count)] }.joined().utf16
            }
        }
        return out.withUnsafeBufferPointer { NSString(characters: $0.baseAddress ?? UnsafePointer(bitPattern: 1)!, length: $0.count) } as String
    }

    /// The fuzz reaches lone surrogates as code units (not U+FFFD).
    @Test func fuzzKeepsLoneSurrogates() {
        var rng = Rng(state: 7)
        var seen = false
        for _ in 0..<200 where Self.text(&rng, from: []).utf16.contains(where: { Self.loneSurrogates.contains($0) }) { seen = true }
        #expect(seen)
    }

    @Test func onePassMatchesTheScanOnFuzzedInputs() {
        var rng = Rng(state: 0x5EED_6E8)
        var hits = 0, misses = 0
        for _ in 0..<300 {
            let gate = GlobalSearch.TextGate(knownValues: Self.values(&rng))
            let needles = gate.needles ?? []
            for _ in 0..<40 {
                let s = Self.text(&rng, from: needles)
                let fast = gate.mayHold(s), slow = gate.mayHoldByScan(s)
                #expect(fast == slow, "\(s.debugDescription)")
                if slow { hits += 1 } else { misses += 1 }
            }
        }
        #expect(hits > 100 && misses > 100, "the fuzz covers both answers (\(hits) / \(misses))")
    }

    /// Ruling G-R9: `slugHolds` (one pass over each candidate's slug) answers as the needle-by-needle scan, on fuzzed texts
    /// built from the slug needles, the values as written (so their slug spelling is reached through `KBMarkdown.slug`),
    /// case and separator changes, and the same noise as above.
    @Test func slugOnePassMatchesTheScanOnFuzzedInputs() {
        var rng = Rng(state: 0x5106_6E9)
        var hits = 0, misses = 0
        for _ in 0..<300 {
            let values = Self.values(&rng)
            let gate = GlobalSearch.TextGate(knownValues: values)
            var pieces = gate.slugNeedles + values.map(\.value)
            pieces += pieces.map { $0.uppercased() } + pieces.map { $0.replacingOccurrences(of: "-", with: " ") }
            for _ in 0..<40 {
                let s = Self.text(&rng, from: pieces)
                let fast = gate.slugHolds(s), slow = gate.slugHoldsByScan(s)
                #expect(fast == slow, "\(s.debugDescription)")
                if slow { hits += 1 } else { misses += 1 }
            }
        }
        #expect(hits > 100 && misses > 100, "the fuzz covers both answers (\(hits) / \(misses))")
    }

    /// Overlapping needles and suffix chains (`abcd` inside `xabcdy`, `bc` after a failed `abx`).
    @Test func failureLinksFindEveryNeedle() {
        let set = NeedleSet(["abcd", "bc", "cdz", "aab"])
        for s in ["xabcdy", "abx bc", "aaab", "abcdz", "ab c", ""] {
            let scan = ["abcd", "bc", "cdz", "aab"].contains { (s as NSString).range(of: $0, options: .literal).location != NSNotFound }
            #expect(set.matches(s) == scan, "\(s)")
        }
        #expect(NeedleSet([""]).matches("anything") == false)
        #expect(NeedleSet([]).isEmpty)
    }

    /// The gate's answers are unchanged: a value is still found as written, split by hidden characters, and in its slug form.
    @Test func gateAnswersUnchanged() {
        let gate = GlobalSearch.TextGate(knownValues: [("K", "Zq7Kp2Lm9Xw4Rt8B")])
        #expect(gate.holdsSecret("key Zq7Kp2Lm9Xw4Rt8B here"))
        #expect(gate.holdsSecret("key Zq7Kp2\u{200B}Lm9Xw4Rt8B here"))
        #expect(!gate.holdsSecret("nothing here"))
        #expect(gate.holdsSecret("AKIAABCDEFGHIJKLMNOP"))
    }
}
