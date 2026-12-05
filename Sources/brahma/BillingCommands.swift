import ArgumentParser
import Foundation
import BrahmaCore

/// Plan X1 Task 14: a company's billing mode and spend caps. Showing refuses inside an agent turn (Ruling 21); every change
/// needs the owner shell. Caps given with a mode are the `anthropic` caps; `caps <provider>` sets another provider's.
struct BillingCommand: ParsableCommand {
    /// Ruling 7c: what the subscription plans include, in the output and the help.
    static let onboarding = "Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits."
    /// Ruling 7(a): the subscription is labelled everywhere.
    static let personalMode = "personal mode: conservative pacing, capped concurrency; unattended runs should use an API key"

    static let configuration = CommandConfiguration(
        commandName: "billing",
        abstract: "Show or set how a company's turns are paid for, and its spend caps per provider.",
        discussion: """
            subscription runs agent turns on your own login (personal mode: conservative pacing, capped concurrency). \
            api-key runs agent turns through Brahma's gateway on the company's provider key (set it with `brahma secret set \
            <company> ANTHROPIC_API_KEY`), metered against the company's caps. fallback uses the subscription and switches to \
            the provider key while the subscription is limited. api-key and fallback need an anthropic monthly cap first; the \
            daily cap defaults to a twentieth of the monthly one. A model routed to another provider always runs on that \
            provider's key and caps (`brahma billing <company> caps <provider>`). On api-key, agent turns run through the \
            gateway; fallback uses the gateway only while the subscription is limited; your own chats with the company use \
            your login.

            \(onboarding)

            EXAMPLES:
              brahma billing acme
              brahma billing acme api-key --monthly-cap 200
              brahma billing acme fallback --monthly-cap 100 --daily-cap 10
              brahma billing acme subscription
              brahma billing acme caps openai --monthly-cap 40
            """)

    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: ArgumentHelp("subscription, api-key, fallback, or caps; omit to show.", valueName: "mode|caps"))
    var action: String?
    @Argument(help: ArgumentHelp("The provider whose caps `caps` sets.", valueName: "provider")) var provider: String?
    @Option(name: .customLong("monthly-cap"), help: ArgumentHelp("Monthly cap in USD.", valueName: "usd")) var monthlyCap: Double?
    @Option(name: .customLong("daily-cap"), help: ArgumentHelp("Daily cap in USD (default: monthly ÷ 20).", valueName: "usd"))
    var dailyCap: Double?

    func run() throws {
        try refuseInsideAgentTurn()  // first: inside a turn nothing else is checked (Ruling 21)
        guard let action else {
            guard provider == nil, monthlyCap == nil, dailyCap == nil else { throw fail("name a mode or `caps` to change anything") }
            let (store, _) = try openStore()
            try Self.show(store, try resolveCompany(store, company))
            return
        }
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        if action == "caps" {
            guard let provider else { throw fail("name the provider: brahma billing \(c.slug) caps <provider> --monthly-cap <usd>") }
            guard let monthlyCap else { throw fail("caps need --monthly-cap <usd>") }
            try Self.setCaps(store, c, provider: provider, monthly: monthlyCap, daily: dailyCap)
            try Self.show(store, c)
            return
        }
        guard let mode = BillingMode(rawValue: action) else {
            throw fail("unknown billing mode '\(action)': subscription, api-key or fallback (or caps <provider>)")
        }
        guard provider == nil else { throw fail("a provider is named only with `caps`; a mode's caps are anthropic's") }
        if let monthlyCap {
            try Self.setCaps(store, c, provider: LaunchAuth.anthropic, monthly: monthlyCap, daily: dailyCap)
        } else if let dailyCap {
            guard let caps = try store.providerCaps(companyId: c.id, provider: LaunchAuth.anthropic) else {
                throw fail("\(c.name) has no anthropic monthly cap yet: add --monthly-cap <usd>")
            }
            try Self.setCaps(store, c, provider: LaunchAuth.anthropic, monthly: caps.monthlyUSD, daily: dailyCap)
        }
        if mode != .subscription, try store.providerCaps(companyId: c.id, provider: LaunchAuth.anthropic) == nil {
            throw fail("\(mode.rawValue) needs an anthropic monthly cap first: brahma billing \(c.slug) \(mode.rawValue) --monthly-cap <usd>")
        }
        try store.setBillingMode(mode, companyId: c.id)
        try Self.show(store, try store.company(id: c.id) ?? c)
    }

    static func setCaps(_ store: Store, _ c: Company, provider: String, monthly: Double, daily: Double?) throws {
        guard try store.provider(id: provider) != nil else { throw fail("no such provider: \(provider) (see brahma providers)") }
        let caps = ProviderCaps(monthlyUSD: monthly, dailyUSD: daily)
        guard [caps.monthlyUSD, caps.dailyUSD].allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw fail("caps must be zero or more dollars") }
        guard caps.dailyUSD <= caps.monthlyUSD else { throw fail("the daily cap cannot be above the monthly cap") }
        try store.setProviderCaps(caps, companyId: c.id, provider: provider)
    }

    /// The mode, the provider policy, and per provider with caps or spend: the caps and today's and this month's spend.
    static func show(_ store: Store, _ c: Company) throws {
        var line = "\(c.name): billing \(c.billingMode.rawValue)"
        if c.billingMode == .subscription { line += " (\(personalMode))" }
        print(safe(line))
        if c.billingMode != .apiKey {
            let opt = c.unattendedSubscription
                ? "on since \(c.unattendedSubscriptionAt.map { $0.formatted(.iso8601) } ?? "?")" : "off (unattended runs need an API key)"
            print(safe("unattended subscription runs: \(opt)"))
        }
        print("provider policy: subscription turns \(try store.subscriptionAllowed() ? "on" : "off")")
        let now = Date()
        var rows: [String] = []
        for p in try store.providers() {
            let caps = try store.providerCaps(companyId: c.id, provider: p.id)
            let today = try store.spend(companyId: c.id, provider: p.id, period: .day, now: now)
            let month = try store.spend(companyId: c.id, provider: p.id, period: .month, now: now)
            guard caps != nil || today > 0 || month > 0 else { continue }
            let capText = caps.map { "caps \(money($0.dailyUSD))/day \(money($0.monthlyUSD))/month" } ?? "no caps (refused)"
            rows.append("  \(p.id)  \(capText)  today \(money(today))  this month \(money(month))")
        }
        if rows.isEmpty {
            print("no provider caps set")
        } else {
            print("providers:")
            rows.forEach { print(safe($0)) }
        }
        switch c.billingMode {
        case .apiKey: print(ownChats)
        case .fallback: print(fallbackChats)
        case .subscription: break
        }
        print(onboarding)
    }

    /// Ruling 73: the owner lane stays on the login whatever the mode.
    static let ownChats = "agent turns run through the gateway; your own chats with the company use your login"
    /// Task 15 fix-in (T14 minor): a fallback company's turns use the gateway only while the subscription is limited.
    static let fallbackChats = "fallback uses the gateway only while the subscription is limited; your own chats with the company use your login"

    static func money(_ usd: Double) -> String { String(format: "$%.2f", usd) }
}
