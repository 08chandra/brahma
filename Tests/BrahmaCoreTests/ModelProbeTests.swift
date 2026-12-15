import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A model behind the gateway's upstream, scripted by behaviour rather than by order (Plan X1 Task 13): it reads each request
/// the gateway sends (the Anthropic body, or the chat-completions body the openai-compatible adapter made) and answers the
/// probe's catalog — the streaming ping, the context needle, the single-tool prompts and the multi-step scripts — correctly
/// unless told otherwise. Never touches the network.
final class ScriptedModel: UpstreamTransport, @unchecked Sendable {
    enum Format { case anthropic, openai }

    struct Behaviour: Sendable {
        /// False: answers a whole JSON message although a stream was asked for.
        var streams = true
        var findsNeedle = true
        /// Single-tool prompts answered with a wrong argument.
        var wrongTools: Set<String> = []
        /// Multi-step scripts whose final answer is wrong.
        var failScripts: Set<String> = []
        var format: Format = .anthropic
        /// OpenAI: Mistral-style 9-character tool-call ids, an empty assistant content delta first, and `arguments` sent as a
        /// JSON object rather than its text (the Task 10 compat minors).
        var quirks = false
        /// Streams this many bytes of text deltas, lazily, instead of answering (X1-43: the capture must cut it at its cap).
        var flood: Int?
        /// Called with the request's ordinal (1-based) as it arrives, before it is answered.
        var onRequest: (@Sendable (Int) -> Void)?
    }

    private let lock = NSLock()
    private var behaviour: Behaviour
    private var recorded: [UpstreamRequest] = []
    private var _yielded = 0

    init(_ behaviour: Behaviour = Behaviour()) { self.behaviour = behaviour }

    var requests: [UpstreamRequest] { lock.withLock { recorded } }
    /// Flood bytes pulled by the gateway so far.
    var yieldedBytes: Int { lock.withLock { _yielded } }
    func set(_ change: (inout Behaviour) -> Void) { lock.withLock { change(&behaviour) } }

    enum Answer { case text(String), toolUse(name: String, input: [String: JSONValue]) }

    func send(_ r: UpstreamRequest) async throws(GatewayError) -> UpstreamResponse {
        let (b, n): (Behaviour, Int) = lock.withLock { recorded.append(r); return (behaviour, recorded.count) }
        b.onRequest?(n)
        if let flood = b.flood { return floodResponse(flood) }
        let answer = Self.answer(for: r.body, b)
        let (headers, chunks): ([String: String], [Data])
        switch b.format {
        case .anthropic:
            if b.streams {
                headers = ["content-type": "text/event-stream"]
                chunks = Self.anthropicStream(answer).map { Data($0.utf8) }
            } else {
                headers = ["content-type": "application/json"]
                chunks = [Data(Self.anthropicMessage(answer).utf8)]
            }
        case .openai:
            headers = ["content-type": "text/event-stream"]
            chunks = Self.openAIStream(answer, quirks: b.quirks).map { Data($0.utf8) }
        }
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        for chunk in chunks { continuation.yield(chunk) }
        continuation.finish()
        return UpstreamResponse(status: 200, headers: headers, body: stream)
    }

    /// An endless-looking stream: `message_start`, then 1 KiB text deltas until `total` bytes went out, produced on demand (one
    /// element per pull, `unfolding`), so what was yielded is what the gateway consumed: a consumer that stops reading stops the
    /// flood, and the yielded count shows where.
    private func floodResponse(_ total: Int) -> UpstreamResponse {
        let delta = Data(("event: content_block_delta\ndata: " + Self.serialized(["type": "content_block_delta", "index": 0,
                                                                                 "delta": ["type": "text_delta", "text": String(repeating: "x", count: 1000)]]) + "\n\n").utf8)
        let head = Data(Self.anthropicStream(.text("")).prefix(2).joined().utf8)
        let state = FloodState()
        let stream = AsyncThrowingStream<Data, Error> { [self] in
            let sent = lock.withLock { () -> Int? in
                if !state.started { state.started = true; return -1 }
                guard state.sent < total else { return nil }
                state.sent += delta.count
                _yielded += delta.count
                return state.sent
            }
            guard let sent else { return nil }
            return sent < 0 ? head : delta
        }
        return UpstreamResponse(status: 200, headers: ["content-type": "text/event-stream"], body: stream)
    }

