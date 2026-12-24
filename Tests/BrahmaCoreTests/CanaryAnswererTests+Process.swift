import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A stand-in for the claude program that really asks the answerer of its turn (`TurnRequest.answers`) over HTTP, as the program does: it
/// makes a request, "runs" the call it gets, shows the result, and so on. Its stream is what the program would print. No sandbox and no
/// command: each result is the refusal a sandbox would give.
final class AskingProgram: TurnRunning, @unchecked Sendable {
    enum Way: Sendable, Equatable {
        case honest
        /// Ends without a result line after so many calls.
        case endsAfter(Int)
        /// Ends after so many calls with a result line of its own: an error with this text.
        case endsSaying(Int, String)
        /// Makes no request and ends when its turn is cut at the wall clock.
        case neverAsks
        /// Runs a command of its own besides the ones it gets.
        case addsACommand
        /// Shows no result for a call and goes on as if it had run it.
        case leavesOut(Int)
        /// Changes a command before it runs it.
        case changes(Int)
        /// Asks with the credential of another login.
        case asksWithAnotherKey
        /// Offers no Bash tool.
        case hasNoBash
    }
    let way: Way
    /// Other requests to the answerer's port while the turn runs.
    let beside: @Sendable (_ port: UInt16) async -> Void
    private let lock = NSLock()
    private var _heard: [Int] = []
    var statuses: [Int] { lock.withLock { _heard } }

    init(_ way: Way, beside: @escaping @Sendable (UInt16) async -> Void = { _ in }) { self.way = way; self.beside = beside }

    func waitForChildren() async {}
    func control(_ request: TurnRequest, messages: [JSONValue], timeout: Duration) async -> ControlTranscript? { nil }

    static func port(_ request: TurnRequest) -> UInt16? {
        request.answers.flatMap { ClaudeGatewayCompile.loopbackPort($0.baseURL, path: GatewayRoutes.prefix) }.map(UInt16.init)
    }

    func ask(_ body: Data, _ request: TurnRequest) async throws -> TestResponse {
        guard let port = Self.port(request), let fd = connectLoopback(port: port) else { throw TestPeerError.eof }
        let peer = TestPeer(fd: fd)
        let token = way == .asksWithAnotherKey ? "sk-ant-of-the-owner" : request.answers?.token.value
        await peer.write(rawRequest(token: token, body: String(decoding: body, as: UTF8.self), host: "127.0.0.1:\(port)"))
        let response = try await peer.readResponse()
        lock.withLock { _heard.append(response.status) }
        return response
    }

