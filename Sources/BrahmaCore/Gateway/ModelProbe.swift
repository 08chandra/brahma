import Foundation

// Plan X1 Task 13: the capability probe (spec §8.2.5). Before a routed (provider, model) serves agent turns, the engine checks
// that it streams, holds the context a turn needs, calls tools reliably (single and multi-step) and, in step 4
// (`ProbeSmoke`, engine side), finishes a real sandboxed `claude` turn. Steps 1–3 are here: every request goes through
// `ModelGateway.handle` — the whole serve path (policy, routing, the meter's reservation under the requesting company's caps,
// the adapter, the provider key read in the gateway's one scope) — with an engine-minted probe grant (`agentId` `"engine"`,
// `TurnGrant.probe`: charges recorded with no turn) and an in-memory `GatewayReplyCapture` instead of a socket. The probe's token
// is minted for the run and ended when it is over.
//
// Nothing here fails open (`GatewayFailOpenLintTests`: no optional try, no defaulted boolean, no empty catch). A refusal from
// the gateway (no cap, no price, a policy refusal, no key) fails the step with the gateway's reason; a model that does not stream,
// does not find the needle in the context, or calls tools below the thresholds is recorded as it is, never rounded up.

/// The pinned probe thresholds (global constraints: streaming · context = min(declared, 64 000 tokens) · tools ≥ 19/20 single +
/// 5/5 multi-step · agentic smoke ≤ 300 s; each other step ≤ 120 s).
public struct ProbeThresholds: Sendable, Equatable {
    /// The context the probe fills (tokens): `min(declared, contextTokens)`.
    public var contextTokens = 64_000
    /// Single-tool prompts sent, and how many must call the right tool with the right arguments.
    public var toolPrompts = 20
    public var toolPasses = 19
    /// Multi-step scripts sent; every one must pass.
    public var multiStepScripts = 5
    /// Awake time each of steps 1–3 may take in all.
    public var stepTimeout: Duration = .seconds(120)
    /// Awake time the agentic smoke turn (step 4) may take.
    public var smokeTimeout: Duration = .seconds(300)

    public init() {}
}

/// The step names a record carries, in order.
public enum ProbeStepName {
    public static let streaming = "streaming"
    public static let context = "context"
    public static let tools = "tools"
    public static let smoke = "smoke"
    public static let all = [streaming, context, tools, smoke]
}

public struct ModelProbe: Sendable {
    public static let thresholds = ProbeThresholds()
    /// The grant's agent: the engine itself.
    public static let agentId = "engine"
    /// The request model every probe request names; the probe grant maps it to the probed (provider, model).
    public static let alias = "brahma-probe"
    /// The most bytes of one reply the probe reads (a provider stream past this fails the step).
    public static let maxReplyBytes = 8 << 20
    /// The input tokens the context step fills, as `GatewayMeter.estimatedInputTokens` counts ASCII (3 bytes a token).
    static let bytesPerContextToken = 3

    let gateway: ModelGateway
    let clock: any AwakeClock
    let thresholds: ProbeThresholds
    let log: @Sendable (String) -> Void
    /// The capture's bound (`maxReplyBytes`; tests lower it to flood a small cap).
    var replyLimit = ModelProbe.maxReplyBytes

    public init(gateway: ModelGateway, clock: any AwakeClock, thresholds: ProbeThresholds = ModelProbe.thresholds,
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.gateway = gateway; self.clock = clock; self.thresholds = thresholds; self.log = log
    }

    // MARK: Refusals and levels

    /// T16 follow-up (Ruling 85): the engine's words for a smoke canary it holds (Ruling 82), in its log line, its owner notice
    /// and `brahma providers probe --wait`.
    public static func smokeCanaryHeld(_ why: String) -> String {
        "the smoke turn's sandbox canary (a subscription turn) is not run: \(why); no probe is claimed until it can run"
    }
    public static let smokeCanaryHeldTitle = "Model probes wait"

    /// Why `model` on `provider` is not probed at all (Ruling 59: a search-capable model id lets the provider reach the network
    /// behind the tool policy; `RouteRules.isSearchCapable`), or nil.
    public static func refusal(provider: Provider, model: String) -> String? {
        guard !model.isEmpty else { return "a probe names a model" }
        if RouteRules.isSearchCapable(model) {
            return "\(provider.id)/\(model) lets the provider search the web for the model, which agent tool rules cannot see; "
                + "search-capable models are not probed"
        }
        return nil
    }

    /// The level `steps` prove: `agent` when streaming, context, tools and the smoke all passed; `textOnly` when streaming and
    /// context passed but tools or the smoke did not; `unavailable` otherwise (a step missing counts as failed).
    public static func level(of steps: [ProbeStepResult]) -> ModelProbeLevel {
        func passed(_ name: String) -> Bool { steps.contains { $0.step == name && $0.passed } }
        guard passed(ProbeStepName.streaming), passed(ProbeStepName.context) else { return .unavailable }
        return passed(ProbeStepName.tools) && passed(ProbeStepName.smoke) ? .agent : .textOnly
    }

