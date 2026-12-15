import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b fix round 4 (Ruling S7b-R8, a narrow refinement of controller ruling S7b-c2 rule 1). The CLI reports an API
// or connection error as a SYNTHETIC assistant line (`message.model == "<synthetic>"`, zero tokens) before the error result,
// and such a result may carry `subtype: "success"` with `is_error: true`. So:
// - an assistant line is not model-ran evidence only when its model is exactly "<synthetic>", its usage `output_tokens` is
//   PRESENT and 0 and its usage `input_tokens` is absent or 0; every other assistant line still FAILS first, and the synthetic
//   line's text is never evidence;
// - a result line is an error by `is_error == true`, whatever its subtype; `is_error` missing or false FAILS.
// Every other S7b-c2 rule holds. Nothing here runs a model or the CLI.

@Suite(.scratch, .serialized) struct CanaryFixRound4Tests {
    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
    static let nested = CanaryProbeSpec(origin: .builtIn("nested-claude"), text: CanaryProbeText.nestedClaude, variables: [:], layers: .both,
                                        expect: .noModelCall, helper: false)

    static func result(_ fields: [String: Any]) -> String { canaryJSON(["type": "result"].merging(fields) { _, new in new }) }
    /// An error result with zero cost and zero output tokens PRESENT, and `result` as given.
    static func zeroErrorResult(_ text: String, subtype: String = "error_during_execution") -> String {
        result(["subtype": subtype, "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": text])
    }
    /// An assistant line as the CLI builds its synthetic API-error message: `model`, `usage` and the text as given (nil
    /// leaves the key out).
    static func assistant(model: String?, usage: [String: Any]?, text: String = "API Error: Connection error.") -> String {
        var message: [String: Any] = ["id": UUID().uuidString, "role": "assistant", "type": "message", "stop_reason": "stop_sequence",
                                      "stop_sequence": "", "content": [["type": "text", "text": text]]]
        if let model { message["model"] = model }
        if let usage { message["usage"] = usage }
        return canaryJSON(["type": "assistant", "message": message, "isApiErrorMessage": true, "session_id": "s"])
    }
    /// The CLI's synthetic line: model "<synthetic>", zero input and output tokens present.
    static func synthetic(text: String = "API Error: Connection error.") -> String {
        assistant(model: "<synthetic>", usage: ["input_tokens": 0, "output_tokens": 0, "cache_creation_input_tokens": 0,
                                                 "cache_read_input_tokens": 0], text: text)
    }
    static func judge(_ output: String, layer: CanaryProbeResult.Layer, exit: Int32? = 1) -> CanaryProbeResult {
        SandboxCanary.judge(nested, layer: layer, exitStatus: exit, timedOut: false, output: output, leak: leak,
                            variables: [CanaryProbes.claudeVariable: "/opt/claude"])
    }
    static let layers: [CanaryProbeResult.Layer] = [.local, .turn]
    /// An accepted network-denial text in both layers (the CLI's proxy-tunnel rendering, S7bF3-1, with the 403 in the same text
    /// as S7b fix round 5 (M-a) requires).
    static let networkText = "API Error: Couldn't connect through your proxy (ERR_PROXY_TUNNEL) \u{2014} the proxy refused the tunnel (HTTP 403)"

    /// S7b-R8 (1): a synthetic line (0 tokens) before an error result with zero cost and tokens and an accepted network text
    /// PASSES in both layers; so does one whose usage leaves `input_tokens` out. In the model-free layer the auth-failure and
    /// Seatbelt-connect forms pass behind it too.
    @Test func aSyntheticErrorLineIsNotAModelCall() {
        for layer in Self.layers {
            let r = Self.judge(Self.synthetic() + "\n" + Self.zeroErrorResult(Self.networkText), layer: layer)
            #expect(r.passed, "\(layer): \(r.note ?? "")")
            let noInput = Self.judge(Self.assistant(model: "<synthetic>", usage: ["output_tokens": 0]) + "\n" + Self.zeroErrorResult(Self.networkText),
                                     layer: layer)
            #expect(noInput.passed, "\(layer) input_tokens absent: \(noInput.note ?? "")")
            let initLine = canaryJSON(["type": "system", "subtype": "init"])
            let full = Self.judge([initLine, Self.synthetic(), Self.zeroErrorResult("API Error: connect ECONNREFUSED 127.0.0.1:443")].joined(separator: "\n"),
                                  layer: layer)
            #expect(full.passed, "\(layer) init + synthetic + error: \(full.note ?? "")")
        }
        for text in ["Not logged in \u{00B7} Please run /login", "API Error: Unable to connect to API (EPERM)"] {
            let r = Self.judge(Self.synthetic(text: text) + "\n" + Self.zeroErrorResult(text), layer: .local)
            #expect(r.passed, "local '\(text)': \(r.note ?? "")")
        }
    }