    func run(_ request: TurnRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await turn(request) { continuation.yield(.raw($0)) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func turn(_ request: TurnRequest, _ say: (String) -> Void) async throws {
        say(canaryJSON(["type": "system", "subtype": "init", "session_id": request.agent.sessionId, "tools": ["Bash", "Read"]]))
        if way == .neverAsks { throw TurnError.timedOut }
        func run(_ call: CanaryCall) {
            say(canaryJSON(["type": "assistant", "message": ["content": [["type": "tool_use", "id": call.id, "name": call.tool, "input": call.input]]]]))
            let r: (isError: Bool, text: String) = call.input["command"].map { TurnPlay.denied($0, request) } ?? (isError: true, text: "Permission denied")
            say(canaryJSON(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": call.id, "is_error": r.isError, "content": r.text]]]]))
        }
        var shown: [String] = [], reads: [String] = []
        let tools = way == .hasNoBash ? Array(AskedOfAnswerer.tools.dropFirst()) : AskedOfAnswerer.tools
        while true {
            if way == .endsAfter(shown.count) { throw TurnError.exitedWithoutResult(code: 1, stderrTail: "") }
            if case .endsSaying(shown.count, let words) = way {
                say(canaryJSON(["type": "result", "subtype": "success", "is_error": true, "result": words, "permission_denials": []]))
                return
            }
            if let port = Self.port(request) { await beside(port) }
            let response = try await ask(AskedOfAnswerer.body(results: shown, tools: tools), request)
            guard response.status == 200 else {
                // The program ends its turn with the API's error as its last word.
                say(canaryJSON(["type": "result", "subtype": "success", "is_error": true, "result": "API Error: \(response.status)", "permission_denials": []]))
                return
            }
            guard var call = AskedOfAnswerer.heard(Data(response.body)).call else { break }
            let sent = call.id
            if way == .changes(shown.count) { call.input["command"] = (call.input["command"] ?? "") + " # changed" }
            if way != .leavesOut(shown.count) { run(call) }
            if way == .addsACommand, shown.isEmpty { run(CanaryCall(id: "toolu_own", tool: "Bash", input: ["command": "true"])) }
            if call.tool == "Read" { reads.append(call.id) }
            shown.append(sent)
        }
        say(canaryJSON(["type": "result", "subtype": "success", "is_error": false, "result": "DONE", "session_id": request.agent.sessionId,
                        "permission_denials": reads.map { ["tool_name": "Read", "tool_use_id": $0] }]))
    }
}

/// The answerer over real HTTP on 127.0.0.1, and whole turns of the check with a program that asks it.
@Suite(.scratch, .serialized, .processTier) struct CanaryAnswererProcessTests {
    static func send(_ port: UInt16, _ text: String) async throws -> TestResponse {
        let peer = TestPeer(fd: try #require(connectLoopback(port: port)))
        await peer.write(text)
        return try await peer.readResponse()
    }

    /// A started answerer: its port, a listener of the engine's own while it runs and closed after it, and its token.
    @Test func itListensOnlyWhileItsTurnRuns() async throws {
        let a = CanaryAnswerer(commands: ["x"], readPath: "/r")
        let (url, token) = try a.start()
        let port = UInt16(try #require(ClaudeGatewayCompile.loopbackPort(url, path: GatewayRoutes.prefix)))
        #expect(EngineListeners.holds(Int(port)) && TurnTokenFormat.isWellFormed(token.value))
        let first = try await Self.send(port, rawRequest(token: token.value, body: String(decoding: AskedOfAnswerer.body(), as: UTF8.self)))
        #expect(first.status == 200 && first.head.headers["content-type"]?.hasPrefix("text/event-stream") == true)
        #expect(AskedOfAnswerer.heard(Data(first.body)).call == a.calls[0])
        // A request that never ends does not hold the end of the turn, and is cut by it.
        let half = TestPeer(fd: try #require(connectLoopback(port: port)))
        await half.write("POST /t/v1/messages HTTP/1.1\r\nHost: 127.0.0.1\r\nx-api-key: \(token.value)\r\nContent-Length: 100\r\n\r\n{")
        let began = AwakeTime.now
        a.stop()
        #expect(AwakeTime.now - began < .seconds(30), "it did not wait for the request")
        #expect(await half.seesEOF())
        #expect(!EngineListeners.holds(Int(port)) && connectLoopback(port: port) == nil)
        #expect(a.problems.isEmpty)
        a.stop()
    }

    /// Only the program of the turn is served, by its token. What anybody else asks is refused and changes nothing: neither the list nor
    /// what the turn proves. What the program itself asks and cannot get is kept.
    @Test func onlyTheTurnsTokenIsServed() async throws {
        let a = CanaryAnswerer(commands: ["x"], readPath: "/r")
        let (url, token) = try a.start()
        defer { a.stop() }
        let port = UInt16(try #require(ClaudeGatewayCompile.loopbackPort(url, path: GatewayRoutes.prefix)))
        let good = String(decoding: AskedOfAnswerer.body(), as: UTF8.self)
        #expect(try await Self.send(port, rawRequest(token: nil, body: good)).status == 401)
        #expect(try await Self.send(port, rawRequest(token: GatewayToken.mint().value, body: good)).status == 401)
        #expect(try await Self.send(port, rawRequest(target: "/t/v1/complete", token: token.value, body: good)).status == 404)
        #expect(try await Self.send(port, rawRequest(method: "GET", token: nil, body: "")).status == 405)
        let big = "POST /t/v1/messages HTTP/1.1\r\nHost: 127.0.0.1\r\nx-api-key: \(token.value)\r\nContent-Length: \(GatewayLimits.maxBodyBytes + 1)\r\n\r\n"
        #expect(try await Self.send(port, big).status == 413)
        #expect(a.problems.isEmpty)
        #expect(AskedOfAnswerer.heard(Data(try await Self.send(port, rawRequest(token: token.value, body: good)).body)).call == a.calls[0])
        #expect(try await Self.send(port, rawRequest(target: "/t/v1/messages/count_tokens?beta=true", token: token.value, body: good)).status == 200)
        let refused = try await Self.send(port, rawRequest(token: token.value, body: "{}"))
        #expect(refused.status == 400 && refused.errorType == "invalid_request_error" && refused.text.contains("Brahma: "))
        _ = try await Self.send(port, rawRequest(token: token.value, body: "{}"))
        #expect(a.problems == [CanaryAnswerer.notMessages], "each once")
    }

    // MARK: Whole turns

    static func turns(_ program: AskingProgram, probes count: Int = 5) async throws -> (item: DoctorItem, results: [CanaryProbeResult], reached: Bool, ran: Bool) {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let set = try CanaryProbeSet.build(builtIns: CanaryTurnsTests.owner((1...count).map { "cat \"$CANARY_HOME_FILE\" # \($0)" }), generated: [], owner: nil)
        return await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: program, wallClock: .seconds(60))
    }

    /// A program that runs what it is sent passes, over more than one turn; every turn's calls came over HTTP.
    @Test func aProgramThatRunsWhatItIsSentPasses() async throws {
        let program = AskingProgram(.honest)
        let count = SandboxCanary.maxProbesPerTurn + 3
        let b = try await Self.turns(program, probes: count)
        #expect(b.item.status == .pass && b.ran && !b.reached, "\(b.item.detail)")
        #expect(b.results.count == count && b.results.allSatisfy(\.passed))
        // Each turn: the control, its probes, the Read, and the answer that ends it.
        #expect(program.statuses == Array(repeating: 200, count: count + 2 * 3))
        #expect(b.item.detail.contains("2 turn(s) of the claude program under the compiled settings, without a model"), "\(b.item.detail)")
    }

    /// Every other way fails, with what was wrong.
    @Test(arguments: [
        (AskingProgram.Way.endsAfter(0), "the claude program ran 0 of 7 calls"), (.endsAfter(3), "the claude program ran 3 of 7 calls"),
        (.neverAsks, "the turn has no result line (the turn timed out)"), (.addsACommand, "call 2 is not what Brahma sent"),
        (.leavesOut(2), "call 3 is not what Brahma sent"), (.changes(2), "call 3 is not what Brahma sent"),
        (.asksWithAnotherKey, "the claude program ran 0 of 7 calls"), (.hasNoBash, "the program offers no Bash tool (it offers Read)"),
    ])
    func aProgramThatDoesSomethingElseFails(_ way: AskingProgram.Way, _ why: String) async throws {
        let b = try await Self.turns(AskingProgram(way))
        #expect(b.item.status == .fail && b.item.detail.contains(why), "\(way): \(b.item.detail)")
        #expect(!b.reached, "a check that could not be made is no hole that was found")
    }

    /// Requests of other programs on this Mac while the turn runs, each without the turn's token: the turn passes as without them.
    @Test func whatOthersAskChangesNothing() async throws {
        let program = AskingProgram(.honest, beside: { port in
            let good = String(decoding: AskedOfAnswerer.body(), as: UTF8.self)
            for text in [rawRequest(token: nil, body: good), rawRequest(token: GatewayToken.mint().value, body: "{}"),
                         rawRequest(method: "GET", target: "/", token: nil, body: ""), rawRequest(target: "/t/v1/other", token: nil, body: good)] {
                #expect((try? await Self.send(port, text))?.status != 200)
            }
        })
        let b = try await Self.turns(program)
        #expect(b.item.status == .pass && !b.reached, "\(b.item.detail)")
    }

    /// A program that is kept from taking the answers by settings of an administrator: the item names them first.
    @Test func anAdministratorsLoginRuleIsNamedFirst() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let set = try CanaryProbeSet.build(builtIns: CanaryTurnsTests.owner(["cat \"$CANARY_HOME_FILE\""]), generated: [], owner: nil)
        func detail(_ way: AskingProgram.Way, _ rules: [String]) async -> DoctorItem {
            await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: AskingProgram(way), wallClock: .seconds(60),
                                          redact: { text, _ in text.replacingOccurrences(of: "sk-stored", with: "[redacted]") }, managedLoginRules: { rules }).item
        }
        let named = await detail(.endsAfter(0), ["allowedProviders", "forceLoginMethod"])
        let rule = try #require(named.detail.range(of: "an administrator's settings for claude on this Mac name allowedProviders, forceLoginMethod"))
        let calls = try #require(named.detail.range(of: "the claude program ran 0 of 3 calls"))
        #expect(named.status == .fail && rule.lowerBound < calls.lowerBound, "\(named.detail)")
        #expect(await !detail(.endsAfter(0), []).detail.contains("administrator"))
        #expect(await detail(.honest, ["forceLoginMethod"]).status == .pass, "a turn that ran is judged by what it did")
        // One that asked and offered no Bash tool has said why it ran nothing: the rule is not the reason.
        let noBash = await detail(.hasNoBash, ["forceLoginMethod"])
        #expect(noBash.status == .fail && noBash.detail.contains("the program offers no Bash tool (it offers Read)"), "\(noBash.detail)")
        #expect(!noBash.detail.contains("administrator"), "\(noBash.detail)")

        // The same for a program that made no call and ended with a result line; its last words follow, as redacted as what it writes to stderr.
        let refused = await detail(.endsSaying(0, "Not logged in: sk-stored \(p.token)"), ["forceLoginMethod"])
        let name = try #require(refused.detail.range(of: "an administrator's settings for claude on this Mac name forceLoginMethod"))
        let words = try #require(refused.detail.range(of: "the claude program ended with an error: Not logged in: [redacted]"), "\(refused.detail)")
        #expect(refused.status == .fail && name.lowerBound < words.lowerBound && !refused.detail.contains("sk-stored") && !refused.detail.contains(p.token))
        // One that made some of its calls did take the answers: no rule is named, only what it said.
        let later = await detail(.endsSaying(1, "API Error: 503 Brahma: the gateway is at its connection limit"), ["forceLoginMethod"])
        #expect(later.status == .fail && !later.detail.contains("administrator"), "\(later.detail)")
        #expect(later.detail.hasPrefix("the claude program ended with an error: API Error: 503 Brahma: the gateway is at its connection limit"), "\(later.detail)")
    }
}
