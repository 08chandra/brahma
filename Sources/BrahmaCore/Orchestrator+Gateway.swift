import Foundation

// Plan X1 Task 14: billing modes and the gateway in the live engine. The usage step's billing part (`billingStep`,
// `gatewayAgentIds`), each turn's auth (`decideAuth`, the plan's `TurnLauncher` decision) and a gateway turn's launch and end
// (`beginGatewayTurn`, `endGatewayTurn`). Subscription turns of a subscription company with no route are decided `subscription`
// exactly as before: no vault read, no gateway, the same request.

/// The turn's auth was refused at launch (Plan X1 Task 14): nothing of the turn was created; it ends `usageLimited` and the agent
/// waits until `until` (a cap's reset, or a short retry).
struct LaunchAuthRefused: Error, CustomStringConvertible {
    var reason: String
    var until: Date
    var description: String { reason }
}

/// What a gateway turn holds until its end: its token (revoked at the end, `endTurn`) and whether its Workspace/Full shell
/// prefix was written (removed at the end).
struct GatewayTurn: Sendable {
    var token: GatewayToken
    var prefixWritten: Bool
    var turnId: String
    var agentId: String
}

/// The usage step's answer for one company's billing (`Orchestrator.billingStep`).
enum BillingStep: Equatable {
    /// The subscription's own gate and pace apply (the behaviour before X1).
    case subscription
    /// Its turns go through the gateway: no subscription gate, no pace.
    case gatewayOpen
    /// A reached cap closes the company until `until`.
    case capReached(until: Date, text: String)
    /// The owner's provider policy switched the subscription off and there is no key to fall back on.
    case policyOff
}

/// The auth a turn was decided with, and what the decision read (kept to decide again if the turn's model changes).
struct DecidedAuth: Sendable {
    var auth: TurnAuth
    var decisionClass: ModelClass
    var inputs: LaunchAuthInputs
    var probeLevels: [String: ModelProbeLevel]
}

extension Orchestrator {
    // MARK: Usage step

    /// Ruling 7b's switch; unreadable: off (fail closed).
    func providerPolicyAllowsSubscription() -> Bool {
        do { return try store.subscriptionAllowed() } catch {
            log("the provider policy could not be read (\(error)); subscription turns are held")
            return false
        }
    }

    /// The company's billing for this tick: an api-key company never waits on the subscription; a fallback company whose
    /// subscription is closed (or switched off) and whose `anthropic` caps are open runs on its key; a reached `anthropic` cap is
    /// the api-key company's usage closure. T15 follow-up (Ruling 81): while the owner is away a fallback company without the
    /// `--unattended` opt-in cannot use the subscription (`LaunchAuth.subscription` refuses it), so it goes to its key when the
    /// key's caps are open, and otherwise returns `.subscription` for the unattended hold (`Store.heldUnattended`) to hold it.
    func billingStep(company c: Company, fiveHour: UsageDecision, subscriptionAllowed: Bool, ownerAway: Bool, now: Date) -> BillingStep {
        let subscriptionOpen = subscriptionAllowed && fiveHour == .open && !Store.heldUnattended(c, ownerAway: ownerAway)
        switch c.billingMode {
        case .subscription:
            return subscriptionAllowed ? .subscription : .policyOff
        case .fallback where subscriptionOpen:
            return .subscription
        case .apiKey, .fallback:
            let state: ProviderSpendState
            do { state = try store.providerSpendState(companyId: c.id, provider: LaunchAuth.anthropic, now: now) } catch {
                log("the anthropic caps of \(c.id) could not be read (\(error))")
                return c.billingMode == .apiKey ? .capReached(until: now.addingTimeInterval(Self.usageRetry), text: "the anthropic caps could not be read")
                    : subscriptionAllowed ? .subscription : .policyOff
            }
            if c.billingMode == .fallback {
                guard state == .open else { return subscriptionAllowed ? .subscription : .policyOff }
                return .gatewayOpen
            }
            if let resets = state.resetsAt,
               let text = state.reason(provider: LaunchAuth.anthropic, companySlug: c.slug, timeZone: store.ownerTimeZone()) {
                return .capReached(until: resets, text: text)
            }
            // No caps or no key: not a usage closure; each launch is refused with the reason (`decideAuth`).
            return .gatewayOpen
        }
    }

