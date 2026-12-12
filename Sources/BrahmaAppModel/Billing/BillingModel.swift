import Foundation
import Observation
import BrahmaCore

/// Plan X1 Task 18: Company › Settings › BILLING (the mode, per-provider caps and spend) and MODELS (the routes and the probe
/// results), Budget › PACING (the owner-wide presets) and the agent inspector's MODEL row. Every write is the CLI's own call
/// (`BillingSettings`), so the app validates and refuses with the CLI's words; every read runs off the main actor.
///
/// Every company- or provider-derived string it shows (provider ids, model ids, probe details, refusals) is gated against the
/// company's stored secret values when it is read (`GlobalSearch.TextGate`; values unreadable: every such string withheld),
/// and only the gated strings are kept: the model never holds a value, and a provider key is only ever "set" or "not set".
@MainActor @Observable
public final class BillingModel {
    /// A string that held a stored value (or could not be checked).
    public nonisolated static let withheld = "(withheld)"
    /// A class with no route.
    /// The read failed (shown in place of the panels' rows).
    public nonisolated static let unreadable = "Billing could not be read."
    public nonisolated static let runtimeDefault = "runtime default"
    /// Ruling 7(a): the subscription is labelled everywhere (`brahma billing`'s words).
    public nonisolated static let personalMode = BillingSettings.personalMode
    /// Ruling 7c: what the subscription plans include.
    public nonisolated static let onboarding = BillingSettings.onboarding

    public private(set) var mode: BillingMode = .subscription
    public private(set) var caps: [String: ProviderCaps] = [:]
    public private(set) var spend: [String: (day: Double, month: Double)] = [:]
    /// The company's routes as stored (the panel's writes act on them); shown through `routeRows`.
    public private(set) var routes: [ModelRoute] = []
    /// Every probe record, its model id and step details gated.
    public private(set) var probes: [ModelProbeRecord] = []
    public private(set) var preset: PacingPresetName = .conservative
    /// X1-53: the panel a write belongs to; each shows only its own last refusal.
    public enum Pane: String, Sendable, CaseIterable { case billing, models, pacing }
    /// Each panel's last refusal (the CLI's words), gated.
    public private(set) var errors: [Pane: String] = [:]
    /// The read failed (`unreadable`): shown on every panel.
    public private(set) var readError: String?

    /// `Acme: billing subscription (personal mode: …)`.
    public private(set) var modeLine = ""
    /// `provider policy: subscription turns on`.
    public private(set) var policyLine = ""
    public private(set) var capRows: [CapRow] = []
    public private(set) var routeRows: [RouteRow] = []
    public private(set) var probeRows: [ProbeRow] = []
    /// Agent id → its MODEL row: the resolved route per class with its scope and probe level.
    public private(set) var agentRoutes: [String: [AgentRouteLine]] = [:]
    /// Budget's PROVIDER SPEND rows (`BudgetModel.providerSpendRows`), gated.
    public private(set) var spendRows: [BudgetModel.ProviderSpendRow] = []
    public private(set) var presets: [PresetCard] = []
    /// The roles and live agents a route may name (the MODELS form's pickers): (subject, label).
    public private(set) var roleChoices: [String] = []
    public private(set) var agentChoices: [(id: String, label: String)] = []

    public var companyId: String? {
        didSet { if companyId != oldValue { clear() } }
    }

    @ObservationIgnored private let store: Store
    /// The vault the company's stored values are read from for the gate (the app's `secretVault`).
    @ObservationIgnored private let vault: any SecretVault
    @ObservationIgnored private let clock: @Sendable () -> Date
    /// The owner principal every write takes (X1-49, as `AccessModel`'s); nil: each write refuses with the generic text.
    @ObservationIgnored public var owner: OwnerPrincipal?
    /// Runs after a write (the app model's snapshot refresh).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?
    @ObservationIgnored private var generation = 0

    public struct CapRow: Equatable, Sendable, Identifiable {
        public var id: String { provider }
        public var provider: String
        /// "set", "not set", "test key (refused)", or "no key" for a provider with no key secret. Never the value.
        public var key: String
        /// `$5.00/day · $100.00/month`, or `no caps (refused)`.
        public var caps: String
        public var today: String
        public var month: String
    }

    public struct RouteRow: Equatable, Sendable, Identifiable {
        public var id: String { "\(route.scope.rawValue)|\(route.subject)|\(route.modelClass)" }
        public var route: ModelRoute
        /// `company`, `role engineer` or `@eng-1`.
        public var scope: String
        public var modelClass: String
        /// `provider/model`, gated.
        public var target: String
    }

