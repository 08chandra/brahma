import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

/// Plan ML Task 9: the Budget view (ruling h) — its sidebar row and launch target, and the WEEKLY, BY MODE and STORAGE panels.
@MainActor @Suite(.scratch) struct BudgetModelTests {
    @Test func budgetTargetAndRows() async throws {
        #expect(SelectTarget("budget") == .budget)
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let app = AppModel(store: store, paths: paths)
        let sizing = CountingSizing()
        app.storageSizing = sizing
        await app.load()
        #expect(app.selectedCompanyId == acme.id)
        #expect(app.budget == nil, "nothing is measured before Budget is opened")

        app.apply(.budget)
        #expect(app.sidebarSelection == .budget)
        let budget = try #require(app.budget)
        #expect(BudgetModel.panels == ["WEEKLY", "BY MODE", "STORAGE"])
        #expect(budget.paceLine == (app.paceLine ?? BudgetModel.noPace))
        #expect(budget.modeBreakdownLine == nil)
        #expect(budget.byModeText == "No spend recorded this week.")
        #expect(BudgetModel(paceLine: "7D on pace", modeBreakdownLine: "This week by mode: Standard 100%", storage: budget.storage).byModeText
                == "This week by mode: Standard 100%")

        try await eventually { budget.storage.report != nil }
        #expect(budget.storage.companyId == acme.id)
        #expect(budget.storage.rows.map(\.label) == ["DATABASE (EST.)", "WORKSPACE", "RESOURCES", "TRANSCRIPTS", "ARCHIVE", "TOTAL",
                                                     "BACKUPS (ALL COMPANIES)", "FREE DISK"])
        #expect(budget.storage.rows.first { $0.label == "WORKSPACE" }?.value == "1000 B")
        #expect(StorageModel.title == "STORAGE")
        #expect(StorageModel.footer.text
                == "HOT TIER: everything. Brahma keeps all records; nothing is deleted automatically. A warm archive tier comes later.")
        // The sidebar row.
        app.select(.missionControl)
        app.select(.budget)
        #expect(app.sidebarSelection == .budget)
        #expect(sizing.measurements == 1, "reopening Budget within the interval reuses the measurement")
    }

    /// Plan X1 Task 17: Budget's per-provider gateway spend — every provider the company has caps for or spent on this month,
    /// today's and this month's dollars against the caps, and a reached cap's reason. Task 18's PACING/BILLING panels show them.
    @Test func providerSpendRows() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        try store.setOwnerTimeZone("UTC")
        let now = Date()
        #expect(try BudgetModel.providerSpendRows(store: store, companyId: acme.id, now: now) == [], "no caps and no spend: no rows")
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 100, dailyUSD: 5), companyId: acme.id, provider: "anthropic")
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 40, dailyUSD: 2), companyId: acme.id, provider: "openai")
        for (provider, usd) in [("anthropic", 1.2), ("openai", 2.0)] {
            _ = try store.recordCharge(GatewayCharge(companyId: acme.id, turnId: nil, itemId: nil, agentId: "a", provider: provider, model: "m",
                                                     inputTokens: 1, outputTokens: 1, cacheReadTokens: 0, cacheWriteTokens: 0, usd: usd,
                                                     estimated: false, state: .settled, at: now))
        }
        let rows = try BudgetModel.providerSpendRows(store: store, companyId: acme.id, now: now)
        #expect(rows.map(\.provider) == ["anthropic", "openai"])
        #expect(rows[0] == BudgetModel.ProviderSpendRow(provider: "anthropic", today: "$1.20 of $5.00 today", month: "$1.20 of $100.00 this month",
                                                        closed: nil))
        #expect(rows[1].today == "$2.00 of $2.00 today" && rows[1].month == "$2.00 of $40.00 this month")
        #expect(rows[1].closed?.hasPrefix("openai daily cap reached ($2.00 of $2.00); resets ") == true, "\(rows[1])")
        // The app's Budget carries them for the selected company.
        let app = AppModel(store: store, paths: paths)
        await app.load()
        app.apply(.budget)
        await app.billing.reload()  // Task 18: Budget shows them as BillingModel read them, gated
        #expect(try #require(app.budget).providerSpend == rows)
    }
}
