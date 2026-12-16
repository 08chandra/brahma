import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

extension Orchestrator {
    /// Tests only: puts `task` straight into the registry's `slot`. It wakes no idle waiter: a test that plants clears its
    /// slots (`clearForTest`) before anything waits for the engine to be idle.
    func plantForTest(_ slot: TaskRegistry.Slot, key: String = "planted", _ task: Task<Void, Never>) {
        if slot.isKeyed { registry.insert(task, owner: slot, key: key) } else { registry[single: slot] = task }
    }

    /// Tests only: how many tasks `slot` has taken (`TaskRegistry.acceptedCount`).
    func acceptedForTest(_ slot: TaskRegistry.Slot) -> Int { registry.acceptedCount(owner: slot) }

    /// Tests only: empties `slot` (the planted task's own completion does not).
    func clearForTest(_ slot: TaskRegistry.Slot, key: String = "planted") {
        registry.remove(owner: slot, key: slot.isKeyed ? key : TaskRegistry.singleKey)
    }
}

/// Plan R Task 9 (SVC-3): the engine's task slots in one `TaskRegistry`. The slot sets are pinned: what `isIdle` covers, what
/// the shutdown cancels and waits for, and what stays outside both.
@Suite(.scratch) struct TaskRegistryTests {
    typealias Slot = TaskRegistry.Slot

    @Test func slotSetsPinned() {
        let idle: Set<Slot> = [.tasks, .healthTasks, .gitTasks, .checkTasks, .mergeTasks, .timerTasks, .conciergeTasks, .smokeTasks,
                               .releaseTasks, .secretsTask, .gateTask, .mirrorTask, .taintRetryTask, .pushTask, .stopObserverTask, .previewTask]
        #expect(TaskRegistry.idleSlots.count == 16)
        #expect(Set(TaskRegistry.idleSlots) == idle)
        #expect(TaskRegistry.idleSlots.filter(\.isKeyed).count == 9, "9 dictionaries and 7 singles")
        // The ruled shutdown fix: the gate pass and the taint retry are awaited too.
        #expect(TaskRegistry.shutdownSlots.count == 17)
        #expect(Set(TaskRegistry.shutdownSlots) == idle.union([.requestPump]))
        #expect(Set(Slot.allCases).subtracting(idle) == [.requestPump], "the request pump stays outside isIdle")
        #expect(Slot(rawValue: "walShipper") == nil, "the WAL shipper is no task slot: outside isIdle and the shutdown set")
        #expect(TaskRegistry.childSlots == [.checkTasks, .mergeTasks, .smokeTasks, .releaseTasks])
        #expect(TaskRegistry.drainableSlots == [.tasks, .checkTasks, .mergeTasks, .releaseTasks, .conciergeTasks, .smokeTasks])
    }

    /// Each slot's shutdown step keeps the name `shutdown(bound:)` returned before the registry.
    @Test func stepNamesUnchanged() {
        #expect(Slot.tasks.stepName(key: "a1") == "turn of agent a1")
        #expect(Slot.checkTasks.stepName(key: "r1") == "check r1")
        #expect(Slot.conciergeTasks.stepName(key: "q1") == "concierge q1")
        #expect(Slot.secretsTask.stepName(key: "") == "secrets reload")
        #expect(Slot.previewTask.stepName(key: "") == "preview pass")
        #expect(Slot.requestPump.stepName(key: "") == "engine requests")
        #expect(Slot.mirrorTask.stepName(key: "") == "resource mirror scan")
        #expect(Set(Slot.allCases.map { $0.stepName(key: "k") }).count == Slot.allCases.count, "one name per slot")
    }

