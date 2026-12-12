import Foundation

/// Plan X1 Task 18: the owner's billing, route and pacing writes, shared by the CLI (`brahma billing`, `brahma company models`,
/// `brahma agent model`, `brahma settings pacing`) and the app's BILLING, MODELS and PACING panels, so both validate the same
/// way and refuse with the same words. A refusal is `SettingsError.invalid(<the CLI's message>)`; a store error propagates.
/// Every write is the owner's (`Store` refuses each in an agent process, Ruling C6-4).
public enum BillingSettings {
    /// Ruling 7(a): the subscription is labelled everywhere.
    public static let personalMode = "personal mode: conservative pacing, capped concurrency; unattended runs should use an API key"
    /// Ruling 7c: what the subscription plans include.
    public static let onboarding = "Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits."

    /// `brahma company models --role`'s rule (X1-52: the app's MODELS form applies it too).
    public static let roleRule = "a role is 1-64 of a-z, 0-9, - and _"
    public static func isRoleName(_ role: String) -> Bool { role.range(of: "^[a-z0-9_-]{1,64}$", options: .regularExpression) != nil }

    /// `<provider>/<model>`, split at the first `/` (a model id may hold more, as `openrouter/vendor/model-1` does).
    public static func splitTarget(_ text: String) throws -> (provider: String, model: String) {
        guard let slash = text.firstIndex(of: "/"), slash != text.startIndex, text.index(after: slash) != text.endIndex else {
            throw SettingsError.invalid("name a model as <provider>/<model>, e.g. anthropic/claude-sonnet-5-5")
        }
        return (String(text[..<slash]), String(text[text.index(after: slash)...]))
    }

    /// Sets `provider`'s caps for the company. Refused: an unknown provider, a negative or non-finite cap, a daily cap above
    /// the monthly one. No daily cap: monthly ÷ 20.
    public static func setCaps(_ store: Store, _ c: Company, provider: String, monthly: Double, daily: Double?) throws {
        guard try store.provider(id: provider) != nil else { throw SettingsError.invalid("no such provider: \(provider) (see brahma providers)") }
        let caps = ProviderCaps(monthlyUSD: monthly, dailyUSD: daily)
        guard [caps.monthlyUSD, caps.dailyUSD].allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw SettingsError.invalid("caps must be zero or more dollars")
        }
        guard caps.dailyUSD <= caps.monthlyUSD else { throw SettingsError.invalid("the daily cap cannot be above the monthly cap") }
        try store.setProviderCaps(caps, companyId: c.id, provider: provider)
    }

    /// Sets the billing mode; caps given with it are the `anthropic` ones (a daily cap alone keeps the monthly one). api-key and
    /// fallback need an anthropic monthly cap first. Caps given are stored even when the mode is then refused, as the CLI does.
    public static func setMode(_ store: Store, _ c: Company, mode: BillingMode, monthlyCap: Double?, dailyCap: Double?) throws {
        if let monthlyCap {
            try setCaps(store, c, provider: LaunchAuth.anthropic, monthly: monthlyCap, daily: dailyCap)
        } else if let dailyCap {
            guard let caps = try store.providerCaps(companyId: c.id, provider: LaunchAuth.anthropic) else {
                throw SettingsError.invalid("\(c.name) has no anthropic monthly cap yet: add --monthly-cap <usd>")
            }
            try setCaps(store, c, provider: LaunchAuth.anthropic, monthly: caps.monthlyUSD, daily: dailyCap)
        }
        if mode != .subscription, try store.providerCaps(companyId: c.id, provider: LaunchAuth.anthropic) == nil {
            throw SettingsError.invalid("\(mode.rawValue) needs an anthropic monthly cap first: brahma billing \(c.slug) \(mode.rawValue) --monthly-cap <usd>")
        }
        try store.setBillingMode(mode, companyId: c.id)
    }

    /// Refuses (with `RouteRules.refusal`'s words) a target the gateway could not serve.
    public static func requireRoutable(_ store: Store, provider: String, model: String) throws {
        let prices = PriceBook(owner: try store.priceRows())
        if let why = RouteRules.refusal(providerId: provider, model: model, provider: try store.provider(id: provider), prices: prices) {
            throw SettingsError.invalid(why)
        }
    }

    /// Checks `route` as `requireRoutable` does, then sets it and queues its probe (Task 13) in one transaction. A store refusal
    /// comes back as `SettingsError.invalid` with its text, as the CLI prints it.
    public static func setRoute(_ store: Store, _ route: ModelRoute) throws {
        try requireRoutable(store, provider: route.provider, model: route.model)
        do {
            try store.setRouteQueuingProbe(route, requestedBy: "owner")
        } catch {
            throw SettingsError.invalid("\(error)")
        }
    }

    /// Sets the owner-wide pacing preset; the saved doctor report's `pacing` item follows the change, as a new `brahma doctor`
    /// would (Task 15 round-1 re-review).
    public static func setPacing(_ store: Store, _ name: PacingPresetName) throws {
        try store.setPacingPreset(name)
        if var report = try store.latestProbe(), let i = report.items.firstIndex(where: { $0.name == "pacing" }) {
            report.items[i] = Doctor.pacingItem(.named(name), ownerReserve: 1 - store.weeklyShare())
            try store.saveProbe(report)
        }
    }
}
