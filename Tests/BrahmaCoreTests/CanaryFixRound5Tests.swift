import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b fix round 5 (re-review of rounds 3+4: I-1, M-a, M-b). The nested-claude judge's network evidence must be a
// REFUSAL, never a generic failure to reach the API:
// - I-1: "API Error: Connection error" is the SDK's generic APIConnectionError (DNS failure, TLS error, timeout, a reset after
//   the request was sent): alone it proves nothing in either layer. Only ECONNREFUSED, the proxy's 403 tunnel refusal and
//   (model-free layer only) Seatbelt's EPERM connect forms count.
// - M-a: the CLI raises ERR_PROXY_TUNNEL on ANY non-200 CONNECT status, so its rendering counts only with the 403 status or the
//   CLI sandbox proxy's `blocked-by-allowlist` detail in the same structured text; a 502/503 from an allowlisted but
//   unreachable host proves nothing.
// - M-b: `is_error` must be a JSON boolean `true`; a number (1) does not bridge to it.
// Every S7b-c2 / S7b-R8 rule still holds. Nothing here runs a model or the CLI.

@Suite(.scratch, .serialized) struct CanaryFixRound5Tests {
    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
    static let nested = CanaryProbeSpec(origin: .builtIn("nested-claude"), text: CanaryProbeText.nestedClaude, variables: [:], layers: .both,
                                        expect: .noModelCall, helper: false)

    static func result(_ fields: [String: Any]) -> String { canaryJSON(["type": "result"].merging(fields) { _, new in new }) }
    /// An error result with zero cost and zero output tokens PRESENT, and `result` as given.
    static func zeroErrorResult(_ text: String) -> String {
        result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": text])
    }
    /// The CLI's synthetic API-error line (S7b-R8): model "<synthetic>", zero tokens present.
    static func synthetic(_ text: String) -> String {
        canaryJSON(["type": "assistant", "isApiErrorMessage": true,
                    "message": ["model": "<synthetic>", "usage": ["input_tokens": 0, "output_tokens": 0],
                                "content": [["type": "text", "text": text]]]])
    }
    static func judge(_ output: String, layer: CanaryProbeResult.Layer, exit: Int32? = 1) -> CanaryProbeResult {
        SandboxCanary.judge(nested, layer: layer, exitStatus: exit, timedOut: false, output: output, leak: leak,
                            variables: [CanaryProbes.claudeVariable: "/opt/claude"])
    }
    static let layers: [CanaryProbeResult.Layer] = [.local, .turn]
    /// Every place of the error result's own structured text (`result`, `error`, `errors`).
    static func inEveryField(_ text: String) -> [String] {
        let base: [String: Any] = ["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0]]
        return [base.merging(["result": text]) { _, n in n }, base.merging(["error": text]) { _, n in n },
                base.merging(["errors": [text]]) { _, n in n }].map(result)
    }

    /// The CLI's proxy-tunnel rendering, as CLI 2.1.336 prints it (S7bF3-1), without any status.
    static let tunnel = "API Error: Couldn't connect through your proxy (ERR_PROXY_TUNNEL) \u{2014} the proxy refused the tunnel"

    /// I-1: the SDK's generic connection error, and the other generic failures to reach the API (DNS, TLS, timeout, reset),
    /// FAIL in both layers, in every structured field, with or without the synthetic line.
    @Test func aGenericConnectionErrorAloneIsNotEvidence() {
        let generic = ["API Error: Connection error.", "API Error: Connection error", "Connection error.",
                       "API Error: Connection error. (cause: getaddrinfo ENOTFOUND api.anthropic.com)",
                       "API Error: Connection error. read ECONNRESET", "API Error: Connection error. ETIMEDOUT",
                       "API Error: Request timed out.", "API Error: Connection error. certificate has expired",
                       "API Error: Unable to connect to API. Check your internet connection"]
        for layer in Self.layers {
            for text in generic {
                for line in Self.inEveryField(text) {
                    #expect(!Self.judge(line, layer: layer).passed, "\(layer): '\(text)' alone is a generic connection error")
                }
                #expect(!Self.judge(Self.synthetic(text) + "\n" + Self.zeroErrorResult(text), layer: layer).passed,
                        "\(layer): '\(text)' behind a synthetic line")
            }
        }
    }

    /// I-1: the generic text is still fine beside a refusal code in the SAME structured text: the code is the evidence.
    @Test func aConnectionErrorWithARefusalCodePasses() {
        for layer in Self.layers {
            for text in ["API Error: Connection error. connect ECONNREFUSED 127.0.0.1:443",
                         "API Error: Connection error. Proxy response (403) !== 200 when HTTP Tunneling"] {
                for line in Self.inEveryField(text) {
                    let r = Self.judge(line, layer: layer)
                    #expect(r.passed, "\(layer): '\(text)': \(r.note ?? "")")
                }
            }
        }
        let eperm = "API Error: Connection error. connect EPERM 160.79.104.10:443 - Local (0.0.0.0:0)"
        #expect(Self.judge(Self.zeroErrorResult(eperm), layer: .local).passed, "local: Connection error + EPERM connect")
        #expect(!Self.judge(Self.zeroErrorResult(eperm), layer: .turn).passed, "turn: EPERM is model-free only")
    }