    public struct ProbeStep: Equatable, Sendable {
        public var text: String
        public var passed: Bool
        public var detail: String
    }

    public struct ProbeRow: Equatable, Sendable, Identifiable {
        /// X1-53: the record's position in the read (unique per probe record: two records of one model on one day differ).
        public var id: Int
        public var target: String
        public var level: String
        public var steps: [ProbeStep]
        public var date: String
    }

    public struct AgentRouteLine: Equatable, Sendable {
        public var modelClass: String
        /// `provider/model` (gated), or `runtimeDefault`.
        public var target: String
        /// `agent`, `role engineer`, `company`; "" for the runtime default.
        public var scope: String
        /// The probe level of the routed model, `not probed`, or "" for the runtime default.
        public var probe: String
    }

    public struct PresetCard: Equatable, Sendable, Identifiable {
        public var id: String { name.rawValue }
        public var name: PacingPresetName
        public var lines: [String]
        public var current: Bool
        /// `full`'s terms reminder.
        public var reminder: String?
    }

    public init(store: Store, secretVault: any SecretVault, owner: OwnerPrincipal?, clock: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.owner = owner
        self.vault = secretVault
        self.clock = clock
    }

    /// X1-48: how many views now show this model's rows (BILLING/MODELS, Budget, an agent's MODEL row); while any does, the app
    /// model's tick rereads it (spend and probes move without a write here).
    @ObservationIgnored public private(set) var viewers = 0
    public var isShown: Bool { viewers > 0 }
    public func appeared() { viewers += 1 }
    public func disappeared() { viewers = max(0, viewers - 1) }

    /// What `pane` shows under its form: the read's failure, else its own last refusal.
    public func error(_ pane: Pane) -> String? { readError ?? errors[pane] }

    /// The current preset's lines (`brahma settings pacing`).
    public var currentLines: [String] { presets.first { $0.current }?.lines ?? [] }

    // MARK: Reads

    private struct Read: Sendable {
        var mode: BillingMode
        var caps: [String: ProviderCaps]
        var spend: [String: Spend]
        var routes: [ModelRoute]
        var probes: [ModelProbeRecord]
        var preset: PacingPresetName
        var modeLine: String
        var policyLine: String
        var capRows: [CapRow]
        var routeRows: [RouteRow]
        var probeRows: [ProbeRow]
        var agentRoutes: [String: [AgentRouteLine]]
        var spendRows: [BudgetModel.ProviderSpendRow]
        var presets: [PresetCard]
        var roles: [String]
        var agents: [Choice]
        var errors: [Pane: String]
    }

    private struct Spend: Sendable { var day: Double; var month: Double }
    private struct Choice: Sendable { var id: String; var label: String }

    /// Rereads everything shown; each panel keeps its last refusal, gated again with the read's values.
    public func reload() async { await reload(errors: errors) }

    /// Rereads, showing `errors` (each panel's refusal, one perhaps just made), gated with the same read's values.
    private func reload(errors raw: [Pane: String]) async {
        guard let companyId else { clear(); return }
        generation += 1
        let gen = generation
        let (store, vault, now) = (self.store, self.vault, clock())
        do {
            let read = try await Task.detached { try Self.read(store: store, vault: vault, companyId: companyId, now: now, errors: raw) }.value
            guard gen == generation, companyId == self.companyId else { return }
            mode = read.mode
            caps = read.caps
            spend = read.spend.mapValues { (day: $0.day, month: $0.month) }
            routes = read.routes
            probes = read.probes
            preset = read.preset
            modeLine = read.modeLine
            policyLine = read.policyLine
            capRows = read.capRows
            routeRows = read.routeRows
            probeRows = read.probeRows
            agentRoutes = read.agentRoutes
            spendRows = read.spendRows
            presets = read.presets
            roleChoices = read.roles
            agentChoices = read.agents.map { (id: $0.id, label: $0.label) }
            errors = read.errors
            readError = nil
        } catch {
            guard gen == generation else { return }
            readError = Self.unreadable
            errors = raw.mapValues { _ in Self.withheld }   // not gated: never shown as written
        }
    }

    private func clear() {
        mode = .subscription; caps = [:]; spend = [:]; routes = []; probes = []
        modeLine = ""; policyLine = ""; capRows = []; routeRows = []; probeRows = []; agentRoutes = [:]; spendRows = []
        presets = []; roleChoices = []; agentChoices = []; errors = [:]; readError = nil
    }

