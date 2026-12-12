import Foundation
import Observation
import BrahmaCore

/// Plan X1 Task 18: Company › Settings › BILLING (the mode, per-provider caps and spend) and MODELS (the routes and the probe
/// results), Budget › PACING (the owner-wide presets) and the agent inspector's MODEL row. Every write is the CLI's own call
/// (`BillingSettings`), so the app validates and refuses with the CLI's words; every read runs off the main actor.
///
/// Every company- or provider-derived string it shows (provider ids, model ids, probe details, refusals) is gated against the
/// company's stored secret values when it is read (`GlobalSearch.TextGate`; values unreadable: every such string withheld).
/// Every string the views show is a gated one; the only raw values public on the surface are picker tags, never shown:
/// `CapRow.providerId` and the ids of `roleChoices`/`agentChoices` (X1-52). The views never read a secret value, and a provider
/// key is only ever "set" or "not set". The stored routes the MODELS rows act on are kept privately (X1-50).
///
/// T18 re-review minor 1: the gate's values are read from the vault once per company and then only on a secret change — the
/// company's secret records (names, flags, `updatedAt`) differ from the last read's (a `brahma secret set` from the CLI
/// included), or `reload(rereadingValues: true)` (the settings model's `afterChange`) — never merely by the tick's reread: a
/// Keychain read per secret every two seconds would keep flipping the process-wide interaction setting under the owner's
/// own actions.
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
    /// X1-50: the company's routes as stored, row for row with `routeRows` (`clearRoute` acts on them). Private: the views
    /// read only the gated rows.
    private var rawRoutes: [ModelRoute] = []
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
    /// The roles and live agents a route may name (the MODELS form's pickers): (id, label). X1-52: the id is the raw role name
    /// or agent id (the picker's tag, written as the route's subject), the label gated; a role outside `isRoleName` is left out.
    public private(set) var roleChoices: [(id: String, label: String)] = []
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
    /// The gate the last read used, for `companyId` (nil gate: the values could not be read; every derived string withheld
    /// until a secret change rereads them).
    @ObservationIgnored private var gateCache: GateCache?
    private struct GateCache: Sendable {
        var companyId: String
        /// The secret records the values were read for (`fingerprint(_:)`).
        var fingerprint: String
        var gate: GlobalSearch.TextGate?
    }

    private nonisolated static func fingerprint(_ secrets: [SecretMeta]) -> String {
        secrets.map { "\($0.id)|\($0.name)|\($0.isTest)|\($0.protectShort)|\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: "\n")
    }
    /// How many vault reads of the gate's values, and how many rereads, this model made (tests).
    @ObservationIgnored private(set) var valueReads = 0
    @ObservationIgnored private(set) var reads = 0

    public struct CapRow: Equatable, Sendable, Identifiable {
        public var id: String { providerId }
        /// X1-52: the provider's id as stored (`Provider.isValidId`), the caps picker's tag; never shown.
        public var providerId: String
        /// The id as shown, gated.
        public var provider: String
        /// "set", "not set", "test key (refused)", or "no key" for a provider with no key secret. Never the value.
        public var key: String
        /// `$5.00/day · $100.00/month`, or `no caps (refused)`.
        public var caps: String
        public var today: String
        public var month: String
    }

    public struct RouteRow: Equatable, Sendable, Identifiable {
        /// The row's position in the read (X1-50: no raw route on the public surface).
        public var id: Int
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
    /// T18 re-review minor 3: a model made in place of `old` (the store reopened after a restore) keeps the views that show it.
    func adoptViewers(of old: BillingModel) { viewers = old.viewers }

    /// What `pane` shows under its form: the read's failure, else its own last refusal.
    public func error(_ pane: Pane) -> String? { readError ?? errors[pane] }

    /// The current preset's lines (`brahma settings pacing`).
    public var currentLines: [String] { presets.first { $0.current }?.lines ?? [] }

    // MARK: Reads

    private struct Read: Sendable {
        var mode: BillingMode
        var routes: [ModelRoute]
        var preset: PacingPresetName
        var modeLine: String
        var policyLine: String
        var capRows: [CapRow]
        var routeRows: [RouteRow]
        var probeRows: [ProbeRow]
        var agentRoutes: [String: [AgentRouteLine]]
        var spendRows: [BudgetModel.ProviderSpendRow]
        var presets: [PresetCard]
        var roles: [Choice]
        var agents: [Choice]
        var errors: [Pane: String]
        var gate: GateCache
        var valuesRead: Bool
    }

    private struct Choice: Sendable { var id: String; var label: String }

    /// A write's refusals until the read that gates them lands (private, raw): a reload started meanwhile (the tick's) gates
    /// these, so it never puts back the panels' older refusals over a newer one.
    @ObservationIgnored private var pendingErrors: [Pane: String]?

    /// Rereads everything shown; each panel keeps its last refusal, gated again. `rereadingValues`: the company's stored
    /// values are read from the vault again (a secret was stored or removed); otherwise the gate of the last read is reused.
    public func reload(rereadingValues: Bool = false) async {
        if rereadingValues { gateCache = nil }
        await reload(errors: pendingErrors ?? errors)
    }

    /// Rereads, showing `errors` (each panel's refusal, one perhaps just made), gated with the same read's values.
    private func reload(errors raw: [Pane: String]) async {
        guard let companyId else { clear(); return }
        generation += 1
        let gen = generation
        let (store, vault, now) = (self.store, self.vault, clock())
        let cached = gateCache.flatMap { $0.companyId == companyId ? $0 : nil }
        do {
            let read = try await Task.detached {
                try Self.read(store: store, vault: vault, companyId: companyId, now: now, errors: raw, cached: cached)
            }.value
            reads += 1
            if read.valuesRead { valueReads += 1 }
            guard gen == generation, companyId == self.companyId else { return }
            gateCache = read.gate
            mode = read.mode
            rawRoutes = read.routes
            preset = read.preset
            modeLine = read.modeLine
            policyLine = read.policyLine
            capRows = read.capRows
            routeRows = read.routeRows
            probeRows = read.probeRows
            agentRoutes = read.agentRoutes
            spendRows = read.spendRows
            presets = read.presets
            roleChoices = read.roles.map { (id: $0.id, label: $0.label) }
            agentChoices = read.agents.map { (id: $0.id, label: $0.label) }
            errors = read.errors
            readError = nil
            pendingErrors = nil
        } catch {
            guard gen == generation else { return }
            pendingErrors = nil
            readError = Self.unreadable
            errors = raw.mapValues { _ in Self.withheld }   // not gated: never shown as written
        }
    }

    private func clear() {
        mode = .subscription; rawRoutes = []
        modeLine = ""; policyLine = ""; capRows = []; routeRows = []; probeRows = []; agentRoutes = [:]; spendRows = []
        presets = []; roleChoices = []; agentChoices = []; errors = [:]; readError = nil; pendingErrors = nil; gateCache = nil
    }

    private nonisolated static func read(store: Store, vault: any SecretVault, companyId: String, now: Date, errors: [Pane: String],
                                         cached: GateCache?) throws -> Read {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        // The values the strings are gated against (the last read's, unless a secret changed); unreadable: every derived string
        // withheld.
        let secrets = try store.secrets(companyId: companyId)
        let stamp = fingerprint(secrets)
        let reuse = cached.flatMap { $0.fingerprint == stamp ? $0 : nil }
        let gate = reuse.map(\.gate) ?? (try? store.knownSecretValues(companyId: companyId, vault: vault)).map { GlobalSearch.TextGate(knownValues: $0) }
        func shown(_ s: String, max: Int = 200) -> String { gate?.final(s, max: max) ?? withheld }

        let providers = try store.providers()
        var capRows: [CapRow] = []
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
            capRows.append(CapRow(providerId: p.id, provider: shown(p.id, max: 64), key: key,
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
        let routeRows = routes.enumerated().map { index, r in
            RouteRow(id: index, scope: scopeLabel(r.scope, r.subject), modelClass: shown(r.modelClass, max: 32),
                     target: shown("\(r.provider)/\(r.model)"))
        }

        let records = try store.probeRecords()
        let zone = store.ownerTimeZone()
        let day = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: zone).year().month().day()
        let probeRows = records.enumerated().map { index, raw in
            ProbeRow(id: index, target: shown("\(raw.provider)/\(raw.model)"), level: raw.level.rawValue,
                     steps: raw.steps.map { ProbeStep(text: shown("\($0.step) \($0.score)", max: 64), passed: $0.passed, detail: shown($0.detail, max: 400)) },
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
        return Read(mode: company.billingMode, routes: routes, preset: preset,
                    modeLine: shown(modeLine, max: 400),
                    policyLine: "provider policy: subscription turns \(allowed ? "on" : "off")",
                    capRows: capRows, routeRows: routeRows, probeRows: probeRows, agentRoutes: agentRoutes, spendRows: spendRows,
                    presets: presets, roles: roles.filter(BillingSettings.isRoleName).sorted().map { Choice(id: $0, label: shown($0, max: 64)) },
                    agents: agents.filter { $0.state != .killed }.map { Choice(id: $0.id, label: shown("@" + $0.name, max: 80)) },
                    errors: errors.mapValues { shown($0, max: 400) },
                    gate: GateCache(companyId: companyId, fingerprint: stamp, gate: gate), valuesRead: reuse == nil)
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
        await write(.models) { store, _ in
            if route.scope == .role, !BillingSettings.isRoleName(route.subject) { throw SettingsError.invalid(BillingSettings.roleRule) }
            try BillingSettings.setRoute(store, route)
        }
    }

    /// The MODELS form: `target` is `<provider>/<model>`, parsed as the CLI parses it.
    public func setRoute(scope: RouteScope, subject: String, modelClass: ModelClass, target: String) async {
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
        guard routeRows.indices.contains(row.id), routeRows[row.id] == row, rawRoutes.indices.contains(row.id) else { return }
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
        var shown = pendingErrors ?? errors
        shown[pane] = refusal   // a good write clears its panel's refusal; the others keep theirs
        pendingErrors = shown
        await reload(errors: shown)
        if refusal == nil { await afterChange?() }
    }
}
