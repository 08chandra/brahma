import Foundation

/// How one turn is authorized (Plan X1 Task 14, spec §8.2.1): the owner's subscription (the CLI's own login), with the model an
/// explicit Anthropic route names (allowlist-checked; nil: the mode's own), or the model gateway on a provider key, for `provider`,
/// with the routed classes and whether Claude model ids are served as sent (Anthropic billing).
public enum TurnAuth: Equatable, Sendable {
    case subscription(model: String?)
    case gateway(provider: String, aliases: [ModelClass: ResolvedRoute], passThrough: Bool)

    public var route: AuthRoute {
        switch self {
        case .subscription: .subscription
        case .gateway: .gateway
        }
    }

    /// The model an explicit Anthropic route gives a subscription turn (nil: the mode's own, or a gateway turn).
    public var subscriptionModel: String? {
        if case .subscription(let model) = self { return model }
        return nil
    }
}

/// Everything `LaunchAuth.decide` reads, as values and pure lookups (no store, no vault): the launcher fills it.
public struct LaunchAuthInputs: Sendable {
    public var agent: Agent
    public var company: Company
    public var billing: BillingMode
    /// The class of the model the mode decision picked (`ModelClass.of(family:)`).
    public var decisionClass: ModelClass
    /// The company's routes (`Store.routes(companyId:)`).
    public var routes: [ModelRoute]
    /// The subscription's usage gate is open for the company (its five-hour window; the pace is the scheduler's).
    public var subscriptionOpen: Bool
    /// Provider id → whether the company can use it now: it exists, its key is set, the company has caps for it and neither is
    /// reached. A reached cap's reason is the owner's text (`<provider> daily cap reached ($x of $y); resets <time>`).
    public var providerOpen: @Sendable (String) -> LaunchDecision<Void>
    /// (provider, model) → its capability probe level for the running `claude` and adapter, nil while unprobed.
    public var probeLevel: @Sendable (String, String) -> ModelProbeLevel?
    /// (provider, model) → whether the price book has it (the gateway refuses an unpriced model).
    public var priced: @Sendable (String, String) -> Bool
    /// Whether the engine's gateway can serve this turn (running; on Workspace and Full, its shell prefix area verified).
    public var gatewayAvailable: LaunchDecision<Void>
    /// Whether a shape passed its sandbox canary (asked with the `+gateway` shape, spec §8.1.2).
    public var canaryPassed: @Sendable (TurnShape) -> Bool
    /// The turn's shape on the subscription (`TurnShape.of(request, auth: .subscription)`); a gateway result asks the canary for
    /// it with `auth: .gateway` (its key is this one's `+gateway`).
    public var shape: TurnShape
    /// The owner's provider-policy switch (Ruling 7b): off, no subscription turn runs anywhere.
    public var subscriptionAllowed: Bool
    /// The turn would run with the owner away (Ruling 7′): a subscription turn then needs the company's recorded opt-in
    /// (`company.unattendedSubscription`).
    public var unattended: Bool

    public init(agent: Agent, company: Company, billing: BillingMode, decisionClass: ModelClass, routes: [ModelRoute],
                subscriptionOpen: Bool, providerOpen: @escaping @Sendable (String) -> LaunchDecision<Void>,
                probeLevel: @escaping @Sendable (String, String) -> ModelProbeLevel?,
                priced: @escaping @Sendable (String, String) -> Bool, gatewayAvailable: LaunchDecision<Void>,
                canaryPassed: @escaping @Sendable (TurnShape) -> Bool, shape: TurnShape, subscriptionAllowed: Bool, unattended: Bool) {
        self.agent = agent; self.company = company; self.billing = billing; self.decisionClass = decisionClass; self.routes = routes
        self.subscriptionOpen = subscriptionOpen; self.providerOpen = providerOpen; self.probeLevel = probeLevel; self.priced = priced
        self.gatewayAvailable = gatewayAvailable; self.canaryPassed = canaryPassed; self.shape = shape
        self.subscriptionAllowed = subscriptionAllowed; self.unattended = unattended
    }
}