    @Test func countsAndIdle() async {
        let r = TaskRegistry()
        #expect(r.isIdle)
        let gate = Gate()
        let t = Task { await gate.wait() }
        r.insert(t, owner: .requestPump)
        #expect(r.isIdle, "the request pump is not in-flight work")
        r.insert(t, owner: .tasks, key: "a")
        r.insert(t, owner: .tasks, key: "b")
        r[single: .gateTask] = t
        r.insert(t, owner: .smokeTasks, key: "c")
        #expect(!r.isIdle)
        #expect(r.count(owner: .tasks) == 2)
        #expect(r.count(owner: .gateTask) == 1)
        #expect(r[keyed: .tasks].keys.sorted() == ["a", "b"])
        #expect(r.otherChildren == 1)
        #expect(r.drainable == 3, "two turns and the main smoke")
        #expect(Slot.allCases.reduce(0) { $0 + r.count(owner: $1) } == 5)
        #expect(r.acceptedCount(owner: .tasks) == 2 && r.acceptedCount(owner: .previewTask) == 0)
        #expect(r.remove(owner: .tasks, key: "a") != nil)
        #expect(r.remove(owner: .tasks, key: "a") == nil)
        r[keyed: .tasks] = [:]
        r[single: .gateTask] = nil
        r.remove(owner: .smokeTasks, key: "c")
        #expect(r.isIdle)
        #expect(r.count(owner: .requestPump) == 1, "the pump is still held")
        gate.open()
        await t.value
    }

    /// `cancelForShutdown` cancels every task of the shutdown set and names one step per task.
    @Test func cancelForShutdownCancelsTheShutdownSet() async {
        let r = TaskRegistry()
        let gate = Gate()
        func waiter() -> Task<Void, Never> { Task { await gate.wait() } }
        let turn = waiter(), pump = waiter(), gatePass = waiter(), taintRetry = waiter()
        r.insert(turn, owner: .tasks, key: "a1")
        r.insert(pump, owner: .requestPump)
        r.insert(gatePass, owner: .gateTask)
        r.insert(taintRetry, owner: .taintRetryTask)
        let steps = r.cancelForShutdown()
        #expect(Set(steps.map(\.name)) == ["turn of agent a1", "engine requests", "gate pass", "taint retry"])
        #expect(turn.isCancelled && pump.isCancelled && gatePass.isCancelled && taintRetry.isCancelled)
        gate.open()
        for t in [turn, pump, gatePass, taintRetry] { await t.value }
    }

    /// SVC-3 review (3): once the shutdown began, no task joins a slot by any path (insert, keyed or single forwarder): it is
    /// cancelled at once and handed to the shutdown to await; what was there stays, and finishing tasks still leave.
    @Test func shutdownRefusesNewTasks() async {
        let r = TaskRegistry()
        let gate = Gate()
        func waiter() -> Task<Void, Never> { Task { await gate.wait() } }
        let turn = waiter(), canary = waiter(), replacement = waiter(), push = waiter(), planted = waiter()
        r.insert(turn, owner: .tasks, key: "a1")
        _ = r.cancelForShutdown()
        #expect(r.isShuttingDown)
        r[keyed: .healthTasks] = ["canary x": canary]
        r[keyed: .tasks] = ["a1": replacement]
        r[single: .pushTask] = push
        r.insert(planted, owner: .gitTasks, key: "c1")
        #expect(canary.isCancelled && replacement.isCancelled && push.isCancelled && planted.isCancelled)
        #expect(r.count(owner: .healthTasks) == 0 && r.count(owner: .pushTask) == 0 && r.count(owner: .gitTasks) == 0)
        #expect(r[keyed: .tasks]["a1"] == turn, "the task already there stays")
        let late = r.takeLateSpawns()
        #expect(late.map(\.name).sorted() == ["late git c1", "late health canary x", "late push", "late turn of agent a1"])
        #expect(r.takeLateSpawns().isEmpty, "handed over once")
        r[keyed: .tasks] = [:]
        #expect(r.isIdle, "a finishing task still leaves")
        gate.open()
        for t in [turn, canary, replacement, push, planted] { await t.value }
    }

    /// SVC-3 review nit: a timed-out idle wait names every slot `isIdle` covers.
    @Test func busyDescriptionNamesEverySlot() async throws {
        let w = try World()
        let o = w.orchestrator
        let gate = Gate()
        let t = Task { await gate.wait() }
        for slot in TaskRegistry.idleSlots { await o.plantForTest(slot, t) }
        let text = await o.busyDescription()
        for slot in TaskRegistry.idleSlots {
            #expect(text.contains("\(slot.rawValue)=" + (slot.isKeyed ? "[\"planted\"]" : "running")), "\(slot): \(text)")
        }
        for slot in TaskRegistry.idleSlots { await o.clearForTest(slot) }
        #expect(await o.busyDescription().contains("secretsTask=idle"))
        gate.open()
        await t.value
    }
}
