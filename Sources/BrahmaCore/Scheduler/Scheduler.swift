import Foundation

public struct SchedulerConfig: Sendable {
    /// The user's own ceiling (`brahma run --hard-cap`); the plan tier's hard cap applies as well.
    public var hardCap: Int = 16
    public var safetyCap: Int = SafetyCap.current
    public var turnBudgetPerHour: Int = 30
    /// Per-mode concurrency caps come from the plan tier. The orchestrator re-reads the stored tier every tick.
    public var planTier: PlanTier = .max5x
    /// Weekly owner reserve (`1 - weeklyShare`); a company may override it. The orchestrator re-reads the stored
    /// share every tick.
    public var ownerReserve: Double = UsageGate.defaultReserve
    /// Engine-run checks in flight at once. They count against the same safety cap as turns (`otherChildren`).
    public var maxConcurrentChecks: Int = 2
    /// Plan X1 Task 15: the pacing preset's ceiling on model turns, across all companies and both auth routes (nil: none, as
    /// before). It bounds turns only: checks, merges, smoke runs and releases never count against it, nor it against them.
    public var turnCeiling: Int? = nil

    public init() {}

    public var effectiveHardCap: Int { min(hardCap, planTier.hardCap) }

    public func modeCap(_ m: UsageMode) -> Int { min(planTier.modeCap(m), hardCap) }
}

public struct Candidate: Sendable {
    public var agent: Agent
    public var company: Company
    public var blockingCount: Int

    public init(agent: Agent, company: Company, blockingCount: Int) {
        self.agent = agent
        self.company = company
        self.blockingCount = blockingCount
    }
}

public enum Scheduler {
    /// How many more turns may start right now: the global cap (hard and safety caps, halved under memory warning) less
    /// what is running. Zero under a hold (an engine hold or the owner's stop) or critical memory pressure. Admission and engine dispatch share this count.
    /// `safetyOnly`: child processes that count against the safety cap only, never the plan tier's hard cap (running
    /// preview servers and preview starts: memory and process safety, not usage). Free slots are
    /// `min(hardCap − running − otherChildren, safetyCap − running − otherChildren − safetyOnly)`, both halved (never below 1)
    /// under `.warning`.
    public static func freeSlots(config: SchedulerConfig, running: Int, otherChildren: Int = 0, safetyOnly: Int = 0,
                                 pressure: MemoryPressure = .normal, held: Bool = false) -> Int {
        if held || pressure == .critical { return 0 }
        var hard = config.effectiveHardCap, safety = config.safetyCap
        if pressure == .warning {
            let cap = max(1, min(hard, safety) / 2)
            hard = min(hard, cap); safety = min(safety, cap)
        }
        return max(min(hard - running - otherChildren, safety - running - otherChildren - safetyOnly), 0)
    }

    /// Model turns that may still start under the pacing preset's ceiling (`SchedulerConfig.turnCeiling`), with `runningTurns`
    /// in flight; unbounded without one.
    public static func turnRoom(config: SchedulerConfig, runningTurns: Int) -> Int {
        config.turnCeiling.map { max(0, $0 - runningTurns) } ?? .max
    }

