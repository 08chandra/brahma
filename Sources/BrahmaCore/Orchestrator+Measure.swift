import Foundation

extension Orchestrator {
    /// Plan X6a Task 5 (the plan's `MeasureStep`, last in the tick): records the tick's idle-while-actionable seconds per
    /// company and an owner-wide reserve breach once per crossing into the reserve (`MeasureRecorder`). Counters only; a failure is
    /// logged and never stops the tick.
    func measureTick(now: Date, companies: [Company], decisions: [String: UsageDecision], paceClosed: Set<String>,
                     info: RateLimitInfo?, reserve: Double) {
        attempt {
            let byCompany = Dictionary(grouping: try store.agents(), by: \.companyId)
            let ticks = companies.map { c -> MeasureRecorder.CompanyTick in
                var closed = false
                if case .closed? = decisions[c.id] { closed = true }
                return MeasureRecorder.CompanyTick(company: c, agents: byCompany[c.id] ?? [], runningTurns: runningByCompany[c.id] ?? 0,
                                                   usageClosed: closed, paceClosed: paceClosed.contains(c.id))
            }
            try measureRecorder.record(store: store, ticks: ticks, now: now)
        }
        attempt { _ = try measureRecorder.recordBreach(store: store, info: info, reserve: reserve) }
    }
}
