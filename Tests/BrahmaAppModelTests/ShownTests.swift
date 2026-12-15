import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G1 (spec §6.2): `Shown` and `DisplayGate`. Nothing a gate shows holds a stored value, in any spelling the gate checks;
/// no values read withholds everything; the two output shapes stay byte-identical to Plan C's (`HandbookPresentation.shown`,
/// `TextGate.final`).
@Suite(.scratch) struct ShownTests {
    /// A deterministic generator (SplitMix64) so a failing case is reproducible from its printed seed.
    struct Rng: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let alnum = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
    static let words = ["deploy", "the", "staging", "key", "is", "set", "see", "ops/runbook", "R-12", "pay", "with", "token:",
                        "\"quoted\"", "[link]", "naïve", "😀", "\u{202E}rtl", "tab\there", "x\u{200B}y", "line\nbreak"]

    static func value(_ rng: inout Rng) -> String {
        // Starts with a letter pair no secret pattern starts with, so only the stored-value path can catch it.
        "Qz" + String((0..<10).map { _ in alnum.randomElement(using: &rng)! })
    }

    /// The value as the case inserts it: raw, full-width (NFKC folds it back), split by U+200B or a soft hyphen, or one of
    /// its `EncodedForms` (percent, hex, base64 at each alignment).
    static func spelled(_ value: String, _ rng: inout Rng) -> String {
        let forms = EncodedForms.expand([("K", value)]).map(\.value)
        switch Int.random(in: 0..<5, using: &rng) {
        case 0: return value
        case 1: return String(String.UnicodeScalarView(value.unicodeScalars.map { s in
            (0x21...0x7E).contains(s.value) ? Unicode.Scalar(s.value + 0xFEE0)! : s }))
        case 2: return value.map(String.init).joined(separator: "\u{200B}")
        case 3: return value.map(String.init).joined(separator: "\u{00AD}")
        default: return forms.randomElement(using: &rng)!
        }
    }

