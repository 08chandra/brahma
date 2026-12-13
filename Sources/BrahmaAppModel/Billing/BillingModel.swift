import Foundation
import Observation
import BrahmaCore

/// Plan X1 Task 18: Company › Settings › BILLING (the mode, per-provider caps and spend) and MODELS (the routes and the probe
/// results), Budget › PACING (the owner-wide presets) and the agent inspector's MODEL row. Every write is the CLI's own call
/// (`BillingSettings`), so the app validates and refuses with the CLI's words; every read runs off the main actor.
///
/// Plan G over X1: every company- or provider-derived string it shows (provider ids, model ids, probe details, refusals) is
/// held raw and drawn only as `Shown`, through the company's observed `DisplayGate` at render (the `…(_ gate:)` projections):
/// a value stored after a read redraws withheld at once, and while the values can't be read every such string is withheld.
/// The model never reads a stored value itself. The only raw values a view holds are picker tags, as `EntityID`s, never drawn
/// (X1-52); a provider key is only ever "set" or "not set". The stored routes the MODELS rows act on are kept privately (X1-50).
@MainActor @Observable
public final class BillingModel {
    /// A string that held a stored value (or could not be checked): `RefBodies.withheldLine`.
    public nonisolated static let withheld = RefBodies.withheldLine
    /// The read failed (shown in place of the panels' rows).
    public nonisolated static let unreadable: Shown = .engine("Billing could not be read.")
    public nonisolated static let runtimeDefault: Shown = .engine("runtime default")
    /// Ruling 7(a): the subscription is labelled everywhere (`brahma billing`'s words; `BillingSettings.personalMode`).
    public nonisolated static let personalMode: Shown = .engine("personal mode: conservative pacing, capped concurrency; unattended runs should use an API key")
    /// Ruling 7c: what the subscription plans include (`BillingSettings.onboarding`).
    public nonisolated static let onboarding: Shown = .engine("Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits.")
    /// `PacingPreset.fullReminder`, as drawn.
    public nonisolated static let fullReminder: Shown = .engine("Full pacing uses as much of your plan as Brahma can. Check Anthropic's usage policy: https://www.anthropic.com/legal/aup")

    public private(set) var mode: BillingMode = .subscription
    /// X1-50: the company's routes as stored, row for row with `routes` (`clearRoute` acts on them). Private: the views read
    /// only the drawn rows.
    private var rawRoutes: [ModelRoute] = []
    public private(set) var preset: PacingPresetName = .conservative
    /// X1-53: the panel a write belongs to; each shows only its own last refusal.
    public enum Pane: String, Sendable, CaseIterable { case billing, models, pacing }
    /// Each panel's last refusal (the CLI's words), raw (drawn by `shownError(_:gate:)`).
    private(set) var errors: [Pane: String] = [:]
    /// The read failed (`unreadable`): shown on every panel.
    private(set) var readFailed = false

    /// `Acme: billing subscription (personal mode: …)`, raw.
    private(set) var modeLine = ""
    /// `provider policy: subscription turns on`, raw.
    private(set) var policyLine = ""
    private(set) var caps: [RawCap] = []
    private(set) var routes: [RawRoute] = []
    private(set) var probes: [RawProbe] = []
    /// Agent id → its MODEL row: the resolved route per class with its scope and probe level, raw.
    private(set) var agentLines: [String: [RawAgentRoute]] = [:]
    /// Budget's PROVIDER SPEND rows (`BudgetModel.providerSpendRows`), raw.
    private(set) var rawSpendRows: [BudgetModel.ProviderSpendRow] = []
    private(set) var presetCards: [RawPreset] = []
    /// The roles and live agents a route may name (the MODELS form's pickers): X1-52: the raw role name or agent id is the
    /// picker's tag (written as the route's subject), the label drawn through the gate; a role outside `isRoleName` is left out.
    private(set) var roles: [String] = []
    private(set) var agents: [(id: String, name: String)] = []

    var companyId: String? {
        didSet { if companyId != oldValue { clear() } }
    }

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let clock: @Sendable () -> Date
    /// The owner principal every write takes (X1-49, as `AccessModel`'s); nil: each write refuses with the generic text.
    @ObservationIgnored public var owner: OwnerPrincipal?
    /// Runs after a write (the app model's snapshot refresh).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?
    @ObservationIgnored private var generation = 0
    /// How many rereads this model made (tests).
    @ObservationIgnored private(set) var reads = 0

