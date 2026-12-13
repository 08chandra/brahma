import Testing
import Foundation
@testable import BrahmaCore

/// Ruling G-R8 (bench): the ASCII fast paths of the display pipeline, the slug and the `kb:` scan give the general paths'
/// answers, on fuzzed ASCII (controls, white space, quotes, brackets, `kb:` in every case) and on non-ASCII text.
@Suite(.scratch) struct TextGateFastPathTests {
    static let alphabet: [String] = ["a", "Z", "k", "K", "b", "B", ":", " ", "  ", "\t", "\n", "\r\n", "\r", "\u{0B}", "\u{0C}",
                                     "\u{1F}", "\u{7F}", "\u{00}", "\"", "[", "]", "-", "_", "9", "#", "/", "kb:", "KB:", "kB:"]

    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func fuzz(_ n: Int, seed: UInt64) -> [String] {
        var rng = SeededGenerator(seed: seed)
        return (0..<n).map { _ in (0..<Int.random(in: 0...24, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! }.joined() }
    }

    @Test func asciiDisplayMatchesTheScalarPath() {
        for s in Self.fuzz(3000, seed: 42) + ["", " lead and trail ", "a\r\nb", "say \"hi\" [x]"] {
            for inert in [false, true] {
                #expect(GlobalSearch.TextGate.displayASCII(s, inert: inert) == GlobalSearch.TextGate.displayScalars(s, inert: inert),
                        Comment(rawValue: s.debugDescription))
            }
        }
        // Non-ASCII takes the general path.
        #expect(GlobalSearch.TextGate.display("ﬁ\u{200B}x", inert: false) == GlobalSearch.TextGate.displayScalars("ﬁ\u{200B}x", inert: false))
    }

    @Test func asciiSlugMatchesKBMarkdownSlug() {
        for s in Self.fuzz(3000, seed: 7) + ["Hunter2 Rotation", "A_B-c d"] {
            #expect(GlobalSearch.TextGate.slug(s) == KBMarkdown.slug(s), Comment(rawValue: s.debugDescription))
        }
        #expect(GlobalSearch.TextGate.slug("Ünïcode Ｋey") == KBMarkdown.slug("Ünïcode Ｋey"))
    }

    @Test func kbPrefixMatchesTheCaseInsensitiveSearch() {
        for s in Self.fuzz(3000, seed: 99) {
            #expect(GlobalSearch.TextGate.hasKBPrefix(s) == (s.range(of: "kb:", options: .caseInsensitive) != nil),
                    Comment(rawValue: s.debugDescription))
        }
    }
}
