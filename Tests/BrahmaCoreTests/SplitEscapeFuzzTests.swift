import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 3, items 1 and 2: a value written in escapes that white space breaks, inside an escape (`%6 8`) or
/// between two of them (`%5A\n%71`), whatever spaces the value itself holds. Seeded: the same cases every run.
@Suite(.scratch) struct SplitEscapeFuzzTests {
    static let gaps = [" ", "\n", "\r\n", "  ", "\t", "\n    ", "\u{00A0}", "\u{200B}\n", "\u{200D}"]

    enum Style: CaseIterable {
        case percent, percentLower, hex, octal, decimal, decimalBare, hexReference, unit, braces, mixed

        /// The escapes that spell `c`, one per element (several bytes of one character are several escapes).
        func escapes(_ c: Unicode.Scalar, _ rng: inout SplitMix) -> [String] {
            let bytes = Array(String(Character(c)).utf8), v = c.value
            switch self {
            case .percent: return bytes.map { String(format: "%%%02X", $0) }
            case .percentLower: return bytes.map { String(format: "%%%02x", $0) }
            case .hex: return bytes.map { String(format: "\\x%02x", $0) }
            case .octal: return bytes.map { String(format: "\\%03o", $0) }
            case .decimal: return ["&#\(v);"]
            case .decimalBare: return ["&#\(v)"]
            case .hexReference: return ["&#x" + String(v, radix: 16) + ";"]
            case .unit: return String(Character(c)).utf16.count == 1 ? [String(format: "\\u%04x", v)] : ["\\u{" + String(v, radix: 16) + "}"]
            case .braces: return ["\\u{" + String(v, radix: 16) + "}"]
            case .mixed: return Style.allCases.dropLast().randomElement(using: &rng)!.escapes(c, &rng)
            }
        }
    }

    /// `units` (each an escape, or a raw character) as one text with 1 to 4 gaps, each inside an escape or between two.
    static func broken(_ units: [(text: String, escape: Bool)], _ rng: inout SplitMix) -> String? {
        var places: [(unit: Int, at: Int)] = []
        for (i, u) in units.enumerated() where u.escape {
            places += (1..<u.text.utf8.count).map { (i, $0) }
            if i > 0, units[i - 1].escape { places += [(i, 0), (i, 0)] }   // as likely as two places inside
        }
        guard !places.isEmpty else { return nil }
        var texts = units.map { Array($0.text.utf8) }
        let chosen = places.shuffled(using: &rng).prefix(Int.random(in: 1...4, using: &rng)).sorted { ($0.unit, $0.at) > ($1.unit, $1.at) }
        for p in chosen { texts[p.unit].insert(contentsOf: gaps.randomElement(using: &rng)!.utf8, at: p.at) }
        return String(decoding: texts.joined(), as: UTF8.self)
    }

    static func randomValue(_ rng: inout SplitMix) -> String {
        let words = ["correct", "horse", "battery", "staple", "caf\u{e9}", "Zq7RvK", "x9", "p@ss", "\u{43F}\u{430}\u{440}", "R&D", "50%", "a\u{1F600}b", "k_2-9"]
        while true {
            let parts = (0..<Int.random(in: 1...4, using: &rng)).map { _ in words.randomElement(using: &rng)! }
            var value = parts[0]
            for p in parts.dropFirst() { value += [" ", " ", " ", "  ", "-", "", "\u{00A0}", "\u{3000}", "\u{2003}", "\u{00A0} "].randomElement(using: &rng)! + p }
            if value.count >= 8 { return value }
        }
    }

