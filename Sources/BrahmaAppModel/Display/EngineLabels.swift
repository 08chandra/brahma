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
    /// The stop of a restore that has not finished, while the sentence naming its snapshot can't be shown.
    /// `UnfinishedRestore.sentence` without the snapshot's name and path.
    static func unfinishedRestore(_ restore: UnfinishedRestore) -> Shown {
        switch (restore.rebuiltAt, restore.files != nil) {
        case (nil, true):
            .engine("A restore has not finished. Files may be missing, and files you purged may be back, until it is repeated. Automatic backups wait. If no restore is running, run this before you resume: brahma restore <snapshot> --with-files. The snapshot's path can't be shown here.")
        case (nil, false):
            .engine("A restore has not finished. Search may miss things until it is repeated. Automatic backups wait. If no restore is running, run this before you resume: brahma restore <snapshot>. The snapshot's path can't be shown here.")
        case (let time?, true):
            .engine("A restore has not finished. Files may be missing, and files you purged may be back, until it is repeated. Automatic backups wait. If no restore is running, run this before you resume: brahma restore --at \(time, pattern: "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", timeZone: .gmt) --with-files")
        case (let time?, false):
            .engine("A restore has not finished. Search may miss things until it is repeated. Automatic backups wait. If no restore is running, run this before you resume: brahma restore --at \(time, pattern: "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", timeZone: .gmt)")
        }
    }
    public static let stopButton: Shown = .engine("STOP EVERYTHING")
    public static let fullWarning: Shown = .engine("Full lets agents do anything your account can, including installing software and reading your files.")
    public static let testKeyCaption: Shown = .engine("Test keys are given to agents as environment variables. Other keys stay with the engine.")
    /// G10–G12a fix round 1 (MUST 1): the banners drawn while values can't be read.
    public static let valuesUnreadBanner: Shown = .engine("Stored values can't be read — company text is hidden until they can.")
    public static let noSecretStoreBanner: Shown = .engine("Brahma can't read its secrets: no secret store is available in this app.")
    static let alertsUnreadBanner: Shown = .engine("Brahma can't read the credentials for your phone alerts, so none are sent. Press Load secrets (macOS may ask you to allow it).")
    public static let secretsHeldBanner: Shown = .engine("Brahma can't read some of its secrets; agents are paused. Run `brahma secret load` or press Load secrets in the app.")
    /// G12a review: the startup notice and an error while the values can't be read (an unread gate). A read gate withholds a
    /// text holding a value as any other (D1).
    public static let startupNoticeHidden: Shown = .engine("Brahma started with a warning. Its details are hidden until your stored values can be checked.")
    public static let toolPathWarningHidden: Shown = .engine("The engine could not read your login shell's PATH, so tools installed with Homebrew or nvm may be missing in agent turns. Run brahma engine status in Terminal for why.")
    public static let errorHidden: Shown = .engine("Something failed. The details are hidden until your stored values can be checked.")
    public static let sandboxBanner: Shown = .engine("Sandbox check failed or pending — see Inbox")
    /// X8-51 (Plan G over X8): the narrow row's and the board card's EXTERNAL icon (tooltip and accessibility label);
    /// `ItemRow.externalHelp` is the same literal.
    public static let externalHelp: Shown = .engine("External: imported from outside, untrusted")
    /// Plan G final fix wave (MUST 2, D6): an open editor while the values can't be read (its draft kept, hidden, unsaved);
    /// a field re-gated mid-edit; a page whose new value can't be redacted.
    public static let editingPaused: Shown = .engine("Stored values can't be read — editing paused. Your edit is kept and comes back when they can.")
    public static let redactedMidEdit: Shown = .engine("A stored value is now in a field you were editing: that field is shown redacted (or withheld and locked). Your other edits are kept.")
    public static let editingLocked: Shown = .engine("This text now holds a stored value that can't be redacted: editing is locked. Cancel closes the editor without saving.")
    public static let fullAccessLabel: Shown = .engine("Full access: Full lets agents do anything your account can, including installing software and reading your files.")
}

/// Plan G12a: a ref kind's chip (`OpenedRef.kindChip`: the kind, upper case), as drawn.
extension WorkRefKind {
    public var shownChip: Shown {
        switch self {
        case .file: .engine("FILE")
        case .diff: .engine("DIFF")
        case .commit: .engine("COMMIT")
        case .item: .engine("ITEM")
        case .ask: .engine("ASK")
        case .kb: .engine("KB")
        case .memory: .engine("MEMORY")
        case .artifact: .engine("ARTIFACT")
        case .resource: .engine("RESOURCE")
        case .preview: .engine("PREVIEW")
        case .run: .engine("RUN")
        case .release: .engine("RELEASE")
        case .message: .engine("MESSAGE")
        case .thread: .engine("THREAD")
        case .agent: .engine("AGENT")
        case .channel: .engine("CHANNEL")
        case .sprint: .engine("SPRINT")
        case .fact: .engine("FACT")
        }
    }
}

/// Plan G12a: a Show group's header (`ShowBarModel.groupTitle`), as drawn.
extension ShowGroup {
    public var shownTitle: Shown {
        switch self {
        case .top: .engine("TOP HIT")
        case .answer: .engine("ANSWER")
        case .items: .engine("ITEMS")
        case .asks: .engine("ASKS")
        case .files: .engine("FILES")
        case .commits: .engine("COMMITS")
        case .artifactsResources: .engine("ARTIFACTS & RESOURCES")
        case .handbook: .engine("HANDBOOK")
        case .memory: .engine("MEMORY")
        case .messages: .engine("MESSAGES")
        case .people: .engine("PEOPLE")
        case .releases: .engine("RELEASES")
        case .sprints: .engine("SPRINTS")
        case .activity: .engine("ACTIVITY")
        case .previews: .engine("PREVIEWS")
        }
    }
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

extension MergeStrategy {
    /// Plan G12a: the strategy's name as drawn (engine words).
    public var shownTitle: Shown {
        switch self {
        case .ff: .engine("Rebase + fast-forward")
        case .merge: .engine("Rebase + merge commit")
        }
    }
}

// MARK: - Plan G over X1 and X6a: the new engine enums' titles as drawn (each its raw value, a literal)

extension ModelClass {
    public var shownTitle: Shown {
        switch self {
        case .deep: .engine("deep")
        case .standard: .engine("standard")
        case .fast: .engine("fast")
        }
    }
}

extension ModelProbeLevel {
    public var shownTitle: Shown {
        switch self {
        case .agent: .engine("agent")
        case .textOnly: .engine("textOnly")
        case .unavailable: .engine("unavailable")
        }
    }
}

extension RouteScope {
    public var shownTitle: Shown {
        switch self {
        case .company: .engine("company")
        case .role: .engine("role")
        case .agent: .engine("agent")
        }
    }
}

extension BillingMode {
    public var shownTitle: Shown {
        switch self {
        case .subscription: .engine("subscription")
        case .apiKey: .engine("api-key")
        case .fallback: .engine("fallback")
        }
    }
}

extension PacingPresetName {
    public var shownTitle: Shown {
        switch self {
        case .conservative: .engine("conservative")
        case .standard: .engine("standard")
        case .full: .engine("full")
        }
    }
}