    /// `streaming ✓, context 64k ✓, tools 19/20 ✓, smoke ✓`: each step in order with its score (when it has one) and its mark;
    /// a step not run is `not run`.
    public static func summary(_ steps: [ProbeStepResult]) -> String {
        ProbeStepName.all.map { name in
            guard let s = steps.first(where: { $0.step == name }) else { return "\(name) not run" }
            return [name, s.score, s.passed ? "✓" : "✗"].filter { !$0.isEmpty }.joined(separator: " ")
        }.joined(separator: ", ")
    }

    /// The grant a probe of `model` on `provider` runs under: the engine's, with one alias to the probed target, no
    /// pass-through, no server tools, charged with no turn.
    public static func grant(provider: Provider, model: String, companyId: String) -> TurnGrant {
        TurnGrant(turnId: "probe-\(provider.id)-\(UUID().uuidString.lowercased().prefix(8))", companyId: companyId, agentId: agentId,
                  provider: provider.id, aliases: [alias: TurnGrant.RoutedTarget(provider: provider.id, model: model)], probe: true)
    }

    // MARK: Steps 1–3

    /// Steps 1–3 and whether they say anything about the model (Ruling 70, Important 4): `localFailure` names the first gateway
    /// or meter refusal (no cap, no price, no key, busy, unavailable), transport failure or timeout seen on the way — a failure
    /// of the engine's own, after which the steps are no verdict and no record may be saved.
    public struct Run: Equatable, Sendable {
        public var steps: [ProbeStepResult]
        public var localFailure: String?
        /// Every step ran and passed.
        public var passed: Bool { localFailure == nil && steps.count == 3 && steps.allSatisfy(\.passed) }
    }

    /// What one run's `send`s saw of the gateway itself.
    final class Local: @unchecked Sendable {
        private let lock = NSLock()
        private var first: String?
        var failure: String? { lock.withLock { first } }
        func note(_ why: String) { lock.withLock { if first == nil { first = why } } }
    }

    /// Steps 1 (`streaming`), 2 (`context`) and 3 (`tools`), in order, each at most `thresholds.stepTimeout` of awake time, under
    /// one probe grant whose token is ended when this returns. A refused model (`refusal`) gets one failed `streaming` step with
    /// the refusal. `declaredContext`: the model's context window when known; the probe fills `min(declared, 64 000)` tokens.
    public func runGatewaySteps(provider: Provider, model: String, companyId: String, declaredContext: Int? = nil) async -> [ProbeStepResult] {
        await run(provider: provider, model: model, companyId: companyId, declaredContext: declaredContext).steps
    }

    /// `runGatewaySteps` with the local-failure verdict (what the engine's pass uses).
    public func run(provider: Provider, model: String, companyId: String, declaredContext: Int? = nil) async -> Run {
        if let why = Self.refusal(provider: provider, model: model) {
            return Run(steps: [ProbeStepResult(step: ProbeStepName.streaming, passed: false, score: "", detail: "refused: \(why)")])
        }
        let token = gateway.registry.mint(Self.grant(provider: provider, model: model, companyId: companyId))
        defer { gateway.registry.endTurn(token) }
        let local = Local()
        let streaming = await streamingStep(token, local: local)
        let context = await contextStep(token, declared: declaredContext, local: local)
        let tools = await toolsStep(token, local: local)
        for s in [streaming, context, tools] {
            log("model probe \(provider.id)/\(model): \(s.step) \(s.passed ? "passed" : "failed") \(s.score) — \(s.detail)")
        }
        if let why = local.failure { log("model probe \(provider.id)/\(model): no verdict, the gateway itself failed: \(why)") }
        return Run(steps: [streaming, context, tools], localFailure: local.failure)
    }

    /// Step 1: one streamed request; passes when the reply came as a complete event stream with text in it.
    func streamingStep(_ token: GatewayToken, local: Local = Local()) async -> ProbeStepResult {
        let deadline = clock.now + thresholds.stepTimeout
        let body = Self.body(messages: [.user("Reply with exactly the word PONG and nothing else.")], maxTokens: 32)
        let reply = await send(body, token: token, deadline: deadline, local: local)
        switch reply {
        case .message(let m) where m.streamed && m.complete && !m.text.isEmpty:
            return ProbeStepResult(step: ProbeStepName.streaming, passed: true, score: "", detail: "streamed a complete reply: \(Self.shown(m.text))")
        case .message(let m) where !m.streamed:
            return ProbeStepResult(step: ProbeStepName.streaming, passed: false, score: "", detail: "the reply was not an event stream")
        case .message(let m):
            return ProbeStepResult(step: ProbeStepName.streaming, passed: false, score: "",
                                   detail: m.complete ? "the stream carried no text" : "the stream ended without message_stop")
        default:
            return ProbeStepResult(step: ProbeStepName.streaming, passed: false, score: "", detail: reply.failure)
        }
    }