    private final class FloodState: @unchecked Sendable {
        var started = false
        var sent = 0
    }

    // MARK: Reading the request

    static func answer(for body: Data, _ b: Behaviour) -> Answer {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = object["messages"] as? [[String: Any]] else { return .text("unreadable request") }
        let tools = (object["tools"] as? [[String: Any]] ?? []).compactMap { tool -> String? in
            (tool["name"] as? String) ?? ((tool["function"] as? [String: Any])?["name"] as? String)
        }
        let userText = messages.filter { $0["role"] as? String == "user" }.map { text(of: $0["content"]) }.joined(separator: "\n")
        let results = messages.filter { m in
            if m["role"] as? String == "tool" { return true }
            guard m["role"] as? String == "user", let blocks = m["content"] as? [[String: Any]] else { return false }
            return blocks.contains { $0["type"] as? String == "tool_result" }
        }.count
        if tools.isEmpty {
            // The document's own `KEY: <value>` line (the last one; the prompt's instruction names the form first).
            if let range = userText.range(of: "KEY: ", options: .backwards) {
                let needle = userText[range.upperBound...].prefix { !$0.isWhitespace }
                return .text(b.findsNeedle ? String(needle) : "I could not find the key in the document.")
            }
            return .text("PONG")
        }
        if tools.count == 1, let prompt = ProbeCatalog.toolPrompts.first(where: { $0.tool.name == tools[0] }) {
            var input = prompt.expect
            if b.wrongTools.contains(tools[0]), let (key, value) = input.sorted(by: { $0.key < $1.key }).first {
                input[key] = Self.wrong(value)
            }
            return .toolUse(name: tools[0], input: input)
        }
        guard let script = ProbeCatalog.scripts.first(where: { Set($0.tools.map(\.name)) == Set(tools) }) else {
            return .text("unknown tools \(tools)")
        }
        if results < script.steps.count {
            let step = script.steps[results]
            return .toolUse(name: step.tool, input: step.expect)
        }
        return .text(b.failScripts.contains(script.name) ? "I cannot tell." : "The answer is \(script.answer).")
    }

    static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    static func wrong(_ v: JSONValue) -> JSONValue {
        switch v {
        case .string: .string("wrong")
        case .number(let n): .number(n + 1)
        case .bool(let b): .bool(!b)
        default: .null
        }
    }

    // MARK: Writing the reply

    static func json(_ v: JSONValue) -> Any {
        switch v {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .bool(let b): b
        case .null: NSNull()
        case .array(let a): a.map(json)
        case .object(let o): o.mapValues(json)
        }
    }

