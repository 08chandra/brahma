import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 2: where a text spells a stored value (`EncodedValueFinder`), and what is taken out of a stored text
/// (`TextGate.withholdingEncoded`): the smallest span, never the line or the text around it.
@Suite(.scratch) struct EncodedValueFinderTests {
    typealias F = EncodedSecretGateTests
    typealias Gate = GlobalSearch.TextGate
    static let value = F.value

    static func redactor(_ name: String, _ value: String) -> Redactor { EncodedReaderPathTests.redactor([(name, value)]) }

    // MARK: The trace

    /// The traced decoder reads exactly what the plain one reads, on any mix of escapes, broken escapes and bytes.
    @Test func tracedDecodingIsTheSame() {
        var rng = SplitMix(seed: 41)
        let parts = ["%", "%7", "%73", "%C3%A9", "%FF", "&", "&amp;", "&#115;", "&#x73;", "&#0", ";", "\\", "\\u0073", "\\ud83d\\ude00",
                     "\\ud83d", "\\x73", "\\163", "\\n", "é", "e\u{301}", "\u{200D}", " ", "\n", "a", "7", "3", "\u{1F600}"]
        for _ in 0..<4000 {
            let s = (0..<Int.random(in: 0...14, using: &rng)).map { _ in parts.randomElement(using: &rng)! }.joined()
            let plain = EncodedText.decodedOnce(s), traced = EncodedText.decodedOnce(TracedText(s))
            #expect(plain.map { Array($0.utf8) } == traced?.bytes, "\(s.debugDescription)")
            guard let traced else { continue }
            #expect(zip(traced.from, traced.to).allSatisfy { $0 < $1 && Int($1) <= s.utf8.count }, "\(s.debugDescription)")
        }
    }

    // MARK: Smallest span (finding 2)

    @Test func everyFormLosesOnlyItsSpan() {
        let r = EncodedReaderPathTests.redactor()
        for (name, text) in EncodedReaderPathTests.forms {
            let out = r.applyForReader("before 50%\nkey=\(text) after\nend")
            // Base64: the value is looked for by the characters that depend on it alone; the last one is padding's too.
            #expect(out == "before 50%\nkey=[redacted PAY_TOKEN]\(name == "base64" ? "g==" : "") after\nend", "\(name): \(out)")
        }
    }

    /// White space between ordinary words joins nothing: prose with a stray `% fa` keeps every word.
    @Test func ordinaryProseIsKept() throws {
        let r = Self.redactor("PASS", "passwordreset")
        for s in ["The build is 20% faster password reset flow", "20% faster\npassword reset", "save 5% add &am p; password  reset", "100% ab\npass word reset"] {
            #expect(r.applyForReader(s) == s, "\(s)")
        }
        // Split inside its own escapes, the value is still found, and only it goes.
        let split = F.percentAll("passwordreset").replacingOccurrences(of: "%73", with: "%7 3")
        #expect(r.applyForReader("a 20% faster x \(split) y") == "a 20% faster x [redacted PASS] y")
        #expect(r.applyForReader("a 20% faster x \(split.replacingOccurrences(of: " ", with: "\n")) y") == "a 20% faster x [redacted PASS] y")
    }

    /// Whatever stands around it, nothing readable is left, and the fallback (a whole line) is never needed.
    @Test func nothingIsLeftAndNoLineIsLost() {
        var rng = SplitMix(seed: 7)
        let r = EncodedReaderPathTests.redactor(), gate = r.readerGate()
        let noise = ["50% ", "a%20b ", "&amp; ", "\n", "x", "é", "\\n", "&#", "%", "\u{200B}", "\u{301}", "7", ";", " "]
        let forms = EncodedReaderPathTests.forms
        for _ in 0..<1500 {
            let left = (0..<4).map { _ in noise.randomElement(using: &rng)! }.joined(), right = (0..<4).map { _ in noise.randomElement(using: &rng)! }.joined()
            let s = "KEEP1 " + left + forms.randomElement(using: &rng)!.text + right + " KEEP2"
            let out = r.applyForReader(s)
            #expect(!gate.stillHoldsValue(out), "\(s.debugDescription) -> \(out.debugDescription)")
            // Bytes: a combining mark may follow the first space.
            #expect(out.utf8.starts(with: "KEEP1 ".utf8) && out.utf8.reversed().starts(with: " KEEP2".utf8.reversed()) && !out.contains(Gate.withheldLine), "\(s.debugDescription) -> \(out.debugDescription)")
        }
    }

