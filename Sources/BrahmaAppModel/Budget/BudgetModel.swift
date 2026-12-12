import Foundation
import BrahmaCore

/// The Budget view (Plan ML Task 9, ruling h): a sidebar row of its own. Panels WEEKLY (3a's pace line), BY MODE (3a's
/// mode breakdown) and STORAGE (`StorageModel`). The top bar's "Budget by mode" popover stays as it is; later panels (the
/// allowance row, owner requests) attach here.
@MainActor
public struct BudgetModel {
    public nonisolated static let panels = ["WEEKLY", "BY MODE", "STORAGE"]
    /// Plan X1 Task 18: the panels after STORAGE.
    public nonisolated static let providerSpendPanel = "PROVIDER SPEND"
    public nonisolated static let pacingPanel = "PACING"
    public nonisolated static let noSpend = "No spend recorded this week."
    /// WEEKLY before the week has a pace (no calibration yet).
    public nonisolated static let noPace = "No weekly pace yet."

    public let paceLine: String
    public let modeBreakdownLine: String?
    public let storage: StorageModel
    /// Plan X1 Task 17: the company's gateway spend per provider (`providerSpendRows`, gated by Task 18's `BillingModel`); empty
    /// when it has none. Shown by Budget's PROVIDER SPEND panel.
    public let providerSpend: [ProviderSpendRow]

    public init(paceLine: String, modeBreakdownLine: String?, storage: StorageModel, providerSpend: [ProviderSpendRow] = []) {
        self.paceLine = paceLine
        self.modeBreakdownLine = modeBreakdownLine
        self.storage = storage
        self.providerSpend = providerSpend
    }

    /// One provider's gateway spend for the company: today's and this month's dollars (owner's calendar), each against its cap.
    public struct ProviderSpendRow: Equatable, Sendable {
        public var provider: String
        /// `$1.20 of $5.00 today`, or `$1.20 today (no cap)`.
        public var today: String
        public var month: String
        /// A cap reached: its reason (`openai daily cap reached ($2.00 of $2.00); resets …`); nil while open.
        public var closed: String?

        public init(provider: String, today: String, month: String, closed: String?) {
            self.provider = provider; self.today = today; self.month = month; self.closed = closed
        }
    }

    public nonisolated static let providerSpendUnreadable = "Provider spend could not be read."

    /// Every provider the company has caps for or spent on this month, in provider order. Throws when the store can't be read.
    public nonisolated static func providerSpendRows(store: Store, companyId: String, now: Date) throws -> [ProviderSpendRow] {
        guard let company = try store.company(id: companyId) else { return [] }
        let zone = store.ownerTimeZone()
        var rows: [ProviderSpendRow] = []
        for p in try store.providers() {
            let caps = try store.providerCaps(companyId: companyId, provider: p.id)
            let day = try store.spend(companyId: companyId, provider: p.id, period: .day, now: now)
            let month = try store.spend(companyId: companyId, provider: p.id, period: .month, now: now)
            guard caps != nil || month > 0 else { continue }
            func text(_ spent: Double, _ cap: Double?, _ period: String) -> String {
                cap.map { "\(money(spent)) of \(money($0)) \(period)" } ?? "\(money(spent)) \(period) (no cap)"
            }
            let state = try store.providerSpendState(companyId: companyId, provider: p.id, now: now)
            rows.append(ProviderSpendRow(provider: p.id, today: text(day, caps?.dailyUSD, "today"), month: text(month, caps?.monthlyUSD, "this month"),
                                         closed: state.resetsAt == nil ? nil : state.reason(provider: p.id, companySlug: company.slug, timeZone: zone)))
        }
        return rows
    }

    nonisolated static func money(_ v: Double) -> String { "$" + String(format: "%.2f", v) }

    /// BY MODE's text.
    public var byModeText: String { modeBreakdownLine ?? Self.noSpend }
}

extension AppModel {
    /// Work › Budget of the selected company; nil until Budget was opened.
    public var budget: BudgetModel? {
        storage.map { BudgetModel(paceLine: paceLine ?? BudgetModel.noPace, modeBreakdownLine: modeBreakdownLine, storage: $0,
                                  providerSpend: providerSpend) }
    }

    /// Plan X1 Task 17: the selected company's gateway spend per provider, as Task 18's `BillingModel` last read it (every
    /// string gated against the company's stored values); unreadable: one row saying so (never an empty table that reads as no
    /// spend).
    var providerSpend: [BudgetModel.ProviderSpendRow] {
        guard selectedCompanyId != nil else { return [] }
        if billing.errorMessage == BillingModel.unreadable {
            return [BudgetModel.ProviderSpendRow(provider: "—", today: BudgetModel.providerSpendUnreadable, month: "", closed: nil)]
        }
        return billing.spendRows
    }

    /// The storage meter, made on first use, pointed at the selected company (cached measurements are reused).
    @discardableResult
    public func ensureStorage() -> StorageModel? {
        guard let companyId = selectedCompanyId else { return nil }
        let model = storage ?? StorageModel(store: store, paths: paths, sizing: storageSizing)
        storage = model
        Task { await model.show(companyId: companyId) }
        return model
    }
}
