import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 19 red team, Ruling 90: the provider key never reaches `claude` in an encoded, escaped, split or compressed
/// form — not in a relayed error, not in a whole message, not across stream events.
@Suite(.scratch) struct GatewayKeyRedactorTests {
    static let key = AnthropicFixture.key

    /// The forms a hostile provider could echo the key in.
    static func encodings(_ key: String) -> [String: String] {
        let bytes = Array(key.utf8)
        var out: [String: String] = [
            "raw": key,
            "percent upper": bytes.map { String(format: "%%%02X", $0) }.joined(),
            "percent lower": bytes.map { String(format: "%%%02x", $0) }.joined(),
            "percent non-alphanumerics": key.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!,
            "json \\u": bytes.map { String(format: "\\u%04x", $0) }.joined(),
            "json \\/ mixed": key.replacingOccurrences(of: "-", with: "\\u002d"),
        ]
        for offset in 0..<3 {
            let b64 = (Data(repeating: 0x7a, count: offset) + Data(key.utf8) + Data("tail".utf8)).base64EncodedString()
            out["base64 offset \(offset)"] = b64
            out["base64url offset \(offset)"] = b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        }
        return out
    }

    /// No raw piece of the key, nor a whole encoded form, is left in `text`.
    static func holdsNoKey(_ text: String) -> Bool {
        let probe = KeyLeakScan.forms(key)
        return !probe.contains { text.contains($0) } && !encodings(key).values.contains { text.contains($0) }
            && !KeyRedactor(key: key).leaks(Array(text.utf8))
    }

    @Test func redactsEveryEncodedForm() {
        let redactor = KeyRedactor(key: Self.key)
        for (name, form) in Self.encodings(Self.key) {
            let out = redactor.redact("invalid x-api-key: \(form) (check it)")
            #expect(Self.holdsNoKey(out), "\(name): \(out)")
            #expect(out.contains("[redacted]") || out == KeyRedactor.withheld, "\(name): \(out)")
        }
        // A 16-character piece (a truncated echo) is withheld whole.
        let piece = String(Array(Self.key)[14..<30])
        #expect(redactor.redact("key …\(piece)… rejected") == KeyRedactor.withheld)
    }

    @Test func leavesOrdinaryTextAlone() {
        let redactor = KeyRedactor(key: Self.key)
        let text = "invalid x-api-key; keys look like sk-ant-api03-… and %41%42 or \\u0041 are fine"
        #expect(redactor.redact(text) == text)
        #expect(!redactor.leaks(Array(String(Self.key.prefix(15)).utf8)))
        // base64 of the public prefix alone is not a piece.
        #expect(!redactor.leaks(Array(Data("sk-ant-api03-".utf8).base64EncodedString().utf8)))
    }

    @Test func lenientDecoders() {
        #expect(KeyRedactor.percentDecoded(Array("a%41%4g%".utf8)) == Array("aA%4g%".utf8))
        #expect(KeyRedactor.jsonUnescaped(Array(#"aA\/\"€\q"#.utf8)) == Array(#"aA/"€\q"#.utf8))
    }

    // MARK: Through the gateway