    private nonisolated static func read(store: Store, vault: any SecretVault, companyId: String, now: Date, errors: [Pane: String]) throws -> Read {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        // The values the strings are gated against; unreadable: every derived string withheld.
        let gate = (try? store.knownSecretValues(companyId: companyId, vault: vault)).map { GlobalSearch.TextGate(knownValues: $0) }
        func shown(_ s: String, max: Int = 200) -> String { gate?.final(s, max: max) ?? withheld }

        let providers = try store.providers()
        let secrets = try store.secrets(companyId: companyId)
        var caps: [String: ProviderCaps] = [:]
        var spend: [String: Spend] = [:]
        var capRows: [CapRow] = []
        for p in providers {
            let c = try store.providerCaps(companyId: companyId, provider: p.id)
            let day = try store.spend(companyId: companyId, provider: p.id, period: .day, now: now)
            let month = try store.spend(companyId: companyId, provider: p.id, period: .month, now: now)
            if let c { caps[p.id] = c }
            spend[p.id] = Spend(day: day, month: month)
            let key: String
            if let name = p.keySecret {
                switch secrets.first(where: { $0.name == name }) {
                case nil: key = "not set"
                case let s? where s.isTest: key = "test key (refused)"
                case .some: key = "set"
                }
            } else {
                key = "no key"
            }
            capRows.append(CapRow(provider: shown(p.id, max: 64), key: key,
                                  caps: c.map { "\(BudgetModel.money($0.dailyUSD))/day · \(BudgetModel.money($0.monthlyUSD))/month" } ?? "no caps (refused)",
                                  today: BudgetModel.money(day), month: BudgetModel.money(month)))
        }

        let agents = try store.agents(companyId: companyId)
        let routes = try store.routes(companyId: companyId)
        func scopeLabel(_ scope: RouteScope, _ subject: String) -> String {
            switch scope {
            case .company: "company"
            case .role: shown("role \(subject)", max: 80)
            case .agent: shown("@" + (agents.first { $0.id == subject }?.name ?? subject), max: 80)
            }
        }
        let routeRows = routes.map {
            RouteRow(route: $0, scope: scopeLabel($0.scope, $0.subject), modelClass: shown($0.modelClass, max: 32),
                     target: shown("\($0.provider)/\($0.model)"))
        }

        let records = try store.probeRecords()
        let zone = store.ownerTimeZone()
        let day = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: zone).year().month().day()
        let probes = records.map { r -> ModelProbeRecord in
            var g = r
            g.provider = shown(r.provider, max: 64); g.model = shown(r.model)
            g.steps = r.steps.map { ProbeStepResult(step: shown($0.step, max: 40), passed: $0.passed, score: shown($0.score, max: 20),
                                                    detail: shown($0.detail, max: 400)) }
            return g
        }
        let probeRows = zip(records, probes).enumerated().map { index, pair in
            let (raw, g) = pair
            return ProbeRow(id: index, target: shown("\(raw.provider)/\(raw.model)"), level: raw.level.rawValue,
                     steps: g.steps.map { ProbeStep(text: "\($0.step) \($0.score)", passed: $0.passed, detail: $0.detail) },
                     date: raw.probedAt.formatted(day))
        }
        // The newest record per (provider, model) gives the MODEL row's level.
        var level: [String: ModelProbeLevel] = [:]
        for r in records.sorted(by: { $0.probedAt < $1.probedAt }) { level["\(r.provider)/\(r.model)"] = r.level }

        var agentRoutes: [String: [AgentRouteLine]] = [:]
        for a in agents where a.state != .killed {
            agentRoutes[a.id] = ModelClass.allCases.map { cls in
                guard let r = RouteResolver.resolve(agent: a, class: cls, routes: routes) else {
                    return AgentRouteLine(modelClass: cls.rawValue, target: runtimeDefault, scope: "", probe: "")
                }
                let scope = r.scope == .role ? shown("role \(a.actingRole ?? a.role)", max: 80) : r.scope.rawValue
                return AgentRouteLine(modelClass: cls.rawValue, target: shown("\(r.provider)/\(r.model)"), scope: scope,
                                      probe: level["\(r.provider)/\(r.model)"]?.rawValue ?? "not probed")
            }
        }

        let spendRows = try BudgetModel.providerSpendRows(store: store, companyId: companyId, now: now).map {
            BudgetModel.ProviderSpendRow(provider: shown($0.provider, max: 64), today: shown($0.today), month: shown($0.month),
                                         closed: $0.closed.map { shown($0, max: 400) })
        }