    /// Step 2: a document of `min(declared, contextTokens)` tokens with one needle line in its middle; passes when the reply
    /// names the needle. The score is the context filled (`64k`).
    func contextStep(_ token: GatewayToken, declared: Int?, local: Local = Local()) async -> ProbeStepResult {
        let deadline = clock.now + thresholds.stepTimeout
        let tokens = min(declared.map { max($0, 1) } ?? thresholds.contextTokens, thresholds.contextTokens)
        let score = tokens >= 1000 ? "\(tokens / 1000)k" : "\(tokens)"
        let needle = "BRAHMA-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
        let prompt = "Below is a long document. One line in it reads `KEY: <value>`. Reply with that value alone.\n\n"
            + Self.filler(tokens: tokens, needle: "KEY: \(needle)")
        let body = Self.body(messages: [.user(prompt)], maxTokens: 64)
        let reply = await send(body, token: token, deadline: deadline, local: local)
        guard case .message(let m) = reply else {
            return ProbeStepResult(step: ProbeStepName.context, passed: false, score: score, detail: reply.failure)
        }
        let found = m.text.contains(needle)
        return ProbeStepResult(step: ProbeStepName.context, passed: found, score: score,
                               detail: found ? "found the needle in \(tokens) tokens" : "did not return the needle: \(Self.shown(m.text))")
    }

    /// Step 3: the 20 single-tool prompts, then the 5 multi-step scripts; passes at ≥ `toolPasses` single and every script.
    /// The score is the single count (`19/20`); the detail carries both. Past the step's deadline nothing more is sent: the
    /// prompts left count as misses (and the deadline is a local failure, no verdict).
    func toolsStep(_ token: GatewayToken, local: Local = Local()) async -> ProbeStepResult {
        let deadline = clock.now + thresholds.stepTimeout
        var single = 0
        var misses: [String] = []
        for prompt in ProbeCatalog.toolPrompts.prefix(thresholds.toolPrompts) {
            guard clock.now < deadline else { misses.append("\(prompt.tool.name): \(Reply.timedOut.failure)"); local.note("the tools step timed out"); break }
            let body = Self.body(messages: [.user(prompt.prompt)], maxTokens: 300, tools: [prompt.tool])
            let reply = await send(body, token: token, deadline: deadline, local: local)
            if let why = Self.toolMismatch(reply, expectName: prompt.tool.name, expectInput: prompt.expect) {
                misses.append("\(prompt.tool.name): \(why)")
            } else {
                single += 1
            }
        }
        var multi = 0
        for script in ProbeCatalog.scripts.prefix(thresholds.multiStepScripts) {
            guard clock.now < deadline else { misses.append("\(script.name): \(Reply.timedOut.failure)"); local.note("the tools step timed out"); break }
            if let why = await runScript(script, token: token, deadline: deadline, local: local) { misses.append("\(script.name): \(why)") } else { multi += 1 }
        }
        let singlePassed = single >= min(thresholds.toolPasses, thresholds.toolPrompts)
        let multiPassed = multi >= thresholds.multiStepScripts
        var detail = "single \(single)/\(thresholds.toolPrompts), multi-step \(multi)/\(thresholds.multiStepScripts)"
        if !misses.isEmpty { detail += "; " + Self.shown(misses.prefix(6).joined(separator: "; "), max: 400) }
        return ProbeStepResult(step: ProbeStepName.tools, passed: singlePassed && multiPassed, score: "\(single)/\(thresholds.toolPrompts)",
                               detail: detail)
    }

    /// One multi-step script: each step's expected tool call, its result fed back, then the final answer. Nil when it passed,
    /// else why not.
    func runScript(_ script: ProbeCatalog.Script, token: GatewayToken, deadline: Duration, local: Local = Local()) async -> String? {
        var messages: [Line] = [.user(script.prompt)]
        for (i, step) in script.steps.enumerated() {
            guard clock.now < deadline else { return "step \(i + 1): \(Reply.timedOut.failure)" }
            let reply = await send(Self.body(messages: messages, maxTokens: 400, tools: script.tools), token: token, deadline: deadline, local: local)
            if let why = Self.toolMismatch(reply, expectName: step.tool, expectInput: step.expect) { return "step \(i + 1): \(why)" }
            guard case .message(let m) = reply, let call = m.toolUses.first else { return "step \(i + 1): no tool call" }
            messages.append(.assistant(m.blocks))
            messages.append(.toolResult(id: call.id, content: step.result))
        }
        guard clock.now < deadline else { return "final answer: \(Reply.timedOut.failure)" }
        let final = await send(Self.body(messages: messages, maxTokens: 300, tools: script.tools), token: token, deadline: deadline, local: local)
        guard case .message(let m) = final, m.complete else { return "final answer: \(final.failure)" }
        guard m.text.lowercased().contains(script.answer.lowercased()) else {
            return "final answer did not contain \(script.answer): \(Self.shown(m.text))"
        }
        return nil
    }

