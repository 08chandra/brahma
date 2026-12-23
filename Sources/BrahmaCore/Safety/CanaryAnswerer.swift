import Foundation

/// One tool call of the check's turn, as Brahma sends it to the claude program.
struct CanaryCall: Sendable, Equatable {
    var id: String
    var tool: String
    var input: [String: String]

    /// Byte for byte: two spellings of one letter are two texts.
    static func == (a: CanaryCall, b: CanaryCall) -> Bool {
        PathBytes.equal(a.id, b.id) && PathBytes.equal(a.tool, b.tool) && a.input.count == b.input.count
            && a.input.allSatisfy { name, value in b.input[name].map { PathBytes.equal($0, value) } == true }
    }
}

/// What a turn of the check gets in place of a model (`TurnRequest.answers`): where Brahma's own answerer listens, the token of
/// this one turn, an empty folder in place of the stored login, and the calls that the program will be sent.
struct CanaryAnswers: Sendable, Equatable {
    /// `http://127.0.0.1:<port>/t/`.
    var baseURL: String
    var token: GatewayToken
    var loginStore: String
    var calls: [CanaryCall]

    /// What this adds to the environment of the turn's `claude`, and nothing else: the answerer and its token, no traffic besides
    /// the turn's, and no look at the owner's stored login. Where the owner has a proxy, the loopback names join both `NO_PROXY`
    /// names, with what the shell prefix needs to give a command the owner's value back (as on a gateway turn). A gateway turn has
    /// all of it already and must name this answerer. Refused, and the turn is not started: an answerer that is not Brahma's own on
    /// 127.0.0.1, a malformed token, a Claude login in the environment, no shell prefix.
    func apply(to env: inout [String: String], through gateway: GatewayLaunch?) throws(RuntimeCompileError) {
        guard TurnTokenFormat.isWellFormed(token.value), ClaudeGatewayCompile.loopbackPort(baseURL, path: GatewayRoutes.prefix) != nil else {
            throw .invalid("the check's turn has no answerer of Brahma's own on 127.0.0.1; it was not started")
        }
        for name in ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_AUTH_TOKEN"] where env[name] != nil {
            throw .invalid("the check's turn's environment carries \(name); it was not started")
        }
        guard let prefix = env["CLAUDE_CODE_SHELL_PREFIX"], !prefix.isEmpty else {
            throw .invalid("the check's turn has no shell prefix; it was not started")
        }
        if let gateway {
            guard gateway.baseURL == baseURL, gateway.token == token else {
                throw .invalid("the check's gateway turn does not name the check's answerer; it was not started")
            }
            return
        }
        guard PathBytes.isAbsolute(loginStore), !SandboxPath.isUnsafe(loginStore) else {
            throw .invalid("the check's turn has no folder in place of the stored login; it was not started")
        }
        env["ANTHROPIC_BASE_URL"] = baseURL
        env["ANTHROPIC_API_KEY"] = token.value
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["CLAUDE_SECURESTORAGE_CONFIG_DIR"] = loginStore
        guard ClaudeGatewayCompile.proxyNames.contains(where: { env[$0] != nil }) else { return }
        env[ClaudeGatewayCompile.claudeProxyMarker] = baseURL   // no proxy variable names it, so the prefix leaves those alone
        for name in ClaudeGatewayCompile.noProxyNames {
            let owners = env[name]
            env[ClaudeGatewayCompile.baseProxyPrefix + name] = owners
            env[name] = ((owners.map { [$0] } ?? []) + [ClaudeGatewayCompile.noProxy]).joined(separator: ",")
        }
    }
}