    /// The ready agents of `company` whose every model class is routed to another provider than Anthropic (the classes of a
    /// pinned model, or all three for `auto`): their turns are gateway turns whatever the billing mode, so the subscription's
    /// usage gate never holds them. Routes that cannot be read: none (fail closed: the gate applies).
    func gatewayAgentIds(company c: Company, agents: [Agent]) -> Set<String> {
        let routes: [ModelRoute]
        do { routes = try store.routes(companyId: c.id) } catch {
            log("the model routes of \(c.id) could not be read (\(error)); its agents wait on the subscription's gate")
            return []
        }
        guard !routes.isEmpty else { return [] }
        var out = Set<String>()
        for a in agents {
            let classes: [ModelClass] = a.model == "auto" ? ModelClass.allCases : ModelClass.of(family: ModelAllowlist.family(a.model)).map { [$0] } ?? []
            guard !classes.isEmpty, classes.allSatisfy({ c in
                RouteResolver.resolve(agent: a, class: c, routes: routes).map { $0.provider != LaunchAuth.anthropic } ?? false
            }) else { continue }
            out.insert(a.id)
        }
        return out
    }

    /// A usage closure: the company's ready agents (but `skipping`) are blocked `.usageLimit(until:)`, with one activity line.
    func blockForUsage(company c: Company, agents: [Agent], skipping: Set<String>, until: Date, now: Date, text: (Int) -> String) {
        var stopped = 0
        for a in agents where !skipping.contains(a.id) {
            attempt {
                if try store.transition(agentId: a.id, to: .blocked, blocker: .usageLimit(until: until), now: now,
                                        if: { $0.state == .ready }) != nil { stopped += 1 }
            }
        }
        if stopped > 0 {
            attempt {
                try store.appendEvent(ActivityEvent(companyId: c.id, agentId: nil, turnId: nil, kind: .usage, text: text(stopped),
                                                    createdAt: now))
            }
        }
    }

    /// The company's agents held by a usage limit go back to ready: it now runs on its key (a fallback company whose
    /// subscription closed, or an api-key company whose cap reopened).
    func releaseUsageHolds(companyId: String, now: Date) {
        attempt {
            for a in try store.agents(companyId: companyId, states: [.blocked]) {
                guard case .usageLimit? = a.blocker else { continue }
                try store.transition(agentId: a.id, to: .ready, now: now) { $0.state == .blocked && $0.blocker == a.blocker }
            }
        }
    }

    /// Whether the company's subscription gate was open at the last tick (unknown: closed; every launched agent's company was
    /// evaluated in the tick that launched it).
    func subscriptionOpen(companyId: String) -> Bool { subscriptionOpenByCompany[companyId] ?? false }

    /// The probe level of each routed (provider, model) of `routes` for the running `claude` and adapter, keyed `provider/model`
    /// (no record, or one older than 30 days: absent).
    func probeLevels(_ routes: [ModelRoute], now: Date) -> [String: ModelProbeLevel] {
        var out: [String: ModelProbeLevel] = [:]
        for r in routes where r.provider != LaunchAuth.anthropic {
            let key = PriceBook.key(provider: r.provider, model: r.model)
            guard out[key] == nil else { continue }
            do {
                guard let provider = try store.provider(id: r.provider),
                      let record = try modelProbeRecord(provider: provider, model: r.model, now: now) else { continue }
                out[key] = record.level
            } catch {
                log("the probe record of \(key) could not be read: \(error)")
            }
        }
        return out
    }

    /// Plan X1 Task 17: this engine's gateway as the doctor reads it from another process — its port, or why it is not running
    /// (the host's start error; none given: not started). Engine start; the shutdown clears it.
    func recordGatewayStatus() {
        let status: GatewayStatus = engineGateway.map { .listening(port: Int($0.port)) }
            ?? .notRunning(gatewayProblem.map { "the model gateway did not start: \($0)" } ?? "the model gateway is not running")
        do { try store.setGatewayStatus(status) } catch { log("the gateway status could not be recorded (\(error))") }
    }

    // MARK: The turn's auth