/// Which auth a turn launches with (Plan X1 Task 14; spec §8.2.1 and §8.2.5). The table, for the route that serves the turn's
/// decision class (`RouteResolver`: the agent's, its role's, the company's):
///
/// | Route | Billing | Result |
/// |---|---|---|
/// | another provider | any | gateway, if the gateway is available, the provider open, the model priced and probed `agent` |
/// | `anthropic/<model>` | subscription | the subscription with `--model <model>`, if allowed and the usage gate is open |
/// | `anthropic/<model>` | api-key, fallback | as the rows below, the gateway rewriting the model to the routed one |
/// | none | subscription | the subscription if the usage gate is open, else `usage gate closed` |
/// | none | api-key | gateway(anthropic, pass-through) if anthropic is open and the model priced |
/// | none | fallback | the subscription if open, else gateway(anthropic) if open and priced |
///
/// Every refusal is a `deny` with the first failing reason; nothing defaults open. The subscription is also refused by the
/// owner's provider policy (Ruling 7b) and, unattended, without the company's opt-in (Ruling 7′). A gateway result whose
/// `+gateway` shape has not passed its canary is a deny (`canary for <shape> not passed yet`); the engine then asks the canary.
/// Other routed classes of the agent join the aliases only when their model is priced, their provider open and (another
/// provider) probed `agent` or `textOnly` — except on a fallback from a closed subscription, which serves exactly what the
/// subscription would have: no other provider (`fallbackNeverChangesModel`).
public enum LaunchAuth {
    public static let anthropic = "anthropic"

    /// The deny reasons the launcher tells apart.
    public static let usageGateClosed = "usage gate closed"
    public static let policyOff = "subscription turns are off by provider policy"
    public static func canaryPending(_ shape: TurnShape) -> String { "canary for \(shape.key) not passed yet" }
    /// R-90b (Ruling 94): the probe command's real form, the company by its slug (as `GatewayStall`).
    public static func unprobed(_ provider: String, _ model: String, companySlug: String) -> String {
        "model \(provider)/\(model) is not probed yet; its capability probe is queued (brahma providers probe \(provider) \(model) "
            + "--company \(companySlug))"
    }

    public static func decide(_ i: LaunchAuthInputs) -> LaunchDecision<TurnAuth> {
        let route = RouteResolver.resolve(agent: i.agent, class: i.decisionClass, routes: i.routes)
        if let route, route.provider != anthropic {
            return otherProvider(i, route: route)
        }
        switch i.billing {
        case .subscription:
            return subscription(i, explicit: route)
        case .apiKey:
            return anthropicGateway(i, explicit: route, addOthers: true)
        case .fallback:
            let sub = subscription(i, explicit: route)
            guard let closed = sub.denial else { return sub }
            switch anthropicGateway(i, explicit: route, addOthers: false) {
            case .allow(let auth): return .allow(auth)
            case .deny(let why): return .deny("\(closed); fallback: \(why)")
            }
        }
    }

    /// Ruling 7′'s refusal and nudge (the launch's backstop; the usage step holds such companies at admission, Ruling 80).
    public static func unattendedNudge(slug: String) -> String {
        "unattended runs need an API key (brahma billing \(slug) api-key), or the owner's opt-in: "
            + "brahma company set \(slug) auth subscription --unattended"
    }

    // MARK: Rows

    /// The subscription, with the explicit Anthropic route's model when there is one.
    static func subscription(_ i: LaunchAuthInputs, explicit: ResolvedRoute?) -> LaunchDecision<TurnAuth> {
        guard i.subscriptionAllowed else { return .deny(policyOff) }
        if i.unattended, !i.company.unattendedSubscription { return .deny(unattendedNudge(slug: i.company.slug)) }
        if let explicit, !ModelAllowlist.allows(explicit.model) || ModelAllowlist.isGatewayAlias(explicit.model) {
            return .deny("the route anthropic/\(explicit.model) names a model the subscription does not allow "
                         + "(\(ModelAllowlist.refusal(explicit.model)))")
        }
        guard i.subscriptionOpen else { return .deny(usageGateClosed) }
        return .allow(.subscription(model: explicit?.model))
    }