    /// One text spelling `value`, encoded once or twice, broken by white space.
    static func text(_ value: String, _ rng: inout SplitMix) -> String? {
        let style = Style.allCases.randomElement(using: &rng)!
        let rawShare = [0, 0, 0.3].randomElement(using: &rng)!
        var units: [(text: String, escape: Bool)] = []
        for c in value.unicodeScalars {
            // A reference without its `;` ends where the next escape starts, never before a raw digit.
            let bare = units.last.map { $0.escape && $0.text.hasPrefix("&") && !$0.text.hasSuffix(";") } == true
            if !bare, c.value < 0x80, c != "%", c != "&", c != "\\", Double.random(in: 0..<1, using: &rng) < rawShare { units.append((String(Character(c)), false)); continue }
            units += style.escapes(c, &rng).map { ($0, true) }
        }
        if Int.random(in: 0..<4, using: &rng) == 0 {
            // The whole text encoded once more; the white space stands in the outer escapes, or in the inner text.
            let inner = units.map(\.text).joined()
            if Bool.random(using: &rng) {   // of ASCII bytes, so each outer escape is one character of the inner text
                return broken(EncodedSecretGateTests.percentAll(inner).split(separator: "%").map { ("%" + $0, true) }, &rng)
            }
            return broken(units, &rng).map { EncodedSecretGateTests.percentAll($0) }
        }
        return broken(units, &rng)
    }

    @Test func noBrokenEscapeHidesAValue() {
        // `GATE_FUZZ_SEED` and `GATE_FUZZ_CASES` run other, longer sequences.
        let environment = ProcessInfo.processInfo.environment
        let total = environment["GATE_FUZZ_CASES"].flatMap(Int.init) ?? 4000
        var rng = SplitMix(seed: environment["GATE_FUZZ_SEED"].flatMap(UInt64.init) ?? 1302)
        var cases = 0, spaced = 0, stored = 0, scanned = 0, shown = 0, wide = 0
        var samples: [String] = []
        while cases < total {
            let value = Self.randomValue(&rng)
            guard let spelled = Self.text(value, &rng) else { continue }
            cases += 1
            if value.contains(" ") { spaced += 1 }
            let r = EncodedReaderPathTests.redactor([("PASS", value)]), gate = r.readerGate()
            let s = "KEEP the 1st line\nkey= \(spelled) ok KEEP2"
            let out = r.applyForReader(s)
            let survives = !out.contains("[redacted PASS]") || gate.stillHoldsValue(out)
            if survives { stored += 1 }
            if EncodedValueFinder(knownValues: [("PASS", value)]).names(in: s).isEmpty { scanned += 1 }
            if !gate.holdsSecret(s) { shown += 1 }
            let exact = out == "KEEP the 1st line\nkey= [redacted PASS] ok KEEP2"
            if !survives, !exact { wide += 1 }
            if survives || !exact || !gate.holdsSecret(s), samples.count < 6 { samples.append("\(value.debugDescription): \(spelled.debugDescription) -> \(out.debugDescription)") }
        }
        let counts = "\(cases) cases (\(spaced) values with a space): \(stored) survive in stored text, \(scanned) pass a scan, \(shown) pass the display gate, \(wide) lose more or less than the value"
        print("split escape fuzz: \(counts)")
        #expect(stored == 0 && scanned == 0 && shown == 0 && wide == 0, "\(counts)\n\(samples.joined(separator: "\n"))")
    }