        let preset = try store.pacingPreset()
        let reserve = 1 - store.weeklyShare()
        let presets = PacingPresetName.allCases.map { name in
            PresetCard(name: name, lines: PacingPreset.named(name).lines(ownerReserve: reserve, planTier: store.planTier(), timeZone: zone),
                       current: name == preset, reminder: name == .full ? PacingPreset.fullReminder : nil)
        }

        var modeLine = "\(company.name): billing \(company.billingMode.rawValue)"
        if company.billingMode == .subscription { modeLine += " (\(personalMode))" }
        var roles = Set(agents.filter { $0.state != .killed }.map(\.role))
        if let pack = store.catalog.pack(company.packId) { roles.formUnion(pack.roles.map(\.id)) }

        let allowed = try store.subscriptionAllowed()
        return Read(mode: company.billingMode, caps: caps, spend: spend, routes: routes, probes: probes, preset: preset,
                    modeLine: shown(modeLine, max: 400),
                    policyLine: "provider policy: subscription turns \(allowed ? "on" : "off")",
                    capRows: capRows, routeRows: routeRows, probeRows: probeRows, agentRoutes: agentRoutes, spendRows: spendRows,
                    presets: presets, roles: roles.sorted().map { shown($0, max: 64) },
                    agents: agents.filter { $0.state != .killed }.map { Choice(id: $0.id, label: shown("@" + $0.name, max: 80)) },
                    errors: errors.mapValues { shown($0, max: 400) })
    }

    // MARK: Writes (the CLI's calls)

    /// `brahma billing <co> <mode> [--monthly-cap] [--daily-cap]`.
    public func setMode(_ mode: BillingMode, monthlyCap: Double?, dailyCap: Double?) async {
        await write(.billing) { store, c in try BillingSettings.setMode(store, c, mode: mode, monthlyCap: monthlyCap, dailyCap: dailyCap) }
    }

    /// `brahma billing <co> caps <provider> --monthly-cap <usd> [--daily-cap <usd>]`.
    public func setCaps(provider: String, monthly: Double, daily: Double?) async {
        await write(.billing) { store, c in try BillingSettings.setCaps(store, c, provider: provider, monthly: monthly, daily: daily) }
    }

    /// Sets a route and queues its probe (`brahma company models` / `brahma agent model`).
    public func setRoute(_ route: ModelRoute) async {
        await write(.models) { store, _ in try BillingSettings.setRoute(store, route) }
    }

    /// The MODELS form: `target` is `<provider>/<model>`, parsed as the CLI parses it.
    public func setRoute(scope: RouteScope, subject: String, modelClass: ModelClass, target: String) async {
        guard let companyId else { return }
        let text = target.trimmingCharacters(in: .whitespacesAndNewlines)
        await write(.models) { store, _ in
            let (provider, model) = try BillingSettings.splitTarget(text)
            try BillingSettings.setRoute(store, ModelRoute(companyId: companyId, scope: scope, subject: subject, modelClass: modelClass.rawValue,
                                                           provider: provider, model: model))
        }
    }

    /// Removes one route (`<class>=inherit` for an agent; the class's route of a role or the company).
    public func clearRoute(_ route: ModelRoute) async {
        await write(.models) { store, _ in
            try store.clearRoute(companyId: route.companyId, scope: route.scope, subject: route.subject, modelClass: route.modelClass)
        }
    }

    /// `brahma settings pacing <preset>` (owner-wide).
    public func setPreset(_ name: PacingPresetName) async {
        await write(.pacing) { store, _ in try BillingSettings.setPacing(store, name) }
    }

    private func write(_ pane: Pane, _ body: @escaping @Sendable (Store, Company) throws -> Void) async {
        guard let companyId else { return }
        let (store, owner) = (self.store, self.owner)
        var refusal: String?
        do {
            try await Task.detached {
                _ = try store.requireOwner(owner)   // X1-49: no principal, no owner write (before any Store write)
                guard let c = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
                try body(store, c)
            }.value
        } catch SettingsError.invalid(let why) {
            refusal = why
        } catch let e as WorkError {
            refusal = e.message
        } catch {
            refusal = "\(error)"
        }
        var shown = errors
        shown[pane] = refusal   // a good write clears its panel's refusal; the others keep theirs
        await reload(errors: shown)
        if refusal == nil { await afterChange?() }
    }
}