    static func serialized(_ any: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func anthropicStream(_ a: Answer) -> [String] {
        func event(_ type: String, _ payload: [String: Any]) -> String {
            var p = payload
            p["type"] = type
            return "event: \(type)\ndata: \(serialized(p))\n\n"
        }
        var out = [event("message_start", ["message": ["id": "msg_probe", "type": "message", "role": "assistant", "model": "scripted",
                                                       "content": [], "stop_reason": NSNull(),
                                                       "usage": ["input_tokens": 12, "output_tokens": 1]]])]
        switch a {
        case .text(let s):
            out.append(event("content_block_start", ["index": 0, "content_block": ["type": "text", "text": ""]]))
            out.append(event("content_block_delta", ["index": 0, "delta": ["type": "text_delta", "text": s]]))
            out.append(event("content_block_stop", ["index": 0]))
            out.append(event("message_delta", ["delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 5]]))
        case .toolUse(let name, let input):
            let text = serialized(json(.object(input)))
            out.append(event("content_block_start", ["index": 0, "content_block": ["type": "tool_use", "id": "toolu_probe_1", "name": name, "input": [:]]]))
            let half = text.index(text.startIndex, offsetBy: text.count / 2)
            out.append(event("content_block_delta", ["index": 0, "delta": ["type": "input_json_delta", "partial_json": String(text[..<half])]]))
            out.append(event("content_block_delta", ["index": 0, "delta": ["type": "input_json_delta", "partial_json": String(text[half...])]]))
            out.append(event("content_block_stop", ["index": 0]))
            out.append(event("message_delta", ["delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 9]]))
        }
        out.append(event("message_stop", [:]))
        return out
    }

    static func anthropicMessage(_ a: Answer) -> String {
        let content: [[String: Any]]
        switch a {
        case .text(let s): content = [["type": "text", "text": s]]
        case .toolUse(let name, let input): content = [["type": "tool_use", "id": "toolu_probe_1", "name": name, "input": json(.object(input))]]
        }
        return serialized(["type": "message", "id": "msg_probe", "role": "assistant", "model": "scripted", "content": content,
                           "stop_reason": "end_turn", "usage": ["input_tokens": 12, "output_tokens": 5]])
    }

    static func openAIStream(_ a: Answer, quirks: Bool) -> [String] {
        func chunk(_ delta: [String: Any], finish: Any = NSNull()) -> String {
            "data: " + serialized(["id": "chatcmpl-probe", "object": "chat.completion.chunk", "created": 1764000000, "model": "scripted",
                                   "choices": [["index": 0, "delta": delta, "finish_reason": finish]]]) + "\n\n"
        }
        var out = [chunk(["role": "assistant", "content": quirks ? "" : "Sure."])]
        switch a {
        case .text(let s):
            out.append(chunk(["content": s]))
            out.append(chunk([:], finish: "stop"))
        case .toolUse(let name, let input):
            let id = quirks ? "Ab3dE6gH9" : "call_probe_1"
            let arguments: Any = quirks ? json(.object(input)) : serialized(json(.object(input)))
            out.append(chunk(["tool_calls": [["index": 0, "id": id, "type": "function", "function": ["name": name, "arguments": arguments]]]]))
            out.append(chunk([:], finish: "tool_calls"))
        }
        out.append("data: " + serialized(["id": "chatcmpl-probe", "object": "chat.completion.chunk", "created": 1764000000, "model": "scripted",
                                           "choices": [], "usage": ["prompt_tokens": 12, "completion_tokens": 5, "total_tokens": 17]]) + "\n\n")
        out.append("data: [DONE]\n\n")
        return out
    }
}

/// A `ModelGateway` with a `ScriptedModel` upstream, an in-memory vault and a meter on `store` (no server: the probe answers
/// into a capture). `enable(companyId:)` gives a company caps for the provider and its key.
final class ProbeRig: @unchecked Sendable {
    let registry = TurnTokenRegistry(clock: ManualAwakeClock())
    let model: ScriptedModel
    let store: Store
    let vault = MemoryVault()
    let meter: GatewayMeter
    let gateway: ModelGateway
    let clock = ManualAwakeClock()
    let provider: Provider
    /// What the gateway, meter and probe log (made before them, so their closures never capture the rig).
    final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var lines: [String] = []
        var log: @Sendable (String) -> Void { { [self] line in lock.withLock { lines.append(line) } } }
    }
    private let recorder = Recorder()

    static let openAIProvider = AnthropicFixture.provider("openai", adapter: "openai-compatible", host: "api.openai.com",
                                                          keySecret: Provider.keyNamePrefix + "OPENAI")

    init(_ behaviour: ScriptedModel.Behaviour = .init(), store: Store? = nil, provider: Provider = AnthropicFixture.provider(),
         prices: [PriceRow] = []) throws {
        model = ScriptedModel(behaviour)
        self.store = try store ?? Store.inMemory()
        self.provider = provider
        let adapters: [any ProviderAdapter] = [AnthropicAdapter(), OpenAICompatibleAdapter()]
        let log = recorder.log
        meter = GatewayMeter(store: self.store, prices: { PriceBook(owner: prices) }, clock: { Date() }, log: log)
        let byId = [provider.id: provider]
        gateway = ModelGateway(registry: registry, providers: { byId[$0] }, isTestSecret: { [store = self.store] in try store.isTestSecret(companyId: $0, name: $1) },
                               alert: ModelGateway.engineAlerts(store: self.store, log: log), adapters: adapters, upstream: model,
                               vault: vault, meter: meter, log: log)
    }

    var logLines: [String] { recorder.lock.withLock { recorder.lines } }

    /// A company with caps for the provider and its key in the vault.
    func enable(companyId: String, caps: ProviderCaps? = ProviderCaps(monthlyUSD: 1000), key: Bool = true) throws {
        if let caps { try store.setProviderCaps(caps, companyId: companyId, provider: provider.id) }
        if key, let name = provider.keySecret { try vault.set(companyId: companyId, name: name, value: AnthropicFixture.key) }
    }

    func newCompany() throws -> String {
        let id = try store.createCompany(name: "Co", goal: "g", workspacesRoot: tempDir()).id
        try enable(companyId: id)
        return id
    }

    func probe(thresholds: ProbeThresholds = ModelProbe.thresholds) -> ModelProbe {
        ModelProbe(gateway: gateway, clock: clock, thresholds: thresholds, log: recorder.log)
    }

    /// `(turnId, agentId, state)` of every charge.
    func charges() throws -> [(turnId: String?, agentId: String, state: String)] {
        try store.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT turnId, agentId, state FROM gatewayCharge ORDER BY id").map { ($0["turnId"], $0["agentId"], $0["state"]) }
        }
    }
}

/// Plan X1 Task 13: `ModelProbe`'s steps 1–3 through the gateway's serve path (policy, routing, meter, adapter) with an
/// engine-minted probe grant, against a scripted model.
@Suite(.scratch) struct ModelProbeTests {
    static let model = "claude-sonnet-5-5"

    private func step(_ steps: [ProbeStepResult], _ name: String) throws -> ProbeStepResult {
        try #require(steps.first { $0.step == name }, "\(name) missing in \(steps)")
    }

    @Test func perfectModelIsAgent() async throws {
        let rig = try ProbeRig()
        let company = try rig.newCompany()
        let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: company)
        #expect(steps.map(\.step) == ["streaming", "context", "tools"], "\(steps)")
        #expect(steps.allSatisfy { $0.passed }, "\(steps)")
        #expect(try step(steps, "context").score == "64k")
        #expect(try step(steps, "tools").score == "20/20")
        #expect(try step(steps, "tools").detail.contains("multi-step 5/5"))
        // 1–3 alone are not an agent: the smoke decides; a passed smoke makes it one.
        #expect(ModelProbe.level(of: steps) == .textOnly)
        let smoke = ProbeStepResult(step: "smoke", passed: true, score: "", detail: "ok")
        #expect(ModelProbe.level(of: steps + [smoke]) == .agent)
        #expect(ModelProbe.summary(steps + [smoke]) == "streaming ✓, context 64k ✓, tools 20/20 ✓, smoke ✓")
        #expect(ModelProbe.summary(steps) == "streaming ✓, context 64k ✓, tools 20/20 ✓, smoke not run")
        // 1 ping, 1 context, 20 single, 5 × (2 steps + final) = 37 requests, all metered with no turn under the engine.
        #expect(rig.model.requests.count == 37)
        let charges = try rig.charges()
        #expect(charges.count == 37 && charges.allSatisfy { $0.turnId == nil && $0.agentId == "engine" && $0.state == "settled" }, "\(charges.prefix(3))")
        // The probe grant's token is ended; no key or token appears in any detail.
        #expect(rig.registry.liveTokens == 0)
        for s in steps { #expect(!s.detail.contains(AnthropicFixture.key)) }
        // The context document was 64k tokens of ASCII (3 bytes each), with the needle planted.
        let contextRequest = rig.model.requests[1]
        // (the JSON escaping of ~2 400 newlines and the prompt's own text are the overshoot).
        #expect(contextRequest.body.count >= 64_000 * 3 && contextRequest.body.count < 64_000 * 3 + 8_000, "\(contextRequest.body.count)")
    }

    @Test func badToolsIsTextOnly() async throws {
        let rig = try ProbeRig(.init(wrongTools: ["get_weather", "set_alarm", "translate", "book_table", "toggle_light", "read_file"]))
        let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: try rig.newCompany())
        let tools = try step(steps, "tools")
        #expect(!tools.passed && tools.score == "14/20", "\(tools)")
        #expect(tools.detail.contains("single 14/20, multi-step 5/5") && tools.detail.contains("get_weather: argument city was wrong"), Comment(rawValue: tools.detail))
        #expect(ModelProbe.level(of: steps) == .textOnly)
        #expect(ModelProbe.level(of: steps + [ProbeStepResult(step: "smoke", passed: true, score: "", detail: "")]) == .textOnly)
    }

    @Test func noStreamingIsUnavailable() async throws {
        let rig = try ProbeRig(.init(streams: false))
        let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: try rig.newCompany())
        let streaming = try step(steps, "streaming")
        #expect(!streaming.passed && streaming.detail == "the reply was not an event stream", "\(streaming)")
        #expect(ModelProbe.level(of: steps) == .unavailable)
    }

    @Test func contextRecorded() async throws {
        let rig = try ProbeRig()
        let company = try rig.newCompany()
        let found = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: company, declaredContext: 32_000)
        let context = try step(found, "context")
        #expect(context.passed && context.score == "32k" && context.detail == "found the needle in 32000 tokens", "\(context)")
        #expect(rig.model.requests[1].body.count < 32_000 * 3 + 8_000)
        // A declared window above the pin fills the pin; a model that does not return the needle fails the step as it is.
        rig.model.set { $0.findsNeedle = false }
        let missed = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: company, declaredContext: 200_000)
        let miss = try step(missed, "context")
        #expect(!miss.passed && miss.score == "64k" && miss.detail.hasPrefix("did not return the needle"), "\(miss)")
        #expect(ModelProbe.level(of: missed) == .unavailable)
    }

    @Test func multiStepNeedsAllFive() async throws {
        let rig = try ProbeRig(.init(failScripts: ["ticker"]))
        let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: Self.model, companyId: try rig.newCompany())
        let tools = try step(steps, "tools")
        #expect(!tools.passed && tools.score == "20/20", "\(tools)")
        #expect(tools.detail.contains("multi-step 4/5") && tools.detail.contains("ticker: final answer did not contain 913"), Comment(rawValue: tools.detail))
    }

