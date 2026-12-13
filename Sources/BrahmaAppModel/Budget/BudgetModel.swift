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

    public init(paceLine: String, modeBreakdownLine: String?, storage: StorageModel) {
        self.paceLine = paceLine
        self.modeBreakdownLine = modeBreakdownLine
        self.storage = storage
    }

    /// BY MODE's text.
    var byModeText: String { modeBreakdownLine ?? Self.noSpend }
}

extension AppModel {
    /// Work › Budget of the selected company; nil until Budget was opened.
    public var budget: BudgetModel? {
        storage.map { BudgetModel(paceLine: paceLine ?? BudgetModel.noPace, modeBreakdownLine: modeBreakdownLine, storage: $0) }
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
