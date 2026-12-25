import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A line of claude's that nests deeper than `JSONDepth` reads: decoding it would overflow the stack of the engine's thread and end
/// every company's work, and skipping it would hide a tool call, a result or a cost. The turn fails closed instead.
@Suite(.scratch, .serialized, .processTier) struct UnreadableOutputTests {
    static let initLine = #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-haiku-5-5","tools":["Bash"],"agents":[]}"#
    static let resultLine = #"{"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"s1","total_cost_usd":0.5}"#

    static func nested(_ levels: Int, objects: Bool) -> String {
        objects ? String(repeating: #"{"a":"#, count: levels) + "1" + String(repeating: "}", count: levels)
            : String(repeating: "[", count: levels) + String(repeating: "]", count: levels)
    }

    /// A tool call whose input nests `levels` deep.
    static func call(_ levels: Int, objects: Bool) -> String {
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"a":"# + nested(levels, objects: objects) + "}}]}}"
    }

    /// A tool's answer whose content nests `levels` deep.
    static func answer(_ levels: Int, objects: Bool) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","is_error":false,"content":"# + nested(levels, objects: objects) + "}]}}"
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var levels: Int, objects: Bool
        var testDescription: String { "\(levels) \(objects ? "objects" : "arrays")" }
        static let all = [152, 500, 100_000].flatMap { [Case(levels: $0, objects: true), Case(levels: $0, objects: false)] }
    }

    private static func request(in dir: URL) -> TurnRequest {
        let agent = Agent(id: "a1-\(UUID().uuidString)", companyId: "c1", name: "eng", role: "eng", model: "sonnet", sessionId: "s1",
                          sessionStarted: false, state: .running, blocker: nil, requestedBlocker: nil, paused: false,
                          readySince: nil, createdAt: Date(timeIntervalSince1970: 0))
        let company = Company(id: "c1", name: "Acme", slug: "acme", goal: "g", workspacePath: dir.path, status: .running,
                              usageMode: .low, priorityWeight: 1, createdAt: Date(timeIntervalSince1970: 0))
        return TurnRequest(agent: agent, company: company, prompt: "P", appendSystemPrompt: "ROLE",
                           mcpConfigPath: "/tmp/x.mcp.json", workingDirectory: dir.path, profile: .workspace)
    }

    /// The runner: the process is stopped at once (it would run on for a minute), nothing after the line counts, not even a result.
    @Test(arguments: Case.all) func theTurnStopsAtTheLine(_ c: Case) async throws {
        for line in [Self.call(c.levels, objects: c.objects), Self.answer(c.levels, objects: c.objects)] {
            let dir = try tempDir()
            try Data([Self.initLine, line, Self.resultLine, ""].joined(separator: "\n").utf8).write(to: dir.appending(path: "out.jsonl"))
            let script = try FakeTools.script("fake-claude", "cat > /dev/null\ncat out.jsonl\nexec sleep 60\n")
            let runner = ClaudeProcessRunner(claudePath: script.path, maxTurnDuration: .seconds(50))
            var request = Self.request(in: dir)
            request.emitRawLines = true
            var events: [StreamEvent] = [], thrown: (any Error)?
            do { for try await e in runner.run(request) { events.append(e) } } catch { thrown = error }
            #expect(thrown as? TurnError == .unreadableOutput(reason: "the model's output nested deeper than Brahma reads"))
            guard case .spawned(let pid)? = events.first else { Issue.record("no process"); continue }
            #expect(kill(pid, 0) != 0, "the process is gone")
            #expect(events.contains { if case .initialized = $0 { true } else { false } }, "what came before it counts")
            #expect(!events.contains { if case .result = $0 { true } else { false } }, "nothing after it does")
            #expect(events.filter { if case .raw = $0 { true } else { false } } == [.raw(Self.initLine)], "nor is it handed on raw")
        }
    }

    /// A control session answers nothing after such a line, and says why.
    @Test func aControlSessionFails() async throws {
        let dir = try tempDir()
        try Data((Self.nested(500, objects: true) + "\n").utf8).write(to: dir.appending(path: "out.jsonl"))
        let script = try FakeTools.script("fake-claude", "cat out.jsonl\nexec sleep 60\n")
        let runner = ClaudeProcessRunner(claudePath: script.path)
        let began = AwakeTime.now
        let transcript = await runner.control(Self.request(in: dir), messages: [.object(["request_id": .string("i1")])], timeout: .seconds(50))
        #expect(AwakeTime.now - began < .seconds(40), "not waited for")
        #expect(transcript == ControlTranscript(exitStatus: nil, lines: [], failure: "the model's output nested deeper than Brahma reads"))
    }

    /// The engine: the turn failed with its reason, what the session did is recorded as tainted, its transcript is not resumed, and
    /// another agent's turn runs. An earlier good result does not save the turn.
    @Test(arguments: [false, true]) func theEngineFailsTheTurnClosed(resultFirst: Bool) async throws {
        let out = try tempDir()
        let script = try FakeTools.script("fake-claude", """
            cat > /dev/null
            if [ -f '\(out.path)'/"$BRAHMA_AGENT_ID" ]; then cat '\(out.path)'/"$BRAHMA_AGENT_ID"; exec sleep 60; fi
            echo '\(Self.initLine)'
            echo '\(Self.resultLine)'
            """)
        // The session's transcript holds the same line; the turn's end reads it.
        let config = try tempDir()
        try FileManager.default.createDirectory(at: config.appending(path: "projects/p"), withIntermediateDirectories: true)
        try Data((Self.call(500, objects: true) + "\n").utf8).write(to: config.appending(path: "projects/p/s1.jsonl"))
        let w = try World(transcriptSource: TranscriptSource(configDir: config),
                          runner: ClaudeProcessRunner(claudePath: script.path, maxTurnDuration: .seconds(50)))
        let company = try w.company("Acme")
        let deep = try w.hire(company, "deep"), other = try w.hire(company, "other")
        let lines = [Self.initLine] + (resultFirst ? [Self.resultLine] : []) + [Self.call(500, objects: true), ""]
        try Data(lines.joined(separator: "\n").utf8).write(to: out.appending(path: deep.id))
        let before = try w.agent(deep).sessionId
        try w.dm(company, deep)
        try await w.cycle()

        let turn = try #require(try w.turns(deep).last)
        #expect(turn.outcome == .failed)
        #expect(turn.summary?.contains("the model's output nested deeper than Brahma reads") == true, "\(turn.summary ?? "")")
        #expect(turn.taintedAt != nil); #expect(turn.taintSource == TaintPolicy.unreadableOutputSource)
        let captured = try #require(try w.store.transcript(turnId: turn.id))
        #expect(try TranscriptCapture.read(captured, paths: w.paths) == TranscriptCapture.leftOut + Data("\n".utf8))
        for line in [Self.call(500, objects: true), String(decoding: TranscriptCapture.leftOut, as: UTF8.self)] {
            #expect(TranscriptCapture.renderRecord(line) == "[a line nested deeper than Brahma reads was left out]")
        }
        let after = try w.agent(deep)
        #expect(after.consecutiveFailures == 1)
        #expect(after.sessionId != before && !after.sessionStarted, "a fresh session, not the same transcript")
        #expect(try w.store.events(afterId: 0, companyId: company.id).contains { $0.text.contains(TaintPolicy.unreadableOutputSource) })

        try w.dm(company, other)
        try await w.cycle()
        #expect(try w.turns(other).last?.outcome == .succeeded)
        #expect(try !w.agent(other).sessionTainted)
    }

    /// The message that led to the line stays undelivered, so the turn is tried again: after the ordinary back-off, three times in all.
    /// Then the agent waits for the owner, who is told. A message from the owner is one more try.
    @Test func theRetriesEnd() async throws {
        let out = try tempDir()
        let script = try FakeTools.script("fake-claude", """
            cat > /dev/null
            if [ -f '\(out.path)'/"$BRAHMA_AGENT_ID" ]; then cat '\(out.path)'/"$BRAHMA_AGENT_ID"; exec sleep 60; fi
            echo '\(Self.initLine)'
            echo '\(Self.resultLine)'
            """)
        let w = try World(runner: ClaudeProcessRunner(claudePath: script.path, maxTurnDuration: .seconds(50)))
        let company = try w.company("Acme")
        let deep = try w.hire(company, "deep"), other = try w.hire(company, "other")
        try Data([Self.initLine, Self.call(200, objects: true), ""].joined(separator: "\n").utf8).write(to: out.appending(path: deep.id))
        func alerts() throws -> [Ask] {
            try w.store.asks(companyId: company.id).filter {
                $0.kind == .engineAlert && $0.subjectId == EngineAlerts.askSubject(reason: Orchestrator.unreadableOutputReason(deep.id))
            }
        }
        try w.dm(company, deep)
        for n in 1...3 {
            #expect(try alerts().isEmpty, "not before the third")
            try await w.cycle()
            #expect(try w.turns(deep).count == n)
            guard n < 3 else { break }
            let back = retryBackoff(failures: n)
            #expect(try w.agent(deep).blocker == .retry(until: w.clock.now.addingTimeInterval(back), failures: n))
            // Not before its back-off; another agent's work is done meanwhile.
            try w.dm(company, other)
            try await w.cycle()
            #expect(try w.turns(deep).count == n); #expect(try w.turns(other).count == n)
            #expect(try w.turns(other).last?.outcome == .succeeded)
            w.clock.advance(back + 1)
        }
        guard case .owner? = try w.agent(deep).blocker else { Issue.record("\(String(describing: try w.agent(deep).blocker))"); return }
        #expect(try alerts().count == 1)
        // A decision on an ask of its own is no message of the owner's.
        let ask = try w.store.propose(companyId: company.id, by: .agent(deep.id), kind: .prd, title: "PRD", summary: "why", now: w.clock.now)
        _ = try w.store.ownerDecide(askId: ask.id, approve: false, now: w.clock.now, owner: .test)
        for _ in 0..<3 {
            w.clock.advance(3600)
            try await w.cycle()
        }
        #expect(try w.turns(deep).count == 3, "never again by itself")
        try w.dm(company, deep, "try again")
        try await w.cycle()
        w.clock.advance(3600)
        try await w.cycle()
        #expect(try w.turns(deep).count == 4, "once for the owner's message")
        #expect(try w.turns(deep).allSatisfy { $0.outcome == .failed && $0.taintSource == TaintPolicy.unreadableOutputSource })
    }
}
