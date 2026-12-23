import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// JSON from outside the engine is asked of `JSONDepth` before anything decodes it: each reader that refuses it, and the lint that
/// keeps a new reader from decoding without asking. (The turn's own lines: `UnreadableOutputTests`.)
@Suite(.scratch) struct ForeignJSONTests {
    static let deep = String(repeating: #"{"a":"#, count: 400) + "1" + String(repeating: "}", count: 400)

    @Test func theHelpersRefuseBeforeDecoding() throws {
        #expect(throws: JSONDepth.Refusal.tooDeep) { try JSONValue.foreign(Data(Self.deep.utf8)) }
        #expect(throws: JSONDepth.Refusal.tooDeep) { try JSONDepth.jsonObject(Data(Self.deep.utf8)) }
        #expect(throws: DecodingError.self) { try JSONValue.foreign(Data("{".utf8)) }
        #expect(try JSONValue.foreign(Data(#"{"a":[1]}"#.utf8)) == .object(["a": .array([.number(1)])]))
        #expect(try JSONDepth.jsonObject(Data(#"{"a":1}"#.utf8)) as? [String: Int] == ["a": 1])
    }

    @Test func aModelProbesReply() {
        let whole = GatewayReplyCapture(limit: 100_000)
        _ = whole.record(.json(status: 200, body: Data(#"{"content":\#(Self.deep)}"#.utf8)))
        #expect(ModelProbe.read(whole) == .malformed("the reply is not JSON"))
        #expect(ModelProbe.assemble(events: Data("data: \(Self.deep)\n\n".utf8), ended: true) == .malformed("an event is not JSON"))
        // A tool call's input, sent in pieces of text.
        let piece = Self.deep.replacingOccurrences(of: "\"", with: "\\\"")
        let events = [#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"n"}}"#,
                      #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\#(piece)"}}"#]
        #expect(ModelProbe.assemble(events: Data(events.map { "data: \($0)\n\n" }.joined().utf8), ended: true) == .malformed("a tool_use input is not JSON"))
    }

    /// Neither relayed (it may be an error that holds the key) nor counted as a stream whose usage is known.
    @Test func aProvidersEvent() {
        var tap = AnthropicUsageTap()
        let relayed = tap.relay(Data("event: error\ndata: {\"type\":\"error\",\"error\":{\"message\":\"KEY\",\"x\":\(Self.deep)}}\n\n".utf8), redact: { $0 })
        let text = String(decoding: relayed, as: UTF8.self)
        #expect(text.contains("withheld") && !text.contains("KEY") && JSONDepth.refusal(relayed) == nil, "\(text.prefix(300))")
        tap.read(event: #"{"type":"message_delta","delta":{},"usage":{"output_tokens":87}}"#)
        tap.read(event: #"{"type":"message_stop"}"#)
        #expect(!tap.outcome(endedNormally: true).complete)
        #expect(!AnthropicUsageTap.outcome(ofMessage: Data(#"{"usage":{"output_tokens":1},"x":\#(Self.deep)}"#.utf8)).complete)
    }

    @Test func anExtensionPackage() throws {
        let data = Data(Self.deep.utf8)
        #expect(ExtensionManifest.parse(data).problems == ["plugin.json is not a JSON object"])
        #expect(BrahmaSidecar.parse(data).problems == ["brahma.json is not a JSON object"])
        #expect(ExtensionLock.decode(data) == nil)
        // Its install scripts cannot be seen: refused, not passed.
        let f = try PluginFixture()
        try f.write("skills/demo/scripts/package.json", #"{"scripts":{"postinstall":"node evil.js"},"x":\#(Self.deep)}"#)
        try f.write("brahma.json", Self.deep)
        let issues = ExtensionValidator.validate(staged: f.root).issues
        #expect(issues.contains { $0.message.contains("install scripts can't be checked") }, "\(issues)")
        #expect(issues.contains { $0.message == "brahma.json is not a JSON object" })
    }

    @Test func anImportedPackagesFiles() async throws {
        let f = try PluginFixture(files: ["hooks/hooks.json": Self.deep, ".mcp.json": Self.deep])
        let home = try tempDir()
        let staged = try await ExtensionImporter.stage(source: .folder(f.root), paths: BrahmaPaths(home: home.appending(path: "h"), workspaces: home.appending(path: "w")),
                                                       helper: nil)
        #expect(staged.notices.contains { $0.contains("(unnamed)") }, "\(staged.notices)")
        let bad = try PluginFixture(manifest: Self.deep)
        await #expect(throws: (any Error).self) {
            try await ExtensionImporter.stage(source: .folder(bad.root), paths: BrahmaPaths(home: home.appending(path: "h"), workspaces: home.appending(path: "w")),
                                              helper: nil)
        }
    }

    /// A probe whose output holds such a line proves nothing.
    @Test func aCanaryProvesNothingByIt() {
        let refusal = #"{"type":"result","is_error":true,"total_cost_usd":0,"usage":{"output_tokens":0},"result":"connect ECONNREFUSED"}"#
        func problem(_ lines: String...) -> String? {
            SandboxCanary.noModelCallProblem(output: lines.joined(separator: "\n"), refused: false, exitStatus: 1, timedOut: false, layer: .local)
        }
        #expect(problem(refusal) == nil)
        let answer = #"{"type":"assistant","message":{"content":\#(Self.deep)}}"#
        #expect(problem(answer, refusal)?.contains("nested deeper") == true)
        let turn = SandboxCanary.judgeTurn(lines: [answer], probes: [], calls: [], controlText: "c", leak: CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)"),
                                           expectedTools: [], runError: nil)
        #expect(turn.problems.contains { $0.contains("1 stream line(s) nested deeper") }, "\(turn.problems)")
        #expect(ModeCanary.parse([Self.deep]).isEmpty); #expect(LiveProbeGates.objects([Self.deep]).isEmpty)
    }

    @Test func anMCPRequest() throws {
        let store = try Store.inMemory()
        let server = MCPServer(tools: CompanyTools(store: store, companyId: "c", agentId: "a"))
        let answer = try #require(server.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"x","arguments":\#(Self.deep)}}"#))
        #expect(answer.contains("nests deeper than 64 levels") && answer.contains("-32600"))
        #expect(server.handle(line: #"{"jsonrpc":"2.0","id":8,"method":"ping"}"#)?.contains("\"id\":8") == true, "it goes on")
    }

    // MARK: Lint

    /// Every place that decodes JSON of any shape (`JSONSerialization.jsonObject`, a `JSONValue`) without `JSONValue.foreign` or
    /// `JSONDepth.jsonObject`, with why it may. Reading into a fixed type recurses only as deep as the type and is not listed.
    static let direct: [String: (count: Int, why: String)] = [
        "Sources/BrahmaFoundation/Util/JSONDepth.swift": (1, "the helper"),
        "Sources/BrahmaModel/JSONValue.swift": (3, "the type itself, and the helper"),
        // Asked just before, where a refusal has an answer of its own.
        "Sources/BrahmaCore/Runtime/Claude/StreamParser.swift": (1, "the runner asks, and ends the turn"),
        "Sources/BrahmaCore/Turns/TurnRunner.swift": (1, "asked above it, and the session fails"),
        "Sources/BrahmaCore/Backup/TranscriptCapture.swift": (2, "asked above each, and the line is left out"),
        "Sources/BrahmaCore/Preview/BackendAdapter.swift": (1, "asked above it, and the file is not copied"),
        "Sources/BrahmaEngineClient/Wire/Envelope.swift": (2, "Framing asks before the envelope; the other is the engine's own message"),
        "Sources/BrahmaCore/Gateway/Canonical.swift": (5, "StrictJSON reads the body first, to 64 levels"),
        // A process of its own, on its main thread (8 MiB), where Foundation's own limit of 512 levels comes first.
        "Sources/BrahmaCore/Turns/PreToolHook.swift": (1, "the hook's process"),
        "Sources/BrahmaCore/Safety/Taint.swift": (1, "the hook's process"),
        "Sources/BrahmaSafety/Helper/Ops/StageCopyOp.swift": (1, "the helper's process"),
        "Sources/brahma/DevCommands.swift": (1, "the owner's own argument"),
        // Not from an agent, a model, a repository or the network.
        "Sources/BrahmaCore/Runtime/Claude/ClaudeSettings.swift": (1, "the engine's own settings"),
        "Sources/BrahmaCore/MCP/MCPServer.swift": (1, "the engine's own tool list"),
        "Sources/BrahmaCore/Backup/HomeSnapshot.swift": (1, "the engine's own manifest"),
        "Sources/BrahmaCore/Backup/CompanyExporter.swift": (1, "the engine's own report"),
        "Sources/BrahmaCore/Engine/Doctor.swift": (2, "the administrator's managed settings"),
        "Sources/BrahmaCore/Preview/AppleAdapters.swift": (2, "simctl's lists"),
    ]
    static let pattern = #"\bJSONSerialization\s*\.\s*jsonObject\b|\bJSONValue\s*[\]?]*\s*\.\s*self\b"#

    static func count(_ code: String) -> Int {
        LintRegex.get(pattern).numberOfMatches(in: code, range: NSRange(location: 0, length: (code as NSString).length))
    }

    @Test func noNewReaderDecodesWithoutAsking() throws {
        #expect(Self.count("JSONSerialization.jsonObject(with: d); x.decode(JSONValue.self, from: d); y.decode([String: JSONValue].self, from: d)") == 3)
        #expect(Self.count("JSONValue.foreign(d); JSONDepth.jsonObject(d); JSONSerialization.data(withJSONObject: d)") == 0)
        var found: [String: Int] = [:]
        for file in try SourceCorpus.files(under: "Sources", root: SourceLint.packageRoot) {
            let n = Self.count(file.code.string)
            if n > 0 { found[file.path] = n }
        }
        for path in Set(found.keys).union(Self.direct.keys).sorted() where found[path, default: 0] != Self.direct[path]?.count ?? 0 {
            Issue.record("\(path): \(found[path, default: 0]) place(s) decode JSON directly, \(Self.direct[path]?.count ?? 0) listed. JSON from outside the engine goes through JSONValue.foreign or JSONDepth.jsonObject; list only what cannot be.")
        }
    }
}