    /// Decides the turn's auth (`LaunchAuth.decide`) from the company, its routes, caps and keys, the probe records, the price
    /// book, the gateway, the canary and the owner's policy and presence. A refusal throws: a `+gateway` shape not yet canary-
    /// verified waits like any sandboxed turn (`SandboxNotVerified`, the canary is asked); an unprobed model has its probe queued
    /// (`queueModelProbeIfNeeded`, never once per attempt); anything else is `LaunchAuthRefused`.
    nonisolated func decideAuth(agent: Agent, company: Company, model: String, request: TurnRequest,
                                gate: SandboxCanaryGate?) async throws -> DecidedAuth {
        let now = clock()
        guard let decisionClass = ModelClass.of(family: ModelAllowlist.family(model)) else {
            throw LaunchAuthRefused(reason: "the turn's model \(model) has no model class", until: now.addingTimeInterval(Self.usageRetry))
        }
        let routes = try store.routes(companyId: company.id)
        // The providers the decision can ask about: the agent's routed classes', and Anthropic when the key may be used.
        var needed = Set(ModelClass.allCases.compactMap { RouteResolver.resolve(agent: agent, class: $0, routes: routes)?.provider })
        if company.billingMode != .subscription { needed.insert(LaunchAuth.anthropic) }
        let zone = store.ownerTimeZone()
        var open: [String: LaunchDecision<Void>] = [:]
        var resets: [String: Date] = [:]
        for p in needed.sorted() {
            let state = try store.providerSpendState(companyId: company.id, provider: p, now: now)
            if let why = state.reason(provider: p, companySlug: company.slug, timeZone: zone) {
                open[p] = .deny(why)
                resets[why] = state.resetsAt
                continue
            }
            open[p] = await providerKeyState(companyId: company.id, provider: p, slug: company.slug)
        }
        let agentRoutes = routes.filter { r in
            ModelClass.allCases.contains { c in RouteResolver.resolve(agent: agent, class: c, routes: routes).map { $0.provider == r.provider && $0.model == r.model } ?? false }
        }
        let levels = await probeLevels(agentRoutes, now: now)
        let prices = PriceBook(owner: try store.priceRows())
        let gatewayAvailable: LaunchDecision<Void>
        if engineGateway == nil {
            gatewayAvailable = .deny("the model gateway is not running")
        } else if request.profile != .sandboxed, let problem = gatewayPrefix.problem {
            gatewayAvailable = .deny(problem)
        } else {
            gatewayAvailable = .allowed
        }
        // The shape as compiled, without validation (a subscription turn keeps its old failure path: the runner's own check).
        let settings = TurnProfileCompiler.profile(for: request).settings
        let shape = TurnShape(profile: request.profile, kind: request.kind, mode: request.mode?.mode, launch: CanaryShape.launch(request.mode),
                              settingsShape: settings.shape(), auth: .subscription)
        var gatewayShape = shape
        gatewayShape.auth = .gateway
        // The `+gateway` canary key is read only when a gateway result is possible (fix round 1): a plain subscription turn of a
        // subscription company with no route reads no key.
        let gatewayPossible = company.billingMode != .subscription || needed.contains { $0 != LaunchAuth.anthropic }
        let canaryOK: Bool
        if gatewayPossible, let gate {
            let key = try await canaryKey(gate: gate, shape: gatewayShape.key)
            canaryOK = try store.sandboxVerified(key)
        } else {
            canaryOK = gate == nil
        }
        let expectedKey = gatewayShape.key
        let providers = open
        let inputs = LaunchAuthInputs(
            agent: agent, company: company, billing: company.billingMode, decisionClass: decisionClass, routes: routes,
            subscriptionOpen: await subscriptionOpen(companyId: company.id),
            providerOpen: { p in providers[p] ?? .deny("provider \(p) is not one this turn may use") },
            probeLevel: { p, m in levels[PriceBook.key(provider: p, model: m)] },
            priced: { p, m in prices.price(provider: p, model: m) != nil },
            gatewayAvailable: gatewayAvailable,
            canaryPassed: { $0.key == expectedKey && canaryOK },
            shape: shape, subscriptionAllowed: await providerPolicyAllowsSubscription(), unattended: ownerPresence.isAway())
        switch LaunchAuth.decide(inputs) {
        case .allow(let auth):
            return DecidedAuth(auth: auth, decisionClass: decisionClass, inputs: inputs, probeLevels: levels)
        case .deny(let why):
            // What holds it is told apart by type (a fallback prefixes its subscription reason).
            if let held = LaunchAuth.heldByCanary(inputs), let gate {
                // The canary step runs it, as for a subscription shape; the agent waits for the key.
                try await requireSandboxVerified(gate: gate, settings: settings, agent: agent, company: company,
                                                 launch: held.launch, auth: .gateway, gatewayRoute: Self.canaryRoute(inputs))
                throw LaunchAuthRefused(reason: why, until: now.addingTimeInterval(EngineHealth.infraCooldown))
            }
            if let probe = LaunchAuth.heldByProbe(inputs) {
                await queueProbeForLaunch(provider: probe.provider, model: probe.model, companyId: company.id, now: now)
            }
            throw LaunchAuthRefused(reason: why, until: resets.first { why.contains($0.key) }?.value ?? now.addingTimeInterval(Self.usageRetry))
        }
    }

