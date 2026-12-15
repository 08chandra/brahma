import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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

    /// G12b review: every ASCII byte alone and every pair of them, exhaustively, through each fast path and its general path.
    @Test func everyASCIIByteAndPairMatchesTheGeneralPaths() {
        let singles = (0..<128).map { String(UnicodeScalar(UInt8($0))) }
        var all = singles
        for a in singles { for b in singles { all.append(a + b) } }
        for s in all {
            for inert in [false, true] {
                #expect(GlobalSearch.TextGate.displayASCII(s, inert: inert) == GlobalSearch.TextGate.displayScalars(s, inert: inert),
                        Comment(rawValue: s.debugDescription))
            }
            #expect(GlobalSearch.TextGate.slug(s) == KBMarkdown.slug(s), Comment(rawValue: s.debugDescription))
            #expect(GlobalSearch.TextGate.hasKBPrefix(s) == (s.range(of: "kb:", options: .caseInsensitive) != nil),
                    Comment(rawValue: s.debugDescription))
        }
        // `kb:` across three bytes, in every case.
        for k in ["k", "K"] { for b in ["b", "B"] { #expect(GlobalSearch.TextGate.hasKBPrefix("x" + k + b + ":y")) } }
    }

    /// G12b review: `holdsSecret` (every G-R8/G-R9 fast path) gives the answer of the scan with none
    /// (`holdsSecretByScan`), end to end, on generated secrets and texts: mixed case, non-ASCII, confusables (full-width,
    /// compatibility forms), embedded zero-width and default-ignorable characters (G-R13), slugs and `kb:` refs.
    @Test func holdsSecretMatchesTheScanEndToEnd() {
        var rng = SeededGenerator(seed: 1213)
        let letters = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        func secret() -> String {
            String((0..<Int.random(in: 16...24, using: &rng)).map { _ in letters.randomElement(using: &rng)! })
        }
        let secrets = (0..<6).map { _ in secret() } + ["Hunter2 Rotation", "Pässwörd-Ünïcode-2026", "ＦｕｌｌＷｉｄｔｈＳｅｃｒｅｔ99"]
        let gate = GlobalSearch.TextGate(knownValues: secrets.enumerated().map { ("V\($0.offset)", $0.element) })
        let splitters = ["\u{200B}", "\u{FEFF}", "\u{2060}", "\u{FE0F}", "\u{034F}", "\u{00AD}", " ", "\n", "\u{202E}"]
        func variants(_ v: String) -> [String] {
            let mid = v.index(v.startIndex, offsetBy: v.count / 2)
            var out = [v, v.lowercased(), v.uppercased(), String(v.prefix(v.count - 1)), "\"" + v + "\"", "[" + v + "]"]
            out += splitters.map { String(v[..<mid]) + $0 + String(v[mid...]) }
            // Full-width confusables of the ASCII letters and digits.
            out.append(String(String.UnicodeScalarView(v.unicodeScalars.map { s in
                (0x21...0x7E).contains(s.value) ? Unicode.Scalar(s.value + 0xFEE0)! : s
            })))
            out.append("kb:handbook/page#" + KBMarkdown.slug(v))
            out.append("see kb:Ops#" + v.lowercased().replacingOccurrences(of: " ", with: "-") + "-notes")
            return out
        }
        let noise = ["", "the ", "line: ", "Ünïcode ", "ﬁle ", "→ ", "kb:x ", "KB:y/"]
        var texts: [String] = []
        for v in secrets {
            for t in variants(v) {
                let pre = noise.randomElement(using: &rng)!, post = noise.randomElement(using: &rng)!
                texts.append(pre + t + post)
            }
        }
        texts += (0..<400).map { _ in Self.fuzz(1, seed: rng.next()).first! + secret() }
        texts += Self.fuzz(500, seed: 5)
        for t in texts {
            #expect(gate.holdsSecret(t) == gate.holdsSecretByScan(t), Comment(rawValue: t.debugDescription))
        }
    }

    /// Ruling G-R13: every default-ignorable code point is invisible to the gate, so a value split by one (U+FE0F, U+034F,
    /// a Hangul filler, a Mongolian selector, a tag variation selector) is caught; none is ASCII, so the fast paths stay exact.
    @Test func defaultIgnorablesAreInvisibleAndNeverASCII() {
        let value = "Zq7RvK2mWp9XtB4n"
        let gate = GlobalSearch.TextGate(knownValues: [("PAY_TOKEN", value)])
        for v: UInt32 in [0xFE0F, 0x034F, 0xFE00, 0x115F, 0x1160, 0x3164, 0x180B, 0x180C, 0x180D, 0xE0100, 0xE01EF] {
            let split = String(Character(Unicode.Scalar(v)!))
            #expect(SecretGate.isInvisible(Unicode.Scalar(v)!), Comment(rawValue: String(v, radix: 16)))
            #expect(gate.holdsSecret("a " + value.prefix(8) + split + value.dropFirst(8) + " b"), Comment(rawValue: String(v, radix: 16)))
        }
        for v in UInt32(0)..<0x110000 {
            guard let s = Unicode.Scalar(v), s.properties.isDefaultIgnorableCodePoint else { continue }
            #expect(v >= 0x80 && SecretGate.isInvisible(s))
        }
    }
}