    /// Ordinary text with stray `%`, whole escapes and the value's own words, its spaces where a writer puts them: every byte kept.
    @Test func proseIsKept() {
        var rng = SplitMix(seed: 77)
        let values = ["passwordreset", "correct horse battery", "open sesame now", "caf\u{e9}cr\u{e8}me"]
        let words = ["password", "reset", "passwordreset", "correct", "horse", "battery", "correcthorse", "open", "sesame", "now", "sesamenow", "caf\u{e9}", "cr\u{e8}me", "20%", "5% ", "%",
                     "20% faster", "100% de", "AT&T", "R&D", "a%20b", "&amp;", "&nbsp;", "\\n", "\\t", "\\\"", "C:\\new", "caf%C3%A9", "%20", "&quot;", "&#39;", "%2 0", "5 %", "6%6 1", "a", "the", ",", "."]
        var cases = 0, damaged = 0, withheld = 0
        var samples: [String] = []
        let redactors = values.map { (value: $0, r: EncodedReaderPathTests.redactor([("PASS", $0)])) }
        while cases < 20_000 {
            let s = (0..<Int.random(in: 3...12, using: &rng)).map { _ in
                words.randomElement(using: &rng)! + [" ", " ", " ", "\n", "  "].randomElement(using: &rng)!
            }.joined()
            let (value, r) = redactors.randomElement(using: &rng)!
            // What a reader sees of it, decoded by the plain decoder: a text that does spell the value is no prose case.
            let seen = ([s] + EncodedText.decodedForms(s)).map { GlobalSearch.TextGate.display($0, inert: false) }
            guard !seen.contains(where: { $0.contains(value) }) else { continue }
            cases += 1
            let out = r.applyForReader(s)
            if out != s { damaged += 1; if samples.count < 6 { samples.append("\(value): \(s.debugDescription) -> \(out.debugDescription)") } }
            if !EncodedValueFinder(knownValues: [("PASS", value)]).names(in: s).isEmpty { withheld += 1 }
        }
        print("split escape prose: \(cases) cases, \(damaged) damaged, \(withheld) named by a scan")
        #expect(damaged == 0 && withheld == 0, "\(damaged), \(withheld) of \(cases)\n\(samples.joined(separator: "\n"))")
    }

    /// The reviewer's cases, one by one.
    @Test func theReportedCases() {
        let value = "correct horse battery", all = EncodedSecretGateTests.percentAll(value)
        let r = EncodedReaderPathTests.redactor([("PASS", value)]), gate = r.readerGate()
        for s in [all.replacingOccurrences(of: "%68", with: "%6 8"), all.replacingOccurrences(of: "%68", with: "%6\n8"),
                  all.replacingOccurrences(of: "%20", with: "%2 0"), all.replacingOccurrences(of: "%72%65", with: "%72\n%65"),
                  "correct %6 8orse battery"] {
            #expect(r.applyForReader("a \(s) b") == "a [redacted PASS] b", "\(s)")
            #expect(gate.holdsSecret("a \(s) b"), "\(s)")
            #expect(SecretScan.findings(diff: "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -0,0 +1,\(s.contains("\n") ? 2 : 1) @@\n+" + s.replacingOccurrences(of: "\n", with: "\n+"),
                                        knownValues: [("PASS", value)]).contains { $0.contains("PASS") }, "\(s)")
        }
        // White space of several bytes in the value, broken at each place between two escapes.
        for wide in ["pass\u{A0}word zebra", "pass\u{3000}word\u{2003}zebra"] {
            let r = EncodedReaderPathTests.redactor([("WIDE", wide)]), gate = r.readerGate()
            let escapes = EncodedSecretGateTests.percentAll(wide).split(separator: "%").map { "%" + $0 }
            for k in 1..<escapes.count {
                let s = escapes[..<k].joined() + "\n" + escapes[k...].joined()
                #expect(r.applyForReader("a \(s) b") == "a [redacted WIDE] b", "\(s.debugDescription)")
                #expect(gate.holdsSecret("a \(s) b"), "\(s.debugDescription)")
                #expect(EncodedValueFinder(knownValues: [("WIDE", wide)]).names(in: s) == ["WIDE"], "\(s.debugDescription)")
            }
        }
        let accented = EncodedReaderPathTests.redactor([("ACC", "caf\u{e9}-k9-Zebra")])
        #expect(accented.applyForReader("a caf\\xc3 \\xa9-k9-Zebra b") == "a [redacted ACC] b")
        // A protected short value stays a whole word, whatever stands next to it once the white space is out.
        Redactor.protectShortValues(["qz7kw"])
        let short = EncodedReaderPathTests.redactor([("PIN", "qz7kw")])
        #expect(short.applyForReader("is %7 1z7kw ok") == "is [redacted PIN] ok")
        #expect(short.applyForReader("is x%7 1z7kw ok") == "is x%7 1z7kw ok")
        // The accepted limit: a raw value that ordinary white space breaks is kept in stored text.
        #expect(r.applyForReader("correct ho rse battery") == "correct ho rse battery")
    }
}
