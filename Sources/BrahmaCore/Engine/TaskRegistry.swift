import Foundation

/// Plan R Task 9 (SVC-3): the engine's task slots in one place. Before it the Orchestrator kept 17 stored properties (nine
/// dictionaries, eight single tasks), each with its own `didSet`, and spelled the idle set and the shutdown set out by hand.
/// The slots keep their names on the Orchestrator as forwarders into this registry, so every call site reads as before.
///
/// Owned by the Orchestrator actor and only ever touched on it: never captured off it, and not `Sendable`. It does not wake
/// idle waiters itself; the Orchestrator's forwarders do that after each change, as the `didSet`s did.
final class TaskRegistry {
    enum Slot: String, CaseIterable, Sendable {
        // Keyed: one task per key (agent id, run id, company id, timer id, request id).
        case tasks, healthTasks, gitTasks, checkTasks, mergeTasks, timerTasks, conciergeTasks, smokeTasks, releaseTasks
        // Single: at most one pass in flight.
        case secretsTask, gateTask, mirrorTask, taintRetryTask, pushTask, stopObserverTask, previewTask
        /// The engine-request pump: runs from start to shutdown, so it is never in-flight work (outside `isIdle`).
        case requestPump

        var isKeyed: Bool {
            switch self {
            case .tasks, .healthTasks, .gitTasks, .checkTasks, .mergeTasks, .timerTasks, .conciergeTasks, .smokeTasks, .releaseTasks: true
            case .secretsTask, .gateTask, .mirrorTask, .taintRetryTask, .pushTask, .stopObserverTask, .previewTask, .requestPump: false
            }
        }

        /// The name of a shutdown step for one of this slot's tasks: engine-written (a task kind and an engine id), never
        /// anything an agent wrote. The names `shutdown(bound:)` has always returned.
        func stepName(key: String) -> String {
            switch self {
            case .tasks: "turn of agent \(key)"
            case .healthTasks: "health \(key)"
            case .gitTasks: "git \(key)"
            case .checkTasks: "check \(key)"
            case .mergeTasks: "merge \(key)"
            case .timerTasks: "timer \(key)"
            case .conciergeTasks: "concierge \(key)"
            case .smokeTasks: "smoke \(key)"
            case .releaseTasks: "release \(key)"
            case .secretsTask: "secrets reload"
            case .gateTask: "gate pass"
            case .mirrorTask: "resource mirror scan"
            case .taintRetryTask: "taint retry"
            case .pushTask: "push"
            case .stopObserverTask: "stop observers"
            case .previewTask: "preview pass"
            case .requestPump: "engine requests"
            }
        }
    }

    /// What `isIdle` covers: every slot that holds in-flight work (16). The request pump is not in-flight work, and the WAL
    /// shipper (`Orchestrator.walShipper`, not a task) runs for the engine's whole life: both stay outside.
    static let idleSlots: [Slot] = [
        .tasks, .healthTasks, .gitTasks, .checkTasks, .mergeTasks, .timerTasks, .conciergeTasks, .smokeTasks, .releaseTasks,
        .secretsTask, .gateTask, .mirrorTask, .taintRetryTask, .pushTask, .stopObserverTask, .previewTask,
    ]

    /// What the shutdown cancels and waits for: every in-flight slot and the request pump. Controller ruling "fix, don't pin"
    /// (Plan R Task 9): the gate pass and the taint retry are in it, so neither runs on once the shutdown has returned and the
    /// host closes the Store. Their `Blocking` bodies ignore cancellation; the shutdown's bound still caps the wait.
    static let shutdownSlots: [Slot] = idleSlots + [.requestPump]

    /// The children that are not turns (checks, merges, main smokes, releases): they count against the same caps as turns.
    static let childSlots: [Slot] = [.checkTasks, .mergeTasks, .smokeTasks, .releaseTasks]

    /// What an upgrade drains before the service restarts the engine (Task 16): turns, checks, merges and releases.
    static let drainableSlots: [Slot] = [.tasks, .checkTasks, .mergeTasks, .releaseTasks]

    /// Slot → key → task. A single slot keeps its task under `singleKey`.
    private var slots: [Slot: [String: Task<Void, Never>]] = [:]
    static let singleKey = ""

    func insert(_ task: Task<Void, Never>, owner: Slot, key: String = TaskRegistry.singleKey) {
        slots[owner, default: [:]][key] = task
    }

    @discardableResult
    func remove(owner: Slot, key: String = TaskRegistry.singleKey) -> Task<Void, Never>? {
        slots[owner]?.removeValue(forKey: key)
    }

    func count(owner: Slot) -> Int { slots[owner]?.count ?? 0 }

    /// A keyed slot as a dictionary (what the Orchestrator's forwarders read and write).
    subscript(keyed owner: Slot) -> [String: Task<Void, Never>] {
        get { slots[owner] ?? [:] }
        set { slots[owner] = newValue.isEmpty ? nil : newValue }
    }

    /// A single slot's task, if one is in flight.
    subscript(single owner: Slot) -> Task<Void, Never>? {
        get { slots[owner]?[Self.singleKey] }
        set {
            if let newValue { slots[owner] = [Self.singleKey: newValue] } else { slots[owner] = nil }
        }
    }

    /// No engine-owned work in flight (`Orchestrator.waitUntilIdle`).
    var isIdle: Bool { Self.idleSlots.allSatisfy { count(owner: $0) == 0 } }

    /// Every task the registry holds, in every slot.
    func all() -> [Task<Void, Never>] { Slot.allCases.flatMap { slots[$0].map { Array($0.values) } ?? [] } }

    /// Checks, merges, main smokes and releases in flight (`Orchestrator.otherChildren`, and so the awake count).
    var otherChildren: Int { Self.childSlots.reduce(0) { $0 + count(owner: $1) } }

    /// Turns, checks, merges and releases in flight (`Orchestrator.drainableWork`).
    var drainable: Int { Self.drainableSlots.reduce(0) { $0 + count(owner: $1) } }

    /// Cancels every task of the shutdown set and returns one step per task that waits for it, named by `stepName`. Synchronous
    /// on the actor: the caller runs these steps with its own (litestream, previews, the gateway) under one bound
    /// (`EngineShutdown.run`), so nothing waits here and a task that ignores cancellation is still bounded.
    func cancelForShutdown() -> [EngineShutdown.Step] {
        var steps: [EngineShutdown.Step] = []
        for slot in Self.shutdownSlots {
            for (key, task) in (slots[slot] ?? [:]).sorted(by: { $0.key < $1.key }) {
                task.cancel()
                steps.append(EngineShutdown.Step(name: slot.stepName(key: key)) { await task.value })
            }
        }
        return steps
    }
}