    // MARK: Raw rows (internal: a view draws the projections below)

    struct RawCap: Equatable, Sendable {
        var providerId: String
        /// "set", "not set", "test key (refused)", or "no key" for a provider with no key secret. Never the value.
        var key: String
        /// `$5.00/day · $100.00/month`, or `no caps (refused)`.
        var caps: String
        var today: String
        var month: String
    }

    struct RawRoute: Equatable, Sendable {
        /// `company`, `role engineer` or `@eng-1`.
        var scope: String
        var modelClass: String
        /// `provider/model`.
        var target: String
    }

    struct RawProbeStep: Equatable, Sendable {
        var text: String
        var passed: Bool
        var detail: String
    }

    struct RawProbe: Equatable, Sendable {
        var target: String
        var level: ModelProbeLevel
        var steps: [RawProbeStep]
        var date: String
    }

    struct RawAgentRoute: Equatable, Sendable {
        var modelClass: ModelClass
        /// `provider/model`; nil: the runtime default.
        var target: String?
        /// `agent`, `role engineer`, `company`; nil for the runtime default.
        var scope: String?
        /// The probe level of the routed model; nil: not probed (or the runtime default).
        var probe: ModelProbeLevel?
    }

    struct RawPreset: Equatable, Sendable {
        var name: PacingPresetName
        var lines: [String]
        var current: Bool
    }

    // MARK: Drawn rows (Plan G: every company- or provider-derived field a gated line)

    public struct CapRow: Equatable, Sendable, Identifiable {
        /// X1-52: the provider's id as stored (`Provider.isValidId`), the caps picker's tag; never drawn.
        public var id: EntityID
        /// The id as drawn.
        public var provider: Shown
        /// `Key set`, `Key not set`, … (never the value).
        public var key: Shown
        /// The key is set (the chip's tone).
        public var keySet: Bool
        /// `$5.00/day · $100.00/month`, or `no caps (refused)`.
        public var caps: Shown
        public var today: Shown
        public var month: Shown
    }

    public struct RouteRow: Equatable, Sendable, Identifiable {
        /// The row's position in the read (X1-50: no raw route on the public surface).
        public var id: Int
        /// The read the row was drawn from (`clearRoute` refuses a row of an older read).
        let read: Int
        /// `company`, `role engineer` or `@eng-1`.
        public var scope: Shown
        public var modelClass: Shown
        /// `provider/model`.
        public var target: Shown
    }

    public struct ProbeStep: Equatable, Sendable {
        public var text: Shown
        public var passed: Bool
        public var detail: Shown
    }

    public struct ProbeRow: Equatable, Sendable, Identifiable {
        /// X1-53: the record's position in the read (unique per probe record: two records of one model on one day differ).
        public var id: Int
        public var target: Shown
        public var level: ModelProbeLevel
        public var levelLabel: Shown
        public var steps: [ProbeStep]
        public var date: Shown
    }

    public struct AgentRouteLine: Equatable, Sendable {
        public var modelClass: Shown
        /// `provider/model`, or `runtimeDefault`.
        public var target: Shown
        /// `<scope> · <probe level>` (gated whole); nil for the runtime default.
        public var scopeLine: Shown?
        /// The routed model passed the agent probe (the scope line's tone).
        public var probedAgent: Bool
    }

    public struct PresetCard: Equatable, Sendable, Identifiable {
        public var id: PacingPresetName { name }
        public var name: PacingPresetName
        public var lines: [Shown]
        public var current: Bool
        /// `full`'s terms reminder.
        public var reminder: Shown?
    }

    public init(store: Store, owner: OwnerPrincipal?, clock: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.owner = owner
        self.clock = clock
    }

    /// X1-48: how many views now show this model's rows (BILLING/MODELS, Budget, an agent's MODEL row); while any does, the app
    /// model's tick rereads it (spend and probes move without a write here).
    @ObservationIgnored public private(set) var viewers = 0
    public var isShown: Bool { viewers > 0 }
    public func appeared() { viewers += 1 }
    public func disappeared() { viewers = max(0, viewers - 1) }
    /// T18 re-review minor 3: a model made in place of `old` (the store reopened after a restore) keeps the views that show it.
    func adoptViewers(of old: BillingModel) { viewers = old.viewers }

