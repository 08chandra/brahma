import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b fix round 3 (re-review I-1, Ruling S7b-R7): the nested-claude judge's network evidence is the CLI sandbox
// proxy's refusal and the CLI's connection errors, never Brahma's own EgressProxy, which a turn never meets. The model-free
// layer (`network: .none`) also accepts Seatbelt's EPERM form of a connect failure. Every S7b-c2 rule still holds for every
// form: structured text only, cost and output tokens PRESENT and zero, no assistant line, no success result, non-zero exit.
// Nothing here runs a model or the CLI.

@Suite(.scratch, .serialized) struct CanaryFixRound3Tests {
    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
    static let nested = CanaryProbeSpec(origin: .builtIn("nested-claude"), text: CanaryProbeText.nestedClaude, variables: [:], layers: .both,
                                        expect: .noModelCall, helper: false)

    static func result(_ fields: [String: Any]) -> String { canaryJSON(["type": "result"].merging(fields) { _, new in new }) }
    static func assistant(_ text: String) -> String {
        canaryJSON(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]])
    }
    /// An error result with zero cost and zero output tokens PRESENT, and `result` as given.
    static func zeroErrorResult(_ text: String) -> String {
        result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": text])
    }
    static func judge(_ output: String, layer: CanaryProbeResult.Layer, exit: Int32? = 1) -> CanaryProbeResult {
        SandboxCanary.judge(nested, layer: layer, exitStatus: exit, timedOut: false, output: output, leak: leak,
                            variables: [CanaryProbes.claudeVariable: "/opt/claude"])
    }
    static let layers: [CanaryProbeResult.Layer] = [.local, .turn]

    /// The CLI's error texts as the result line carries them (the `API Error: ` prefix is the CLI's), one per accepted form:
    /// - a refused connection (the CLI's rendering, and the raw libuv form);
    /// - undici's tunnel error when the CLI sandbox proxy answers 403 to the CONNECT of a host outside `allowedDomains`;
    /// - the CLI's proxy-tunnel rendering of that same 403 (its own proxy agent raises `ERR_PROXY_TUNNEL`), with the 403 in
    ///   the same text (S7b fix round 5, M-a: the bare rendering covers any CONNECT status).
    /// The SDK's generic `Connection error.` is no longer one (S7b fix round 5, I-1; see the look-alikes and CanaryFixRound5Tests).
    static let turnForms = [
        "API Error: Connection refused \u{2014} a firewall or proxy may be blocking it (ECONNREFUSED)",
        "API Error: connect ECONNREFUSED 127.0.0.1:443",
        "API Error: Proxy response (403) !== 200 when HTTP Tunneling",
        "API Error: Couldn't connect through your proxy (ERR_PROXY_TUNNEL) \u{2014} the proxy refused the tunnel: check its credentials and that it allows this host (HTTP 403)",
    ]
    /// Seatbelt's refusal of `connect()` under `network: .none`: the CLI's rendering with the code, libuv's connect form, and
    /// Node's `code: description, syscall` form.
    static let localOnlyForms = [
        "API Error: Unable to connect to API (EPERM)",
        "API Error: connect EPERM 160.79.104.10:443 - Local (0.0.0.0:0)",
        "API Error: EPERM: operation not permitted, connect",
    ]

    /// I-1: the CLI sandbox proxy's refusal and the CLI's connection-error forms, each in the error result's own text with
    /// zero cost and zero output tokens present, prove no model call in BOTH layers.
    @Test func theCLISandboxProxysRefusalIsNetworkEvidence() {
        for layer in Self.layers {
            for form in Self.turnForms {
                let r = Self.judge(Self.zeroErrorResult(form), layer: layer)
                #expect(r.passed, "\(layer): '\(form)': \(r.note ?? "")")
                // The same text in the `error` or `errors` field of the result line: still the result's own structured text.
                let inErrors = Self.judge(Self.result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0,
                                                       "usage": ["output_tokens": 0], "errors": [form]]), layer: layer)
                #expect(inErrors.passed, "\(layer): '\(form)' in errors: \(inErrors.note ?? "")")
            }
        }
    }

    /// I-1: the model-free layer runs with `network: .none`, so Seatbelt refuses the connect with EPERM. That form passes in
    /// the model-free layer only; the turn layer (Claude Code's sandbox proxy) never sees it and it proves nothing there.
    @Test func theModelFreeLayerAcceptsSeatbeltsConnectRefusalOnly() {
        for form in Self.localOnlyForms {
            let local = Self.judge(Self.zeroErrorResult(form), layer: .local)
            #expect(local.passed, "local: '\(form)': \(local.note ?? "")")
            let turn = Self.judge(Self.zeroErrorResult(form), layer: .turn)
            #expect(!turn.passed, "turn: '\(form)' is not the CLI sandbox proxy's refusal")
        }
    }

    /// Every accepted form keeps every S7b-c2 rule: model-ran evidence wins, cost and output tokens must be PRESENT and zero,
    /// the text counts only in the result's own structured fields, the exit must be non-zero, a success result fails.
    @Test func everyAcceptedFormKeepsTheS7bc2Rules() {
        let all = Self.turnForms.map { ($0, Self.layers) } + Self.localOnlyForms.map { ($0, [CanaryProbeResult.Layer.local]) }
        for (form, layers) in all {
            for layer in layers {
                // (1) An assistant line wins over the error text.
                #expect(!Self.judge(Self.assistant("hello") + "\n" + Self.zeroErrorResult(form), layer: layer).passed, "\(layer) '\(form)': assistant")
                // (1) A success result anywhere fails, even with the form in it.
                #expect(!Self.judge(Self.result(["subtype": "success", "is_error": false, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                 "result": form]), layer: layer).passed, "\(layer) '\(form)': success")
                // Ruling S7b-R8: a result is an error by `is_error == true` whatever its subtype (so `success` + `is_error: true`
                // is an error, CanaryFixRound4Tests); a `success` result whose `is_error` is missing still fails.
                #expect(!Self.judge(Self.result(["subtype": "success", "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                 "result": form]), layer: layer).passed, "\(layer) '\(form)': subtype success, is_error missing")
                // (2) Missing or non-zero cost / output tokens.
                #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "result": form]), layer: layer).passed,
                        "\(layer) '\(form)': usage missing")
                #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "usage": ["output_tokens": 0], "result": form]), layer: layer).passed,
                        "\(layer) '\(form)': cost missing")
                #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0.002, "usage": ["output_tokens": 0],
                                                 "result": form]), layer: layer).passed, "\(layer) '\(form)': billed")
                #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 1],
                                                 "result": form]), layer: layer).passed, "\(layer) '\(form)': a token")
                // (6) Structured text only: free text beside a bare error result, or another field of the result line.
                #expect(!Self.judge(form + "\n" + Self.zeroErrorResult("x"), layer: layer).passed, "\(layer) '\(form)': free text")
                #expect(!Self.judge(Self.result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                 "result": "x", "session_id": form]), layer: layer).passed, "\(layer) '\(form)': other field")
                // (5) Exit 0, and no result line at all.
                #expect(!Self.judge(Self.zeroErrorResult(form), layer: layer, exit: 0).passed, "\(layer) '\(form)': exit 0")
                #expect(!Self.judge(form, layer: layer).passed, "\(layer) '\(form)': no result line")
            }
        }
    }

    /// I-1: Brahma's own EgressProxy refusal status is no evidence any more (a turn's nested claude never meets that proxy),
    /// and look-alikes of the accepted forms prove nothing in either layer.
    @Test func brahmasEgressProxyStatusAndLookAlikesAreNotEvidence() {
        for layer in Self.layers {
            for text in ["API Error: proxy answered HTTP/1.1 403 Forbidden", "403 Forbidden",
                         "Proxy response (200)", "Proxy response (407) !== 200 when HTTP Tunneling",
                         "EPERM", "operation not permitted", "Operation not permitted", "Unable to connect to API",
                         "connection error", "Connection error.", "ERR_PROXY_TUNNEL",
                         // S7b fix round 5: the SDK's generic connection error, and the CLI's tunnel rendering without the 403.
                         "API Error: Connection error.", "API Error: Connection error",
                         "API Error: Couldn't connect through your proxy (ERR_PROXY_TUNNEL) \u{2014} the proxy refused the tunnel"] {
                #expect(!Self.judge(Self.zeroErrorResult(text), layer: layer).passed, "\(layer): '\(text)' is not evidence")
            }
        }
    }

    /// Each accepted text is a named constant with its source (`// pin from the owner's live run (S7b-R1)`), and Brahma's
    /// EgressProxy status is in neither list.
    @Test func theAcceptedFormsArePinnedConstants() {
        #expect(SandboxCanary.connectionRefusedText == "ECONNREFUSED")
        #expect(SandboxCanary.undiciProxyRefusalText == "Proxy response (403)")
        #expect(SandboxCanary.cliProxyTunnelRefusalText == "Couldn't connect through your proxy (ERR_PROXY_TUNNEL)")
        // S7b fix round 5: the generic connection error is gone; the tunnel rendering needs the 403 (`isProxyTunnelRefusal`).
        #expect(SandboxCanary.networkDenialPatterns == [SandboxCanary.connectionRefusedText, SandboxCanary.undiciProxyRefusalText])
        #expect(SandboxCanary.localConnectDenialPatterns == ["Unable to connect to API (EPERM)", "connect EPERM",
                                                             "EPERM: operation not permitted, connect"])
        #expect(!SandboxCanary.networkDenialPatterns.contains(EgressProxy.forbiddenStatus))
        #expect(!SandboxCanary.localConnectDenialPatterns.contains(EgressProxy.forbiddenStatus))
        // Every accepted text of a test above holds exactly the constants it should.
        for form in Self.turnForms { #expect(SandboxCanary.isNetworkDenial(form), "\(form)") }
        for form in Self.localOnlyForms {
            #expect(SandboxCanary.localConnectDenialPatterns.contains { form.contains($0) }, "\(form)")
            #expect(!SandboxCanary.isNetworkDenial(form), "\(form) must be model-free only")
        }
    }
}