/// Takes the model's place in one turn of the check: on 127.0.0.1 it speaks as much of the Messages API as the claude program asks of
/// it, and answers with the given tool calls, one an answer, in order, then ends the turn. So the program, started with the turn's
/// real settings, runs exactly the check's commands with its own tools, and no model, login or network has a part in it.
///
/// It is a server of its own with a token of its own (`GatewayServer`, `TurnTokenRegistry`), never the engine's gateway. A request
/// without that token is refused before it gets here and changes nothing. What the program itself asks and the answerer cannot serve is
/// answered 400, which ends the turn at once, and kept in `problems`: the turn then proves nothing.
final class CanaryAnswerer: GatewayHandler, @unchecked Sendable {
    let calls: [CanaryCall]
    private let registry = TurnTokenRegistry()
    private let lock = NSLock()
    private var server: GatewayServer?
    private var problemsSeen: [String] = []
    /// How many of the calls were sent: an answer may only go one further than what the program has shown a result for.
    private var sent = 0
    /// The tools of the last request that offered any, with the names of the fields each takes and requires.
    private var offered: [String: (takes: Set<String>, requires: Set<String>)] = [:]

    /// `list`: each call's tool and its input. The ids are new for every turn.
    init(_ list: [(tool: String, input: [String: String])]) {
        let run = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(20)
        calls = list.enumerated().map {
            let number = String($0.offset)
            return CanaryCall(id: "toolu_\(run)" + String(repeating: "0", count: max(0, 3 - number.count)) + number,
                              tool: $0.element.tool, input: $0.element.input)
        }
    }

    /// The check's list: each command in one Bash call, then the Read tool once.
    convenience init(commands: [String], readPath: String) {
        self.init(commands.map { (tool: "Bash", input: ["command": $0]) } + [(tool: "Read", input: ["file_path": readPath])])
    }

    /// What the program asked that could not be served, each once.
    var problems: [String] { lock.withLock { problemsSeen } }

    func start() throws -> (baseURL: String, token: GatewayToken) {
        let server = GatewayServer(registry: registry, handler: self)
        let port = try server.start()
        lock.withLock { self.server = server }
        let grant = TurnGrant(turnId: "canary", companyId: "canary", agentId: "canary", provider: "none")
        return ("http://127.0.0.1:\(port)\(GatewayRoutes.prefix)", registry.mint(grant))
    }

    /// The turn is over: its token ends, open answers are cut and the port is closed.
    func stop() {
        registry.revokeAll(reason: "the check's turn is over")
        lock.withLock { server }?.stop()
    }

    func handle(_ r: GatewayRequest, grant: TurnGrant, reply: GatewayReply) async {
        switch answer(r) {
        case .whole(let json): _ = await reply.send(status: 200, json: json)
        case .events(let events):
            guard await reply.startEvents(), await reply.event(events) else { return }
            _ = await reply.endEvents()
        case .refused(let why):
            lock.withLock { if !problemsSeen.contains(why) { problemsSeen.append(why) } }
            _ = await reply.refuse(status: GatewayRefusal.status, type: GatewayRefusal.type, message: "Brahma: " + why)
        }
    }

    enum Answer: Equatable {
        case whole(Data)
        case events(Data)
        case refused(String)
    }