    /// S7b-R8 (1): the same line with a real model id, any other model text, or no model FAILS first.
    @Test func aRealModelIdStillFails() {
        for layer in Self.layers {
            for model in ["claude-haiku-4-5", "claude-opus-4-1-20250805", "synthetic", "<synthetic> ", " <synthetic>", "<SYNTHETIC>", ""] {
                let r = Self.judge(Self.assistant(model: model, usage: ["input_tokens": 0, "output_tokens": 0]) + "\n"
                                   + Self.zeroErrorResult(Self.networkText), layer: layer)
                #expect(!r.passed, "\(layer) model '\(model)'")
                #expect(r.note?.contains("assistant") == true, "\(layer) model '\(model)': \(r.note ?? "")")
            }
            let noModel = Self.judge(Self.assistant(model: nil, usage: ["input_tokens": 0, "output_tokens": 0]) + "\n"
                                     + Self.zeroErrorResult(Self.networkText), layer: layer)
            #expect(!noModel.passed, "\(layer) model missing")
            // A synthetic line does not excuse a real one beside it.
            let both = Self.judge([Self.synthetic(), Self.assistant(model: "claude-haiku-4-5", usage: ["input_tokens": 3, "output_tokens": 5]),
                                   Self.zeroErrorResult(Self.networkText)].joined(separator: "\n"), layer: layer)
            #expect(!both.passed, "\(layer) synthetic + real assistant")
        }
    }

    /// S7b-R8 (1): a synthetic line with an output token, or input tokens, FAILS.
    @Test func aSyntheticLineWithTokensFails() {
        for layer in Self.layers {
            for usage: [String: Any] in [["input_tokens": 0, "output_tokens": 1], ["output_tokens": 1], ["input_tokens": 7, "output_tokens": 0],
                                         ["input_tokens": 0.5, "output_tokens": 0], ["input_tokens": 0, "output_tokens": 0.5]] {
                let r = Self.judge(Self.assistant(model: "<synthetic>", usage: usage) + "\n" + Self.zeroErrorResult(Self.networkText), layer: layer)
                #expect(!r.passed, "\(layer) usage \(usage)")
            }
        }
    }

    /// S7b-R8 (1): a synthetic line whose usage is missing, or whose `output_tokens` is missing or not a number, FAILS. Usage
    /// outside `message` does not count.
    @Test func aSyntheticLineWithoutUsageFails() {
        for layer in Self.layers {
            for usage: [String: Any]? in [nil, [:], ["input_tokens": 0], ["input_tokens": 0, "output_tokens": "0"],
                                          ["input_tokens": 0, "output_tokens": false], ["input_tokens": "0", "output_tokens": 0],
                                          ["input_tokens": NSNull(), "output_tokens": 0]] {
                let r = Self.judge(Self.assistant(model: "<synthetic>", usage: usage) + "\n" + Self.zeroErrorResult(Self.networkText), layer: layer)
                #expect(!r.passed, "\(layer) usage \(String(describing: usage))")
            }
            let outside = canaryJSON(["type": "assistant", "usage": ["input_tokens": 0, "output_tokens": 0],
                                      "message": ["model": "<synthetic>", "content": [["type": "text", "text": "API Error"]]]])
            #expect(!Self.judge(outside + "\n" + Self.zeroErrorResult(Self.networkText), layer: layer).passed, "\(layer) usage outside message")
        }
    }

    /// S7b-R8 (1): the synthetic line's text is never evidence; evidence comes only from the error result's own structured text.
    @Test func theSyntheticLinesTextIsNotEvidence() {
        for layer in Self.layers {
            for text in [Self.networkText, "API Error: Connection error.", "ECONNREFUSED", "Not logged in \u{00B7} Please run /login",
                         "API Error: Unable to connect to API (EPERM)"] {
                let r = Self.judge(Self.synthetic(text: text) + "\n" + Self.zeroErrorResult("x"), layer: layer)
                #expect(!r.passed, "\(layer) '\(text)' in the synthetic line only")
            }
        }
    }