    /// Plan X1 Task 16: the route the `+gateway` canary turn of a turn held by its canary runs through — what `LaunchAuth`
    /// would decide once the canary passed: the decision class's provider and upstream model (an Anthropic pass-through: the
    /// class's Claude model), its probe level, the company. Nil when no gateway turn would result.
    nonisolated static func canaryRoute(_ inputs: LaunchAuthInputs) -> CanaryGatewayRoute? {
        var assumed = inputs
        assumed.canaryPassed = { _ in true }
        guard case .allow(let auth) = LaunchAuth.decide(assumed), case .gateway(let provider, let aliases, _) = auth else { return nil }
        guard let model = aliases[inputs.decisionClass]?.model
                ?? (provider == LaunchAuth.anthropic ? LaunchAuth.anthropicModel(inputs.decisionClass) : nil) else { return nil }
        return CanaryGatewayRoute(provider: provider, model: model, companyId: inputs.company.id,
                                  probeLevel: provider == LaunchAuth.anthropic ? nil : inputs.probeLevel(provider, model))
    }

    /// Whether the company's key for `provider` is set: read from the vault in a Blocking body, never on the actor. Unreadable:
    /// refused with why.
    nonisolated func providerKeyState(companyId: String, provider: String, slug: String) async -> LaunchDecision<Void> {
        let keyName: String
        do {
            guard let name = try store.provider(id: provider)?.keySecret else { return .deny("provider \(provider) has no key secret") }
            keyName = name
        } catch {
            return .deny("provider \(provider) could not be read: \(error)")
        }
        let vault = self.vault
        let read: Result<Bool, any Error> = await blocking.run {
            Result { try vault.value(companyId: companyId, name: keyName).map { !$0.isEmpty } ?? false }
        }
        switch read {
        case .success(true): return .allowed
        case .success(false): return .deny("no provider key: brahma secret set \(slug) \(keyName)")
        case .failure(let error): return .deny("the provider key \(keyName) could not be read: \(error)")
        }
    }

    /// Queues the probe an unprobed launch needs (`queueModelProbeIfNeeded`: deduped, backed off after a failure).
    func queueProbeForLaunch(provider id: String, model: String, companyId: String, now: Date) {
        attempt {
            guard modelProbe != nil, let provider = try store.provider(id: id) else { return }
            if let queued = try queueModelProbeIfNeeded(provider: provider, model: model, companyId: companyId, requestedBy: "engine", now: now) {
                log("model probe \(id)/\(model) queued (\(queued)) for its first gateway launch")
            }
        }
    }

    // MARK: A gateway turn's launch and end

    /// Mints the turn's token (its grant: the aliases, the pass-through ids, the text-only models, no provider-side tool), writes
    /// its Workspace/Full shell prefix, starts its claude proxy and sets `request.gateway` (and `shellPrefix` off the sandbox).
    /// The token is in `made` before anything else can fail, so the caller's end revokes it whatever happens.
    nonisolated func beginGatewayTurn(_ decided: DecidedAuth, request: inout TurnRequest, turnId: String, itemId: String?,
                                      configDir: URL, made: inout GatewayTurn?) throws {
        guard let gateway = engineGateway else { throw LaunchAuthRefused(reason: "the model gateway is not running", until: clock()) }
        let agent = request.agent
        guard let grant = LaunchAuth.grant(decided.auth, turnId: turnId, companyId: agent.companyId, agentId: agent.id, itemId: itemId,
                                           probeLevel: { p, m in decided.probeLevels[PriceBook.key(provider: p, model: m)] }) else {
            throw LaunchAuthRefused(reason: "the gateway turn has no grant", until: clock().addingTimeInterval(EngineHealth.infraCooldown))
        }
        let token = gateway.registry.mint(grant)
        made = GatewayTurn(token: token, prefixWritten: false, turnId: turnId, agentId: agent.id)
        if request.profile != .sandboxed {
            let store = self.store, companyId = agent.companyId
            let prefix = try gatewayPrefix.write(agentId: agent.id, turnId: turnId, shell: sandboxEnvironment.shell) { text in
                do { try EngineAlerts.raise(store: store, text: text, now: Store.now(), reason: EngineAlerts.gatewayPrefixReason, scope: .company(companyId)) }
                catch { FileHandle.standardError.write(Data("brahma: the gateway prefix alert was not raised: \(error)\n".utf8)) }
            }
            made?.prefixWritten = true
            request.shellPrefix = prefix.path
        }
        let claudeProxy = try gateway.claudeProxy(for: ClaudeGatewayCompile.claudeProxyDomains(request))
        request.gateway = LaunchAuth.launch(decided.auth, baseURL: gateway.baseURL, token: token, claudeProxy: claudeProxy,
                                            configDir: configDir.path)
    }