    /// Anthropic through the gateway on the company's key: the explicit route's model as the decision class's alias, else the
    /// decision's own Claude model served as sent.
    static func anthropicGateway(_ i: LaunchAuthInputs, explicit: ResolvedRoute?, addOthers: Bool) -> LaunchDecision<TurnAuth> {
        if let why = i.gatewayAvailable.denial { return .deny(why) }
        if let why = i.providerOpen(anthropic).denial { return .deny(why) }
        guard let model = explicit?.model ?? anthropicModel(i.decisionClass) else {
            return .deny("no Claude model id for the \(i.decisionClass.rawValue) class")
        }
        guard i.priced(anthropic, model) else { return .deny(unpriced(anthropic, model)) }
        var aliases: [ModelClass: ResolvedRoute] = [:]
        if let explicit { aliases[i.decisionClass] = explicit }
        if addOthers { aliases.merge(others(i)) { main, _ in main } }
        return gated(i, .gateway(provider: anthropic, aliases: aliases, passThrough: true))
    }

    /// Another provider serves the decision class: the gateway, whatever the billing mode.
    static func otherProvider(_ i: LaunchAuthInputs, route: ResolvedRoute) -> LaunchDecision<TurnAuth> {
        if let why = i.gatewayAvailable.denial { return .deny(why) }
        if let why = i.providerOpen(route.provider).denial { return .deny(why) }
        guard i.priced(route.provider, route.model) else { return .deny(unpriced(route.provider, route.model)) }
        switch i.probeLevel(route.provider, route.model) {
        case nil:
            return .deny(unprobed(route.provider, route.model, companySlug: i.company.slug))
        case .textOnly?:
            return .deny("model \(route.provider)/\(route.model) is text-only (its capability probe), so it cannot run an agent "
                         + "turn; route the \(i.decisionClass.rawValue) class to a model probed agent")
        case .unavailable?:
            return .deny("model \(route.provider)/\(route.model) failed its capability probe")
        case .agent?:
            break
        }
        var aliases = others(i)
        aliases[i.decisionClass] = route
        return gated(i, .gateway(provider: route.provider, aliases: aliases, passThrough: false))
    }

    /// The agent's other routed classes that may join a gateway turn's aliases.
    static func others(_ i: LaunchAuthInputs) -> [ModelClass: ResolvedRoute] {
        var out: [ModelClass: ResolvedRoute] = [:]
        for c in ModelClass.allCases where c != i.decisionClass {
            guard let r = RouteResolver.resolve(agent: i.agent, class: c, routes: i.routes),
                  i.providerOpen(r.provider).isAllowed, i.priced(r.provider, r.model) else { continue }
            if r.provider != anthropic {
                switch i.probeLevel(r.provider, r.model) {
                case .agent?, .textOnly?: break
                case .unavailable?, nil: continue
                }
            }
            out[c] = r
        }
        return out
    }

    /// A gateway result stands only once its `+gateway` shape passed the canary.
    static func gated(_ i: LaunchAuthInputs, _ auth: TurnAuth) -> LaunchDecision<TurnAuth> {
        var shape = i.shape
        shape.auth = .gateway
        guard i.canaryPassed(shape) else { return .deny(canaryPending(shape)) }
        return .allow(auth)
    }

    // MARK: What holds a refused turn (typed, whatever the deny's wording: a fallback prefixes its subscription reason)