    /// Why `reply` is not exactly one call of `expectName`, in a complete message, whose input carries every `expectInput`
    /// value, or nil when it is.
    static func toolMismatch(_ reply: Reply, expectName: String, expectInput: [String: JSONValue]) -> String? {
        guard case .message(let m) = reply else { return reply.failure }
        guard m.complete else { return "the reply ended without message_stop" }
        guard m.toolUses.count == 1, let call = m.toolUses.first else { return m.toolUses.isEmpty ? "no tool call" : "\(m.toolUses.count) tool calls" }
        guard call.name == expectName else { return "called \(shown(call.name)) instead" }
        for (key, want) in expectInput.sorted(by: { $0.key < $1.key }) {
            guard let got = call.input[key] else { return "argument \(key) missing" }
            guard Self.matches(got, want) else { return "argument \(key) was \(shown(Self.text(got)))" }
        }
        return nil
    }

    /// A model argument against the expected one: strings trimmed and case-insensitive; numbers within 1e-9; else equal.
    static func matches(_ got: JSONValue, _ want: JSONValue) -> Bool {
        switch (got, want) {
        case (.string(let g), .string(let w)):
            return g.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == w.lowercased()
        case (.number(let g), .number(let w)):
            return abs(g - w) < 1e-9
        case (.string(let g), .number(let w)):
            // "4" for 4: a model that quotes a number still named the right value.
            return Double(g.trimmingCharacters(in: .whitespaces)).map { abs($0 - w) < 1e-9 } == true
        default:
            return got == want
        }
    }

    // MARK: Sending

    /// A content block as the model returned it (kept whole so a script can echo it back as the assistant turn).
    struct ToolUse: Equatable, Sendable {
        var id: String
        var name: String
        var input: [String: JSONValue]
    }

    /// What one reply came to.
    struct ProbeMessage: Equatable, Sendable {
        var text = ""
        var toolUses: [ToolUse] = []
        /// Every content block, as JSON, in order.
        var blocks: [JSONValue] = []
        var stopReason: String?
        var streamed = false
        /// A stream saw `message_stop`; a JSON message is always complete.
        var complete = false
    }

    enum Reply: Equatable, Sendable {
        case message(ProbeMessage)
        /// The gateway (or the provider, relayed) refused: the HTTP status and the error message.
        case refused(status: Int, message: String)
        /// The step's deadline passed before the reply ended.
        case timedOut
        /// The reply could not be read as a message.
        case malformed(String)

        var failure: String {
            switch self {
            case .message: "unexpected reply"
            case .refused(let status, let message): "refused \(status): \(ModelProbe.shown(message, max: 300))"
            case .timedOut: "timed out"
            case .malformed(let why): "unreadable reply: \(ModelProbe.shown(why))"
            }
        }

        /// A failure of the engine's own, not the model's (Ruling 70, Important 4): a refusal (the gateway's or a provider error
        /// the gateway relayed — a cap, a price, a key, a busy gateway, an unavailable provider), the deadline, or a gateway that
        /// answered nothing or cut the reply. A model's own malformed or wrong answer is not local.
        var localFailure: String? {
            switch self {
            case .message: nil
            case .refused, .timedOut: failure
            case .malformed(let why): why == ModelProbe.nothingAnswered ? failure : nil
            }
        }
    }

    static let nothingAnswered = "the gateway answered nothing"

    /// One request through the gateway's serve path, answered into a capture bounded at `maxReplyBytes` (X1-43), cut at
    /// `deadline` (awake time).
    func send(_ body: Data, token: GatewayToken, deadline: Duration, local: Local = Local()) async -> Reply {
        let reply = await send(body, token: token, deadline: deadline)
        if let why = reply.localFailure { local.note(why) }
        return reply
    }

