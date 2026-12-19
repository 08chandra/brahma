import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan R Task 9 (SVC-3): the service's hold (`Orchestrator.setServiceHold`) joins the tick's `held`. While it is set nothing
/// new starts and running work finishes; cleared, the next tick schedules as before. `drainableWork` counts what an upgrade
/// waits for.
@Suite(.scratch, .serialized, .timeLimit(.minutes(5)))
struct ServiceHoldTests {
    @Test func holdStopsNewWork() async throws {
        let w = try World(); let c = try w.company("Acme"); let ceo = try w.hire(c, "ceo")
        let mgr = try w.hire(c, "mgr", role: "manager")
        let eng = try w.store.hire(companyId: c.id, name: "eng", role: "engineer", model: "sonnet", managerId: mgr.id)
        _ = try submittedItem(w, c, eng)
        await w.orchestrator.setServiceHold("upgrade pending")
        try w.dm(c, ceo)
        for _ in 0..<3 { try await w.cycle() }
        #expect(w.fake.requests.isEmpty, "no turn admitted")
        #expect(w.checks.calls.isEmpty, "no check started")
        #expect(try w.agent(ceo).state == .ready)
        let o = w.orchestrator
        let (merges, smokes, releases, preview) = await (o.mergeTasks, o.smokeTasks, o.releaseTasks, o.previewTask)
        #expect(merges.isEmpty && smokes.isEmpty && releases.isEmpty && preview == nil, "no merge, smoke, release or preview pass")
        #expect(await o.serviceHold == "upgrade pending")
    }

    // Positive controls (SVC-3 review nit): one fixture each with merge, main-smoke, release or preview work ready. Under the
    // hold its slot takes no task and nothing moves; cleared, the same fixture's next cycle runs it.

    @Test func holdStopsMergeUntilCleared() async throws {
        let m = try MergeFixture()
        let o = m.world.orchestrator
        let i = try await m.approved()
        await o.setServiceHold("upgrade pending")
        try await m.cycle()
        #expect(await o.acceptedForTest(.mergeTasks) == 0, "no merge batch under the hold")
        #expect(try m.fresh(i).status != .done)
        await o.setServiceHold(nil)
        try await m.cycle()
        #expect(await o.acceptedForTest(.mergeTasks) >= 1)
        #expect(try m.fresh(i).status == .done, "the control: the same merge lands once the hold is cleared")
    }

    @Test func holdStopsMainSmokeUntilCleared() async throws {
        let fx = try MainSmokeTests.Fx()
        let o = fx.w.orchestrator
        try fx.setSmoke("true")
        try fx.merge(["a.txt": "x"])
        await o.setServiceHold("upgrade pending")
        try await fx.w.cycle()
        #expect(await o.acceptedForTest(.smokeTasks) == 0, "no main smoke under the hold")
        #expect(try fx.runs().map(\.status) == [.queued], "queued, not run")
        #expect(fx.sandbox.calls.isEmpty)
        await o.setServiceHold(nil)
        try await fx.w.cycle()
        #expect(await o.acceptedForTest(.smokeTasks) >= 1)
        #expect(try fx.runs().map(\.status) == [.passed], "the control: the same run passes once the hold is cleared")
    }

    @Test func holdStopsReleaseUntilCleared() async throws {
        let fx = try ReleaseExecutorTests.Fx()
        let o = fx.w.orchestrator
        let approved = try fx.proposeAndApprove()
        await o.setServiceHold("upgrade pending")
        try await fx.w.cycle()
        #expect(await o.acceptedForTest(.releaseTasks) == 0, "no release under the hold")
        #expect(try fx.reload(approved).status == .approved)
        await o.setServiceHold(nil)
        try await fx.w.cycle()
        #expect(await o.acceptedForTest(.releaseTasks) >= 1)
        let r = try fx.reload(approved)
        #expect(r.status == .deployed, "the control: the same release deploys once the hold is cleared (\(r.failedReason ?? ""))")
    }

