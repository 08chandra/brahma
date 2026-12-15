import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round: the shared helper itself (`TextGate.withholdingEncoded`, `Redactor.applyForReader`).
@Suite(.scratch) struct ReaderRedactionTests {
    typealias Gate = GlobalSearch.TextGate
    static let percent = EncodedSecretGateTests.percentAll(EncodedSecretGateTests.value)

    /// Fix round 2 (owner's ruling): only the span that spells the value goes, not its line.
    @Test func onlyTheSpanIsReplaced() {
        let r = EncodedReaderPathTests.redactor()
        #expect(r.applyForReader("a\nkey \(Self.percent)\r\nc\n") == "a\nkey [redacted PAY_TOKEN]\r\nc\n")
        #expect(r.applyForReader("key " + Self.percent) == "key [redacted PAY_TOKEN]")
        #expect(r.applyForReader(r.applyForReader("a\n" + Self.percent)) == "a\n[redacted PAY_TOKEN]")
        // The raw value is redacted in place, as before; the engine's own text keeps every line.
        #expect(r.applyForReader("k=\(EncodedSecretGateTests.value) ok") == "k=[redacted PAY_TOKEN] ok")
        #expect(r.apply("a\n" + Self.percent) == "a\n" + Self.percent)
        // The fallback's marker reads as a placeholder too, so the redacted editors refuse to save it back.
        #expect(Gate.withheldLine.range(of: #"^\[redacted [^\]]+\]$"#, options: .regularExpression) != nil)
    }

    /// A value written over two lines: no line holds it; the span over both goes, the text around it stays.
    @Test func aValueAcrossLinesLosesOnlyItsSpan() {
        #expect(EncodedReaderPathTests.redactor([("PASS", "correct horse battery")]).applyForReader("top\ncorrect%20h%6Frse\nbattery") == "top\n[redacted PASS]")
    }

    @Test func plainTextIsUnchanged() {
        let gate = EncodedSecretGateTests.gate, r = EncodedReaderPathTests.redactor()
        let plain = EncodedReaderPathTests.plain
        // No stored value: patterns and slug spellings are the redactors' business, not this helper's.
        for s in [plain, "", "\n", "\r\n\r\n", "kb:ops/zq7-rvk #x", "-----BEGIN PRIVATE KEY-----\nsk-abcdefghijklmnopqrstuvwx &amp;", "a\u{0}b%00"] {
            #expect(Array(gate.withholdingEncoded(s).utf8) == Array(s.utf8), "\(s)")
            #expect(Array(r.applyForReader(s).utf8) == Array(r.apply(s).utf8), "\(s)")
        }
        #expect(Redactor().applyForReader(Self.percent) == Self.percent)   // nothing stored
    }

    /// A reload replaces the gate with the values.
    @Test func reloadsReplaceTheGate() {
        let r = EncodedReaderPathTests.redactor()
        #expect(r.applyForReader(Self.percent) == "[redacted PAY_TOKEN]")
        r.update([("OTHER", "another-value-1")], version: "2")
        #expect(r.applyForReader(Self.percent) == Self.percent)
        #expect(r.applyForReader("x " + EncodedSecretGateTests.jsonU("another-value-1")) == "x [redacted OTHER]")
    }

    /// A protected short value counts as a whole token only, encoded too.
    @Test func shortValuesAreWholeTokens() {
        Redactor.protectShortValues(["zx9q"])
        let r = EncodedReaderPathTests.redactor([("PIN", "zx9q")])
        #expect(r.applyForReader("pin %7A%78%39%71.") == "pin [redacted PIN].")
        #expect(r.applyForReader("pin a%7A%78%39%71b") == "pin a%7A%78%39%71b")
    }
}
