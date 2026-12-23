import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// What a sandboxed turn's session may have (`TurnExpectations.allowedTools`): the sandbox check judges its own session's tools, plugins
// and MCP servers, and every turn of an agent is held to the same rule by its own init line. The init lines here are those of claude
// 2.1.357, recorded for each kind of turn.

@Suite(.scratch) struct TurnInitRuleTests {
    static let company = [#"{"name":"company","status":"connected","source":"dynamic"}"#]
    static let post = "mcp__company__post_message"

    static func line(tools: [String], plugins: [String] = [], servers: [String] = Self.company) -> String {
        #"{"type":"system","subtype":"init","session_id":"s","model":"claude-haiku-5-5","tools":["# + tools.map { "\"\($0)\"" }.joined(separator: ",")
            + #"],"mcp_servers":["# + servers.joined(separator: ",") + #"],"plugins":["# + plugins.joined(separator: ",") + #"],"agents":[],"skills":[]}"#
    }

    /// What the engine says of a session with this init line, for a turn compiled with `allowed`.
    static func why(_ line: String, allowed: Set<String>?, extensions: Set<String> = []) throws -> String? {
        let events = try #require(StreamParser.parseAll(line: line))
        let info = try #require(events.compactMap { event -> InitInfo? in if case .initInfo(let i) = event { return i } else { return nil } }.first)
        var e = TurnExpectations()
        e.allowedTools = allowed
        e.extensions = extensions
        return TurnAudit.initViolation(info, expectations: e)
    }

    static func compiled(_ kind: TurnKind, _ launch: ParityCell.Launch = .none, mode: ParityCell.Mode? = nil) throws -> Set<String> {
        let world = try GoldenWorld()
        let cell = try #require(ParityShapes.enumerate().first {
            $0.profile == .sandboxed && $0.kind == kind && $0.launch == launch && (mode == nil || $0.mode == mode)
        }, "\(kind) \(launch)")
        return Set(try #require(TurnProfileCompiler.profile(for: try world.request(cell)).tools))
    }

    /// The sessions as they are pass: work, plan and review turns, one with sub-agents, an Ultra turn, one that mounts an extension,
    /// and one through the gateway.
    @Test func theSessionsOfEveryKindOfTurnPass() throws {
        let work = ["Bash", "Edit", "NotebookEdit", "Read", "ToolSearch", "WebFetch", "WebSearch", "Write", Self.post]
        #expect(try Self.why(Self.line(tools: work), allowed: try Self.compiled(.work)) == nil)
        #expect(try Self.why(Self.line(tools: work.filter { $0 != "WebSearch" }), allowed: try Self.compiled(.work)) == nil, "the gateway's: one tool less")
        #expect(try Self.why(Self.line(tools: ["Bash", "Read", "ToolSearch", "WebFetch", "WebSearch", "Write", Self.post]), allowed: try Self.compiled(.plan)) == nil)
        #expect(try Self.why(Self.line(tools: ["Bash", "Read", "ToolSearch", Self.post]), allowed: try Self.compiled(.review)) == nil)
        for name in ["Task", "Agent"] {
            #expect(try Self.why(Self.line(tools: [name] + work), allowed: Set(BuiltinTools.withTask)) == nil, "\(name): one tool, two names")
            #expect(try Self.why(Self.line(tools: [name, "Workflow"] + work), allowed: Set(BuiltinTools.ultra)) == nil)
        }
        let mounted = #"{"name":"tidyext","path":"/data/ext/tidyext","source":"tidyext@inline","version":"1.0.0"}"#
        let security = #"{"name":"cc-plugin-sec-default","path":"builtin","source":"cc-plugin-sec-default@builtin"}"#
        #expect(try Self.why(Self.line(tools: work + ["Skill"], plugins: [mounted, security]), allowed: try Self.compiled(.work), extensions: ["tidyext"]) == nil)
        #expect(try Self.why(Self.line(tools: ["Bash"], servers: []), allowed: ["Bash"]) == nil, "a turn without a company")
    }