    /// A preview pass starts on every tick that is not held, so any fixture has the work.
    @Test func holdStopsPreviewPassUntilCleared() async throws {
        let w = try World()
        let o = w.orchestrator
        await o.setServiceHold("suspended")
        for _ in 0..<2 { try await w.cycle() }
        #expect(await o.acceptedForTest(.previewTask) == 0, "no preview pass under the hold")
        await o.setServiceHold(nil)
        try await w.cycle()
        #expect(await o.acceptedForTest(.previewTask) >= 1, "the control: a pass starts once the hold is cleared")
    }

    @Test func runningWorkFinishesUnderHold() async throws {
        let w = try World(); let c = try w.company("Acme"); let ceo = try w.hire(c, "ceo")
        let release = Gate(), started = Gate()
        w.fake.onRun = { _ in started.open() }
        w.fake.script("ceo", .init(gate: release))
        try w.dm(c, ceo)
        await w.orchestrator.tick()
        await started.wait()
        await w.orchestrator.setServiceHold("suspended")
        await w.orchestrator.tick()
        #expect(await w.orchestrator.runningCount() == 1, "the hold cancels nothing")
        release.open()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(try w.turns(ceo).map(\.outcome) == [.succeeded])
    }

    @Test func clearingResumes() async throws {
        let w = try World(); let c = try w.company("Acme"); let ceo = try w.hire(c, "ceo")
        await w.orchestrator.setServiceHold("suspended")
        try w.dm(c, ceo)
        try await w.cycle()
        #expect(w.fake.requests.isEmpty)
        await w.orchestrator.setServiceHold(nil)
        #expect(await w.orchestrator.serviceHold == nil)
        try await w.cycle()
        #expect(try w.turns(ceo).map(\.outcome) == [.succeeded])
    }

    /// Turns, checks, merges, releases, concierge runs, main smokes and model probes count (Task 16 picks "drainable" for the
    /// last three; they are held from starting too: `holdStopsMainSmokeUntilCleared`); nothing else in flight does.
    @Test func drainableWorkCountsTurnsChecksMergesReleasesConciergeSmokesProbes() async throws {
        let w = try World()
        let o = w.orchestrator
        #expect(await o.drainableWork() == 0)
        let gate = Gate()
        let planted: [TaskRegistry.Slot] = [.tasks, .checkTasks, .mergeTasks, .releaseTasks, .healthTasks, .gitTasks, .timerTasks,
                                            .conciergeTasks, .smokeTasks, .secretsTask, .gateTask, .previewTask, .requestPump]
        var tasks: [Task<Void, Never>] = []
        for slot in planted {
            let t = Task { await gate.wait() }
            tasks.append(t)
            await o.plantForTest(slot, t)
        }
        #expect(await o.drainableWork() == 6, "a health check is not drainable")
        let probe = Task { await gate.wait() }
        tasks.append(probe)
        await o.plantForTest(.healthTasks, key: Orchestrator.modelProbeTaskName("r1"), probe)
        #expect(await o.drainableWork() == 7, "a model probe is")
        #expect(o.gauges.drainable == 7, "the same count, read off the engine's actor (the service's status)")
        await o.clearForTest(.checkTasks)
        #expect(await o.drainableWork() == 6)
        await o.clearForTest(.healthTasks, key: Orchestrator.modelProbeTaskName("r1"))
        for slot in planted { await o.clearForTest(slot) }
        #expect(await o.drainableWork() == 0)
        #expect(o.gauges.drainable == 0)
        gate.open()
        for t in tasks { await t.value }
    }

    /// An item submitted for review by `eng` (its check queued), as `EmergencyStopTests` builds it.
    private func submittedItem(_ w: World, _ c: Company, _ eng: Agent) throws -> WorkItem {
        let item = try w.store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Do it", checkSpec: CheckSpec(command: "true", paths: ["src/p1"]), status: .ready), now: w.clock.now)
        let tools = CompanyTools(store: w.store, companyId: c.id, agentId: eng.id)
        _ = try tools.call(name: "claim_lease", arguments: ["key": .string(item.key)]).text
        let wt = GitWorkspace(root: URL(fileURLWithPath: c.workspacePath, isDirectory: true)).worktreePath(key: item.key)
        let file = wt.appending(path: "src/work.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "work".write(to: file, atomically: true, encoding: .utf8)
        _ = try tools.call(name: "submit_for_review", arguments: ["key": .string(item.key), "summary": .string("did it")]).text
        return item
    }
}
