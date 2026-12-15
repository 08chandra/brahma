import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P extra flakes: the owner's stop against demos running real shell commands, measured on the wall (process tier). The
/// unit siblings are the rest of `DemoTests` (the stop flag, the kill switch, the start phase).
@Suite(.scratch, .processTier) struct DemoProcessTests {
    /// Fix round 1, I1: the owner's stop halts a demo already in progress: the running demo command is cancelled, no later
    /// surface demos, nothing is recorded, and the sprint stays pending for after the resume.
    @Test func stopHaltsRunningDemo() async throws {
        let f = try DemoTests.Fx()
        // The first run (the start) exits at once; the second (the sprint demo) marks itself and blocks.
        try f.cli("slow", demo: "test -f once || { touch once; exit 0; }; touch second; sleep 60")
        try f.cli("fast", demo: "echo fast")
        let sprint = try f.reviewSprint()
        let runner = f.x.runner
        let demo = Task { await runner.demo(sprint: sprint) }
        let sandbox = f.x.sandbox
        #expect(await PreviewRunnerTests.waitUntil(.seconds(120)) {
            sandbox.calls.contains { $0.command.hasPrefix("test -f once") && FileManager.default.fileExists(atPath: $0.cwd.appending(path: "second").path) }
        }, "the slow demo never reached its blocking step")
        // The owner's stop lands mid-demo: the flag, then the observer. The blocked command (60 s) is cancelled, so the
        // demo ends with the stop, not with the sleep (measured from the stop, not from the load-dependent setup).
        let stopped = Date()
        _ = try f.store.emergencyStop(note: "test", by: "owner", now: f.x.now)
        await runner.stopAll(reason: "stopped by the owner")
        let outcome = await demo.value
        #expect(outcome == nil)
        #expect(Date().timeIntervalSince(stopped) < 30, "the blocked demo command was not cancelled")
        #expect(sandbox.calls.filter { $0.command == "echo fast" }.count == 1, "the second surface's demo ran after the stop")
        let rows = try f.rows(sprint), posts = try f.posts().filter { $0.senderId == "system" }
        #expect(rows.isEmpty && posts.isEmpty)
        #expect(try DemoRunner.pending(store: f.store).map(\.id) == [sprint.id])
        #expect(try f.store.resumeAfterStop(now: f.x.now))
    }


    /// Fix round 2, O1: the owner's stop while a CLI start is in flight (its update has no process) cancels it without a trap,
    /// promptly, and records it stopped.
    @Test func stopCancelsCLIStartInFlight() async throws {
        let f = try DemoTests.Fx()
        try f.cli("slow", demo: "sleep 20")
        await f.x.runner.reconcile(now: f.x.now)
        await f.x.sandbox.waitForRun { $0.command == "sleep 20" }
        let stopped = Date()
        await f.x.runner.stopAll(reason: "stopped by the owner")
        let latency = Date().timeIntervalSince(stopped)
        #expect(latency < 10, "the stop waited \(latency) s for the start")
        let state = try f.x.state("slow")
        #expect(state.status == .stopped && state.message == PreviewRunner.ownerStopMessage && state.pid == nil, "\(state)")
        #expect(try f.events().filter { $0.hasPrefix("Preview slow ran") }.isEmpty)
    }

}