    /// Pure: picks which ready agents to start now. Weighted round-robin across companies, bounded by the
    /// global cap (min of hard and safety caps) and each company's usage-mode cap.
    ///
    /// - `held`: an engine hold, held secrets or the owner's emergency stop (Task 7c) admits nothing. `pressure == .critical` admits nothing;
    ///   `.warning` halves the global cap (never below 1).
    /// - `otherChildren`: child processes that are not turns (checks, merges) and count against the same cap.
    /// - `paceClosed`: companies shut only by the weekly pace; their critical-path candidates
    ///   (`blockingCount > 0`) are still admitted.
    /// - `paceStrict`: pace-closed companies whose spend has reached the owner's reserve (`util >= 1 - reserve`);
    ///   the critical-path exemption ends there and nothing is admitted.
    /// - `ownerRequestAgentIds` (Plan C Task C4c): agents an owner show request waits on. They go first among their company's
    ///   ready candidates (above the critical path) and count as critical under a closed pace; nothing here ever stops a
    ///   running turn (only ready agents are candidates).
    /// - `gatewayAgents` (Plan X1 Task 14): agents whose turns run through the model gateway on a provider key (their model is
    ///   routed to another provider). The subscription's usage gate and weekly pace are not theirs, so neither holds them back;
    ///   the hold, memory pressure, the global caps and their company's mode cap still do. Empty: exactly the behaviour before.
    public static func select(candidates: [Candidate], runningByCompany: [String: Int], config: SchedulerConfig,
                              usage: (Company) -> UsageDecision, otherChildren: Int = 0, safetyOnly: Int = 0,
                              pressure: MemoryPressure = .normal, held: Bool = false,
                              paceClosed: Set<String> = [], paceStrict: Set<String> = [],
                              ownerRequestAgentIds: Set<String> = [], gatewayAgents: Set<String> = []) -> [Agent] {
        let runningTurns = runningByCompany.values.reduce(0, +)
        var globalFree = min(freeSlots(config: config, running: runningTurns, otherChildren: otherChildren,
                                       safetyOnly: safetyOnly, pressure: pressure, held: held),
                             turnRoom(config: config, runningTurns: runningTurns))
        if globalFree <= 0 { return [] }

        var companies: [String: Company] = [:]
        var queues: [String: [Candidate]] = [:]
        var gateOpen: [String: Bool] = [:]
        for cand in candidates where cand.company.status == .running {
            let id = cand.company.id
            if !gatewayAgents.contains(cand.agent.id) {
                if gateOpen[id] == nil { gateOpen[id] = usage(cand.company) == .open }
                guard gateOpen[id] == true else { continue }
                if paceStrict.contains(id) { continue }
                if paceClosed.contains(id), cand.blockingCount <= 0, !ownerRequestAgentIds.contains(cand.agent.id) { continue }
            }
            companies[id] = cand.company
            queues[id, default: []].append(cand)
        }
        for id in queues.keys {
            queues[id]!.sort { a, b in
                let (oa, ob) = (ownerRequestAgentIds.contains(a.agent.id), ownerRequestAgentIds.contains(b.agent.id))
                if oa != ob { return oa }
                if a.blockingCount != b.blockingCount { return a.blockingCount > b.blockingCount }
                let (ra, rb) = (roleWeight(a.agent.role), roleWeight(b.agent.role))
                if ra != rb { return ra > rb }
                let (sa, sb) = (a.agent.readySince ?? .distantFuture, b.agent.readySince ?? .distantFuture)
                if sa != sb { return sa < sb }
                return a.agent.name < b.agent.name
            }
        }
        var assigned = Dictionary(uniqueKeysWithValues: queues.keys.map { ($0, runningByCompany[$0] ?? 0) })
        var taken: [String: Int] = [:]
        var result: [Agent] = []

        while globalFree > 0 {
            let eligible = companies.values.filter {
                (taken[$0.id] ?? 0) < queues[$0.id]!.count && assigned[$0.id]! < config.modeCap($0.usageMode)
            }
            func ratio(_ c: Company) -> Double { Double(assigned[c.id]!) / Double(max(1, c.priorityWeight)) }
            // An owner request's agent goes first across companies too.
            func ownerFirst(_ c: Company) -> Bool { ownerRequestAgentIds.contains(queues[c.id]![taken[c.id] ?? 0].agent.id) }
            guard let pick = eligible.min(by: { a, b in
                let (oa, ob) = (ownerFirst(a), ownerFirst(b))
                if oa != ob { return oa }
                let (ra, rb) = (ratio(a), ratio(b))
                return ra != rb ? ra < rb : a.name < b.name
            }) else { break }
            let i = taken[pick.id] ?? 0
            result.append(queues[pick.id]![i].agent)
            taken[pick.id] = i + 1
            assigned[pick.id]! += 1
            globalFree -= 1
        }
        return result
    }
}
