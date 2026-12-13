import Foundation
import BrahmaCore

/// The Budget view (Plan ML Task 9, ruling h): a sidebar row of its own. Panels WEEKLY (3a's pace line), BY MODE (3a's
/// mode breakdown) and STORAGE (`StorageModel`). The top bar's "Budget by mode" popover stays as it is; later panels (the
/// allowance row, owner requests) attach here.
@MainActor
public struct BudgetModel {
    public nonisolated static let panels = ["WEEKLY", "BY MODE", "STORAGE"]
    /// Plan G12a: as drawn.
    public nonisolated static let shownPanels: [Shown] = [.engine("WEEKLY"), .engine("BY MODE"), .engine("STORAGE")]
    /// Plan X1 Task 18: the panels after STORAGE (Plan G: as drawn).
    public nonisolated static let providerSpendPanel: Shown = .engine("PROVIDER SPEND")
    public nonisolated static let pacingPanel: Shown = .engine("PACING")
    public nonisolated static let noSpend = "No spend recorded this week."
    /// WEEKLY before the week has a pace (no calibration yet).
    public nonisolated static let noPace = "No weekly pace yet."

    let paceLine: String
    let modeBreakdownLine: String?
    /// Plan G12b: WEEKLY's line as drawn, dimmed before the week has a pace.
    public func shownPace(_ gate: DisplayGate) -> Shown { gate.line(paceLine.uppercased(), max: 400) }
    public var hasPace: Bool { paceLine != Self.noPace }
    /// Plan G12b: BY MODE's text as drawn, dimmed when nothing was spent.
    public func shownByMode(_ gate: DisplayGate) -> Shown { gate.show(byModeText) }
    public var hasModeBreakdown: Bool { modeBreakdownLine != nil }
    public let storage: StorageModel
    /// Plan X1 Task 17: the company's gateway spend per provider (`providerSpendRows`, as Task 18's `BillingModel` last read
    /// it), raw; empty when it has none. Plan G: drawn through the company's gate (`shownProviderSpend`).
    let providerSpend: [ProviderSpendRow]
    /// The spend could not be read: PROVIDER SPEND draws one row saying so (never an empty table that reads as no spend).
    let providerSpendUnread: Bool

    public init(paceLine: String, modeBreakdownLine: String?, storage: StorageModel, providerSpend: [ProviderSpendRow] = [],
                providerSpendUnread: Bool = false) {
        self.paceLine = paceLine
        self.modeBreakdownLine = modeBreakdownLine
        self.storage = storage
        self.providerSpend = providerSpend
        self.providerSpendUnread = providerSpendUnread
    }

    /// Plan G over X1: PROVIDER SPEND's rows as drawn through `gate` (the company's observed gate).
    public func shownProviderSpend(_ gate: DisplayGate) -> [ShownProviderSpendRow] {
        if providerSpendUnread {
            return [ShownProviderSpendRow(id: 0, provider: .engine("—"), today: .engine("Provider spend could not be read."), month: .empty,
                                          closed: nil)]
        }
        return providerSpend.enumerated().map { $1.shown(gate, id: $0) }
    }

    /// One provider's gateway spend for the company: today's and this month's dollars (owner's calendar), each against its cap.
    /// Raw (Plan G: internal fields; a view draws `ShownProviderSpendRow`).
    public struct ProviderSpendRow: Equatable, Sendable {
        var provider: String
        /// `$1.20 of $5.00 today`, or `$1.20 today (no cap)`.
        var today: String
        var month: String
        /// A cap reached: its reason (`openai daily cap reached ($2.00 of $2.00); resets …`); nil while open.
        var closed: String?

        public init(provider: String, today: String, month: String, closed: String?) {
            self.provider = provider; self.today = today; self.month = month; self.closed = closed
        }

        /// The row as drawn: the provider id (company-configured) and every line gated.
        func shown(_ gate: DisplayGate, id: Int) -> ShownProviderSpendRow {
            ShownProviderSpendRow(id: id, provider: gate.line(provider, max: 64), today: gate.line(today), month: gate.line(month),
                                  closed: closed.map { gate.line($0, max: 400) })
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
    var byModeText: String { modeBreakdownLine ?? Self.noSpend }
}

extension AppModel {
    /// Work › Budget of the selected company; nil until Budget was opened.
    public var budget: BudgetModel? {
        storage.map { BudgetModel(paceLine: paceLine ?? BudgetModel.noPace, modeBreakdownLine: modeBreakdownLine, storage: $0,
                                  providerSpend: providerSpend, providerSpendUnread: selectedCompanyId != nil && billing.isUnread) }
    }

    /// Plan X1 Task 17: the selected company's gateway spend per provider, as Task 18's `BillingModel` last read it (every
    /// string gated against the company's stored values); unreadable: one row saying so (never an empty table that reads as no
    /// spend).
    var providerSpend: [BudgetModel.ProviderSpendRow] {
        guard selectedCompanyId != nil, !billing.isUnread else { return [] }
        return billing.rawSpendRows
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

/// Plan G over X1: one row of PROVIDER SPEND as drawn.
public struct ShownProviderSpendRow: Equatable, Sendable, Identifiable {
    public var id: Int
    public var provider: Shown
    public var today: Shown
    public var month: Shown
    public var closed: Shown?
}
