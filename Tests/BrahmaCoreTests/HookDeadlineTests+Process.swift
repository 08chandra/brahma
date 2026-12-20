import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore

/// The built `brahma hook post-tool` killed, crashed and hanging, and `pre-tool` hanging (process tier). What the files mean:
/// `HookCallsTests`.
@Suite(.scratch, .serialized, .processTier) struct HookDeadlineProcessTests {
    typealias Home = HookCallsTests.Home

    /// A hook whose input is still open: it has made its call's file and waits.
    private struct Hook {
        let process = Process()
        let input = Pipe(), errors = Pipe(), output = Pipe()

        init(_ h: Home, _ agent: Agent, pre: Bool = false) throws {
            process.executableURL = brahmaExecutableURL()
            process.arguments = ["hook"] + (pre ? ["pre-tool", "--mode", "ultra", "--subagents"] : ["post-tool"]) + ["--db", h.db, "--agent", agent.id]
            process.environment = cliEnvironment(home: h.dir)
            process.standardInput = input; process.standardOutput = output; process.standardError = errors
            try process.run()
        }

        func finish(_ data: Data) -> Int32 {
            feedChildInput(input, data)   // a hook that is gone fails its test, not the whole run (SIGPIPE)
            process.waitUntilExit()
            return process.terminationStatus
        }

        func end(_ signal: Int32) { kill(process.processIdentifier, signal); process.waitUntilExit() }
    }

    /// Whether `count` calls' files stand, looked for on this test's own thread without giving it up: a hook ends itself at its
    /// deadline (10 s), and in a busy run a suspended test may go on later than that.
    private func shown(_ h: Home, _ count: Int) -> Bool {
        for _ in 0..<1500 {
            if h.files.count == count { return true }
            usleep(20_000)
        }
        return false
    }

    @Test func aFinishedHookLeavesNothing() async throws {
        let h = try Home()
        let hook = try Hook(h, h.eng)
        #expect(shown(h, 1))
        #expect(!h.left(h.eng))
        #expect(hook.finish(HookCallsTests.bash("ls")) == 0)
        #expect(h.files.isEmpty); #expect(!(try h.fresh(h.eng).sessionTainted))
    }

    /// At the end of a turn a hook that ends cleanly while it is waited for leaves nothing to count.
    @Test func aHookThatEndsWhileWaitedForIsNotCounted() async throws {
        let h = try Home()
        let hook = try Hook(h, h.eng)
        #expect(shown(h, 1))
        let (dir, id) = (h.dir, h.eng.id)
        let waiting = Task.detached { HookCalls.settled(home: dir, agentId: id, within: 30) }   // scope-escape: reads this test's own folder
        try await Task.sleep(for: .milliseconds(200))
        #expect(hook.finish(HookCallsTests.bash("ls")) == 0)
        #expect(await waiting.value == [])
    }

    /// Killed, and a crash, before the input was read: the agent reads as tainted at once. Beside it a second call that ends
    /// clean, and another agent's, which stays clean.
    @Test(arguments: [SIGKILL, SIGSEGV, SIGABRT]) func aHookThatDiesLeavesItsCall(signal: Int32) async throws {
        let h = try Home()
        let dying = try Hook(h, h.eng), clean = try Hook(h, h.eng), others = try Hook(h, h.other)
        #expect(shown(h, 3))
        #expect(!h.left(h.eng))
        dying.end(signal)
        #expect(h.left(h.eng), "seen while the other call is at work")
        #expect(clean.finish(HookCallsTests.bash("ls")) == 0); #expect(others.finish(HookCallsTests.bash("ls")) == 0)
        #expect(h.left(h.eng)); #expect(!h.left(h.other)); #expect(h.files.count == 1)
        #expect(h.decide(h.eng) == TaintPolicy.refusal(tool: "decide", source: TaintPolicy.uncheckedSource))
    }

    /// The pre-tool hook answers with a denial at its deadline: it never waits for Claude Code to cut it off.
    @Test func aPreToolHookThatHangsDenies() async throws {
        let h = try Home()
        let hanging = try Hook(h, h.eng, pre: true)
        hanging.process.waitUntilExit()
        #expect(hanging.process.terminationReason == .exit); #expect(hanging.process.terminationStatus == 0)
        let answer = try JSONDecoder().decode(JSONValue.self, from: hanging.output.fileHandleForReading.readDataToEndOfFile())
        let decision = answer.objectValue?["hookSpecificOutput"]?.objectValue
        #expect(decision?["permissionDecision"] == .string("deny")); #expect(decision?["permissionDecisionReason"]?.stringValue?.contains("could not be checked") == true)
        // One that gets its input in time answers as before.
        let call = #"{"tool_name":"Agent","tool_input":{}}"#
        let allowed = try Hook(h, h.eng, pre: true)
        #expect(allowed.finish(Data(call.utf8)) == 0); #expect(allowed.output.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    /// A hook that never gets on ends itself at its deadline with the hook-error flag. A stopped one cannot: it stays locked, and
    /// is left behind once killed.
    @Test func aHookThatHangsEndsItself() async throws {
        let h = try Home()
        let hanging = try Hook(h, h.eng), stopped = try Hook(h, h.other)
        #expect(shown(h, 2))
        // At once: its own alarm may end it while the other one is waited for.
        kill(stopped.process.processIdentifier, SIGSTOP)
        #expect(!h.left(h.other), "stopped, and still locked")
        stopped.end(SIGKILL)
        #expect(h.left(h.other))
        let began = DispatchTime.now()
        hanging.process.waitUntilExit()
        let took = Double(DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1e9
        #expect(took < PostToolHook.deadline + 20)
        #expect(hanging.process.terminationReason == .exit); #expect(hanging.process.terminationStatus == 0)
        #expect(String(decoding: hanging.errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("could not be checked"))
        #expect(TaintFlag.source(try #require(TaintFlag.url(home: h.dir, agentId: h.eng.id))) == TaintPolicy.hookErrorSource)
        #expect(!h.left(h.eng), "the flag took its place")
    }
}