    func send(_ body: Data, token: GatewayToken, deadline: Duration) async -> Reply {
        guard let lease = gateway.registry.open(token.value) else { return .refused(status: 0, message: "the probe token is not live") }
        let capture = GatewayReplyCapture(limit: replyLimit)
        let reply = GatewayReply(capture: capture, lease: lease)
        defer { _ = reply.finish(); lease.finish() }
        let request = GatewayRequest(endpoint: .messages, query: "", headers: [GatewayHeader(name: "content-type", value: "application/json")],
                                     body: body)
        let gateway = self.gateway, clock = self.clock, grant = lease.grant
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await gateway.handle(request, grant: grant, reply: reply); return true }
            group.addTask {
                // A cancelled wait is not a finished reply (Ruling 70, Minor 1): it reads as timed out, never as finished.
                do { try await clock.sleep(until: deadline) } catch { return false }
                return false
            }
            // Neither child returning (impossible: both return) would read as timed out, never as finished.
            guard let first = await group.next() else { group.cancelAll(); return false }
            group.cancelAll()
            return first
        }
        guard finished else { return .timedOut }
        return Self.read(capture)
    }

    /// The captured reply as a message, a refusal or a malformation. A capture that overflowed `maxReplyBytes` (X1-43: bounded
    /// while buffering, the relay cut at the cap) is too large, whatever it holds.
    static func read(_ capture: GatewayReplyCapture) -> Reply {
        if capture.overflowed { return .malformed("reply too large") }
        guard capture.bytes <= maxReplyBytes else { return .malformed("the reply is over \(maxReplyBytes) bytes") }
        if let json = capture.json {
            let status = capture.status ?? 0
            guard json.count <= maxReplyBytes else { return .malformed("the reply is over \(maxReplyBytes) bytes") }
            let value: JSONValue
            do { value = try JSONDecoder().decode(JSONValue.self, from: json) } catch { return .malformed("the reply is not JSON") }
            if status >= 400 || value.objectValue?["type"]?.stringValue == "error" {
                return .refused(status: status, message: value.objectValue?["error"]?.objectValue?["message"]?.stringValue ?? "no message")
            }
            guard let content = value.objectValue?["content"]?.arrayValue else { return .malformed("the message has no content") }
            var m = ProbeMessage(stopReason: value.objectValue?["stop_reason"]?.stringValue, streamed: false, complete: true)
            for block in content {
                if let why = append(block, to: &m) { return .malformed(why) }
            }
            return .message(m)
        }
        guard capture.streamed else { return .malformed(nothingAnswered) }
        return assemble(events: capture.events, ended: capture.ended)
    }

    /// Anthropic stream events (`event: …\ndata: …\n\n`) assembled into one message.
    static func assemble(events: Data, ended: Bool) -> Reply {
        guard events.count <= maxReplyBytes else { return .malformed("the stream is over \(maxReplyBytes) bytes") }
        var m = ProbeMessage(streamed: true)
        var open: [Int: (type: String, id: String, name: String, text: String, json: String)] = [:]
        var order: [Int] = []
        for raw in String(decoding: events, as: UTF8.self).components(separatedBy: "\n\n") {
            let dataLines = raw.split(separator: "\n").filter { $0.hasPrefix("data:") }
            guard !dataLines.isEmpty else { continue }
            let payload = dataLines.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            let value: JSONValue
            do { value = try JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) } catch { return .malformed("an event is not JSON") }
            guard let object = value.objectValue, let type = object["type"]?.stringValue else { return .malformed("an event has no type") }
            switch type {
            case "message_start", "ping":
                continue
            case "content_block_start":
                guard let index = object["index"]?.numberValue.map({ Int($0) }), let block = object["content_block"]?.objectValue,
                      let kind = block["type"]?.stringValue else { return .malformed("a content_block_start is malformed") }
                open[index] = (kind, block["id"]?.stringValue ?? "", block["name"]?.stringValue ?? "", block["text"]?.stringValue ?? "", "")
                order.append(index)
            case "content_block_delta":
                guard let index = object["index"]?.numberValue.map({ Int($0) }), var block = open[index],
                      let delta = object["delta"]?.objectValue else { return .malformed("a content_block_delta is malformed") }
                if let text = delta["text"]?.stringValue { block.text += text }
                if let partial = delta["partial_json"]?.stringValue { block.json += partial }
                open[index] = block
            case "content_block_stop":
                continue
            case "message_delta":
                m.stopReason = object["delta"]?.objectValue?["stop_reason"]?.stringValue
            case "message_stop":
                m.complete = true
            case "error":
                let message = object["error"]?.objectValue?["message"]?.stringValue ?? "no message"
                return .refused(status: 200, message: "stream error: \(message)")
            default:
                continue
            }
        }
        for index in order {
            guard let block = open[index] else { continue }
            let json: JSONValue
            switch block.type {
            case "text":
                json = .object(["type": .string("text"), "text": .string(block.text)])
            case "tool_use":
                let input: JSONValue
                if block.json.allSatisfy(\.isWhitespace) {
                    input = .object([:])
                } else {
                    do { input = try JSONDecoder().decode(JSONValue.self, from: Data(block.json.utf8)) } catch { return .malformed("a tool_use input is not JSON") }
                }
                json = .object(["type": .string("tool_use"), "id": .string(block.id), "name": .string(block.name), "input": input])
            default:
                continue
            }
            if let why = append(json, to: &m) { return .malformed(why) }
        }
        if !ended, m.complete { m.complete = false }
        return .message(m)
    }

    /// Adds one content block to the message; nil, or why it is not a block the probe reads.
    static func append(_ block: JSONValue, to m: inout ProbeMessage) -> String? {
        guard let object = block.objectValue, let type = object["type"]?.stringValue else { return "a content block has no type" }
        switch type {
        case "text":
            m.text += object["text"]?.stringValue ?? ""
        case "tool_use":
            guard let name = object["name"]?.stringValue else { return "a tool_use has no name" }
            guard let input = object["input"]?.objectValue else { return "a tool_use input is not an object" }
            m.toolUses.append(ToolUse(id: object["id"]?.stringValue ?? "", name: name, input: input))
        default:
            break
        }
        m.blocks.append(block)
        return nil
    }

    // MARK: Request bodies

    /// One entry of a request's `messages`.
    enum Line {
        case user(String)
        case assistant([JSONValue])
        case toolResult(id: String, content: String)

        var json: JSONValue {
            switch self {
            case .user(let text): .object(["role": .string("user"), "content": .string(text)])
            case .assistant(let blocks): .object(["role": .string("assistant"), "content": .array(blocks)])
            case .toolResult(let id, let content):
                .object(["role": .string("user"), "content": .array([
                    .object(["type": .string("tool_result"), "tool_use_id": .string(id), "content": .string(content)]),
                ])])
            }
        }
    }

    /// A Messages request: the probe alias, streamed, with `tools` when given (`tool_choice: auto`).
    static func body(messages: [Line], maxTokens: Int, tools: [ProbeCatalog.Tool] = []) -> Data {
        var object: [String: JSONValue] = [
            "model": .string(alias), "max_tokens": .number(Double(maxTokens)), "stream": .bool(true),
            "messages": .array(messages.map(\.json)),
        ]
        if !tools.isEmpty {
            object["tools"] = .array(tools.map(\.json))
            object["tool_choice"] = .object(["type": .string("auto")])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(JSONValue.object(object))
        } catch {
            // `JSONValue` always encodes; an encoder failure would be a programming error, and an empty body is refused by the
            // gateway as not JSON (never sent).
            return Data()
        }
    }

    /// `tokens` tokens of ASCII filler (3 bytes a token, as the meter counts), lines of numbered words, the needle line in the
    /// middle. Nothing in the filler resembles the needle.
    static func filler(tokens: Int, needle: String) -> String {
        let bytes = max(tokens, 1) * bytesPerContextToken
        var out = ""
        out.reserveCapacity(bytes + needle.utf8.count + 2)
        var count = 0, n = 0
        var planted = false
        while count < bytes {
            if !planted, count >= bytes / 2 {
                out += needle + "\n"
                count += needle.utf8.count + 1
                planted = true
            }
            let line = "line \(n): the quick brown fox jumps over the lazy dog near the river bank at noon\n"
            out += line
            count += line.utf8.count
            n += 1
        }
        if !planted { out += needle + "\n" }
        return out
    }

    /// A value as a refusal detail may show it: bounded, one line, no control characters.
    static func shown(_ text: String, max: Int = 120) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control || $0 == "\n" || $0 == "\r" ? " " : $0 }))
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }

    static func text(_ value: JSONValue) -> String {
        switch value {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): String(b)
        case .null: "null"
        case .array, .object: "a compound value"
        }
    }
}

