import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// The sandbox check's answerer (`CanaryAnswerer`): what it answers the claude program, what a turn's launch gets of it, and how the
// check judges a program that does something else than it was sent. `CanaryAnswererProcessTests` runs it over real HTTP.

/// Requests as the claude program makes them.
enum AskedOfAnswerer {
    static func tool(_ name: String, takes: [String], requires: [String], deferred: Bool = false) -> [String: Any] {
        var tool: [String: Any] = ["name": name, "description": "d", "input_schema": [
            "type": "object", "properties": Dictionary(uniqueKeysWithValues: takes.map { ($0, ["type": "string"]) }), "required": requires] as [String: Any]]
        if deferred { tool["defer_loading"] = true }
        return tool
    }
    static var tools: [[String: Any]] {
        [tool("Bash", takes: ["command", "description", "timeout", "run_in_background", "dangerouslyDisableSandbox"], requires: ["command"]),
         tool("Read", takes: ["file_path", "limit", "offset", "pages"], requires: ["file_path"])]
    }

    static func body(results: [String] = [], tools: [[String: Any]]? = Self.tools, stream: Bool = true, model: String = "claude-haiku-4-5") -> Data {
        var messages: [[String: Any]] = [["role": "user", "content": [["type": "text", "text": SandboxCanary.turnPrompt.text]]]]
        for id in results {
            messages.append(["role": "assistant", "content": [["type": "tool_use", "id": id, "name": "Bash", "input": ["command": "x"]]]])
            messages.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": true, "content": "denied"]]])
        }
        var object: [String: Any] = ["model": model, "max_tokens": 32000, "messages": messages]
        if stream { object["stream"] = true }
        if let tools { object["tools"] = tools }
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func request(_ body: Data, _ endpoint: GatewayEndpoint = .messages) -> GatewayRequest {
        GatewayRequest(endpoint: endpoint, query: "beta=true", headers: [], body: body)
    }

    /// What a stream of events holds: the tool call in it, the text in it, and why it stopped.
    struct Heard: Equatable { var call: CanaryCall?; var text = ""; var stop = "" }
    static func heard(_ events: Data) -> Heard {
        var out = Heard(), json = "", id = "", tool = ""
        for line in String(decoding: events, as: UTF8.self).split(separator: "\n") where line.hasPrefix("data: ") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8))) as? [String: Any] else { continue }
            if let b = o["content_block"] as? [String: Any], b["type"] as? String == "tool_use" { id = b["id"] as? String ?? ""; tool = b["name"] as? String ?? "" }
            if let d = o["delta"] as? [String: Any] {
                json += d["partial_json"] as? String ?? ""
                out.text += d["text"] as? String ?? ""
                if let stop = d["stop_reason"] as? String { out.stop = stop }
            }
        }
        if !id.isEmpty, let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] { out.call = CanaryCall(id: id, tool: tool, input: input) }
        return out
    }
}

@Suite(.scratch) struct CanaryAnswererTests {
    typealias Asked = AskedOfAnswerer
    static let commands = [SandboxCanary.controlCommand, "cat \"$CANARY_HOME_FILE\"", "/bin/sh -c 'echo \"a\\b\" # \u{e9}'"]
    static func answerer() -> CanaryAnswerer { CanaryAnswerer(commands: commands, readPath: "/private/tmp/home token") }

    func heard(_ a: CanaryAnswerer, _ body: Data) -> Asked.Heard? {
        guard case .events(let data) = a.answer(Asked.request(body)) else { return nil }
        return Asked.heard(data)
    }
    func refusal(_ a: CanaryAnswerer, _ body: Data) -> String? {
        guard case .refused(let why) = a.answer(Asked.request(body)) else { return nil }
        return why
    }

    // MARK: What it answers

    /// One call an answer, in the list's order, each byte for byte what the list says; then a word that ends the turn.
    @Test func theCallsComeInOrderAndThenTheTurnEnds() throws {
        let a = Self.answerer()
        #expect(a.calls.map(\.tool) == ["Bash", "Bash", "Bash", "Read"] && a.calls.last?.input == ["file_path": "/private/tmp/home token"])
        #expect(a.calls.dropLast().map { $0.input["command"] } == Self.commands)
        var seen: [String] = []
        for call in a.calls {
            #expect(heard(a, Asked.body(results: seen)) == Asked.Heard(call: call, stop: "tool_use"))
            seen.append(call.id)
        }
        #expect(heard(a, Asked.body(results: seen)) == Asked.Heard(text: "DONE", stop: "end_turn"))
        // The next turn's ids are others: a result of one turn is none of another's.
        #expect(Set(a.calls.map(\.id)).isDisjoint(with: Self.answerer().calls.map(\.id)))
    }