    /// Anything beyond that ends the turn before its first tool call: it would work outside the sandbox.
    @Test func whatTheTurnWasNotGivenEndsIt() throws {
        let allowed = try Self.compiled(.work)
        func why(_ tools: [String] = ["Bash"], plugins: [String] = [], servers: [String] = Self.company, extensions: Set<String> = []) throws -> String? {
            try Self.why(Self.line(tools: tools, plugins: plugins, servers: servers), allowed: allowed, extensions: extensions)
        }
        #expect(try why(["Bash", "RemoteShell", "Computer"]) == "the session has tools this turn was not given: Computer, RemoteShell")
        for tool in ["Task", "Agent", "Workflow", "mcp__other__run", "mcp__company", "mcp__companyx__run", "bash"] {
            #expect(try why(["Bash", tool]) == "the session has tools this turn was not given: \(tool)")
        }
        #expect(try why(servers: Self.company + [#"{"name":"claude.ai Mail","status":"connected"}"#]) == "the session has MCP servers this turn was not given: claude.ai Mail")
        #expect(try why(servers: ["7"]) == "the session has MCP servers this turn was not given: ?")
        let mounted = #"{"name":"tidyext","path":"/data/ext/tidyext","source":"tidyext@inline"}"#
        #expect(try why(plugins: [mounted]) == "the session has plugins this turn was not given: tidyext@inline", "the turn mounts no extension")
        for other in [#"{"name":"tidyext","path":"/p","source":"tidyext@market"}"#, #"{"name":"tidyext","source":"tidyext@inline"}"#,
                      #"{"name":"tidyext","path":"rel","source":"tidyext@inline"}"#, #""tidyext@inline""#, #"{"name":"cc-plugin-easel","path":"builtin","source":"cc-plugin-easel@builtin"}"#] {
            #expect(try why(plugins: [other], extensions: ["tidyext"])?.hasPrefix("the session has plugins this turn was not given: ") == true, "\(other)")
        }
    }

    /// The engine holds an agent's sandboxed turn to the tools it was compiled with: it is stopped at its init line and the owner is told.
    /// The same session in a company on Workspace goes on.
    @Test(arguments: [PermissionProfile.sandboxed, .workspace]) func anAgentsTurnIsHeldToIt(_ profile: PermissionProfile) async throws {
        let w = try World()
        let c = try w.company("Acme", profile: profile), eng = try w.hire(c, "eng", role: "engineer")
        w.fake.script("eng", .init(events: [
            .initialized(sessionId: "s", model: "claude-sonnet-5-5"),
            .initInfo(InitInfo(sessionId: "s", model: "claude-sonnet-5-5", tools: ["Bash", "RemoteShell"], agents: [])),
            .result(TurnResult(isError: false, subtype: "success", text: "ok", costUSD: 0.01, apiErrorStatus: nil, sessionId: "s")),
        ]))
        try w.dm(c, eng)
        await w.orchestrator.tick()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
        let turn = try #require(try w.turns(eng).first)
        #expect(turn.outcome == (profile == .sandboxed ? .interrupted : .succeeded), "\(turn.summary ?? "")")
        let channel = try w.store.channel(companyId: c.id, name: "dm:owner:system")
        let told = try channel.map { try w.store.messages(channelId: $0.id, limit: 10).map(\.text) } ?? []
        #expect(told.contains { $0.contains("the session has tools this turn was not given: RemoteShell") } == (profile == .sandboxed), "\(told)")
    }

    /// A turn that is not sandboxed is not held to it: its tools are the owner's choice.
    @Test func aTurnThatIsNotSandboxedIsNotHeldToIt() throws {
        #expect(try Self.why(Self.line(tools: ["Bash", "Computer"], servers: [#"{"name":"mail"}"#]), allowed: nil) == nil)
    }
}