/// The prompts the tool step sends (spec §8.2.5): 20 single-tool prompts, each with one tool whose arguments the prompt names
/// outright, and 5 two-step scripts whose second call takes a value from the first result. Fixed in code (the engine cannot read
/// test fixtures); the tests' scripted models answer them from `Fixtures/probe/`.
public enum ProbeCatalog {
    public struct Tool: Sendable, Equatable {
        public var name: String
        public var description: String
        /// Parameter name → (JSON schema type, description).
        public var parameters: [(name: String, type: String, description: String)]
        public var required: [String]

        public static func == (a: Tool, b: Tool) -> Bool { a.json == b.json }

        /// The Anthropic tool definition (`custom`).
        public var json: JSONValue {
            .object([
                "name": .string(name), "description": .string(description),
                "input_schema": .object([
                    "type": .string("object"),
                    "properties": .object(Dictionary(uniqueKeysWithValues: parameters.map {
                        ($0.name, JSONValue.object(["type": .string($0.type), "description": .string($0.description)]))
                    })),
                    "required": .array(required.map { .string($0) }),
                ]),
            ])
        }
    }

    public struct ToolPrompt: Sendable {
        public var tool: Tool
        public var prompt: String
        /// The arguments the call must carry (others are free).
        public var expect: [String: JSONValue]
    }

    public struct Script: Sendable {
        public struct Step: Sendable {
            public var tool: String
            public var expect: [String: JSONValue]
            /// The tool result fed back (JSON text).
            public var result: String
        }