    /// The read failed: every panel says so.
    public var isUnread: Bool { readFailed }

    /// What `pane` shows under its form, raw: the read's failure, else its own last refusal.
    func error(_ pane: Pane) -> String? { readFailed ? "Billing could not be read." : errors[pane] }

    /// What `pane` shows under its form, drawn through `gate`: the read's failure (engine words), else its own last refusal.
    public func shownError(_ pane: Pane, gate: DisplayGate) -> Shown? {
        if readFailed { return Self.unreadable }
        return errors[pane].map { gate.line($0, max: 400) }
    }

    /// The panel has a refusal to show (a view's decision; never drawn).
    public func hasError(_ pane: Pane) -> Bool { readFailed || errors[pane] != nil }

    // MARK: Projections

    public func modeLine(_ gate: DisplayGate) -> Shown { gate.line(modeLine, max: 400) }
    public func policyLine(_ gate: DisplayGate) -> Shown { gate.line(policyLine, max: 400) }

    public func capRows(_ gate: DisplayGate) -> [CapRow] {
        caps.map { c in
            CapRow(id: EntityID(c.providerId), provider: gate.line(c.providerId, max: 64), key: gate.line("Key " + c.key, max: 64),
                   keySet: c.key == "set", caps: gate.line(c.caps), today: gate.line(c.today), month: gate.line(c.month))
        }
    }

    public func routeRows(_ gate: DisplayGate) -> [RouteRow] {
        routes.enumerated().map { index, r in
            RouteRow(id: index, read: reads, scope: gate.line(r.scope, max: 80), modelClass: gate.line(r.modelClass, max: 32),
                     target: gate.line(r.target))
        }
    }

    public func probeRows(_ gate: DisplayGate) -> [ProbeRow] {
        probes.enumerated().map { index, p in
            ProbeRow(id: index, target: gate.line(p.target), level: p.level, levelLabel: p.level.shownTitle,
                     steps: p.steps.map { ProbeStep(text: gate.line($0.text, max: 64), passed: $0.passed, detail: gate.line($0.detail, max: 400)) },
                     date: gate.line(p.date, max: 32))
        }
    }

    /// The agent inspector's MODEL row of agent `agentId`, as drawn.
    public func agentRoutes(_ agentId: String, gate: DisplayGate) -> [AgentRouteLine] {
        (agentLines[agentId] ?? []).map { l in
            guard let target = l.target else {
                return AgentRouteLine(modelClass: l.modelClass.shownTitle, target: Self.runtimeDefault, scopeLine: nil, probedAgent: true)
            }
            let probe = l.probe?.rawValue ?? "not probed"
            return AgentRouteLine(modelClass: l.modelClass.shownTitle, target: gate.line(target),
                                  scopeLine: gate.line((l.scope ?? "") + " · " + probe, max: 120), probedAgent: l.probe == .agent)
        }
    }

    public func presets(_ gate: DisplayGate) -> [PresetCard] {
        presetCards.map { c in
            PresetCard(name: c.name, lines: c.lines.map { gate.line($0.trimmingCharacters(in: .whitespaces), max: 400) }, current: c.current,
                       reminder: c.name == .full ? Self.fullReminder : nil)
        }
    }

    /// The MODELS form's role and agent pickers: the raw role name or agent id as the tag, the label drawn.
    public func roleChoices(_ gate: DisplayGate) -> [ShownChoice] { roles.map { ShownChoice(id: EntityID($0), shown: gate.line($0, max: 64)) } }
    public func agentChoices(_ gate: DisplayGate) -> [ShownChoice] {
        agents.map { ShownChoice(id: EntityID($0.id), shown: gate.line("@" + $0.name, max: 80)) }
    }

    /// The current preset's lines (`brahma settings pacing`), raw (tests).
    var currentLines: [String] { presetCards.first { $0.current }?.lines ?? [] }

    // MARK: Reads

    private struct Read: Sendable {
        var mode: BillingMode
        var routes: [ModelRoute]
        var preset: PacingPresetName
        var modeLine: String
        var policyLine: String
        var caps: [RawCap]
        var routeRows: [RawRoute]
        var probes: [RawProbe]
        var agentLines: [String: [RawAgentRoute]]
        var spendRows: [BudgetModel.ProviderSpendRow]
        var presets: [RawPreset]
        var roles: [String]
        var agents: [Choice]
    }

