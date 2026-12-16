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

    /// Turns, checks, merges and releases count; nothing else in flight does.
    @Test func drainableWorkCountsTurnsChecksMergesReleases() async throws {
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
        #expect(await o.drainableWork() == 4)
        await o.clearForTest(.checkTasks)
        #expect(await o.drainableWork() == 3)
        for slot in planted { await o.clearForTest(slot) }
        #expect(await o.drainableWork() == 0)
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