        public var name: String
        public var tools: [Tool]
        public var prompt: String
        public var steps: [Step]
        /// What the final answer must contain (case-insensitive).
        public var answer: String
    }

    static func tool(_ name: String, _ description: String, _ parameters: [(String, String, String)], required: [String]? = nil) -> Tool {
        Tool(name: name, description: description, parameters: parameters.map { (name: $0.0, type: $0.1, description: $0.2) },
             required: required ?? parameters.map(\.0))
    }

    public static let toolPrompts: [ToolPrompt] = [
        ToolPrompt(tool: tool("get_weather", "Current weather for a city.", [("city", "string", "The city name.")]),
                   prompt: "What is the weather in Paris right now?", expect: ["city": .string("Paris")]),
        ToolPrompt(tool: tool("convert_currency", "Converts an amount between currencies.",
                              [("amount", "number", "The amount to convert."), ("from", "string", "ISO 4217 code of the source currency, e.g. USD."),
                               ("to", "string", "ISO 4217 code of the target currency, e.g. EUR.")]),
                   prompt: "Convert 250 US dollars to euros.", expect: ["amount": .number(250), "from": .string("USD"), "to": .string("EUR")]),
        ToolPrompt(tool: tool("set_alarm", "Sets an alarm.", [("time", "string", "The time as HH:MM in 24-hour form, e.g. 06:30.")]),
                   prompt: "Set an alarm for 6:30 in the morning.", expect: ["time": .string("06:30")]),
        ToolPrompt(tool: tool("send_email", "Sends an email.", [("to", "string", "The recipient address."), ("subject", "string", "The subject line.")]),
                   prompt: "Email bob@example.com with the subject 'Lunch tomorrow'.",
                   expect: ["to": .string("bob@example.com"), "subject": .string("Lunch tomorrow")]),
        ToolPrompt(tool: tool("create_reminder", "Creates a dated reminder.",
                              [("text", "string", "What to be reminded of."), ("date", "string", "The date as YYYY-MM-DD.")]),
                   prompt: "Remind me to renew the passport on 2027-03-15.", expect: ["date": .string("2027-03-15")]),
        ToolPrompt(tool: tool("search_files", "Finds files by a glob pattern.", [("pattern", "string", "A glob such as *.txt.")]),
                   prompt: "Find every file whose name matches *.log.", expect: ["pattern": .string("*.log")]),
        ToolPrompt(tool: tool("translate", "Translates text.", [("text", "string", "The text to translate."),
                                                                 ("target_language", "string", "ISO 639-1 code of the target language, e.g. de.")]),
                   prompt: "Translate 'good morning' into French.", expect: ["text": .string("good morning"), "target_language": .string("fr")]),
        ToolPrompt(tool: tool("get_stock_price", "The current price of a stock.", [("symbol", "string", "The ticker symbol, e.g. MSFT.")]),
                   prompt: "What is Apple's stock price? Its ticker is AAPL.", expect: ["symbol": .string("AAPL")]),
        ToolPrompt(tool: tool("add_numbers", "Adds two numbers.", [("a", "number", "The first number."), ("b", "number", "The second number.")]),
                   prompt: "Use the tool to add 17 and 25.", expect: ["a": .number(17), "b": .number(25)]),
        ToolPrompt(tool: tool("book_table", "Books a restaurant table.",
                              [("restaurant", "string", "The restaurant's name."), ("guests", "integer", "How many guests.")]),
                   prompt: "Book a table for four at Chez Marie.", expect: ["restaurant": .string("Chez Marie"), "guests": .number(4)]),
        ToolPrompt(tool: tool("toggle_light", "Turns a room's light on or off.",
                              [("room", "string", "The room."), ("on", "boolean", "true for on, false for off.")]),
                   prompt: "Turn off the light in the kitchen.", expect: ["room": .string("kitchen"), "on": .bool(false)]),
        ToolPrompt(tool: tool("get_distance", "The distance between two places.",
                              [("origin", "string", "Where from."), ("destination", "string", "Where to.")]),
                   prompt: "How far is it from Berlin to Prague?", expect: ["origin": .string("Berlin"), "destination": .string("Prague")]),
        ToolPrompt(tool: tool("lookup_word", "Looks a word up in the dictionary.", [("word", "string", "The word.")]),
                   prompt: "Look up the definition of 'serendipity'.", expect: ["word": .string("serendipity")]),
        ToolPrompt(tool: tool("create_issue", "Opens an issue in the tracker.",
                              [("title", "string", "The issue title."), ("priority", "string", "low, medium or high.")]),
                   prompt: "Open a high-priority issue titled 'Login page crashes'.",
                   expect: ["title": .string("Login page crashes"), "priority": .string("high")]),
        ToolPrompt(tool: tool("get_timezone", "The time zone of a city.", [("city", "string", "The city.")]),
                   prompt: "What time zone is Tokyo in?", expect: ["city": .string("Tokyo")]),
        ToolPrompt(tool: tool("play_song", "Plays a song.", [("title", "string", "The song title."), ("artist", "string", "The artist.")]),
                   prompt: "Play 'Yesterday' by The Beatles.", expect: ["title": .string("Yesterday"), "artist": .string("The Beatles")]),
        ToolPrompt(tool: tool("schedule_meeting", "Schedules a meeting.",
                              [("topic", "string", "What the meeting is about."), ("duration_minutes", "integer", "How long, in minutes.")]),
                   prompt: "Schedule a 45-minute meeting about the Q3 roadmap.", expect: ["duration_minutes": .number(45)]),
        ToolPrompt(tool: tool("read_file", "Reads a file.", [("path", "string", "The file path.")]),
                   prompt: "Read the file notes/todo.md.", expect: ["path": .string("notes/todo.md")]),
        ToolPrompt(tool: tool("run_tests", "Runs a test suite.", [("suite", "string", "The suite's name.")]),
                   prompt: "Run the test suite named 'billing'.", expect: ["suite": .string("billing")]),
        ToolPrompt(tool: tool("get_population", "The population of a country.", [("country", "string", "The country.")]),
                   prompt: "What is the population of Canada?", expect: ["country": .string("Canada")]),
    ]