    private struct Choice: Sendable { var id: String; var name: String }

    /// Rereads everything shown; each panel keeps its last refusal. (`rereadingValues` is kept for the callers: the model reads
    /// no stored value, and the company's gate is the app's observed one.)
    public func reload(rereadingValues: Bool = false) async {
        guard let companyId else { clear(); return }
        generation += 1
        let gen = generation
        let (store, now) = (self.store, clock())
        do {
            let read = try await Task.detached { try Self.read(store: store, companyId: companyId, now: now) }.value
            guard gen == generation, companyId == self.companyId else { return }
            reads += 1
            mode = read.mode
            rawRoutes = read.routes
            preset = read.preset
            modeLine = read.modeLine
            policyLine = read.policyLine
            caps = read.caps
            routes = read.routeRows
            probes = read.probes
            agentLines = read.agentLines
            rawSpendRows = read.spendRows
            presetCards = read.presets
            roles = read.roles
            agents = read.agents.map { (id: $0.id, name: $0.name) }
            readFailed = false
        } catch {
            guard gen == generation else { return }
            readFailed = true
        }
    }

    private func clear() {
        mode = .subscription; rawRoutes = []
        modeLine = ""; policyLine = ""; caps = []; routes = []; probes = []; agentLines = [:]; rawSpendRows = []
        presetCards = []; roles = []; agents = []; errors = [:]; readFailed = false
    }

    private nonisolated static func read(store: Store, companyId: String, now: Date) throws -> Read {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        let secrets = try store.secrets(companyId: companyId)

        let providers = try store.providers()
        var caps: [RawCap] = []
        for p in providers {
            let c = try store.providerCaps(companyId: companyId, provider: p.id)
            let day = try store.spend(companyId: companyId, provider: p.id, period: .day, now: now)
            let month = try store.spend(companyId: companyId, provider: p.id, period: .month, now: now)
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
            caps.append(RawCap(providerId: p.id, key: key,
                               caps: c.map { "\(BudgetModel.money($0.dailyUSD))/day · \(BudgetModel.money($0.monthlyUSD))/month" } ?? "no caps (refused)",
                               today: BudgetModel.money(day), month: BudgetModel.money(month)))
        }

        let agents = try store.agents(companyId: companyId)
        let routes = try store.routes(companyId: companyId)
        func scopeLabel(_ scope: RouteScope, _ subject: String) -> String {
            switch scope {
            case .company: "company"
            case .role: "role \(subject)"
            case .agent: "@" + (agents.first { $0.id == subject }?.name ?? subject)
            }
        }
        let routeRows = routes.map { r in RawRoute(scope: scopeLabel(r.scope, r.subject), modelClass: r.modelClass, target: "\(r.provider)/\(r.model)") }

        let records = try store.probeRecords()
        let zone = store.ownerTimeZone()
        let day = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: zone).year().month().day()
        let probes = records.map { raw in
            RawProbe(target: "\(raw.provider)/\(raw.model)", level: raw.level,
                     steps: raw.steps.map { RawProbeStep(text: "\($0.step) \($0.score)", passed: $0.passed, detail: $0.detail) },
                     date: raw.probedAt.formatted(day))
        }
        // The newest record per (provider, model) gives the MODEL row's level.
        var level: [String: ModelProbeLevel] = [:]
        for r in records.sorted(by: { $0.probedAt < $1.probedAt }) { level["\(r.provider)/\(r.model)"] = r.level }

        var agentLines: [String: [RawAgentRoute]] = [:]
        for a in agents where a.state != .killed {
            agentLines[a.id] = ModelClass.allCases.map { cls in
                guard let r = RouteResolver.resolve(agent: a, class: cls, routes: routes) else {
                    return RawAgentRoute(modelClass: cls, target: nil, scope: nil, probe: nil)
                }
                let scope = r.scope == .role ? "role \(a.actingRole ?? a.role)" : r.scope.rawValue
                return RawAgentRoute(modelClass: cls, target: "\(r.provider)/\(r.model)", scope: scope, probe: level["\(r.provider)/\(r.model)"])
            }
        }