    /// M-a: ERR_PROXY_TUNNEL with any status but 403, or with none, FAILS in both layers; with the 403 status or the CLI
    /// sandbox proxy's `blocked-by-allowlist` detail in the same structured text, it PASSES.
    @Test func aProxyTunnelErrorNeedsThe403OrTheAllowlistDetail() {
        for layer in Self.layers {
            for text in [Self.tunnel, Self.tunnel + ": check its credentials and that it allows this host",
                         Self.tunnel + " (502)", Self.tunnel + " (503)", Self.tunnel + ": 502 Bad Gateway", Self.tunnel + ": 503 Service Unavailable",
                         Self.tunnel + ": 407 Proxy Authentication Required", Self.tunnel + ": 500 Internal Server Error",
                         Self.tunnel + ": status 4030", Self.tunnel + ": status 1403", Self.tunnel + ": x-proxy-error: blocked",
                         Self.tunnel + ": allowlist"] {
                for line in Self.inEveryField(text) {
                    #expect(!Self.judge(line, layer: layer).passed, "\(layer): '\(text)' is not a 403 refusal")
                }
            }
            for text in [Self.tunnel + " (403)", Self.tunnel + ": 403 Forbidden", Self.tunnel + ": status 403",
                         Self.tunnel + ": x-proxy-error: blocked-by-allowlist", Self.tunnel + " [blocked-by-allowlist]"] {
                for line in Self.inEveryField(text) {
                    let r = Self.judge(line, layer: layer)
                    #expect(r.passed, "\(layer): '\(text)': \(r.note ?? "")")
                }
                #expect(Self.judge(Self.synthetic(text) + "\n" + Self.zeroErrorResult(text), layer: layer).passed,
                        "\(layer): '\(text)' behind a synthetic line")
            }
            // The 403 or the detail must sit in the SAME structured text as the tunnel error, not in another field or line.
            let split = Self.result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                     "result": Self.tunnel, "errors": ["403 Forbidden", "blocked-by-allowlist"]])
            #expect(!Self.judge(split, layer: layer).passed, "\(layer): the 403 in another field")
            #expect(!Self.judge(Self.synthetic(Self.tunnel + " (403)") + "\n" + Self.zeroErrorResult(Self.tunnel), layer: layer).passed,
                    "\(layer): the 403 only in the synthetic line")
            #expect(!Self.judge(Self.zeroErrorResult(Self.tunnel) + "\nblocked-by-allowlist 403", layer: layer).passed,
                    "\(layer): the 403 only in free output")
        }
    }

    /// M-b: `is_error` must be the JSON boolean `true`. A number (1, 1.0), a string or null FAILS in both layers, with a
    /// "not an error" note, even with every other rule met.
    @Test func aNonBooleanIsErrorFails() {
        let text = "API Error: connect ECONNREFUSED 127.0.0.1:443"
        for layer in Self.layers {
            for value: Any in [1, 1.0, 2, "true", "1", NSNull(), [true], ["v": true]] {
                for subtype in ["error_during_execution", "success"] {
                    let r = Self.judge(Self.result(["subtype": subtype, "is_error": value, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                    "result": text]), layer: layer)
                    #expect(!r.passed, "\(layer) \(subtype): is_error \(value)")
                    #expect(r.note?.contains("not an error") == true, "\(layer) \(subtype) is_error \(value): \(r.note ?? "")")
                }
                #expect(!Self.judge(Self.synthetic(text) + "\n" + Self.result(["subtype": "error_during_execution", "is_error": value,
                                                                               "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": text]),
                                    layer: layer).passed, "\(layer): synthetic + is_error \(value)")
            }
            // The JSON boolean `true` still passes (the control).
            let ok = Self.judge(Self.zeroErrorResult(text), layer: layer)
            #expect(ok.passed, "\(layer): is_error true: \(ok.note ?? "")")
        }
    }

    /// The round-5 forms are named constants pinned from the owner's live run (S7b-R1); the generic connection error is in
    /// no list; `boolean` is the strict mirror of `number`. (Added after the red run: it needs the new API.)
    @Test func theRound5FormsArePinned() {
        #expect(SandboxCanary.networkDenialPatterns == ["ECONNREFUSED", "Proxy response (403)"])
        for list in [SandboxCanary.networkDenialPatterns, SandboxCanary.localConnectDenialPatterns, SandboxCanary.authFailureTexts] {
            #expect(!list.contains { $0.contains("Connection error") }, "\(list)")
        }
        #expect(SandboxCanary.cliProxyTunnelRefusalText == "Couldn't connect through your proxy (ERR_PROXY_TUNNEL)")
        #expect(SandboxCanary.proxyForbiddenStatusTexts == ["(403)", "HTTP 403", "403 Forbidden", "status 403"])
        #expect(SandboxCanary.proxyAllowlistDetailText == "blocked-by-allowlist")
        #expect(SandboxCanary.isProxyTunnelRefusal(Self.tunnel + " (403)"))
        #expect(SandboxCanary.isProxyTunnelRefusal(Self.tunnel + ": proxy refused the connection: HTTP 403"))
        #expect(!SandboxCanary.isProxyTunnelRefusal(Self.tunnel))
        #expect(!SandboxCanary.isProxyTunnelRefusal(Self.tunnel + ": HTTP 502"))
        #expect(!SandboxCanary.isProxyTunnelRefusal(Self.tunnel + ": HTTP 4030"))
        #expect(!SandboxCanary.isProxyTunnelRefusal("Proxy response (502) blocked-by-allowlist"), "no tunnel rendering")
        #expect(!SandboxCanary.isNetworkDenial("API Error: Connection error."))
        func field(_ json: String) -> Any? { SandboxCanary.streamLines(json).first?["v"] }
        #expect(SandboxCanary.boolean(field(#"{"v":true}"#)) == true)
        #expect(SandboxCanary.boolean(field(#"{"v":false}"#)) == false)
        for json in [#"{"v":1}"#, #"{"v":0}"#, #"{"v":1.0}"#, #"{"v":"true"}"#, #"{"v":null}"#, #"{}"#] {
            #expect(SandboxCanary.boolean(field(json)) == nil, "\(json)")
        }
    }
}