    static func body(stream: Bool) -> String {
        #"{"model":"claude-opus-5-5","max_tokens":64,"messages":[{"role":"user","content":"hi"}]"#
            + (stream ? #","stream":true}"# : "}")
    }

    static func sse(deltas: [String]) -> Data {
        var s = "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\","
            + "\"model\":\"claude-opus-5-5\",\"content\":[],\"usage\":{\"input_tokens\":5,\"output_tokens\":1}}}\n\n"
            + "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
        for d in deltas {
            let text = "\"" + GatewayRefusal.jsonEscaped(d) + "\""
            s += "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\(text)}}\n\n"
        }
        s += "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
            + "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":9}}\n\n"
            + "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
        return Data(s.utf8)
    }

    /// Every `text_delta` text the client received, joined.
    static func streamedText(_ body: [UInt8]) -> String {
        String(decoding: KeyStreamGuard.content(ofEvents: Data(body)), as: UTF8.self)
    }

    /// A provider streams the key ten characters per event: no event alone holds a piece, together they do. The stream is cut
    /// with an error event before the piece completes; the client never holds 16 characters of it.
    @Test func keySplitAcrossStreamEventsIsCut() async throws {
        let parts = stride(from: 0, to: Self.key.count, by: 10).map { String(Array(Self.key)[$0..<min(Self.key.count, $0 + 10)]) }
        let rig = try ModelGatewayRig([FakeUpstream.sse(Self.sse(deltas: ["Here: "] + parts + [" done"]), chunk: 13)])
        let response = try await rig.exchange(Self.body(stream: true), token: rig.grant())
        #expect(response.status == 200)
        #expect(Self.holdsNoKey(response.text) && Self.holdsNoKey(Self.streamedText(response.body)), "\(response.text)")
        #expect(response.text.contains("event: error") && response.text.contains("Brahma: the provider's response was withheld"), "\(response.text)")
        #expect(!response.text.contains("message_stop"))
        #expect(rig.logLines.allSatisfy(Self.holdsNoKey), "\(rig.logLines)")
    }

    /// The same split, percent-encoded and base64-encoded.
    @Test func encodedKeySplitAcrossStreamEventsIsCut() async throws {
        for form in [Self.encodings(Self.key)["percent upper"]!, Self.encodings(Self.key)["base64 offset 1"]!] {
            let parts = stride(from: 0, to: form.count, by: 7).map { String(Array(form)[$0..<min(form.count, $0 + 7)]) }
            let rig = try ModelGatewayRig([FakeUpstream.sse(Self.sse(deltas: parts))])
            let response = try await rig.exchange(Self.body(stream: true), token: rig.grant())
            #expect(response.text.contains("Brahma: the provider's response was withheld"), "\(form): \(response.text)")
            #expect(!Self.streamedText(response.body).contains(form), "\(form)")
        }
    }

    /// A stream with no key is relayed byte for byte (the guard changes nothing it does not withhold).
    @Test func cleanStreamUnchanged() async throws {
        let sse = Self.sse(deltas: ["Hello", ", ", "world"])
        let rig = try ModelGatewayRig([FakeUpstream.sse(sse)])
        let response = try await rig.exchange(Self.body(stream: true), token: rig.grant())
        #expect(response.status == 200 && Data(response.body) == sse)
    }

    /// A whole message whose content holds the key (JSON-escaped) is withheld: the turn ends (400) with no form of the key.
    @Test func wholeMessageHoldingTheKeyIsWithheld() async throws {
        let escaped = Self.encodings(Self.key)["json \\u"]!
        let message = #"{"type":"message","role":"assistant","content":[{"type":"text","text":"\#(escaped)"}],"usage":{"input_tokens":3,"output_tokens":4}}"#
        let rig = try ModelGatewayRig([FakeUpstream.json(200, message)])
        let response = try await rig.exchange(Self.body(stream: false), token: rig.grant())
        #expect(response.status == GatewayRefusal.status, "\(response.status) \(response.text)")
        #expect(response.text.contains("Brahma: the provider's response was withheld: it held the provider key"), "\(response.text)")
        #expect(Self.holdsNoKey(response.text))
    }

    /// Carry item (gzip): a body the transport did not decode cannot be checked, so it is withheld — whole or streamed.
    @Test func compressedBodyIsWithheld() async throws {
        let gzip = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03]) + Data(Self.key.utf8.map { $0 ^ 0x55 })
        let whole = try ModelGatewayRig([.respond(status: 200, headers: ["content-type": "application/json"], chunks: [gzip], hold: false)])
        let a = try await whole.exchange(Self.body(stream: false), token: whole.grant())
        #expect(a.status == GatewayRefusal.status && a.text.contains("withheld: it was compressed"), "\(a.text)")
        let streamed = try ModelGatewayRig([.respond(status: 200, headers: ["content-type": "text/event-stream"], chunks: [gzip + Data("\n\n".utf8)], hold: false)])
        let b = try await streamed.exchange(Self.body(stream: true), token: streamed.grant())
        #expect(b.text.contains("withheld: it was compressed") && !b.body.starts(with: [0x1f, 0x8b]), "\(b.text)")
    }

    /// An upstream error whose message holds a base64 form of the key: relayed redacted, logged without it.
    @Test func upstreamErrorWithAnEncodedKeyIsRedacted() async throws {
        let b64 = Self.encodings(Self.key)["base64 offset 2"]!
        let body = #"{"type":"error","error":{"type":"authentication_error","message":"bad credentials Basic \#(b64)"}}"#
        let rig = try ModelGatewayRig([FakeUpstream.json(401, body)])
        let response = try await rig.exchange(Self.body(stream: false), token: rig.grant())
        #expect(response.status == 400 && Self.holdsNoKey(response.text), "\(response.text)")
        #expect(rig.logLines.allSatisfy(Self.holdsNoKey), "\(rig.logLines)")
    }
}