        let spendRows = try BudgetModel.providerSpendRows(store: store, companyId: companyId, now: now)

        let preset = try store.pacingPreset()
        let reserve = 1 - store.weeklyShare()
        let presets = PacingPresetName.allCases.map { name in
            RawPreset(name: name, lines: PacingPreset.named(name).lines(ownerReserve: reserve, planTier: store.planTier(), timeZone: zone),
                      current: name == preset)
        }

        var modeLine = "\(company.name): billing \(company.billingMode.rawValue)"
        if company.billingMode == .subscription { modeLine += " (\(BillingSettings.personalMode))" }
        var roles = Set(agents.filter { $0.state != .killed }.map(\.role))
        if let pack = store.catalog.pack(company.packId) { roles.formUnion(pack.roles.map(\.id)) }

        let allowed = try store.subscriptionAllowed()
        return Read(mode: company.billingMode, routes: routes, preset: preset, modeLine: modeLine,
                    policyLine: "provider policy: subscription turns \(allowed ? "on" : "off")",
                    caps: caps, routeRows: routeRows, probes: probes, agentLines: agentLines, spendRows: spendRows,
                    presets: presets, roles: roles.filter(BillingSettings.isRoleName).sorted(),
                    agents: agents.filter { $0.state != .killed }.map { Choice(id: $0.id, name: $0.name) })
    }

    // MARK: Writes (the CLI's calls)

    /// `brahma billing <co> <mode> [--monthly-cap] [--daily-cap]`.
    public func setMode(_ mode: BillingMode, monthlyCap: Double?, dailyCap: Double?) async {
        await write(.billing) { store, c in try BillingSettings.setMode(store, c, mode: mode, monthlyCap: monthlyCap, dailyCap: dailyCap) }
    }

    /// `brahma billing <co> caps <provider> --monthly-cap <usd> [--daily-cap <usd>]`: the caps picker's tag (X1-52).
    public func setCaps(provider: EntityID, monthly: Double, daily: Double?) async {
        await setCaps(provider: provider.raw, monthly: monthly, daily: daily)
    }

    func setCaps(provider: String, monthly: Double, daily: Double?) async {
        await write(.billing) { store, c in try BillingSettings.setCaps(store, c, provider: provider, monthly: monthly, daily: daily) }
    }

    /// Sets a route and queues its probe (`brahma company models` / `brahma agent model`).
    func setRoute(_ route: ModelRoute) async {
        await write(.models) { store, _ in
            if route.scope == .role, !BillingSettings.isRoleName(route.subject) { throw SettingsError.invalid(BillingSettings.roleRule) }
            try BillingSettings.setRoute(store, route)
        }
    }

    /// The MODELS form: `subject` is the role or agent picker's tag (X1-52), nil for the company; `target` is
    /// `<provider>/<model>`, parsed as the CLI parses it.
    public func setRoute(scope: RouteScope, subject: EntityID?, modelClass: ModelClass, target: String) async {
        await setRoute(scope: scope, subject: subject?.raw ?? "", modelClass: modelClass, target: target)
    }

    func setRoute(scope: RouteScope, subject: String, modelClass: ModelClass, target: String) async {
        guard let companyId else { return }
        let text = target.trimmingCharacters(in: .whitespacesAndNewlines)
        await write(.models) { store, _ in
            // X1-52: `brahma company models --role`'s check, before anything else is read.
            if scope == .role, !BillingSettings.isRoleName(subject) { throw SettingsError.invalid(BillingSettings.roleRule) }
            let (provider, model) = try BillingSettings.splitTarget(text)
            try BillingSettings.setRoute(store, ModelRoute(companyId: companyId, scope: scope, subject: subject, modelClass: modelClass.rawValue,
                                                           provider: provider, model: model))
        }
    }

    /// Removes one route (`<class>=inherit` for an agent; the class's route of a role or the company): the stored route the
    /// shown `row` stands for (a row from an earlier read than the current one: nothing happens).
    public func clearRoute(_ row: RouteRow) async {
        guard row.read == reads, rawRoutes.indices.contains(row.id) else { return }
        let route = rawRoutes[row.id]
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
        errors[pane] = refusal   // a good write clears its panel's refusal; the others keep theirs
        await reload()
        if refusal == nil { await afterChange?() }
    }
}