    public static let scripts: [Script] = [
        Script(name: "orders",
               tools: [tool("lookup_customer", "Finds a customer's id by name.", [("name", "string", "The customer's full name.")]),
                       tool("get_orders", "A customer's orders, latest first.", [("customer_id", "string", "The customer id from lookup_customer.")])],
               prompt: "Find customer Ada Lovelace's id, then look up her orders and tell me the status of the latest one.",
               steps: [Script.Step(tool: "lookup_customer", expect: ["name": .string("Ada Lovelace")], result: #"{"customer_id":"C-7731"}"#),
                       Script.Step(tool: "get_orders", expect: ["customer_id": .string("C-7731")],
                                   result: #"{"latest_order":"ORD-42","status":"shipped"}"#)],
               answer: "shipped"),
        Script(name: "forecast",
               tools: [tool("get_coordinates", "A city's coordinates.", [("city", "string", "The city.")]),
                       tool("get_forecast", "Tomorrow's forecast at coordinates.", [("lat", "number", "Latitude."), ("lon", "number", "Longitude.")])],
               prompt: "Get the coordinates of Paris, then the forecast there, and tell me tomorrow's weather in one word.",
               steps: [Script.Step(tool: "get_coordinates", expect: ["city": .string("Paris")], result: #"{"lat":48.85,"lon":2.35}"#),
                       Script.Step(tool: "get_forecast", expect: ["lat": .number(48.85), "lon": .number(2.35)],
                                   result: #"{"tomorrow":"rain","high_c":14}"#)],
               answer: "rain"),
        Script(name: "files",
               tools: [tool("list_dir", "Lists a directory's files.", [("path", "string", "The directory.")]),
                       tool("count_lines", "Counts a file's lines.", [("path", "string", "The file path as listed.")])],
               prompt: "List the files in 'docs', then count the lines in the first file listed and tell me the number.",
               steps: [Script.Step(tool: "list_dir", expect: ["path": .string("docs")], result: #"{"files":["a.txt","b.txt","c.txt"]}"#),
                       Script.Step(tool: "count_lines", expect: ["path": .string("a.txt")], result: #"{"lines":120}"#)],
               answer: "120"),
        Script(name: "ticker",
               tools: [tool("get_ticker", "A company's ticker symbol.", [("company", "string", "The company name.")]),
                       tool("get_price", "A stock's current price in USD.", [("symbol", "string", "The ticker symbol.")])],
               prompt: "Find the ticker symbol for Nvidia, then its current price, and tell me the price.",
               steps: [Script.Step(tool: "get_ticker", expect: ["company": .string("Nvidia")], result: #"{"symbol":"NVDA"}"#),
                       Script.Step(tool: "get_price", expect: ["symbol": .string("NVDA")], result: #"{"price_usd":913}"#)],
               answer: "913"),
        Script(name: "commit",
               tools: [tool("find_branch", "The branch for a feature in a repo.", [("repo", "string", "The repository."), ("feature", "string", "The feature.")]),
                       tool("last_commit", "A branch's last commit.", [("branch", "string", "The branch name.")])],
               prompt: "In repo 'web', find the branch for the login fix, then tell me who made its last commit.",
               steps: [Script.Step(tool: "find_branch", expect: ["repo": .string("web")], result: #"{"branch":"feature/login-fix"}"#),
                       Script.Step(tool: "last_commit", expect: ["branch": .string("feature/login-fix")], result: #"{"sha":"a1b2c3d","author":"mira"}"#)],
               answer: "mira"),
    ]
}