    // MARK: Markers (finding 4)

    /// A value that the engine's own markers spell: the marker is not the value, and is not redacted again or withheld.
    @Test func markersDoNotMatchThemselves() {
        for value in ["redacted", "[redacted", "redacted stored", "PAY_TOKEN"] {
            let r = Self.redactor("PAY_TOKEN", value)
            let once = r.applyForReader("a \(F.percentAll(value)) b\nc")
            #expect(once == "a [redacted PAY_TOKEN] b\nc", "\(value): \(once)")
            #expect(r.applyForReader(once) == once, "\(value)")
            // Outside a marker it is still the value.
            #expect(r.applyForReader("x \(value) y") == "x [redacted PAY_TOKEN] y", "\(value)")
        }
    }

    // MARK: Short derived forms (finding 5)

    /// A long value whose drawn form is under 8 characters (its white space collapses) is still gated in that form.
    @Test func shortDrawnFormsOfALongValue() {
        let r = Self.redactor("PAD", "q7      z4")
        #expect(r.applyForReader("is q7      z4 ok") == "is [redacted PAD] ok")
        #expect(r.applyForReader("is q7 z4 ok") == "is [redacted PAD] ok")
        #expect(r.applyForReader("is q7%20z4 ok") == "is [redacted PAD] ok")
        // Whole tokens only, as a protected short value.
        #expect(r.applyForReader("xq7 z45") == "xq7 z45")
    }

    // MARK: Canonical equality (finding 6)

    /// `é` as one scalar or two is one character to `==` but two spellings to a byte search: each is found, whichever is stored.
    @Test func bothSpellingsOfACharacter() {
        let one = "caf\u{e9}-k9-Zebra", two = "cafe\u{301}-k9-Zebra"
        for stored in [one, two] {
            let r = Self.redactor("ACC", stored)
            for shown in [one, two, F.percentAll(one), F.percentAll(two), F.jsonU(one), F.jsonU(two)] {
                let out = r.applyForReader("<\(shown)>")
                #expect(Array(out.utf8) == Array("<[redacted ACC]>".utf8), "stored \(Array(stored.utf8)), shown \(shown.debugDescription): \(out.debugDescription)")
            }
        }
    }

    /// A combining mark after the value makes its last character another one: the bytes are the value all the same.
    @Test func aMarkAfterTheValue() {
        let r = EncodedReaderPathTests.redactor()
        let out = r.applyForReader("k \(Self.value)\u{301} z")
        #expect(!out.unicodeScalars.elementsEqual("k \(Self.value)\u{301} z".unicodeScalars) && !out.contains("Zq7Rv"), "\(out)")
    }

    // MARK: A text cut before the gate (finding 8)

    @Test func aValueTheCutWentThrough() {
        let r = EncodedReaderPathTests.redactor()
        for (name, text) in F.forms(Self.value) + [("raw", Self.value)] where !name.hasPrefix("percent(") && !name.contains("(") {
            let units = Array(text.utf8)
            for keep in stride(from: units.count / 2, to: units.count, by: max(1, units.count / 9)) {
                let cut = "log line\nkey " + String(decoding: units.prefix(keep), as: UTF8.self)
                let out = r.applyForReader(cut, cutAtEnd: true)
                #expect(out == "log line\nkey [redacted PAY_TOKEN]", "\(name) at \(keep): \(out)")
            }
        }
        #expect(r.applyForReader("ends in Zq7", cutAtEnd: true) == "ends in Zq7")   // under 4 characters
        #expect(r.applyForReader("plain 50%", cutAtEnd: true) == "plain 50%")
    }
}

/// A seeded generator: the same cases every run.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