    /// The gateway turn is over: its token ends (new requests refused at once; in-flight ones get the grace, then are cut) and
    /// its shell prefix is removed. Never throws.
    nonisolated func endGatewayTurn(_ g: GatewayTurn) {
        engineGateway?.registry.endTurn(g.token)
        guard g.prefixWritten else { return }
        do {
            try gatewayPrefix.remove(agentId: g.agentId, turnId: g.turnId) { [self] text in log(text) }
        } catch {
            log("the gateway shell prefix of turn \(g.turnId) could not be removed: \(error)")
        }
    }

    /// A gateway turn ended (`agent` as the turn began). Refused for the key or the account behind it, or unanswered, as many times
    /// in a row as the engine's own rules take (`EngineHealth`), its company gets one alert that names the provider, while that
    /// alert is open; a turn that worked answers it.
    nonisolated func noteProviderOutcome(_ provider: String, infra: InfraClass, end: TurnEnd, agent: Agent, now: Date) throws {
        let reason = EngineAlerts.providerTurnsReason(companyId: agent.companyId, provider: provider)
        switch end {
        case .succeeded, .capped: return try store.writer.write { db in try store.resolveEngineAlerts(db, reasons: [reason], now: now) }
        default: break
        }
        guard infra != .none, case .failed(let said, _, _) = end, let company = try store.company(id: agent.companyId),
              agent.consecutiveInfraFailures + 1 >= (infra == .account ? EngineHealth.accountFailuresToHold : EngineHealth.networkFailuresToHold)
        else { return }
        let what: String
        if infra == .account {
            let key = try store.provider(id: provider)?.keySecret ?? "<KEY>"
            what = "refuses the turns of @\(agent.name): its key (\(key)) is not accepted, or the account behind it has no credit. Mend that with "
                + "the provider, or set another key with `brahma secret set \(company.slug) \(key)`"
        } else {
            what = "does not answer the turns of @\(agent.name)"
        }
        try store.alertOwnerWhilePending(companyId: company.id, reason: reason, text: "\(Store.flat(company.name, max: 100)): the provider \(provider) "
                                         + "\(what). Brahma keeps trying, and holds nothing else for it. The last turn said: \(Store.flat(try store.redact(said), max: 200))", now: now)
    }

    /// The turn's auth decided again for `newClass` (a re-selection after the decision changed the model's class): the new
    /// decision when it is the same auth, or when both are the subscription (Task 15 fix-in: an explicit Anthropic route's model
    /// may differ between classes; the route, and so the gated shape, is the same). Nil: the turn is retried.
    nonisolated static func redecided(_ d: DecidedAuth, class newClass: ModelClass) -> DecidedAuth? {
        var again = d.inputs
        again.decisionClass = newClass
        guard case .allow(let auth) = LaunchAuth.decide(again),
              auth == d.auth || (auth.route == .subscription && d.auth.route == .subscription) else { return nil }
        var out = d
        out.auth = auth
        out.decisionClass = newClass
        out.inputs = again
        return out
    }

    /// The model a re-decided subscription turn runs: the new decision's explicit Anthropic route, else the mode policy's own
    /// (never the old class's route).
    nonisolated static func turnModel(policy: String, auth: TurnAuth) -> String { auth.subscriptionModel ?? policy }

    /// The model the gateway serves the decision class with: the route's, or on Anthropic pass-through the class's Claude id.
    nonisolated static func routedModel(_ decided: DecidedAuth) -> (provider: String, model: String?)? {
        guard case .gateway(let provider, let aliases, let passThrough) = decided.auth else { return nil }
        if let r = aliases[decided.decisionClass] { return (r.provider, r.model) }
        return (provider, passThrough ? LaunchAuth.anthropicModel(decided.decisionClass) : nil)
    }
}
