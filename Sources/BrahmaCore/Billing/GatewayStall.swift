import Foundation

/// `brahma why`'s per-agent gateway lines (Plan X1 Task 17): what holds a waiting agent's gateway turns — its route's model
/// (unpriced, unprobed, probed text-only or unavailable), the route's provider caps, or the api-key billing's Anthropic caps.
/// Pure: the store reads are the caller's (`Store.gatewayWaitReasons`).
public enum GatewayStall {
    /// The lookups one company's lines read.
    public struct Inputs: Sendable {
        public var company: Company
        public var routes: [ModelRoute]
        /// The provider's standing with its caps for this company.
        public var spend: @Sendable (String) -> ProviderSpendState
        /// The newest current probe record of (provider, model), or nil.
        public var probe: @Sendable (String, String) -> ModelProbeRecord?
        public var priced: @Sendable (String, String) -> Bool
        public var timeZone: TimeZone

        public init(company: Company, routes: [ModelRoute], spend: @escaping @Sendable (String) -> ProviderSpendState,
                    probe: @escaping @Sendable (String, String) -> ModelProbeRecord?, priced: @escaping @Sendable (String, String) -> Bool,
                    timeZone: TimeZone) {
            self.company = company; self.routes = routes; self.spend = spend; self.probe = probe; self.priced = priced
            self.timeZone = timeZone
        }
    }

    /// `@<agent> waits: <reason>`, or nil when nothing on the gateway side holds `agent`. The agent's classes are its pinned
    /// model's class, or every class for `auto`; the first class with a reason is named.
    public static func line(agent: Agent, _ i: Inputs) -> String? {
        let classes: [ModelClass] = agent.model == "auto" ? ModelClass.allCases
            : ModelClass.of(family: ModelAllowlist.family(agent.model)).map { [$0] } ?? []
        for c in classes {
            if let why = reason(agent: agent, class: c, i) { return "@\(agent.name) waits: \(why)" }
        }
        return nil
    }

    static func reason(agent: Agent, class c: ModelClass, _ i: Inputs) -> String? {
        let slug = i.company.slug
        if let route = RouteResolver.resolve(agent: agent, class: c, routes: i.routes), route.provider != LaunchAuth.anthropic {
            let (p, m) = (route.provider, route.model)
            if let why = i.spend(p).reason(provider: p, companySlug: slug, timeZone: i.timeZone) { return why }
            guard i.priced(p, m) else { return LaunchAuth.unpriced(p, m) }
            guard let record = i.probe(p, m) else {
                return "model \(p)/\(m) is not probed yet (brahma providers probe \(p) \(m) --company \(slug))"
            }
            switch record.level {
            case .agent: return nil
            case .textOnly: return "model \(p)/\(m) is textOnly (\(shortfall(record.steps)))"
            case .unavailable: return "model \(p)/\(m) is unavailable (\(shortfall(record.steps)))"
            }
        }
        guard i.company.billingMode == .apiKey else { return nil }
        switch i.spend(LaunchAuth.anthropic) {
        case .open: return nil
        case .noCaps: return "billing api-key: no anthropic cap set (brahma billing \(slug) caps anthropic --monthly-cap <usd>)"
        case let state: return state.reason(provider: LaunchAuth.anthropic, companySlug: slug, timeZone: i.timeZone)
        }
    }

    /// The failed steps with their scores: `tools 14/20, needs 19`; `smoke failed`.
    static func shortfall(_ steps: [ProbeStepResult]) -> String {
        let failed = steps.filter { !$0.passed }.map { s -> String in
            if s.step == ProbeStepName.tools, let single = PathBytes.components(s.score).first.flatMap({ Int($0) }) {
                // Below the single-call threshold: the score says it; otherwise the multi-step count failed (the detail).
                return single < ModelProbe.thresholds.toolPasses ? "tools \(s.score), needs \(ModelProbe.thresholds.toolPasses)" : "tools: \(s.detail)"
            }
            return s.score.isEmpty ? "\(s.step) failed" : "\(s.step) \(s.score) failed"
        }
        return failed.isEmpty ? "its capability probe" : failed.joined(separator: ", ")
    }
}