    /// The `+gateway` shape whose canary alone holds this turn: refused as it is, a gateway turn once every shape passed. Nil
    /// otherwise.
    public static func heldByCanary(_ i: LaunchAuthInputs) -> TurnShape? {
        guard decide(i).denial != nil else { return nil }
        var passed = i
        passed.canaryPassed = { _ in true }
        guard case .allow(.gateway)? = Optional(decide(passed)) else { return nil }
        var shape = i.shape
        shape.auth = .gateway
        return shape
    }

    /// The unprobed (provider, model) of the decision class whose probe this turn waits for: refused as it is, and allowed (or
    /// held by its canary only) once that model is probed `agent`. Nil otherwise (nothing to queue: another reason holds it).
    public static func heldByProbe(_ i: LaunchAuthInputs) -> (provider: String, model: String)? {
        guard decide(i).denial != nil,
              let route = RouteResolver.resolve(agent: i.agent, class: i.decisionClass, routes: i.routes), route.provider != anthropic,
              i.probeLevel(route.provider, route.model) == nil else { return nil }
        var probed = i
        let levels = i.probeLevel
        probed.probeLevel = { p, m in p == route.provider && m == route.model ? .agent : levels(p, m) }
        probed.canaryPassed = { _ in true }
        guard decide(probed).allowed != nil else { return nil }
        return (route.provider, route.model)
    }

    static func unpriced(_ provider: String, _ model: String) -> String {
        "\(provider)/\(model) has no price, so the gateway would refuse it: run brahma settings model-price \(provider)/\(model) <usd-in> <usd-out>"
    }

    // MARK: The grant

    /// The Claude model id `claude` sends for a class on Anthropic (`ModelAllowlist`'s full id of the class's family).
    public static func anthropicModel(_ c: ModelClass) -> String? {
        guard let family = RuntimeCatalog.defaultModel(c, on: RuntimeCatalog.claude) else { return nil }
        return ModelAllowlist.models.filter { $0.hasPrefix("claude-") && ModelAllowlist.family($0) == family }.sorted().last
    }

    /// The Claude model ids an Anthropic pass-through turn may send as they are: every full id the allowlist names.
    public static var passThroughModels: Set<String> {
        ModelAllowlist.models.filter { $0.hasPrefix("claude-") }
    }

    /// What a gateway turn's `claude` is given (`TurnRequest.gateway`): the routed classes as `brahma-<class>` aliases; nil for
    /// the subscription.
    public static func launch(_ auth: TurnAuth, baseURL: String, token: GatewayToken, claudeProxy: String,
                              configDir: String) -> GatewayLaunch? {
        guard case .gateway(_, let aliases, _) = auth else { return nil }
        return GatewayLaunch(baseURL: baseURL, token: token, aliases: GatewayLaunch.aliases(for: aliases.keys), claudeProxy: claudeProxy,
                             configDir: configDir)
    }

    /// The gateway grant of a gateway turn: each alias `brahma-<class>` to its route's target, the Claude ids served as sent on
    /// Anthropic billing, every alias target probed `textOnly` refused tools, and no provider-side tool (Ruling 45).
    public static func grant(_ auth: TurnAuth, turnId: String, companyId: String, agentId: String, itemId: String?,
                             probeLevel: (String, String) -> ModelProbeLevel?) -> TurnGrant? {
        guard case .gateway(let provider, let aliases, let passThrough) = auth else { return nil }
        var targets: [String: TurnGrant.RoutedTarget] = [:]
        var textOnly = Set<String>()
        for (c, r) in aliases {
            targets[GatewayLaunch.alias(c)] = TurnGrant.RoutedTarget(provider: r.provider, model: r.model)
            if r.provider != anthropic, probeLevel(r.provider, r.model) == .textOnly { textOnly.insert(r.model) }
        }
        return TurnGrant(turnId: turnId, companyId: companyId, agentId: agentId, itemId: itemId, provider: provider,
                         aliases: targets, passThroughFamilies: passThrough ? passThroughModels : [], textOnlyModels: textOnly,
                         serverTools: [])
    }
}
