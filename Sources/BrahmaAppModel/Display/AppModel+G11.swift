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

    /// G10–G12a fix round 1 (MUST 1): the engine's banners draw while the values can't be read (the app-wide gate `.unread`):
    /// engine sentences are `Shown.engine`; a banner with a detail is gated, and falls back to its sentence without the detail.
    public var shownHoldBanner: Shown? { work.hold.map { HoldText.shownBanner($0, gate: appWideGate) } }
    public var shownStopBanner: Shown? { stopBanner == nil ? nil : shownUnfinishedRestore ?? EngineLabels.stopBanner }
    /// What Resume asks about first: the restore that has not finished, as the banner says it. Without the snapshot's path while the
    /// values can't be read (or when it holds one): what to do is said all the same.
    public var shownUnfinishedRestore: Shown? {
        snapshot.stop?.unfinishedRestore.map { restore in
            let gate = appWideGate
            return gate.isRead && !gate.holds(restore.sentence) ? gate.show(restore.sentence) : EngineLabels.unfinishedRestore(restore)
        }
    }
    public var shownSandboxBanner: Shown? {
        sandboxBanner.map { raw in
            let gate = appWideGate
            return gate.isRead && !gate.holds(raw) ? gate.show(raw) : EngineLabels.sandboxBanner
        }
    }
    /// G12a review: engine text only (two plan tiers), drawn whatever the gate.
    public var shownPlanMismatchAlert: Shown? { work.planMismatchTiers.map(PlanTierText.shownMismatch) }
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

    /// Final review F1: the engine runs without the login shell's `PATH` (it could not be read and none is saved): tools may
    /// be missing in turns, checks, previews and deploys. The service's own sentence (it names the shell and why), through
    /// the app-wide gate; the engine's fixed one while the stored values can't be read.
    public var shownToolPathWarning: Shown? {
        guard let warning = engine?.report?.toolPath?.warning else { return nil }
        let gate = appWideGate
        return gate.isRead ? gate.show(warning) : EngineLabels.toolPathWarningHidden
    }

    /// The banner's notice: the startup notice, else the engine's `PATH` warning.
    public var shownBannerNotice: Shown? { shownStartupNotice ?? shownToolPathWarning }
}

/// G10–G12a fix round 1: a display gate's generation token, for a view to watch (`onChange`) without holding the gate or a
/// `String` it could draw (Ruling G-R11: an identifier is typed).
public struct GateToken: Hashable, Sendable {
    let raw: String
}
