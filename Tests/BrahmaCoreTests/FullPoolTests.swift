import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel

/// The engine's limits when every thread of Swift's shared pool waits in a blocking call: a global dispatch queue gets no
/// thread then either, so whatever is to end such a wait must not run there.
///
/// Each test fills the pool of a child of its own (an exit test), never of the shared test process.
@Suite(.scratch, .processTier) struct FullPoolTests {
    /// How many threads the shared pool has.
    static var width: Int { ProcessInfo.processInfo.activeProcessorCount }

    /// The child's test in a scratch scope of its own. Past `limit` the child ends itself, from a thread: a test that waits for
    /// ever would otherwise never say so.
    static func inChild(limit: TimeInterval, _ body: @Sendable () async throws -> Void) async throws {
        Thread.detachNewThread {   // scope-escape: only sleeps, then ends the process
            Thread.sleep(forTimeInterval: limit)
            FileHandle.standardError.write(Data("still waiting after \(Int(limit)) s\n".utf8))
            _exit(3)
        }
        let scope = ScratchScope()
        try await ScratchScope.$current.withValue(scope) { try await body() }
        await scope.runEndings()
        scope.finish()
    }

    /// More gits that hang than the pool has threads: each ends at its limit, not when it would have ended by itself.
    @Test func hangingGitsEndAtTheirLimit() async throws {
        await #expect(processExitsWith: .success) {
            try await FullPoolTests.inChild(limit: 100) {
                var git = GitWorkspace(root: try GitFixture(files: ["a.txt": "one\n"]).root).main
                git.timeoutSeconds = 1
                let dir = try CheckPinTests.standIn(cases: "*\" rev-parse --verify hang \"*) exec /bin/sleep 30;;")
                _ = try ToolPaths.install(forbiddenRoots: [], path: "\(dir):\(CheckPinTests.path)").get()
                _ = try git.run(["rev-parse", "HEAD"])   // the repository is read once, before the pool is full
                let ended = await withTaskGroup(of: (seconds: Double, timedOut: Bool).self) { group in
                    for _ in 0..<FullPoolTests.width + 4 {
                        group.addTask { [git] in
                            let start = AwakeTime.uptime()
                            let out = try? git.run(["rev-parse", "--verify", "hang"], allowFailure: true)
                            return (AwakeTime.uptime() - start, out?.timedOut == true)
                        }
                    }
                    return await group.reduce(into: []) { $0.append($1) }
                }
                #expect(ended.allSatisfy { $0.timedOut && $0.seconds < 10 }, "a limit of 1 s: \(ended)")
            }
        }
    }

    /// Gits that end in time take their limits with them: neither a thread nor a timer stays until the limit would have come.
    @Test func gitsThatEndLeaveNoLimitBehind() async throws {
        await #expect(processExitsWith: .success) {
            try await FullPoolTests.inChild(limit: 100) {
                let git = GitWorkspace(root: try GitFixture(files: ["a.txt": "one\n"]).root).main, calls = 500
                func run(_ count: Int) throws { for _ in 0..<count { try autoreleasepool { _ = try git.run(["rev-parse", "HEAD"]) } } }
                func held() -> (threads: Int, blocks: Int) {
                    var task = proc_taskinfo(), heap = malloc_statistics_t()
                    _ = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout<proc_taskinfo>.size))
                    malloc_zone_statistics(nil, &heap)
                    return (Int(task.pti_threadnum), Int(heap.blocks_in_use))
                }
                try run(100)
                let before = held()
                try run(calls)
                let after = held()
                #expect(before.threads > 0 && after.threads < before.threads + 10, "threads: \(before.threads), then \(after.threads)")
                #expect(after.blocks - before.blocks < calls * 4, "a waiting timer is some ten blocks: \(before.blocks), then \(after.blocks)")
            }
        }
    }

    enum Turn: String, CaseIterable, Sendable { case plain, outputHeldOpen, deafToSIGTERM }

    /// The pool is never idle: more tasks than it has threads block one after the other, so a turn's own steps get their turn and
    /// a global dispatch queue gets none. The turn still gets its prompt and ends, whatever has to be done for that.
    @Test(arguments: Turn.allCases) func aTurnStartsAndEnds(_ turn: Turn) async throws {
        await #expect(processExitsWith: .success) { [turn = turn.rawValue as String] in
            try await FullPoolTests.inChild(limit: 60) {
                let turn = try #require(Turn(rawValue: turn)), dir = try tempDir(), ready = dir.appending(path: "ready")
                let result = #"{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"s1"}"#
                let script = switch turn {
                case .plain: "cat > '\(ready.path)'; echo '\(result)'"
                case .outputHeldOpen: "cat > '\(ready.path)'; /bin/sleep 90 & echo '\(result)'"
                case .deafToSIGTERM: "trap '' TERM; cat > '\(ready.path)'; for i in $(/usr/bin/jot 90); do /bin/sleep 1; done"
                }
                var runner = ClaudeProcessRunner(claudePath: "/bin/sh", baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": dir.path])
                runner.leadingArguments = ["-c", script, "fake-claude"]
                runner.wallClockSleep = { _ in
                    while turn != .deafToSIGTERM || (try? Data(contentsOf: ready))?.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
                }
                let agent = Agent(id: "a1", companyId: "c1", name: "ceo", role: "ceo", model: "sonnet", sessionId: "s1",
                                  sessionStarted: false, state: .running, blocker: nil, requestedBlocker: nil, paused: false,
                                  readySince: nil, createdAt: Date(timeIntervalSince1970: 0))
                let company = Company(id: "c1", name: "Acme", slug: "acme", goal: "g", workspacePath: dir.path, status: .running,
                                      usageMode: .low, priorityWeight: 1, createdAt: Date(timeIntervalSince1970: 0))
                let request = TurnRequest(agent: agent, company: company, prompt: "PROMPT", appendSystemPrompt: "ROLE",
                                          mcpConfigPath: "/tmp/x.mcp.json", workingDirectory: dir.path, profile: .workspace)

                for _ in 0..<FullPoolTests.width * 3 {
                    Task.detached {   // scope-escape: only sleeps, until the child ends
                        while true { usleep(20_000); await Task.yield() }
                    }
                }
                var timedOut = false, ok = false
                do {
                    for try await event in runner.run(request) { if case .result(let r) = event { ok = r.text == "ok" } }
                } catch TurnError.timedOut { timedOut = true }
                #expect(turn == .deafToSIGTERM ? timedOut : ok)
                #expect(try String(contentsOf: ready, encoding: .utf8) == "PROMPT")
            }
        }
    }
}