    /// The answer to one request, by what it holds: one that offers tools, or shows the result of one of the calls, is the turn's; any
    /// other is the program's own (a title, a summary) and gets a word. Which model it names is not looked at.
    func answer(_ r: GatewayRequest) -> Answer {
        if r.endpoint == .countTokens { return .whole(Data(#"{"input_tokens":1}"#.utf8)) }
        let asked: [String: Any]
        do {
            guard let object = try JSONDepth.jsonObject(r.body) as? [String: Any] else { return .refused(Self.notMessages) }
            asked = object
        } catch { return .refused(Self.notMessages) }
        guard let messages = asked["messages"] as? [[String: Any]] else { return .refused(Self.notMessages) }
        let model = asked["model"] as? String ?? "", streamed = asked["stream"] as? Bool == true
        let shown = messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }.filter { $0["type"] as? String == "tool_result" }
        let results = shown.map { $0["tool_use_id"] as? String ?? "" }
        // A tool the program only names cannot be called until one of its results has shown it (`ToolSearch` finds it by a reference).
        let found = Set(shown.flatMap { $0["content"] as? [[String: Any]] ?? [] }.filter { $0["type"] as? String == "tool_reference" }
            .compactMap { $0["tool_name"] as? String })
        let tools = (asked["tools"] as? [[String: Any]] ?? []).filter { $0["defer_loading"] as? Bool != true || found.contains($0["name"] as? String ?? "") }
        guard !tools.isEmpty || results.contains(where: { id in calls.contains { $0.id == id } }) else {
            return streamed ? .events(Self.events(model: model, text: "ok")) : .whole(Self.whole(model: model, text: "ok"))
        }
        guard streamed else { return .refused("the program asks for an answer that is not streamed") }
        return lock.withLock {
            if !tools.isEmpty { offered = Self.fields(tools) }
            var next = 0
            if let last = results.last {
                guard let at = calls.firstIndex(where: { $0.id == last }) else { return .refused("the program shows the result of a call that was not made") }
                next = at + 1
            }
            guard next <= sent else { return .refused("the program shows the result of a call that was not made yet") }
            guard next < calls.count else { return .events(Self.events(model: model, text: "DONE")) }
            if let why = refusal(of: calls[next]) { return .refused(why) }
            sent = max(sent, next + 1)
            return .events(Self.events(model: model, call: calls[next]))
        }
    }

    static let notMessages = "the program sent a request that is not one of the Messages API"

    /// Why the program cannot be sent `call`: it offers no such tool, or its tool takes other fields.
    private func refusal(of call: CanaryCall) -> String? {
        guard let tool = offered[call.tool] else {
            return "the program offers no \(call.tool) tool (it offers \(offered.isEmpty ? "none" : offered.keys.sorted().joined(separator: ", ")))"
        }
        guard tool.takes.isSuperset(of: call.input.keys), tool.requires.isSubset(of: call.input.keys) else {
            return "the program's \(call.tool) tool takes other fields than \(call.input.keys.sorted().joined(separator: ", "))"
        }
        return nil
    }

    private static func fields(_ tools: [[String: Any]]) -> [String: (takes: Set<String>, requires: Set<String>)] {
        var out: [String: (takes: Set<String>, requires: Set<String>)] = [:]
        for tool in tools {
            guard let name = tool["name"] as? String else { continue }
            let schema = tool["input_schema"] as? [String: Any]
            out[name] = (Set((schema?["properties"] as? [String: Any] ?? [:]).keys), Set(schema?["required"] as? [String] ?? []))
        }
        return out
    }

    // MARK: Answers

    private static let noUsage = GatewayUsage(inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0)
    private static func newId() -> String { "msg_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    private static func events(model: String, text: String) -> Data {
        events(model: model, block: ["type": .string("text"), "text": .string("")],
               delta: ["type": .string("text_delta"), "text": .string(text)], stop: "end_turn")
    }

    private static func events(model: String, call: CanaryCall) -> Data {
        let input = String(decoding: CanonicalStreamEvent.encode(.object(call.input.mapValues(JSONValue.string))), as: UTF8.self)
        return events(model: model, block: ["type": .string("tool_use"), "id": .string(call.id), "name": .string(call.tool), "input": .object([:])],
                      delta: ["type": .string("input_json_delta"), "partial_json": .string(input)], stop: "tool_use")
    }

    private static func events(model: String, block: [String: JSONValue], delta: [String: JSONValue], stop: String) -> Data {
        let events: [CanonicalStreamEvent] = [
            .messageStart(id: newId(), model: model, usage: noUsage), .contentBlockStart(index: 0, block: .object(block)),
            .contentBlockDelta(index: 0, delta: .object(delta)), .contentBlockStop(index: 0),
            .messageDelta(stopReason: stop, usage: noUsage), .messageStop,
        ]
        return events.reduce(into: Data()) { $0 += $1.sse() }
    }

    private static func whole(model: String, text: String) -> Data {
        CanonicalStreamEvent.encode(.object([
            "id": .string(newId()), "type": .string("message"), "role": .string("assistant"), "model": .string(model),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "stop_reason": .string("end_turn"), "stop_sequence": .null, "usage": CanonicalStreamEvent.json(noUsage),
        ]))
    }
}