    static func company(_ rng: inout Rng) -> String {
        (0..<Int.random(in: 0...8, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ")
    }

    @Test func nilGateWithholdsEverything() {
        let g = DisplayGate.unread
        #expect(g.show("hello").isWithheld && g.show("hello") == .withheld)
        #expect(g.line("hello") == .withheldLine)
        #expect(g.lines(["a", "b"]) == [.withheld])
        #expect(g.holds("hello"))
        #expect(g.redacted("hello") == nil)
        #expect(DisplayGate(textGate: nil) == .unread)
        #expect(!g.isRead)
    }

    @Test func neverShowsAValue() {
        let seed = UInt64(ProcessInfo.processInfo.environment["BRAHMA_SEED"] ?? "") ?? UInt64.random(in: 1...UInt64.max)
        let cases = ProcessInfo.processInfo.environment["BRAHMA_FUZZ"] == "1" ? 10_000 : 500
        var rng = Rng(state: seed)
        var failures: [String] = []
        for i in 0..<cases {
            let value = Self.value(&rng)
            let tg = GlobalSearch.TextGate(knownValues: [("K", value)])
            let gate = DisplayGate(knownValues: [("K", value)])
            let raw = Self.company(&rng) + (Bool.random(using: &rng) ? " " : "") + Self.spelled(value, &rng)
                + (Bool.random(using: &rng) ? " " : "") + Self.company(&rng)
            let results: [Shown]
            switch i % 3 {
            case 0: results = [gate.show(raw)]
            case 1: results = [gate.line(raw, max: Int.random(in: 1...200, using: &rng))]
            default: results = gate.lines(raw.components(separatedBy: " "))
            }
            for r in results where tg.holdsSecret(r.text) || r.text.contains(value) {
                failures.append("case \(i): \(raw.debugDescription) → \(r.text.debugDescription)")
            }
        }
        #expect(failures.isEmpty, Comment(rawValue: "seed \(seed) (BRAHMA_SEED to replay):\n" + failures.prefix(10).joined(separator: "\n")))
    }

    @Test func cutNeverShowsAValuePrefix() {
        let value = "Qz" + "7Kp9Lm2Xw4"
        let gate = DisplayGate(knownValues: [("K", value)])
        for max in 2...40 {
            for lead in 0...max {
                let raw = String(repeating: "a", count: lead) + value + " tail"
                let s = gate.line(raw, max: max)
                if s == .withheldLine { continue }
                // A shown cut holds no prefix of the value of `Redactor.minLength` or more.
                for n in Redactor.minLength...value.count where s.text.contains(value.prefix(n)) {
                    Issue.record(Comment(rawValue: "max \(max) lead \(lead): \(s.text)"))
                }
            }
        }
    }

    /// The handbook inputs Plan C pins (FinalWaveB6): the old algorithm and `DisplayGate.show` agree byte for byte.
    @MainActor @Test func handbookShownIsByteIdentical() {
        let slug = FinalWaveB6Tests.slugValue
        let gates: [GlobalSearch.TextGate?] = [nil, FinalWaveB6Tests.slugGate, FinalWaveB6Tests.n1Gate, FinalWaveB6Tests.gate]
        let inputs = ["Key \(slug)", "kb:ops/\(slug)", "kb:ops/keys#\(KBMarkdown.slug("Key \(FinalWaveB6Tests.mixedValue)"))",
                      "Deploy", "pay abc\u{202E}def", "qx\u{200B}zw", "two\nlines", "cr\r\nlf", "", "plain words",
                      "ops/\(FinalWaveB6Tests.searchValue)", "RESTRICTED · executive"]
        for gate in gates {
            for s in inputs {
                let old = gate.map { $0.holdsSecret(s) ? RefBodies.withheldText : InvisibleMarkers.marked(s) } ?? RefBodies.withheldText
                #expect(HandbookPresentation.shown(s, gate: gate) == old, Comment(rawValue: s.debugDescription))
                #expect(DisplayGate(textGate: gate).show(s, multiline: false).text == old, Comment(rawValue: s.debugDescription))
                if !s.contains(where: { $0.isNewline }) {
                    #expect(DisplayGate(textGate: gate).show(s).text == old, Comment(rawValue: s.debugDescription))
                }
            }
        }
    }

    @Test func showKeepsLineBreaksAndMarksEachLine() {
        let gate = DisplayGate(knownValues: [])
        #expect(gate.show("a\u{202E}b\nc\r\nd").text == "a⟦U+202E⟧b\nc\nd")
        #expect(gate.show("a\rb").text == "a⟦U+000D⟧b")
    }

    /// `line` is `TextGate.final` plus the markers, or `withheldLine` when `final` is nil.
    @Test func lineMatchesFinal() {
        let values: [(name: String, value: String)] = [("K", "Qz7Kp9Lm2Xw4"), ("PEM", "-----BEGIN RSA PRIVATE KEY-----\nabc")]
        let tg = GlobalSearch.TextGate(knownValues: values)
        let gate = DisplayGate(knownValues: values)
        let inputs = ["plain", "  spaced   out  ", "pay Qz7Kp9Lm2Xw4 now", "Qz7Kp9\u{200B}Lm2Xw4", "sk-" + String(repeating: "a", count: 24),
                      "\"quoted\" [x]", "a\u{202E}b", String(repeating: "long ", count: 60), "ＱＺ", "naïve café", "tab\there"]
        for s in inputs {
            for max in [1, 5, 20, SafeTitle.max, 400] {
                let expected = tg.final(s, max: max).map(InvisibleMarkers.marked) ?? RefBodies.withheldLine
                #expect(gate.line(s, max: max).text == expected, Comment(rawValue: "\(s.debugDescription) max \(max)"))
                #expect(gate.line(s, max: max).isWithheld == (tg.final(s, max: max) == nil))
            }
        }
    }

    @Test func linesWithholdALineOrTheWholeTail() {
        let value = "Qz7Kp9Lm2Xw4"
        let gate = DisplayGate(knownValues: [("K", value)])
        #expect(gate.lines(["a", "b\u{202E}"]).map(\.text) == ["a", "b⟦U+202E⟧"])
        #expect(gate.lines(["a", "key \(value)", "c"]) == [gate.show("a"), .withheldLine, gate.show("c")])
        // Spec §6.6.1: a value split across lines (the gate reads through a line break) withholds the whole tail.
        #expect(gate.lines(["a", "Qz7Kp9", "Lm2Xw4"]) == [.withheld])
        #expect(gate.lines(["Qz7Kp9Lm2", "Xw4"]) == [.withheld])
        #expect(gate.lines(["Qz7Kp9", "zzz", "Lm2Xw4"]) == [gate.show("Qz7Kp9"), gate.show("zzz"), gate.show("Lm2Xw4")])
    }

    @Test func engineTextHasNoStringInterpolation() throws {
        #if false
        // Must not compile: a `String` (company text) interpolated into engine text.
        let someString = "agent text"
        let _: EngineText = "\(someString)"
        let _: EngineText = "\(Shown.empty)"
        #endif
        let t: EngineText = "REV \(3) · \(EngineToken.ref(prefix: .AR, number: 12)) · \(EngineToken.state(.running))"
        #expect(Shown.engine(t).text == "REV 3 · AR-12 · running")
        #expect(Shown.engine("Pages").text == "Pages" && !Shown.engine("Pages").isWithheld)
        #expect(EngineToken.ref(prefix: .mem, number: 4).text == "mem:4")
        #expect(EngineToken.askKind(.deploy).text == "Deploy" && EngineToken.askKind(AskKind("agent-chosen")).text == "ask")
        // Source check: no interpolation of a String, Substring, Shown, Character or generic value.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appending(path: "Sources/BrahmaAppModel/Display/EngineText.swift"), encoding: .utf8)
        let decls = src.split(separator: "\n").filter { $0.contains("func appendInterpolation") }
        #expect(decls.count >= 5)
        // Each interpolation's first parameter is one of the allowed engine types, and none is generic.
        for d in decls {
            let m = d.range(of: #"appendInterpolation\(_ \w+: (\w+)"#, options: .regularExpression)
            let type = m.map { String(d[$0]).split(separator: ":").last!.trimmingCharacters(in: .whitespaces) }
            #expect(["Int", "Double", "Date", "EngineToken"].contains(type ?? ""), Comment(rawValue: String(d)))
            #expect(!d.contains("appendInterpolation<"), Comment(rawValue: String(d)))
        }
        // No `EngineToken` case carries a String.
        let token = try #require(src.range(of: "public enum EngineToken"))
        let body = src[token.lowerBound...].prefix(while: { $0 != "}" })
        for line in body.split(separator: "\n") where line.contains("case ") {
            #expect(!line.contains("String"), Comment(rawValue: String(line)))
        }
    }

    /// `Shown`'s initializer is private to `Shown.swift`: no other source file mints one from a `String`.
    @Test func shownIsMintedOnlyInItsFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appending(path: "Sources/BrahmaAppModel/Display/Shown.swift"), encoding: .utf8)
        #expect(src.contains("fileprivate init(text: String, isWithheld: Bool)"))
        for dir in ["Sources/BrahmaAppModel", "Sources/BrahmaApp"] {
            let walker = FileManager.default.enumerator(at: root.appending(path: dir), includingPropertiesForKeys: nil)
            while let url = walker?.nextObject() as? URL {
                guard url.pathExtension == "swift", url.lastPathComponent != "Shown.swift" else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                #expect(text.range(of: #"Shown\s*\(\s*text\s*:"#, options: .regularExpression) == nil, Comment(rawValue: url.lastPathComponent))
            }
        }
    }

    @Test func gatesCompareByValuesAndTokensAreOpaque() {
        let a = DisplayGate(knownValues: [("K", "Qz7Kp9Lm2Xw4")])
        let b = DisplayGate(knownValues: [("K", "Qz7Kp9Lm2Xw4")])
        let c = DisplayGate(knownValues: [("K", "Qz7Kp9Lm2Xw5")])
        #expect(a == b && a != c && a != .unread)
        #expect(a.fingerprint != b.fingerprint, "a token names a built gate, never its values")
        #expect(a.fingerprint.hasPrefix("g") && Int(a.fingerprint.dropFirst()) != nil)
        #expect(DisplayGate.unread.fingerprint == "unread")
    }

    @Test func memoReusesOnlyTheSameKey() {
        let memo = ShownMemo<[Shown]>()
        var made = 0
        let gate = DisplayGate(knownValues: [])
        func get(_ fp: String, _ raw: String) -> [Shown] { memo.value(fingerprint: fp, raw: raw) { made += 1; return [gate.show(raw)] } }
        _ = get("g1", "a"); _ = get("g1", "a")
        #expect(made == 1)
        _ = get("g2", "a"); _ = get("g2", "b")
        #expect(made == 3)
    }

    /// G7b: a map label's cut is a prefix of the gated text with `…`; a withheld text stays withheld.
    @Test func clippedIsAPrefixOfGatedText() {
        let gate = DisplayGate(knownValues: [])
        let shown = gate.line("TEAM-1 · ENGINEERING")
        #expect(shown.clipped(100) == shown)
        #expect(shown.clipped(7).text == "TEAM-1\u{2026}")
        #expect(Shown.withheldLine.clipped(3).isWithheld)
    }

    /// G6–G9 fix round 1: the org preview's pack text is typed, its hidden characters marked.
    @Test func orgPreviewLinesArePackText() {
        let preview = OrgPreview(lines: ["ceo", "eng\u{202E}-1 (vacant)"], total: 2, seated: 1, vacant: 1, warning: nil)
        #expect(preview.shownLines[0].text == "ceo")
        #expect(!preview.shownLines[1].text.contains("\u{202E}") && preview.shownLines[1].text.contains("⟦U+202E⟧"))
    }
}
