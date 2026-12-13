import Foundation
import BrahmaCore

/// Plan G11: engine enums' titles as drawn (`Shown.engine`, each a literal), so a view never draws an enum's `String` title.
extension HostingProviderID {
    public var shownTitle: Shown {
        switch self {
        case .cloudflarePages: .engine("Cloudflare Pages")
        case .vercel: .engine("Vercel")
        }
    }
}

/// Plan G11: BrahmaCore's engine sentences as `Shown` (each the same literal; `ShownRowsTests.engineLabelsMatchTheirConstants`
/// pins them to the constants, which BrahmaCore keeps).
public enum EngineLabels {
    public static let stopConfirm: Shown = .engine("Stop every agent, check, preview and deploy in all companies now? Nothing runs until you resume.")
    public static let stopBanner: Shown = .engine("Everything is stopped. Resume when you're ready.")
    public static let stopButton: Shown = .engine("STOP EVERYTHING")
    public static let fullWarning: Shown = .engine("Full lets agents do anything your account can, including installing software and reading your files.")
    public static let testKeyCaption: Shown = .engine("Test keys are given to agents as environment variables. Other keys stay with the engine.")
    public static let fullAccessLabel: Shown = .engine("Full access: Full lets agents do anything your account can, including installing software and reading your files.")
}

extension AutonomyPreset {
    public var shownTitle: Shown {
        switch self {
        case .everything: .engine("Ask me everything")
        case .important: .engine("Ask me what matters")
        case .auto: .engine("Auto")
        }
    }
}

extension AppModel {
    /// Plan G11: the usage lines (engine numbers and words), through the selected company's gate.
    public var shownUsageLine: Shown { displayGate(for: selectedCompanyId).line(usageLine, max: 400) }
    /// Upper case, as the top bar draws it (cased before the gate).
    public var shownUsageGateLine: Shown? { usageGateLine.map { displayGate(for: selectedCompanyId).line($0.uppercased(), max: 400) } }
}

/// Plan G11: engine enums' segment titles, as engine literals (the segmented control upper-cases engine literals only).
extension PermissionProfile {
    public var segmentTitle: StaticString {
        switch self {
        case .sandboxed: "Sandboxed"
        case .workspace: "Workspace"
        case .full: "Full"
        }
    }
}

extension PushDetail {
    public var segmentTitle: StaticString {
        switch self {
        case .counts: "counts"
        case .titles: "titles"
        }
    }
}

extension GrantScope {
    public var segmentTitle: StaticString {
        switch self {
        case .once: "once"
        case .item: "item"
        case .agent: "agent"
        case .role: "role"
        case .company: "company"
        }
    }
}

extension GrantDuration {
    public var segmentTitle: StaticString {
        switch self {
        case .turn: "turn"
        case .sprint: "sprint"
        case .always: "always"
        }
    }
}

extension MapMode {
    public var segmentTitle: StaticString {
        switch self {
        case .org: "ORG"
        }
    }
}
