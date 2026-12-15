import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O gate fix: the display gate, the clipboard and desktop notices withhold a stored value in every encoded form the
/// shared gate decodes (`EncodedText`), alone and chained, and keep ordinary text with `%` and `&amp;`.
@MainActor @Suite(.scratch) struct EncodedDisplayGateTests {
    static let value = EncodedSecretGateTestsForms.value
    static let gate = DisplayGate(knownValues: [("PAY_TOKEN", value)])

    @Test func displayGateWithholdsEveryForm() {
        for (name, text) in EncodedSecretGateTestsForms.forms(Self.value) {
            let line = "50% done token=" + text
            #expect(Self.gate.holds(line), "\(name)")
            #expect(Self.gate.show(line).isWithheld, "\(name) show")
            #expect(Self.gate.line(line).isWithheld, "\(name) line")
            #expect(Self.gate.textGate?.holdsSecret(line) == true, "\(name) TextGate")
        }
    }

    @Test func clipboardRefusesEveryForm() {
        for (name, text) in EncodedSecretGateTestsForms.forms(Self.value) {
            #expect(Self.gate.exact("copy " + text, max: 10_000).isWithheld, "\(name)")
        }
        #expect(!Self.gate.exact("50% done &amp; 100%", max: 10_000).isWithheld)
    }

    @Test func notificationFallsBackOnEveryForm() {
        for (name, text) in EncodedSecretGateTestsForms.forms(Self.value) {
            let body = PostedNotice(id: "n", title: "Initech: Deploy", body: "token " + text, target: "inbox", companyId: "c1", askIds: ["1"])
            let g = GatedNotice.make(body, gate: Self.gate, companyName: "Initech")
            #expect(g.isFallback && !g.title.text.contains(text), "\(name) body")
            let title = PostedNotice(id: "n", title: "Initech: " + text, body: "x", target: "inbox", companyId: "c1", askIds: ["1"])
            #expect(GatedNotice.make(title, gate: Self.gate, companyName: "Initech").isFallback, "\(name) title")
        }
        let clean = PostedNotice(id: "n", title: "50% done", body: "a &amp; b, 100%", target: "inbox", companyId: "c1", askIds: ["1"])
        #expect(!GatedNotice.make(clean, gate: Self.gate, companyName: "Initech").isFallback)
    }

    @Test func ordinaryTextIsShown() {
        for line in ["50% done", "a &amp; b &lt;c&gt;", "AT&T", "C:\\Users\\ann", "%20 and %2F", "\\u0041"] {
            #expect(!Self.gate.holds(line), "\(line)")
            #expect(Self.gate.line(line).text == line, "\(line)")
        }
    }

    /// A long text gated in chunks: a zero-padded encoded value far longer than the chunk overlap is still seen.
    @Test func streamGateSeesLongEncodedForms() {
        let padded = EncodedSecretGateTestsForms.entityDec(Self.value, zeros: 600)
        let text = String(repeating: "x", count: 70_000) + padded + String(repeating: "y", count: 1_000)
        #expect(StreamGate.holds(text, gate: Self.gate, chunk: 4_096))
        #expect(LineGate.holds(text, Self.gate))
        #expect(!StreamGate.holds(String(repeating: "50% &amp; ", count: 8_000), gate: Self.gate, chunk: 4_096))
    }

    /// A piece of a multi-line value (a PEM body) inside a JSON string, its lines joined by `\n` escapes.
    @Test func multiLineValueInsideJSONEscapes() {
        let pem = "-----BEGIN KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\nBKcwggSjAgEAAoIBAQC7VJTUt9Us8cKj\n-----END KEY-----"
        let gate = DisplayGate(knownValues: [("PEM", pem)])
        let json = #"{"private_key": "MIIEvQIB\u0041DANBgkq\u0068kiG9w0\u0042AQEFAASC"}"#
        #expect(gate.holds(json))
        #expect(gate.line(json).isWithheld)
    }
}

/// The forms `EncodedSecretGateTests` (BrahmaCoreTests) uses, repeated here (a test target can't import another).
enum EncodedSecretGateTestsForms {
    static let value = "Zq7RvK2mWp9XtB4n"
    static func percentAll(_ s: String) -> String { s.utf8.map { String(format: "%%%02X", $0) }.joined() }
    static func entityDec(_ s: String, zeros: Int = 0) -> String {
        s.unicodeScalars.map { "&#" + String(repeating: "0", count: zeros) + "\($0.value);" }.joined()
    }
    static func entityHex(_ s: String) -> String { s.unicodeScalars.map { "&#x" + String($0.value, radix: 16) + ";" }.joined() }
    static func jsonU(_ s: String) -> String { s.unicodeScalars.map { String(format: "\\u%04X", $0.value) }.joined() }
    static func backslashX(_ s: String) -> String { s.utf8.map { String(format: "\\x%02x", $0) }.joined() }

    static func forms(_ v: String) -> [(name: String, text: String)] {
        [("percent", percentAll(v)), ("entity-dec", entityDec(v)), ("entity-hex", entityHex(v)), ("entity-zeros", entityDec(v, zeros: 10)),
         ("json-u", jsonU(v)), ("backslash-x", backslashX(v)), ("percent(entity)", percentAll(entityDec(v))),
         ("json(percent)", jsonU(percentAll(v))), ("entity(json)", entityDec(jsonU(v))),
         ("percent(entity(json))", percentAll(entityDec(jsonU(v))))]
    }
}