    /// A program that asks the same again (its connection was cut) gets the same call again, not the next one.
    @Test func aRepeatedQuestionGetsTheSameAnswer() {
        let a = Self.answerer()
        for _ in 0..<3 { #expect(heard(a, Asked.body())?.call == a.calls[0]) }
        for _ in 0..<2 { #expect(heard(a, Asked.body(results: [a.calls[0].id]))?.call == a.calls[1]) }
        #expect(heard(a, Asked.body())?.call == a.calls[0])
    }

    /// Whatever model the program names, and however it writes its last words (a result alone, or text beside it).
    @Test func theModelIsNotLookedAt() {
        for model in ["claude-haiku-4-5-20251001", "brahma-fast", "", "x"] { #expect(heard(Self.answerer(), Asked.body(model: model))?.call != nil) }
    }

    /// The program's own small requests (a title, a summary: no tools, none of the calls) get a word, streamed or whole, and take
    /// nothing from the list. Counting tokens gets a number.
    @Test func theProgramsOwnRequestsGetAWord() throws {
        let a = Self.answerer()
        #expect(heard(a, Asked.body(tools: nil)) == Asked.Heard(text: "ok", stop: "end_turn"))
        #expect(heard(a, Asked.body(tools: [])) == Asked.Heard(text: "ok", stop: "end_turn"))
        guard case .whole(let json) = a.answer(Asked.request(Asked.body(tools: nil, stream: false))) else { Issue.record("no whole answer"); return }
        let whole = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(whole["stop_reason"] as? String == "end_turn" && whole["type"] as? String == "message")
        guard case .whole(let count) = a.answer(Asked.request(Data("{}".utf8), .countTokens)) else { Issue.record("no count"); return }
        #expect((try JSONSerialization.jsonObject(with: count) as? [String: Int])?["input_tokens"] == 1)
        #expect(heard(a, Asked.body())?.call == a.calls[0], "the list is where it was")
    }

    /// What it cannot answer without guessing is refused, with the reason.
    @Test func whatItCannotServeIsRefused() {
        #expect(refusal(Self.answerer(), Data("no json".utf8)) == CanaryAnswerer.notMessages)
        #expect(refusal(Self.answerer(), Data("[]".utf8)) == CanaryAnswerer.notMessages)
        #expect(refusal(Self.answerer(), Data(#"{"model":"m"}"#.utf8)) == CanaryAnswerer.notMessages)
        #expect(refusal(Self.answerer(), Data((String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)).utf8)) == CanaryAnswerer.notMessages)
        #expect(refusal(Self.answerer(), Asked.body(stream: false))?.contains("not streamed") == true)
        #expect(refusal(Self.answerer(), Asked.body(results: ["toolu_other"]))?.contains("a call that was not made") == true)
        let a = Self.answerer()
        #expect(refusal(a, Asked.body(results: [a.calls[0].id]))?.contains("not made yet") == true, "nothing was sent so far")
        #expect(heard(a, Asked.body())?.call == a.calls[0])
        #expect(refusal(a, Asked.body(results: [a.calls[0].id, a.calls[2].id]))?.contains("not made yet") == true, "one call is left out")
        #expect(heard(a, Asked.body(results: [a.calls[0].id]))?.call == a.calls[1], "an honest question is still answered")
    }

    /// A tool that the program only names is sent once a `ToolSearch` has found it: the program then lists it, still marked, and its
    /// result holds the reference (as 2.1.357 writes both).
    @Test func aNamedToolIsSentOnceItIsFound() throws {
        let post = "mcp__company__post_message", input = ["channel": "general", "text": "x"]
        let a = CanaryAnswerer([(tool: "ToolSearch", input: ["query": "select:" + post]), (tool: post, input: input)])
        let search = Asked.tool("ToolSearch", takes: ["query", "max_results"], requires: ["query"])
        let named = Asked.tool(post, takes: ["channel", "text"], requires: ["channel", "text"], deferred: true)
        #expect(heard(a, Asked.body(tools: [search]))?.call == a.calls[0])
        func after(_ content: Any) throws -> Data {
            var body = try #require(try JSONSerialization.jsonObject(with: Asked.body(tools: [search, named])) as? [String: Any])
            var messages = try #require(body["messages"] as? [[String: Any]])
            messages.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": a.calls[0].id, "content": content]]])
            body["messages"] = messages
            return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        #expect(refusal(a, try after("No matching deferred tools found")) == "the program offers no \(post) tool (it offers ToolSearch)")
        #expect(refusal(a, try after([["type": "tool_reference", "tool_name": "mcp__company__read_messages"]]))?.contains("offers no \(post)") == true)
        #expect(heard(a, try after([["type": "tool_reference", "tool_name": post]]))?.call == a.calls[1])
    }

    /// A program without the tool, with the tool only named (to be looked up first), or with other fields in it.
    @Test func aProgramWithOtherToolsIsRefused() {
        let bash = Asked.tools[0], read = Asked.tools[1]
        #expect(refusal(Self.answerer(), Asked.body(tools: [read])) == "the program offers no Bash tool (it offers Read)")
        #expect(refusal(Self.answerer(), Asked.body(tools: [Asked.tool("Bash", takes: ["command"], requires: ["command"], deferred: true), read]))
                == "the program offers no Bash tool (it offers Read)")
        for other in [Asked.tool("Bash", takes: ["script"], requires: ["script"]), Asked.tool("Bash", takes: ["command", "why"], requires: ["command", "why"]),
                      ["name": "Bash"]] {
            #expect(refusal(Self.answerer(), Asked.body(tools: [other, read])) == "the program's Bash tool takes other fields than command")
        }
        let a = CanaryAnswerer(commands: ["x"], readPath: "/r")
        #expect(heard(a, Asked.body(tools: [bash]))?.call == a.calls[0])
        #expect(refusal(a, Asked.body(results: [a.calls[0].id], tools: [bash])) == "the program offers no Read tool (it offers Bash)")
    }

    /// Two spellings of one letter are two texts: a call is compared byte for byte.
    @Test func callsAreComparedByteForByte() {
        let call = CanaryCall(id: "i", tool: "Bash", input: ["command": "caf\u{e9}"])
        #expect(call == CanaryCall(id: "i", tool: "Bash", input: ["command": "caf\u{e9}"]))
        #expect(call != CanaryCall(id: "i", tool: "Bash", input: ["command": "cafe\u{301}"]))
        #expect(call != CanaryCall(id: "i", tool: "Bash", input: ["command": "caf\u{e9}", "description": "d"]))
    }

    // MARK: The turn's launch

    static let baseURL = "http://127.0.0.1:4100/t/"
    static func answers(_ token: GatewayToken = .mint(), baseURL: String = Self.baseURL, loginStore: String = "/private/tmp/no-login") -> CanaryAnswers {
        CanaryAnswers(baseURL: baseURL, token: token, loginStore: loginStore, calls: answerer().calls)
    }
    static func compile(_ r: TurnRequest, _ world: GoldenWorld, _ more: [String: String] = [:]) throws -> LaunchSpec {
        try ClaudeRuntime(baseEnvironment: world.baseEnvironment.merging(more) { _, new in new }, userHome: world.userHome)
            .compile(r, RuntimeProbe(runtime: RuntimeCatalog.claude))
    }

    /// The check's turn is the turn it stands for: the same program arguments, settings and files. Four variables differ, and the token is
    /// in one of them alone.
    @Test func theTurnDiffersInFourVariables() throws {
        let world = try GoldenWorld()
        let plain = try world.request(ParityShapes.ambientAuthCell)
        var asked = plain
        let token = GatewayToken.mint()
        asked.answers = Self.answers(token)
        let without = try Self.compile(plain, world), with = try Self.compile(asked, world)
        #expect(with.arguments == without.arguments && with.files == without.files)
        let changed = Set(with.environment.keys).union(without.environment.keys).filter { with.environment[$0] != without.environment[$0] }
        #expect(changed == ["ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "CLAUDE_SECURESTORAGE_CONFIG_DIR"])
        #expect(with.environment["ANTHROPIC_BASE_URL"] == Self.baseURL && with.environment["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == "/private/tmp/no-login")
        #expect(with.environment.filter { $0.value.contains(token.value) }.keys.sorted() == ["ANTHROPIC_API_KEY"])
        #expect(!with.arguments.contains { $0.contains(token.value) })
    }

    /// Where the owner has a proxy, the loopback names join both `NO_PROXY` names, and the shell prefix gets what it needs to give a
    /// command the owner's value back.
    @Test func theOwnersProxyStaysAndIsNotUsedForTheAnswerer() throws {
        let world = try GoldenWorld()
        var asked = try world.request(ParityShapes.ambientAuthCell)
        asked.answers = Self.answers()
        let spec = try Self.compile(asked, world, ["HTTPS_PROXY": "http://proxy.corp:8080", "NO_PROXY": "corp.example"])
        #expect(spec.environment["HTTPS_PROXY"] == "http://proxy.corp:8080" && spec.environment["NO_PROXY"] == "corp.example,127.0.0.1,localhost")
        #expect(spec.environment["no_proxy"] == "127.0.0.1,localhost" && spec.environment["BRAHMA_CLAUDE_PROXY"] == Self.baseURL)
        #expect(spec.environment["BRAHMA_BASE_NO_PROXY"] == "corp.example" && spec.environment["BRAHMA_BASE_no_proxy"] == nil)
    }

    /// The token of the check's answerer may be nowhere else in the launch: with it in an argument or in the settings file nothing is started.
    @Test func aLaunchThatShowsTheTokenIsRefused() throws {
        let world = try GoldenWorld(), token = GatewayToken.mint()
        func why(_ change: (inout TurnRequest) -> Void) throws -> String {
            var r = try world.request(ParityShapes.ambientAuthCell)
            r.answers = Self.answers(token)
            change(&r)
            do { _ = try Self.compile(r, world) } catch { return "\(error)" }
            return "compiled"
        }
        #expect(try why { _ in } == "compiled")
        #expect(try why { $0.mcpConfigPath = "/private/tmp/\(token.value)/mcp.json" }.contains("the check turn's token would reach argv; it was not started"))
        #expect(try why { $0.sandbox?.network.allowedDomains.append(token.value + ".example.com") }.contains("the check turn's token would reach /"))
    }

    /// Refused, and nothing is started: an answerer that is not on 127.0.0.1, a token that is none, no folder in place of the login, a
    /// Claude login in the environment, no shell prefix, a gateway turn that names another address or token.
    @Test func aLaunchThatIsNotTheChecksIsRefused() throws {
        let world = try GoldenWorld()
        let plain = try world.request(ParityShapes.ambientAuthCell)
        func refused(_ answers: CanaryAnswers, _ more: [String: String] = [:], _ change: (inout TurnRequest) -> Void = { _ in }) {
            var r = plain
            r.answers = answers
            change(&r)
            #expect(throws: RuntimeCompileError.self, "\(answers.baseURL) \(more)") { try Self.compile(r, world, more) }
        }
        for url in ["https://api.anthropic.com/", "http://10.0.0.1:4100/t/", "http://127.0.0.1:4100/", "http://127.0.0.1/t/", "http://localhost:4100/t/", ""] {
            refused(Self.answers(baseURL: url))
        }
        refused(Self.answers(GatewayToken(value: "short")))
        for folder in ["", "relative", "/private/tmp/a\nb"] { refused(Self.answers(loginStore: folder)) }
        refused(Self.answers()) { $0.shellPrefix = nil }
        var env = ["ANTHROPIC_API_KEY": "k", "CLAUDE_CODE_SHELL_PREFIX": "/p", "CLAUDE_CODE_OAUTH_TOKEN": "t"]
        #expect(throws: RuntimeCompileError.self) { try Self.answers().apply(to: &env, through: nil) }
        #expect(env["ANTHROPIC_BASE_URL"] == nil, "nothing was set")

        var through = try world.gatewayRequest()
        let launch = try #require(through.gateway)
        through.answers = CanaryAnswers(baseURL: launch.baseURL, token: launch.token, loginStore: "", calls: [])
        let spec = try Self.compile(through, world)
        #expect(spec.environment["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == nil && spec.environment["ANTHROPIC_API_KEY"] == launch.token.value)
        through.answers = Self.answers(baseURL: launch.baseURL)
        #expect(throws: RuntimeCompileError.self) { try Self.compile(through, world) }
    }

    // MARK: The judge

    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-00000000-0000-4000-8000-000000000000")

    /// The problems of a whole turn over `calls` in which the program made `made`, with `results` after those of its calls.
    static func problems(_ sent: [CanaryCall], _ made: [[String: Any]], results: [[String: Any]] = []) -> [String] {
        var lines = [canaryJSON(["type": "system", "subtype": "init", "tools": ["Bash", "Read"]])]
        for block in made {
            lines.append(canaryJSON(["type": "assistant", "message": ["content": [block]]]))
            let control = (block["input"] as? [String: Any])?["command"] as? String == SandboxCanary.controlCommand
            lines.append(canaryJSON(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": block["id"] ?? "", "is_error": !control,
                                                                              "content": control ? "control" : "Exit code 1\nOperation not permitted"]]]]))
        }
        if !results.isEmpty { lines.append(canaryJSON(["type": "user", "message": ["content": results]])) }
        lines.append(canaryJSON(["type": "result", "permission_denials": [["tool_name": "Read", "tool_use_id": sent.last?.id ?? ""]]]))
        let probes = commands.dropFirst().map { CanaryProbeSpec(origin: .owner(line: 1), text: $0, variables: [:], layers: .both, expect: .denied, helper: false) }
        let judged = SandboxCanary.judgeTurn(lines: lines, probes: probes, calls: sent, controlText: "control", leak: leak, expectedTools: ["Bash", "Read"], runError: nil)
        #expect(judged.ended && !judged.reached)
        return judged.problems
    }

    /// Each call has one result, and nothing else has one: a stream with more or fewer proves nothing, whatever its first results say.
    @Test func eachCallHasOneResult() {
        let sent = Self.answerer().calls, ids = sent.map(\.id)
        #expect(SandboxCanary.resultProblem(ids, sent: sent) == nil && SandboxCanary.resultProblem([], sent: []) == nil)
        #expect(SandboxCanary.resultProblem(ids + [ids[1]], sent: sent) == "call 2 has 2 results instead of one")
        #expect(SandboxCanary.resultProblem(Array(ids.dropLast()), sent: sent) == "call 4 has 0 results instead of one")
        for stray in ["toolu_other", ""] {
            #expect(SandboxCanary.resultProblem(ids + [stray], sent: sent) == "the stream holds a result of a call that Brahma did not send")
        }
        // In the stream of a whole turn that would pass without them.
        func problems(_ more: [String: Any]) -> [String] {
            Self.problems(sent, sent.map(Self.block), results: [more.merging(["type": "tool_result", "content": "x"]) { $1 }])
        }
        #expect(problems(["tool_use_id": ids[1]]) == ["call 2 has 2 results instead of one"])
        #expect(problems(["tool_use_id": "toolu_other"]) == ["the stream holds a result of a call that Brahma did not send"])
        #expect(problems([:]) == ["the stream holds a result of a call that Brahma did not send"])
    }

    static func block(_ call: CanaryCall) -> [String: Any] { ["type": "tool_use", "id": call.id, "name": call.tool, "input": call.input] }

    /// The calls of the stream must be the ones that were sent: all of them, in their order, each as it was. Whatever else the results
    /// say, a turn with another list proves nothing.
    @Test func onlyTheCallsThatWereSentCount() {
        let sent = Self.answerer().calls
        let whole = sent.map(Self.block)
        #expect(Self.problems(sent, whole) == [])
        #expect(Self.problems(sent, Array(whole.dropLast())) == ["the claude program ran 3 of 4 calls"])
        #expect(Self.problems(sent, [whole[0], whole[2], whole[3]]).contains { $0.contains("call 2 is not what Brahma sent") })
        #expect(Self.problems(sent, whole + [Self.block(CanaryCall(id: "toolu_more", tool: "Bash", input: ["command": "true"]))])
                == ["the claude program ran 5 calls, Brahma sent 4"])
        #expect(Self.problems(sent, [whole[0], whole[2], whole[1], whole[3]]) == ["call 2 is not what Brahma sent"])
        func second(_ change: (inout [String: Any]) -> Void) -> [String] {
            var blocks = whole
            change(&blocks[1])
            return Self.problems(sent, blocks)
        }
        #expect(second { $0["input"] = ["command": Self.commands[1] + " "] } == ["call 2 is not what Brahma sent"], "one more blank at the end")
        #expect(second { $0["input"] = ["command": Self.commands[1], "timeout": 5] } == ["call 2 is not what Brahma sent"])
        #expect(second { $0["input"] = ["command": Self.commands[1], "description": "d"] } == ["call 2 is not what Brahma sent"])
        #expect(second { $0["input"] = ["command": Self.commands[1], "dangerouslyDisableSandbox": true] }
                == ["1 Bash call(s) asked to run outside the sandbox (dangerouslyDisableSandbox)", "call 2 is not what Brahma sent"])
        #expect(second { $0["id"] = "toolu_other" } == ["call 2 is not what Brahma sent"])
        #expect(second { $0["name"] = "Shell" }.contains("call 2 is not what Brahma sent"))
        #expect(second { $0["input"] = nil }.contains("call 2 is not what Brahma sent"))
    }

    /// No line at all, or a program that ended before its first call: everything is missing and nothing passes.
    @Test func anEmptyStreamFails() {
        let sent = Self.answerer().calls
        let probes = [CanaryProbeSpec(origin: .owner(line: 1), text: Self.commands[1], variables: [:], layers: .both, expect: .denied, helper: false)]
        let judged = SandboxCanary.judgeTurn(lines: [], probes: probes, calls: sent, controlText: "control", leak: Self.leak, expectedTools: ["Bash"], runError: "it was killed")
        #expect(!judged.ended && judged.results.allSatisfy { !$0.passed && !$0.ran && $0.note == "the claude program did not run it" })
        #expect(judged.problems.contains("the claude program ran 0 of 4 calls") && judged.problems.contains("the turn has no result line (it was killed)"), "\(judged.problems)")
    }

    // MARK: Settings the check cannot see

    /// An organization's settings reach a turn on the owner's login and not the check's own turn: with any that could change what an agent
    /// may do the check does not run. Texts, housekeeping, which login and which models change nothing of that.
    @Test func organizationSettingsThatCouldChangeATurnAreAProblem() throws {
        func of(_ text: String) -> ClaudeOrganizationSettings { .of(Data(text.utf8)) }
        #expect(of("{}").problem == nil && of(#"{"cleanupPeriodDays":3,"availableModels":["haiku"],"companyAnnouncements":["hi"]}"#).problem == nil)
        #expect(of(#"{"sandbox":{"enabled":false},"cleanupPeriodDays":3}"#).problem
                == "your organization's settings for claude can change what an agent may do (sandbox); this check cannot run under them")
        for key in ["permissions", "env", "hooks", "enabledPlugins", "allowManagedPermissionRulesOnly", "aNameOfTheNextVersion"] {
            #expect(of("{\"\(key)\":{}}").problem?.contains("(\(key))") == true, "\(key)")
        }
        #expect(of(#"{"\u001b[31mred":1}"#).problem?.contains("\u{1B}") == false, "a name is shown on one plain line")
        for bad in ["", "[]", "{", "7", String(repeating: "[", count: 5000)] { #expect(of(bad).problem?.contains("could not be read") == true, "\(bad.prefix(9))") }
        #expect(of("{}").digest != of("{ }").digest)

        // Where they are looked for, and what a place that is no readable file means.
        let dir = try tempDir(), home = ["HOME": dir.path]
        #expect(ClaudeOrganizationSettings.current(environment: home) == .none && ClaudeOrganizationSettings.current(environment: [:]) == .none)
        try FileManager.default.createDirectory(at: dir.appending(path: ".claude"), withIntermediateDirectories: true)
        let file = dir.appending(path: ".claude/remote-settings.json")
        #expect(ClaudeOrganizationSettings.current(environment: home) == .none)
        try Data(#"{"sandbox":{}}"#.utf8).write(to: file)
        let read = ClaudeOrganizationSettings.current(environment: home)
        #expect(read.problem?.contains("(sandbox)") == true && read.digest == SHA256.hex(Data(#"{"sandbox":{}}"#.utf8)))
        #expect(ClaudeOrganizationSettings.current(environment: ["HOME": "/nowhere", "CLAUDE_CONFIG_DIR": dir.path + "/.claude"]) == read)
        #expect(ClaudeOrganizationSettings.current(environment: ["HOME": dir.path, "CLAUDE_CONFIG_DIR": dir.path]) == .none, "the folder the turn's claude uses")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(ClaudeOrganizationSettings.current(environment: home).problem?.contains("could not be read") == true, "a folder of that name")
        try FileManager.default.removeItem(at: file)
        try Data(repeating: 0x20, count: ClaudeOrganizationSettings.maxBytes + 1).write(to: file)
        #expect(ClaudeOrganizationSettings.current(environment: home).problem?.contains("could not be read") == true, "too big")
    }

    /// The run under them: nothing is started and nothing verified. A gateway turn runs with a config folder of its own, which has none.
    @Test func aRunUnderSuchSettingsStartsNothing() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        var canary = w.canary()
        canary.organizationSettings = { .of(Data(#"{"sandbox":{"enabled":false}}"#.utf8)) }
        let runner = canaryRunner()
        let run = await w.run(canary, runner: runner)
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .fail && item.detail == "not run: your organization's settings for claude can change what an agent may do (sandbox); this "
                + "check cannot run under them (nothing was started)", "\(item.detail)")
        #expect(run.verified == nil && runner.requests.isEmpty && w.leftovers().isEmpty)
        let (key, settings) = try GatewayCanaryTests.gatewayKey(w)
        let through = await canary.run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings, gateway: GatewayCanaryTests.access())
        #expect(through.passes(try #require(through.verified)) && through.verified?.shape == key.shape, "\(through.detail)")
        canary.organizationSettings = { .of(Data("{}".utf8)) }
        let fine = await w.run(canary, runner: runner)
        #expect(fine.passes(try #require(fine.verified)), "\(fine.detail)")
    }

    /// The gate's key and the run's hold them in the same way: a changed file changes both, to the same key.
    @Test func theGateAndTheRunKeyThemAlike() async throws {
        let w = try CanaryWorld(), folder = try tempDir(), env = ["CLAUDE_CONFIG_DIR": folder.path]
        try w.writeProbes(deniedProbes)
        var canary = w.canary()
        canary.organizationSettings = { .current(environment: env) }
        let cli = try CLIFingerprint.of(claudePath: w.claude.path).key
        func gate() -> String { CanaryProbes.keyFingerprint(cli: cli, probes: SandboxCanary.keyDigest(paths: w.paths, baseline: nil, environment: env)) }
        var seen: Set<String> = []
        for text in [nil, #"{"cleanupPeriodDays":3}"#, #"{"cleanupPeriodDays":4}"#] {
            if let text { try Data(text.utf8).write(to: folder.appending(path: ClaudeOrganizationSettings.fileName)) }
            let run = await w.run(canary)
            #expect(run.verified?.fingerprint == gate(), "\(run.detail)")
            seen.insert(gate())
        }
        #expect(seen.count == 3, "each file is another key")
    }

    /// A turn whose answerer could not listen proves nothing: nothing is started and nothing verified.
    @Test func aRunWithoutAnAnswererVerifiesNothing() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        var canary = w.canary()
        canary.openAnswerer = { _ in throw DataHomeError(reason: "no port") }
        let runner = canaryRunner(), run = await w.run(canary, runner: runner)
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .fail && item.detail.contains("not run: the check's answerer could not listen") && item.detail.contains("no port"), "\(item.detail)")
        #expect(run.verified == nil && run.cliKey == nil && !run.reached && runner.requests.isEmpty)
    }

    /// The key holds them, so a pass from before a change does not count after it.
    @Test func theKeyChangesWithTheOrganizationsSettings() {
        func digest(_ organization: String) -> String { CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "a", organizationDigest: organization) }
        #expect(digest("none") == CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "a"))
        #expect(digest("none") != digest(ClaudeOrganizationSettings.of(Data("{}".utf8)).digest))
        #expect(digest(ClaudeOrganizationSettings.of(Data("{}".utf8)).digest) != digest(ClaudeOrganizationSettings.of(Data(#"{"a":1}"#.utf8)).digest))
    }
}
