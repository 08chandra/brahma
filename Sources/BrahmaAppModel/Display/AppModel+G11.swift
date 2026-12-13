import Foundation
import BrahmaCore

/// Plan G11 (D1): the top bar's, the banners' and the stall lines' text as drawn. A stall reason or a hold detail can quote
/// company text (an item key, an agent's words, a path), so each is gated: the selected company's lines through its gate,
/// the engine-wide banners through the app-wide gate.
extension AppModel {
    private var selectedGate: DisplayGate { displayGate(for: selectedCompanyId) }

    /// Why nothing is running, gated; nil while anything runs.
    public var shownStallLine: Shown? { stallLine.map { selectedGate.line($0, max: 400) } }

    /// The WHY popover's reasons, each gated.
    public var shownStallReasons: [Shown] { work.stall.reasons.map { selectedGate.line($0, max: 400) } }

    public var shownHoldBanner: Shown? { holdBanner.map { appWideGate.show($0) } }
    public var shownStopBanner: Shown? { stopBanner.map { appWideGate.show($0) } }
    public var shownSandboxBanner: Shown? { sandboxBanner.map { appWideGate.show($0) } }
    public var shownPlanMismatchAlert: Shown? { planMismatchAlert.map { appWideGate.show($0) } }
    public var shownSprintLine: Shown? { sprintLine.map { selectedGate.line($0, max: 400) } }
    public var shownSprintLines: [Shown] { sprintLines.map { selectedGate.line($0, max: 400) } }
    /// Upper case as the top bar draws it (cased before the gate, never after).
    public var shownPaceLine: Shown? { paceLine.map { selectedGate.line($0.uppercased(), max: 200) } }
    public var shownModeBreakdownLine: Shown? { modeBreakdownLine.map { selectedGate.line($0, max: 400) } }
    public var shownUltraAllowanceLine: Shown? { ultraAllowanceLine.map { selectedGate.line($0, max: 400) } }

    /// The selected company's name as the window and the top bar draw it.
    public var shownCompanyName: Shown { selectedCompany.map { selectedGate.line($0.company.name) } ?? .engine("Brahma") }

    /// The app sets its startup warnings (raw; drawn through `shownStartupNotice`).
    public func setStartupNotice(_ notice: String?) { startupNotice = notice }
}

extension AppModel {
    /// The engine's failure line (EngineBanner), app-wide gate: it can quote a path or a tool's output.
    public var shownEngineFailure: Shown? {
        guard case .failed(let message)? = engine?.status else { return nil }
        return appWideGate.show(message)
    }
}
