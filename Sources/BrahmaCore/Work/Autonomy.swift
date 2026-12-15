import Foundation
import GRDB

/// How much the owner wants to be asked.
public enum AutonomyPreset: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case everything, important, auto

    public var title: String {
        switch self {
        case .everything: "Ask me everything"
        case .important: "Ask me what matters"
        case .auto: "Auto"
        }
    }
}

/// What the owner does with an ask: approve it, or only be told (FYI).
public enum OwnerRole: String, Sendable, Equatable { case approve, fyi }

public enum AutonomyPolicy {
    /// Plan O review (O11/O12): the supersede rule `Store.internalDecide` applies, in the words the approvals page shows.
    public static let supersedeRule = "An ask that replaces one you decided, or are still deciding, always comes back to you."

    /// Owner ruling (2026-12-15): an ask that carries taint (it came from outside content) always waits for the owner, whatever
    /// the preset; its agent approver's decide records a recommendation and a note only (`Store.internalDecide`), and an Ultra
    /// boost it files is never approved by policy (`Store.routeUltra`). Shown on the approvals page.
    public static let outsideContentRule = "An ask that came from outside content always waits for you; an agent approver only adds its note."

    /// The supersede rule itself: an ask that replaces `old` goes to the owner when the owner decided `old` or is deciding it.
    static func supersedeReturnsToOwner(_ old: Ask) -> Bool {
        old.status == .pendingOwner || old.decidedBy == "owner" || old.ownerDecidedAt != nil
    }

    /// The table, in order:
    /// ```
    /// reserved category (any kind)       → approve under every preset
    /// info, engineAlert, reserved kinds  → approve (needs the owner) under every preset
    /// goal-changing decision             → approve under every preset
    /// everything:  every decision kind   → approve
    /// important:   prd, architecture, release → approve; sprintPlan → fyi; other, boost → risk == .high ? approve : fyi
    /// auto:        every decision kind   → fyi
    /// ```
    /// An ask that carries taint is the owner's whatever this table says (`outsideContentRule`).
    public static func ownerRole(kind: AskKind, risk: AskRisk, category: String?, preset: AutonomyPreset, pack: IndustryPack?,
                                 decisionClass: DecisionClass = .taste) -> OwnerRole {
        ownerRole(kind: kind, risk: risk, category: category, preset: preset, extraReserved: pack?.reservedCategories ?? [],
                  decisionClass: decisionClass)
    }

    static func ownerRole(kind: AskKind, risk: AskRisk, category: String?, preset: AutonomyPreset, extraReserved: [String],
                          decisionClass: DecisionClass = .taste) -> OwnerRole {
        if ReservedMatters.isReserved(category, extra: extraReserved) { return .approve }
        if !kind.isDecision || kind.isReservedKind { return .approve }
        if decisionClass == .goalChanging { return .approve }
        switch preset {
        case .everything: return .approve
        case .auto: return .fyi
        case .important:
            switch kind {
            case .prd, .architecture, .release: return .approve
            case .sprintPlan: return .fyi
            default: return risk == .high ? .approve : .fyi
            }
        }
    }
}
