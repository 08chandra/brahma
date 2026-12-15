import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 14: `LaunchAuth.decide`, one test per row of the table and per deny reason, plus the fallback, text-only, canary
/// and no-subscription-path properties.
@Suite(.scratch) struct LaunchAuthTests {
    /// A company and agent, and the inputs every row varies.
    struct Fixture {
        let store: Store
        var company: Company
        let agent: Agent
        static let shape = TurnShape(profile: .sandboxed, kind: .work, mode: .standard, launch: nil, settingsShape: "shape-s",
                                     auth: .subscription)

        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        }

        func route(_ c: ModelClass, _ provider: String, _ model: String, scope: RouteScope = .company) -> ModelRoute {
            ModelRoute(companyId: company.id, scope: scope, subject: scope == .agent ? agent.id : "", modelClass: c.rawValue,
                       provider: provider, model: model)
        }

        func inputs(_ billing: BillingMode, decision: ModelClass = .standard, routes: [ModelRoute] = [], subscriptionOpen: Bool = true,
                    closed: [String: String] = [:], probes: [String: ModelProbeLevel] = [:], unpriced: Set<String> = [],
                    gateway: LaunchDecision<Void> = .allowed, canary: @escaping @Sendable (TurnShape) -> Bool = { _ in true },
                    subscriptionAllowed: Bool = true, unattended: Bool = false) -> LaunchAuthInputs {
            LaunchAuthInputs(
                agent: agent, company: company, billing: billing, decisionClass: decision, routes: routes,
                subscriptionOpen: subscriptionOpen,
                providerOpen: { p in .deny(unless: closed[p]) },
                probeLevel: { p, m in probes["\(p)/\(m)"] },
                priced: { p, m in !unpriced.contains("\(p)/\(m)") },
                gatewayAvailable: gateway, canaryPassed: canary, shape: Self.shape, subscriptionAllowed: subscriptionAllowed,
                unattended: unattended)
        }
    }

    static let sonnet = "claude-sonnet-5-5"
    static let opus = "claude-opus-5-5"

    func openai(_ m: String = "gpt-x") -> ResolvedRoute { ResolvedRoute(provider: "openai", model: m, scope: .company) }

    // MARK: Row 1: another provider, any billing

    @Test func otherProviderRunsThroughTheGatewayInEveryMode() throws {
        let f = try Fixture()
        for billing in BillingMode.allCases {
            let d = LaunchAuth.decide(f.inputs(billing, routes: [f.route(.standard, "openai", "gpt-x")], probes: ["openai/gpt-x": .agent]))
            #expect(d == .allow(.gateway(provider: "openai", aliases: [.standard: openai()], passThrough: false)), "\(billing)")
        }
    }

    @Test func otherProviderDeniesWithTheFirstFailingReason() throws {
        let f = try Fixture()
        let routes = [f.route(.standard, "openai", "gpt-x")]
        let probed = ["openai/gpt-x": ModelProbeLevel.agent]
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, probes: probed, gateway: .deny("the model gateway is not running")))
                == .deny("the model gateway is not running"))
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, closed: ["openai": "openai daily cap reached ($5.00 of $5.00); resets 00:00"],
                                           probes: probed))
                == .deny("openai daily cap reached ($5.00 of $5.00); resets 00:00"))
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, probes: probed, unpriced: ["openai/gpt-x"])).denial?
            .hasPrefix("openai/gpt-x has no price") == true)
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes)) == .deny(LaunchAuth.unprobed("openai", "gpt-x", companySlug: f.company.slug)))
        // R-90b (Ruling 94): the probe command's real form, the company by its slug.
        #expect(LaunchAuth.unprobed("openai", "gpt-x", companySlug: f.company.slug)
            .hasSuffix("(brahma providers probe openai gpt-x --company \(f.company.slug))"))
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, probes: ["openai/gpt-x": .unavailable])).denial?
            .contains("failed its capability probe") == true)
        // The gateway's own unavailability is reported before the provider's.
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, closed: ["openai": "no key"], gateway: .deny("down"))) == .deny("down"))
    }

    // MARK: Rows 2 and 3: an explicit Anthropic route

    @Test func explicitAnthropicRouteOnTheSubscription() throws {
        let f = try Fixture()
        let routes = [f.route(.standard, "anthropic", Self.opus)]
        // The route's model is carried to the turn (`--model <model>`, fix round 1).
        #expect(LaunchAuth.decide(f.inputs(.subscription, routes: routes)) == .allow(.subscription(model: Self.opus)))
        #expect(LaunchAuth.decide(f.inputs(.subscription, routes: routes)).allowed?.subscriptionModel == Self.opus)
        #expect(LaunchAuth.decide(f.inputs(.subscription, routes: routes, subscriptionOpen: false)) == .deny(LaunchAuth.usageGateClosed))
        // Never ignored: a route to a model the subscription does not allow is a deny, not the decision's own model.
        let odd = [f.route(.standard, "anthropic", "claude-mystery-9")]
        #expect(LaunchAuth.decide(f.inputs(.subscription, routes: odd)).denial?.contains("does not allow") == true)
    }

    @Test func explicitAnthropicRouteOnAPIKeyAndFallback() throws {
        let f = try Fixture()
        let routes = [f.route(.standard, "anthropic", Self.opus)]
        let routed = TurnAuth.gateway(provider: "anthropic", aliases: [.standard: ResolvedRoute(provider: "anthropic", model: Self.opus, scope: .company)],
                                      passThrough: true)
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes)) == .allow(routed))
        #expect(LaunchAuth.decide(f.inputs(.fallback, routes: routes)) == .allow(.subscription(model: Self.opus)))
        #expect(LaunchAuth.decide(f.inputs(.fallback, routes: routes, subscriptionOpen: false)) == .allow(routed))
        #expect(LaunchAuth.decide(f.inputs(.apiKey, routes: routes, unpriced: ["anthropic/\(Self.opus)"])).denial?.contains("no price") == true)
    }

    // MARK: Rows 4-6: no route

    @Test func noRouteOnTheSubscription() throws {
        let f = try Fixture()
        #expect(LaunchAuth.decide(f.inputs(.subscription)) == .allow(.subscription(model: nil)))
        #expect(LaunchAuth.decide(f.inputs(.subscription, subscriptionOpen: false)) == .deny("usage gate closed"))
    }

    @Test func noRouteOnAPIKeyIsAnthropicPassThrough() throws {
        let f = try Fixture()
        #expect(LaunchAuth.decide(f.inputs(.apiKey)) == .allow(.gateway(provider: "anthropic", aliases: [:], passThrough: true)))
        // The subscription's state does not matter.
        #expect(LaunchAuth.decide(f.inputs(.apiKey, subscriptionOpen: false, subscriptionAllowed: false)).allowed != nil)
        #expect(LaunchAuth.decide(f.inputs(.apiKey, closed: ["anthropic": "no cap set for anthropic"])) == .deny("no cap set for anthropic"))
        #expect(LaunchAuth.decide(f.inputs(.apiKey, unpriced: ["anthropic/\(Self.sonnet)"])).denial?.contains("no price") == true)
        #expect(LaunchAuth.decide(f.inputs(.apiKey, gateway: .deny("the model gateway is not running")))
                == .deny("the model gateway is not running"))
    }

    @Test func noRouteOnFallback() throws {
        let f = try Fixture()
        #expect(LaunchAuth.decide(f.inputs(.fallback)) == .allow(.subscription(model: nil)))
        #expect(LaunchAuth.decide(f.inputs(.fallback, subscriptionOpen: false))
                == .allow(.gateway(provider: "anthropic", aliases: [:], passThrough: true)))
        let both = LaunchAuth.decide(f.inputs(.fallback, subscriptionOpen: false, closed: ["anthropic": "anthropic daily cap reached"]))
        #expect(both == .deny("usage gate closed; fallback: anthropic daily cap reached"))
    }

    // MARK: Properties

    /// A closed subscription with a route to openai/x for `fast` only and a `deep` decision: the fallback is Anthropic with the
    /// decision's own model, never another provider for any class.
    @Test func fallbackNeverChangesModel() throws {
        let f = try Fixture()
        let d = LaunchAuth.decide(f.inputs(.fallback, decision: .deep, routes: [f.route(.fast, "openai", "x")], subscriptionOpen: false,
                                           probes: ["openai/x": .agent]))
        #expect(d == .allow(.gateway(provider: "anthropic", aliases: [:], passThrough: true)))
        let auth = try #require(d.allowed)
        let grant = try #require(LaunchAuth.grant(auth, turnId: "t", companyId: f.company.id, agentId: f.agent.id,
                                                  itemId: nil, probeLevel: { _, _ in .agent }))
        #expect(grant.aliases.values.allSatisfy { $0.provider == "anthropic" })
        #expect(grant.provider == "anthropic")
        #expect(grant.passThroughFamilies.contains(Self.opus))
    }

    /// A `deep` route to a model probed `textOnly` never runs a turn.
    @Test func textOnlyNeverMain() throws {
        let f = try Fixture()
        for billing in BillingMode.allCases {
            let d = LaunchAuth.decide(f.inputs(billing, decision: .deep, routes: [f.route(.deep, "openai", "x")], probes: ["openai/x": .textOnly]))
            #expect(d.denial?.contains("text-only") == true, "\(billing)")
        }
    }

    /// Other routed classes join a gateway turn's aliases only when probed `agent` or `textOnly`; a `textOnly` one is refused tools.
    @Test func otherClassesJoinOnlyWhenProbed() throws {
        let f = try Fixture()
        let routes = [f.route(.fast, "openai", "small"), f.route(.deep, "groq", "big")]
        let probes: [String: ModelProbeLevel] = ["openai/small": .textOnly]
        let d = LaunchAuth.decide(f.inputs(.apiKey, routes: routes, probes: probes))
        guard case .gateway(let provider, let aliases, let passThrough)? = d.allowed else {
            Issue.record("not a gateway turn: \(d)"); return
        }
        #expect(provider == "anthropic" && passThrough)
        #expect(aliases == [.fast: ResolvedRoute(provider: "openai", model: "small", scope: .company)], "groq/big is unprobed")
        let auth = try #require(d.allowed)
        let grant = try #require(LaunchAuth.grant(auth, turnId: "t", companyId: f.company.id, agentId: f.agent.id,
                                                  itemId: "i1", probeLevel: { p, m in probes["\(p)/\(m)"] }))
        #expect(grant.aliases == ["brahma-fast": TurnGrant.RoutedTarget(provider: "openai", model: "small")])
        #expect(grant.textOnlyModels == ["small"])
        #expect(grant.serverTools.isEmpty)
        #expect(grant.itemId == "i1")
    }

    @Test func providerPolicyTurnsTheSubscriptionOff() throws {
        let f = try Fixture()
        #expect(LaunchAuth.decide(f.inputs(.subscription, subscriptionAllowed: false)) == .deny(LaunchAuth.policyOff))
        #expect(LaunchAuth.decide(f.inputs(.subscription, routes: [f.route(.standard, "anthropic", Self.opus)], subscriptionAllowed: false))
                == .deny(LaunchAuth.policyOff))
        // Fallback goes to the key instead.
        #expect(LaunchAuth.decide(f.inputs(.fallback, subscriptionAllowed: false))
                == .allow(.gateway(provider: "anthropic", aliases: [:], passThrough: true)))
    }

    @Test func unattendedSubscriptionNeedsTheOptIn() throws {
        var f = try Fixture()
        #expect(LaunchAuth.decide(f.inputs(.subscription, unattended: true)).denial?.contains("unattended runs need an API key") == true)
        #expect(LaunchAuth.decide(f.inputs(.subscription, unattended: false)) == .allow(.subscription(model: nil)))
        try f.store.setUnattendedSubscription(true, companyId: f.company.id)
        f.company = try #require(try f.store.company(id: f.company.id))
        #expect(LaunchAuth.decide(f.inputs(.subscription, unattended: true)) == .allow(.subscription(model: nil)))
        // A key-billed turn never needs the opt-in.
        #expect(LaunchAuth.decide(f.inputs(.apiKey, unattended: true)).allowed != nil)
    }

    /// A gateway result whose `+gateway` shape has not passed its canary is a deny; the subscription is not asked about it.
    @Test func gatewayShapeHeldUntilCanaryPassed() throws {
        let f = try Fixture()
        let asked = Asked()
        let held = LaunchAuth.decide(f.inputs(.apiKey, canary: { asked.add($0); return false }))
        let gatewayShape = { var s = Fixture.shape; s.auth = .gateway; return s }()
        #expect(held == .deny("canary for \(Fixture.shape.settingsShape)+gateway not passed yet"))
        #expect(held == .deny(LaunchAuth.canaryPending(gatewayShape)))
        #expect(asked.shapes == [gatewayShape])
        #expect(LaunchAuth.decide(f.inputs(.apiKey, canary: { $0 == gatewayShape })).allowed != nil)
        let sub = Asked()
        #expect(LaunchAuth.decide(f.inputs(.subscription, canary: { sub.add($0); return false })) == .allow(.subscription(model: nil)))
        #expect(sub.shapes.isEmpty)
    }

    /// Every gateway result compiles to a launch with the base URL and the turn's token, the claude proxy (never the owner's own
    /// proxy) in every proxy variable, the isolated config dir and no non-essential traffic; no owner login reaches it.
    @Test func gatewayTurnHasNoSubscriptionPath() throws {
        let f = try Fixture()
        let world = try GoldenWorld()
        let results: [LaunchDecision<TurnAuth>] = [
            LaunchAuth.decide(f.inputs(.apiKey)),
            LaunchAuth.decide(f.inputs(.fallback, subscriptionOpen: false)),
            LaunchAuth.decide(f.inputs(.subscription, routes: [f.route(.standard, "openai", "gpt-x")], probes: ["openai/gpt-x": .agent])),
            LaunchAuth.decide(f.inputs(.apiKey, decision: .deep, routes: [f.route(.deep, "anthropic", Self.opus), f.route(.fast, "openai", "s")],
                                       probes: ["openai/s": .agent])),
        ]
        let ownerProxy = "http://owner-proxy.example:3128"
        var owner = world.ambientAuthEnvironment
        for name in ClaudeGatewayCompile.proxyNames { owner[name] = ownerProxy }
        for decision in results {
            let auth = try #require(decision.allowed, "\(decision)")
            let template = world.gatewayLaunch()
            let launch = try #require(LaunchAuth.launch(auth, baseURL: template.baseURL, token: GatewayToken.mint(),
                                                        claudeProxy: template.claudeProxy, configDir: template.configDir))
            var r = try world.request(ParityShapes.ambientAuthCell)
            r.gateway = launch
            let spec = try ClaudeRuntime(baseEnvironment: owner, userHome: world.userHome).compile(r, RuntimeProbe(runtime: RuntimeCatalog.claude))
            #expect(spec.environment["ANTHROPIC_BASE_URL"] == launch.baseURL)
            #expect(spec.environment["ANTHROPIC_API_KEY"] == launch.token.value)
            for name in ClaudeGatewayCompile.proxyNames {
                #expect(spec.environment[name] == launch.claudeProxy, "\(name)")
                #expect(spec.environment[name] != ownerProxy, "\(name)")
            }
            #expect(spec.environment["CLAUDE_CONFIG_DIR"] == launch.configDir)
            #expect(spec.environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] == "1")
            #expect(spec.environment["CLAUDE_CODE_OAUTH_TOKEN"] == nil)
            #expect(spec.environment["ANTHROPIC_AUTH_TOKEN"] == nil)
            #expect(!spec.arguments.contains { $0.contains(launch.token.value) })
        }
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [TurnShape] = []
        func add(_ s: TurnShape) { lock.withLock { list.append(s) } }
        var shapes: [TurnShape] { lock.withLock { list } }
    }

    /// Fix round 1: what holds a refused turn is told apart by type, not by its wording — a fallback prefixes its subscription
    /// reason, and the canary or the probe must still be recognised.
    @Test func heldByCanaryAndProbeAreTyped() throws {
        let f = try Fixture()
        let fallbackHeld = f.inputs(.fallback, subscriptionOpen: false, canary: { _ in false })
        #expect(LaunchAuth.decide(fallbackHeld).denial?.hasPrefix("usage gate closed; fallback: canary for ") == true)
        let shape = try #require(LaunchAuth.heldByCanary(fallbackHeld))
        #expect(shape.auth == .gateway && shape.key == Fixture.shape.key + "+gateway")
        #expect(LaunchAuth.heldByCanary(f.inputs(.apiKey, canary: { _ in false })) != nil)
        // Held by something else too (a cap): not the canary's to answer; and an allowed turn is held by nothing.
        #expect(LaunchAuth.heldByCanary(f.inputs(.apiKey, closed: ["anthropic": "cap"], canary: { _ in false })) == nil)
        #expect(LaunchAuth.heldByCanary(f.inputs(.apiKey)) == nil)
        // The probe: an unprobed route, alone or behind the fallback's prefix; never while a cap holds the provider.
        let routes = [f.route(.standard, "openai", "gpt-x")]
        #expect(LaunchAuth.heldByProbe(f.inputs(.fallback, routes: routes, subscriptionOpen: false))! == ("openai", "gpt-x"))
        #expect(LaunchAuth.heldByProbe(f.inputs(.apiKey, routes: routes, canary: { _ in false }))! == ("openai", "gpt-x"))
        #expect(LaunchAuth.heldByProbe(f.inputs(.apiKey, routes: routes, closed: ["openai": "cap"])) == nil)
        #expect(LaunchAuth.heldByProbe(f.inputs(.apiKey, routes: routes, probes: ["openai/gpt-x": .textOnly])) == nil)
    }

    /// Task 15 fix-in (T14 minor): a re-selection that changes the model's class after the auth was decided. Subscription to
    /// subscription is adopted with the new class's routed model (it used to be retried forever); the same auth is adopted; a
    /// change of route is retried (nil).
    @Test func redecidedSubscriptionIsAdopted() throws {
        let f = try Fixture()
        let routes = [f.route(.deep, "anthropic", Self.opus), f.route(.fast, "openai", "gpt-x")]
        let inputs = f.inputs(.subscription, decision: .standard, routes: routes, probes: ["openai/gpt-x": .agent])
        let first = try #require(LaunchAuth.decide(inputs).allowed)
        #expect(first == .subscription(model: nil))
        let decided = DecidedAuth(auth: first, decisionClass: .standard, inputs: inputs, probeLevels: [:])
        let deep = try #require(Orchestrator.redecided(decided, class: .deep))
        #expect(deep.auth == .subscription(model: Self.opus), "the deep class's route is applied")
        #expect(deep.decisionClass == .deep && deep.inputs.decisionClass == .deep)
        let back = try #require(Orchestrator.redecided(deep, class: .standard))
        #expect(back.auth == .subscription(model: nil), "and dropped again for a class with no route")
        #expect(Orchestrator.redecided(decided, class: .fast) == nil, "subscription to gateway: retried")
        #expect(Orchestrator.redecided(decided, class: .standard)?.auth == first, "the same auth")
        // The launch then runs the new decision's route, or the policy's own model when the new class has none.
        #expect(Orchestrator.turnModel(policy: "opus", auth: deep.auth) == Self.opus)
        #expect(Orchestrator.turnModel(policy: "sonnet", auth: back.auth) == "sonnet", "never the old class's route")
    }
}