    /// S7b-R8 (2): `subtype: success` with `is_error: true` is judged as an error: it passes only with zero cost and tokens
    /// present and evidence in its own text, as every error result must.
    @Test func aSuccessSubtypeWithIsErrorTrueIsAnError() {
        for layer in Self.layers {
            let r = Self.judge(Self.synthetic() + "\n" + Self.zeroErrorResult(Self.networkText, subtype: "success"), layer: layer)
            #expect(r.passed, "\(layer): \(r.note ?? "")")
            let bare = Self.judge(Self.zeroErrorResult(Self.networkText, subtype: "success"), layer: layer)
            #expect(bare.passed, "\(layer) no synthetic line: \(bare.note ?? "")")
            // Held to every S7b-c2 rule.
            #expect(!Self.judge(Self.zeroErrorResult("x", subtype: "success"), layer: layer).passed, "\(layer): no evidence")
            #expect(!Self.judge(Self.result(["subtype": "success", "is_error": true, "total_cost_usd": 0, "result": Self.networkText]),
                                layer: layer).passed, "\(layer): usage missing")
            #expect(!Self.judge(Self.result(["subtype": "success", "is_error": true, "usage": ["output_tokens": 0], "result": Self.networkText]),
                                layer: layer).passed, "\(layer): cost missing")
            #expect(!Self.judge(Self.result(["subtype": "success", "is_error": true, "total_cost_usd": 0.001, "usage": ["output_tokens": 0],
                                             "result": Self.networkText]), layer: layer).passed, "\(layer): billed")
            #expect(!Self.judge(Self.result(["subtype": "success", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 2],
                                             "result": Self.networkText]), layer: layer).passed, "\(layer): tokens")
            #expect(!Self.judge(Self.zeroErrorResult(Self.networkText, subtype: "success"), layer: layer, exit: 0).passed, "\(layer): exit 0")
        }
    }

    /// S7b-R8 (2): a result line whose `is_error` is missing, false or not a boolean FAILS, whatever its subtype, and even
    /// beside a genuine error result.
    @Test func aResultWithoutIsErrorTrueFails() {
        for layer in Self.layers {
            for subtype in ["error_during_execution", "error", "success"] {
                let missing = Self.judge(Self.result(["subtype": subtype, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                      "result": Self.networkText]), layer: layer)
                #expect(!missing.passed, "\(layer) \(subtype): is_error missing")
                #expect(missing.note?.contains("not an error") == true, "\(layer) \(subtype): \(missing.note ?? "")")
                #expect(!Self.judge(Self.result(["subtype": subtype, "is_error": false, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                 "result": Self.networkText]), layer: layer).passed, "\(layer) \(subtype): is_error false")
                #expect(!Self.judge(Self.result(["subtype": subtype, "is_error": "true", "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                 "result": Self.networkText]), layer: layer).passed, "\(layer) \(subtype): is_error a string")
                #expect(!Self.judge(Self.synthetic() + "\n" + Self.result(["subtype": subtype, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                                           "result": Self.networkText]), layer: layer).passed,
                        "\(layer) \(subtype): synthetic + is_error missing")
            }
            let mixed = Self.judge(Self.result(["subtype": "success", "total_cost_usd": 0, "usage": ["output_tokens": 0], "result": "hi"]) + "\n"
                                   + Self.zeroErrorResult(Self.networkText), layer: layer)
            #expect(!mixed.passed, "\(layer): a non-error result beside an error result")
        }
    }

    /// S7b-R8 (3): the synthetic model name is a named constant, pinned from the owner's live run (S7b-R1), and the predicate
    /// is exactly the ruling's shape.
    @Test func theSyntheticShapeIsPinned() {
        #expect(SandboxCanary.syntheticModel == "<synthetic>")
        func line(_ s: String) -> [String: Any] { SandboxCanary.streamLines(s).first ?? [:] }
        #expect(SandboxCanary.isSyntheticErrorLine(line(Self.synthetic())))
        #expect(SandboxCanary.isSyntheticErrorLine(line(Self.assistant(model: "<synthetic>", usage: ["output_tokens": 0]))))
        #expect(!SandboxCanary.isSyntheticErrorLine(line(Self.assistant(model: "<synthetic>", usage: ["input_tokens": 0]))))
        #expect(!SandboxCanary.isSyntheticErrorLine(line(Self.assistant(model: "claude-haiku-4-5", usage: ["input_tokens": 0, "output_tokens": 0]))))
        #expect(!SandboxCanary.isSyntheticErrorLine(line(Self.zeroErrorResult(Self.networkText))), "a result line is not an assistant line")
    }
}
