import Foundation
import BrahmaSafety
import BrahmaFoundation

/// The Ultra caps per plan tier (design §3.6, pinned numbers).
public struct UltraCaps: Equatable, Sendable {
    /// `ultraShare`'s default: the share of the company's weekly share (in $LE) Ultra may use.
    public var share: Double
    /// Ultra runs per company per owner-calendar day.
    public var perCompanyDay: Int
    /// Of those, full Ultra runs (max5x: at most one).
    public var fullPerCompanyDay: Int
    /// Ultra turns running at once, engine-wide.
    public var concurrent: Int
    /// `CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS`.
    public var workflowAgents: Int
    /// Slots one Ultra turn takes: `1 + workflowAgents`. Admission needs one more free (for reviews and the critical path).
    public var slots: Int

    public static let max5x = UltraCaps(share: 0.15, perCompanyDay: 2, fullPerCompanyDay: 1, concurrent: 1, workflowAgents: 2, slots: 3)
    public static let max20x = UltraCaps(share: 0.15, perCompanyDay: 6, fullPerCompanyDay: 6, concurrent: 2, workflowAgents: 4, slots: 5)
    public static let pro = UltraCaps(share: 0, perCompanyDay: 0, fullPerCompanyDay: 0, concurrent: 0, workflowAgents: 0, slots: 0)

    public static func of(_ tier: PlanTier) -> UltraCaps {
        switch tier {
        case .max5x: max5x
        case .max20x: max20x
        case .pro: pro
        }
    }
}