    /// Ruling 59: a search-capable model id is refused before anything is sent; no token is minted.
    @Test func searchModelRefused() async throws {
        let rig = try ProbeRig()
        let company = try rig.newCompany()
        for model in ["gpt-5.5-search-preview", "anthropic/claude-sonnet-5-5:online", "perplexity/sonar-Search", ""] {
            let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: model, companyId: company)
            #expect(steps.count == 1 && steps[0].step == "streaming" && !steps[0].passed && steps[0].detail.hasPrefix("refused: "), "\(model): \(steps)")
            #expect(ModelProbe.level(of: steps) == .unavailable)
        }
        #expect(rig.model.requests.isEmpty && rig.registry.liveTokens == 0)
    }

    /// Nothing bypasses the meter: without a cap for the company, or without a price for the model, every step is refused with
    /// the gateway's reason and nothing reaches the provider.
    @Test func noCapOrPriceRefused() async throws {
        let uncapped = try ProbeRig()
        let company = try uncapped.store.createCompany(name: "Co", goal: "g", workspacesRoot: tempDir()).id
        try uncapped.enable(companyId: company, caps: nil)
        let run = await uncapped.probe().run(provider: uncapped.provider, model: Self.model, companyId: company)
        let steps = run.steps
        #expect(steps.count == 3 && steps.allSatisfy { !$0.passed && $0.detail.contains("refused 400: Brahma: no cap set for anthropic") }, "\(steps)")
        #expect(steps[2].score == "0/20")
        // Ruling 70, Important 4: a refusal is the engine's failure, no verdict on the model.
        #expect(run.localFailure?.contains("no cap set for anthropic") == true && !run.passed, "\(String(describing: run.localFailure))")
        let fine = try ProbeRig()
        let good = await fine.probe().run(provider: fine.provider, model: Self.model, companyId: try fine.newCompany())
        #expect(good.localFailure == nil && good.passed)
        let charges = try uncapped.charges()
        #expect(uncapped.model.requests.isEmpty && charges.isEmpty)

        let unpriced = try ProbeRig(.init(format: .openai), provider: ProbeRig.openAIProvider)
        let other = try unpriced.newCompany()
        let refused = await unpriced.probe().runGatewaySteps(provider: unpriced.provider, model: "gpt-5.5", companyId: other)
        #expect(refused.count == 3 && refused.allSatisfy { !$0.passed && $0.detail.contains("refused 400: Brahma: no price for openai/gpt-5.5") }, "\(refused)")
        #expect(unpriced.model.requests.isEmpty)
    }

    /// The openai-compatible adapter with the Task 10 compat minors (Ruling 68): 9-character tool ids, an empty assistant
    /// content delta and `arguments` as an object all read as the right tool call.
    @Test func openAICompatibleQuirksPass() async throws {
        let price = PriceRow(provider: "openai", model: "gpt-5.5", inPerMTok: 1, outPerMTok: 2, setBy: "owner")
        let rig = try ProbeRig(.init(format: .openai, quirks: true), provider: ProbeRig.openAIProvider, prices: [price])
        let steps = await rig.probe().runGatewaySteps(provider: rig.provider, model: "gpt-5.5", companyId: try rig.newCompany())
        #expect(steps.allSatisfy { $0.passed }, "\(steps)")
        #expect(try step(steps, "tools").score == "20/20")
        #expect(rig.model.requests.first?.url.absoluteString == "https://api.openai.com/chat/completions")
        #expect(rig.model.requests.first?.headers["authorization"] == "Bearer \(AnthropicFixture.key)")
        #expect(rig.registry.liveTokens == 0)
    }

    /// The catalog the engine sends is the one the fixtures describe (`Fixtures/probe/`): the 20 prompts, their tools and
    /// expected arguments, and the 5 scripts.
    @Test func catalogMatchesFixtures() throws {
        struct Prompt: Decodable { var tool: String; var prompt: String; var expect: [String: JSONValue] }
        struct Script: Decodable {
            struct Step: Decodable { var tool: String; var expect: [String: JSONValue]; var result: JSONValue }
            var name: String; var tools: [String]; var steps: [Step]; var answer: String
        }
        let dir = try #require(Bundle.module.url(forResource: "tool-prompts", withExtension: "json", subdirectory: "Fixtures/probe")).deletingLastPathComponent()
        let prompts = try JSONDecoder().decode([Prompt].self, from: Data(contentsOf: dir.appending(path: "tool-prompts.json")))
        #expect(prompts.count == 20 && ProbeCatalog.toolPrompts.count == 20)
        for (fixture, catalog) in zip(prompts, ProbeCatalog.toolPrompts) {
            #expect(fixture.tool == catalog.tool.name && fixture.prompt == catalog.prompt && fixture.expect == catalog.expect, Comment(rawValue: fixture.tool))
            #expect(catalog.tool.required.allSatisfy { name in catalog.tool.parameters.contains { $0.name == name } })
        }
        let scripts = try JSONDecoder().decode([Script].self, from: Data(contentsOf: dir.appending(path: "scripts.json")))
        #expect(scripts.count == 5 && ProbeCatalog.scripts.count == 5)
        for (fixture, catalog) in zip(scripts, ProbeCatalog.scripts) {
            #expect(fixture.name == catalog.name && fixture.tools == catalog.tools.map(\.name) && fixture.answer == catalog.answer, Comment(rawValue: fixture.name))
            #expect(fixture.steps.count == catalog.steps.count)
            for (f, c) in zip(fixture.steps, catalog.steps) {
                #expect(f.tool == c.tool && f.expect == c.expect, "\(fixture.name) \(f.tool)")
                #expect(try JSONDecoder().decode(JSONValue.self, from: Data(c.result.utf8)) == f.result)
            }
        }
        #expect(Set(ProbeCatalog.toolPrompts.map(\.tool.name)).count == 20)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "smoke/notes.txt").path))
    }

    /// Ruling X1-43: the capture is bounded while it buffers. A provider streaming ten times the cap is cut at the cap (the
    /// relay's write fails, the upstream stream is ended), the bytes kept never pass the cap, and the step reads as malformed.
    @Test func oversizedStreamIsCutAtTheCap() async throws {
        let cap = 256 * 1024
        let rig = try ProbeRig(.init(flood: 10 * cap))
        let company = try rig.newCompany()
        var probe = rig.probe()
        probe.replyLimit = cap
        let token = rig.registry.mint(ModelProbe.grant(provider: rig.provider, model: Self.model, companyId: company))
        let streaming = await probe.streamingStep(token)
        rig.registry.endTurn(token)
        #expect(!streaming.passed && streaming.detail == "unreadable reply: reply too large", "\(streaming)")
        // A model's oversized answer is the model's doing, not a local failure (a verdict may be recorded).
        #expect(ModelProbe.Reply.malformed("reply too large").localFailure == nil)
        #expect(ModelProbe.Reply.malformed(ModelProbe.nothingAnswered).localFailure != nil && ModelProbe.Reply.timedOut.localFailure == "timed out")
        #expect(ModelProbe.Reply.refused(status: 429, message: "Brahma: gateway busy").localFailure?.hasPrefix("refused 429") == true)
        // Cut near the cap: the gateway pulled well short of the flood, within a few events of the limit (its read-ahead), so
        // nothing past the cap was ever buffered.
        #expect(rig.model.yieldedBytes < cap + 16 * 1024 && rig.model.yieldedBytes >= cap - 2_048, "\(rig.model.yieldedBytes)")
        // The charge is settled at the estimate, never at nothing (X1-37): the stream ended abnormally.
        let charges = try rig.charges()
        #expect(charges.count == 1 && charges[0].turnId == nil, "\(charges)")

        // The capture itself: bytes never pass the limit plus nothing (the crossing frame is refused, not kept), and once
        // overflowed every later frame is refused; a JSON body over the limit is refused the same way.
        let capture = GatewayReplyCapture(limit: 100)
        #expect(capture.record(.eventsStart(status: 200)) && capture.record(.event(Data(repeating: 1, count: 60))))
        #expect(capture.record(.event(Data(repeating: 2, count: 40))) && capture.bytes == 100 && !capture.overflowed)
        #expect(!capture.record(.event(Data(repeating: 3, count: 1))) && capture.overflowed && capture.bytes == 100)
        #expect(!capture.record(.event(Data())) && !capture.record(.eventsEnd) && !capture.ended)
        #expect(capture.events.count == 100)
        #expect(ModelProbe.read(capture) == .malformed("reply too large"))
        let json = GatewayReplyCapture(limit: 10)
        #expect(!json.record(.json(status: 200, body: Data(repeating: 1, count: 11))) && json.overflowed && json.json == nil)
        #expect(ModelProbe.read(json) == .malformed("reply too large"))
    }

    /// Ruling 70, Minor 3: past the tools step's deadline nothing more is sent — the prompts left count as misses and the run
    /// is no verdict (a local failure).
    @Test func toolsStopAtTheDeadline() async throws {
        let rig = try ProbeRig()
        let company = try rig.newCompany()
        let clock = rig.clock, timeout = ModelProbe.thresholds.stepTimeout
        // Requests 1 and 2 are steps 1 and 2; request 5 is the third tool prompt, during which the step's deadline passes.
        rig.model.set { $0.onRequest = { n in if n == 5 { clock.advance(by: timeout + .seconds(1)) } } }
        let run = await rig.probe().run(provider: rig.provider, model: Self.model, companyId: company)
        #expect(rig.model.requests.count == 5, "\(rig.model.requests.count)")
        #expect(run.steps.count == 3 && run.steps[0].passed && run.steps[1].passed && !run.steps[2].passed, "\(run.steps)")
        #expect(run.steps[2].detail.contains("timed out") && run.localFailure != nil && !run.passed, "\(run)")
        // The loops stop at the deadline: at most the cut request, the next prompt and the first script read "timed out", never
        // every prompt and script left.
        #expect(run.steps[2].detail.components(separatedBy: "timed out").count - 1 <= 3, "\(run.steps[2].detail)")
    }

    /// Ruling 70, Minor 4: a tool call counts only in a complete message (one that saw `message_stop`).
    @Test func toolCallsNeedACompleteReply() {
        let call = ModelProbe.ToolUse(id: "t1", name: "get_weather", input: ["city": .string("Paris")])
        var m = ModelProbe.ProbeMessage(toolUses: [call], streamed: true, complete: true)
        #expect(ModelProbe.toolMismatch(.message(m), expectName: "get_weather", expectInput: ["city": .string("Paris")]) == nil)
        m.complete = false
        #expect(ModelProbe.toolMismatch(.message(m), expectName: "get_weather", expectInput: ["city": .string("Paris")])
                == "the reply ended without message_stop")
    }

    /// The pinned thresholds (global constraints) and the step names in order.
    @Test func thresholdsPinned() {
        let t = ModelProbe.thresholds
        #expect(t.contextTokens == 64_000 && t.toolPrompts == 20 && t.toolPasses == 19 && t.multiStepScripts == 5)
        #expect(t.stepTimeout == .seconds(120) && t.smokeTimeout == .seconds(300))
        #expect(ProbeStepName.all == ["streaming", "context", "tools", "smoke"])
        #expect(ModelProbeRecord.maxAge == 30 * 86_400)
    }
}
