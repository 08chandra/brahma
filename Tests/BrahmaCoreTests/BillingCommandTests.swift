import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 14: `brahma billing <co> [subscription|api-key|fallback] [--monthly-cap] [--daily-cap]`, `brahma billing <co>
/// caps <provider> --monthly-cap [--daily-cap]`, `brahma settings provider-policy subscription on|off` and `brahma company set
/// <co> auth subscription --unattended`. Every form refuses inside an agent turn; changes need the owner shell.
@Suite(.scratch) struct BillingCommandTests {
    private func brahma(_ args: [String], home: URL, extra: [String: String] = [:], stdin: String = "") throws -> BrahmaResult {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: home).merging(extra) { $1 }
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        try p.run()
        inp.fileHandleForWriting.write(Data(stdin.utf8))
        try inp.fileHandleForWriting.close()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        TestReap.wait(p, limit: TestReap.runLimit)
        return BrahmaResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self), stderr: String(decoding: e, as: UTF8.self))
    }

    /// An owner home with company Acme (no agents).
    private func acme() throws -> (home: URL, store: Store, id: String) {
        let owner = try OwnerTestHome()
        let created = try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
        try #require(created.status == 0, "\(created.stderr)")
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let id = try #require(try store.companies().first?.id)
        return (owner.url, store, id)
    }

    @Test func apiKeyNeedsCap() throws {
        let (home, store, id) = try acme()
        for mode in ["api-key", "fallback"] {
            let refused = try brahma(["billing", "acme", mode], home: home)
            #expect(refused.status != 0)
            #expect(refused.stderr.contains("needs an anthropic monthly cap first"), "\(refused.stderr)")
            #expect(try store.billingMode(companyId: id) == .subscription)
        }
        let set = try brahma(["billing", "acme", "api-key", "--monthly-cap", "200"], home: home)
        #expect(set.status == 0, "\(set.stderr)")
        #expect(try store.billingMode(companyId: id) == .apiKey)
        #expect(set.stdout.contains("Acme: billing api-key"), "\(set.stdout)")
        // A daily cap alone needs the monthly one first.
        let (home2, _, _) = try acme()
        #expect(try brahma(["billing", "acme", "fallback", "--daily-cap", "5"], home: home2).stderr.contains("no anthropic monthly cap yet"))
        #expect(try brahma(["billing", "acme", "bogus"], home: home).stderr.contains("unknown billing mode"))
    }

    @Test func dailyDefaultsToTwentieth() throws {
        let (home, store, id) = try acme()
        #expect(try brahma(["billing", "acme", "fallback", "--monthly-cap", "100"], home: home).status == 0)
        #expect(try store.providerCaps(companyId: id, provider: "anthropic") == ProviderCaps(monthlyUSD: 100, dailyUSD: 5))
        #expect(try brahma(["billing", "acme", "fallback", "--daily-cap", "8"], home: home).status == 0)
        #expect(try store.providerCaps(companyId: id, provider: "anthropic") == ProviderCaps(monthlyUSD: 100, dailyUSD: 8))
        #expect(try brahma(["billing", "acme", "api-key", "--monthly-cap", "10", "--daily-cap", "11"], home: home).stderr
            .contains("cannot be above the monthly cap"))
        #expect(try store.providerCaps(companyId: id, provider: "anthropic") == ProviderCaps(monthlyUSD: 100, dailyUSD: 8))
    }

    @Test func showsSpend() throws {
        let (home, store, id) = try acme()
        #expect(try brahma(["billing", "acme", "api-key", "--monthly-cap", "200"], home: home).status == 0)
        let now = Date()
        for usd in [1.25, 2.5] {
            _ = try store.recordCharge(GatewayCharge(companyId: id, turnId: nil, itemId: nil, agentId: "a", provider: "anthropic",
                                                     model: "claude-sonnet-5-5", inputTokens: 1, outputTokens: 1, cacheReadTokens: 0,
                                                     cacheWriteTokens: 0, usd: usd, estimated: false, state: .settled, at: now))
        }
        let shown = try brahma(["billing", "acme"], home: home)
        #expect(shown.status == 0, "\(shown.stderr)")
        #expect(shown.stdout.contains("Acme: billing api-key\n"), "\(shown.stdout)")
        #expect(shown.stdout.contains("  anthropic  caps $10.00/day $200.00/month  today $3.75  this month $3.75\n"), "\(shown.stdout)")
        #expect(shown.stdout.contains("provider policy: subscription turns on"))
        #expect(shown.stdout.contains("Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits."))
        #expect(!shown.stdout.contains("openai"), "no caps and no spend: not listed")
        // The subscription is labelled personal mode, with its unattended state.
        #expect(try brahma(["billing", "acme", "subscription"], home: home).stdout
            .contains("Acme: billing subscription (personal mode: conservative pacing, capped concurrency"))
        let help = try brahma(["billing", "--help"], home: home)
        // The help wraps its lines: compared with the whitespace collapsed.
        let flat = help.stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(flat.contains("Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits."), "\(help.stdout)")
    }

    @Test func capsForProvider() throws {
        let (home, store, id) = try acme()
        let set = try brahma(["billing", "acme", "caps", "openai", "--monthly-cap", "40"], home: home)
        #expect(set.status == 0, "\(set.stderr)")
        #expect(try store.providerCaps(companyId: id, provider: "openai") == ProviderCaps(monthlyUSD: 40, dailyUSD: 2))
        #expect(set.stdout.contains("  openai  caps $2.00/day $40.00/month  today $0.00  this month $0.00"), "\(set.stdout)")
        #expect(try brahma(["billing", "acme", "caps", "openai", "--monthly-cap", "40", "--daily-cap", "3"], home: home).status == 0)
        #expect(try store.providerCaps(companyId: id, provider: "openai") == ProviderCaps(monthlyUSD: 40, dailyUSD: 3))
        #expect(try brahma(["billing", "acme", "caps", "nope", "--monthly-cap", "1"], home: home).stderr.contains("no such provider"))
        #expect(try brahma(["billing", "acme", "caps", "openai"], home: home).stderr.contains("--monthly-cap"))
        // Setting a provider's caps never changes the mode.
        #expect(try store.billingMode(companyId: id) == .subscription)
    }

    @Test func refusedInsideAgentTurn() throws {
        let (home, store, id) = try acme()
        for args in [["billing", "acme"], ["billing", "acme", "api-key", "--monthly-cap", "5"], ["billing", "acme", "caps", "openai", "--monthly-cap", "5"],
                     ["settings", "provider-policy"], ["settings", "provider-policy", "subscription", "off"]] {
            let r = try brahma(args, home: home, extra: ["BRAHMA_AGENT_ID": "a1"])
            #expect(r.status != 0, "\(args)")
            #expect(r.stdout.isEmpty, "\(args): \(r.stdout)")
        }
        #expect(try store.billingMode(companyId: id) == .subscription)
        #expect(try store.providerCaps(companyId: id, provider: "openai") == nil)
        #expect(try store.subscriptionAllowed())
    }

    @Test func providerPolicySwitch() throws {
        let (home, store, _) = try acme()
        #expect(try brahma(["settings", "provider-policy"], home: home).stdout == "provider policy: subscription turns on\n")
        let off = try brahma(["settings", "provider-policy", "subscription", "off"], home: home)
        #expect(off.status == 0, "\(off.stderr)")
        #expect(off.stdout == "provider policy: subscription turns off\n")
        #expect(try !store.subscriptionAllowed())
        #expect(try brahma(["settings", "provider-policy", "api-key", "off"], home: home).stderr.contains("'subscription' only"))
        #expect(try brahma(["settings", "provider-policy", "subscription", "on"], home: home).status == 0)
        #expect(try store.subscriptionAllowed())
        // Owner shell only: no owner key, no change.
        let keyless = try OwnerTestHome(initOwner: false)
        #expect(try brahma(["settings", "provider-policy", "subscription", "off"], home: keyless.url).status != 0)
    }

    @Test func unattendedOptInIsRecorded() throws {
        let (home, store, id) = try acme()
        let on = try brahma(["company", "set", "acme", "auth", "subscription", "--unattended"], home: home)
        #expect(on.status == 0, "\(on.stderr)")
        let c = try #require(try store.company(id: id))
        #expect(c.unattendedSubscription && c.unattendedSubscriptionAt != nil)
        #expect(try brahma(["company", "set", "acme", "auth", "subscription"], home: home).status == 0)
        #expect(try store.company(id: id)?.unattendedSubscription == false)
        #expect(try brahma(["company", "set", "acme", "auth", "api-key"], home: home).stderr.contains("brahma billing"))
        #expect(try brahma(["company", "set", "acme", "auto-merge-small", "on"], home: home).status == 0)
        #expect(try brahma(["company", "set", "acme", "auto-merge-small", "maybe"], home: home).status != 0)
    }

    /// Ruling 72: a new company starts in personal mode (no provider key of its own can exist yet); storing a provider key for a
    /// company still in personal mode that has run no turn prints how to switch — never for a test key, an api-key company or a
    /// company that has run turns.
    @Test func personalModeNudgeWhenAProviderKeyIsStored() throws {
        let (home, store, id) = try acme()
        #expect(try store.billingMode(companyId: id) == .subscription)
        let key = ["sk", "ant", "api03", String(repeating: "x", count: 24)].joined(separator: "-")
        let set = try brahma(["secret", "set", "acme", "ANTHROPIC_API_KEY"], home: home, stdin: key + "\n")
        #expect(set.status == 0, "\(set.stderr)")
        #expect(set.stdout.contains("this company is in personal mode; switch with brahma billing acme api-key --monthly-cap <usd>"), "\(set.stdout)")
        #expect(try store.billingMode(companyId: id) == .subscription, "the nudge changes nothing")
        // Task 15 fix-in: another provider's key points to routing a model class to that provider, never to billing api-key.
        let openai = try brahma(["secret", "set", "acme", "BRAHMA_KEY_OPENAI"], home: home,
                                stdin: ["sk", "proj", String(repeating: "y", count: 24)].joined(separator: "-") + "\n")
        #expect(openai.status == 0, "\(openai.stderr)")
        #expect(openai.stdout.contains("this company is in personal mode; to use this key, route a model class to it with brahma company "
                                       + "models acme <class>=openai/<model>"), "\(openai.stdout)")
        #expect(!openai.stdout.contains("billing acme api-key"), "\(openai.stdout)")
        // Another company created now still starts in personal mode (Ruling 72 replaces 7′'s default).
        #expect(try brahma(["company", "create", "Beta", "--goal", "g", "--agents", "0"], home: home).status == 0)
        #expect(try store.companies().first { $0.name == "Beta" }?.billingMode == .subscription)
        // A non-provider secret, or a company on api-key: no nudge.
        let other = try brahma(["secret", "set", "acme", "SOME_API_TOKEN"], home: home, stdin: "value-0123456789abcdef\n")
        #expect(other.status == 0 && !other.stdout.contains("personal mode"), "\(other.stdout)")
        #expect(try brahma(["billing", "acme", "api-key", "--monthly-cap", "5"], home: home).status == 0)
        #expect(!(try brahma(["secret", "set", "acme", "ANTHROPIC_API_KEY"], home: home, stdin: key + "\n").stdout.contains("personal mode")))
    }

    /// Ruling 73: the help says agent turns go through the gateway while the owner's own chats use the owner's login; a key-billed
    /// company's billing view says it too. No vendor name in product terms.
    @Test func helpSaysOwnChatsUseTheLogin() throws {
        let (home, _, _) = try acme()
        let help = try brahma(["billing", "--help"], home: home)
        let flat = help.stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(flat.contains("On api-key, agent turns run through the gateway; fallback uses the gateway only while the subscription "
                              + "is limited; your own chats with the company use your login."), "\(help.stdout)")
        #expect(!flat.contains("On api-key and fallback"), "Task 15 fix-in: fallback is not overstated")
        #expect(!flat.contains("Claude login"))
        let fallback = try brahma(["billing", "acme", "fallback", "--monthly-cap", "5"], home: home).stdout
        #expect(fallback.contains("fallback uses the gateway only while the subscription is limited; your own chats with the company use your login"),
                "\(fallback)")
        #expect(!fallback.contains("agent turns run through the gateway"), "\(fallback)")
        #expect(try brahma(["billing", "acme", "api-key"], home: home).stdout
            .contains("agent turns run through the gateway; your own chats with the company use your login"))
    }

    /// Ruling 72 (b): `company create … --api-key-provider <p> --monthly-cap <usd>` sets the provider's caps; with no key of its
    /// own yet the company starts in personal mode and the next step is printed; an unknown provider is refused before anything.
    @Test func createWithAPIKeyProvider() throws {
        let owner = try OwnerTestHome()
        let made = try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0", "--api-key-provider", "openai", "--monthly-cap", "40"],
                              home: owner.url)
        #expect(made.status == 0, "\(made.stderr)")
        // Task 15 fix-in: another provider's key is used by routing a model class to it, never by billing api-key.
        #expect(made.stdout.contains("Next: set the key with brahma secret set acme BRAHMA_KEY_OPENAI, then route a model class to it with "
                                     + "brahma company models acme <class>=openai/<model>"), "\(made.stdout)")
        #expect(!made.stdout.contains("brahma billing acme api-key"), "\(made.stdout)")
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        #expect(c.billingMode == .subscription)
        #expect(try store.providerCaps(companyId: c.id, provider: "openai") == ProviderCaps(monthlyUSD: 40, dailyUSD: 2))
        let unknown = try brahma(["company", "create", "Beta", "--goal", "g", "--agents", "0", "--api-key-provider", "nope", "--monthly-cap", "1"],
                                 home: owner.url)
        #expect(unknown.status != 0 && unknown.stderr.contains("no such provider: nope"), "\(unknown.stderr)")
        #expect(try store.companies().count == 1, "nothing was created")
        #expect(try brahma(["company", "create", "Gamma", "--goal", "g", "--agents", "0", "--api-key-provider", "openai"], home: owner.url)
            .stderr.contains("go together"))
        let refused = try brahma(["company", "create", "Delta", "--goal", "g", "--agents", "0", "--api-key-provider", "openai", "--monthly-cap", "1"],
                                 home: owner.url, extra: ["BRAHMA_AGENT_ID": "a1"])
        #expect(refused.status != 0 && refused.stdout.isEmpty)
        #expect(try store.companies().count == 1)
    }

    @Test func authOptInRefusedInsideAgentTurn() throws {
        let (home, store, id) = try acme()
        let r = try brahma(["company", "set", "acme", "auth", "subscription", "--unattended"], home: home, extra: ["BRAHMA_AGENT_ID": "a1"])
        #expect(r.status != 0 && r.stdout.isEmpty)
        #expect(try store.company(id: id)?.unattendedSubscription == false)
    }
}
