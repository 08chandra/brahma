import Foundation
import BrahmaCore

/// One org-chart problem the owner should see (an over-span manager, a company with no root).
public struct OrgIssueRow: Equatable, Sendable, Identifiable {
    public var id: Int64
    var kind: String
    var detail: String
    var agentId: String?

    public init(id: Int64, kind: String, detail: String, agentId: String? = nil) {
        self.id = id; self.kind = kind; self.detail = detail; self.agentId = agentId
    }
}

/// The selected company's work, Inbox and health, read in one pass.
public struct WorkSnapshot: Equatable, Sendable {
    /// Recent decisions stay rescindable this long.
    public static let recentDays = 14

    public var items: [WorkItem] = []
    /// Item id → its newest check run.
    public var latestRuns: [String: VerificationRun] = [:]
    public var leases: [WorkLease] = []
    /// Sprints that hold the team's one open sprint: pending approval, active and in review.
    public var openSprints: [Sprint] = []
    /// Asks waiting for the owner.
    public var inbox: [Ask] = []
    /// Policy-approved asks the owner has not acknowledged yet.
    public var fyi: [Ask] = []
    /// Approved in the last 14 days (acknowledged FYIs included): the owner can still rescind them.
    public var recentDecided: [Ask] = []
    public var stall = StallReport(running: 0, reasons: [])
    public var hold: EngineHold?
    public var orgIssues: [OrgIssueRow] = []
    public var totalItems = 0
    public var truncated = false
    /// Ask id → kind title as shown to the owner ("Brief & architecture" for a PRD in a small company).
    public var displayTitles: [String: String] = [:]
    /// Final wave B4, item 6: ask id → the ask's title as the owner is shown it (`Store.ownerShownTitles`: one line, gated
    /// against the stored values this process has loaded, `Store.titleHeldText` while they aren't). Inbox rows and cards show
    /// this, never `Ask.title`.
    public var shownTitles: [String: String] = [:]
    /// Pending asks whose document changed since it was proposed.
    public var changedDocuments: Set<String> = []
    /// The pack's extra reserved categories.
    var reservedCategories: [String] = []
    /// The 7-day pace, nil until a usage reading exists (under the pacing preset's reserve and burst).
    public var pace: Pace?
    /// Plan X1 Task 15: the owner-wide pacing preset, the company's weekly reserve under it, and its daily-share closure in
    /// force (the persisted state the engine holds, Ruling 77; nil: none).
    public var pacing: PacingPreset = .standard
    public var pacedReserve: Double = UsageGate.defaultReserve
    public var dailyShareClosure: DailyShareClosure?
    /// The closure could not be read: shown as unknown, never open (fix round 3).
    public var dailyShareUnknown = false
    /// $LE by work mode over the last 7 days.
    public var costByMode: [String: Double] = [:]
    /// The Budget view's Advanced row (Task 14u): `Ultra allowance <share>% of share · used <u>%`.
    var ultraAllowance: String?
    /// Set when the CLI reports a plan other than the configured one (the owner is asked to confirm).
    var planMismatch: String?
    /// G12a review: the same alert as its two tiers (`PlanTierText.shownMismatch`).
    var planMismatchTiers: PlanMismatch?
    /// The owner's time zone for every calendar-facing string.
    public var timeZone: TimeZone = .current
    /// The company's workspace, where documents named by asks live.
    var workspace: String = ""
    /// The company has a restore epoch the owner has not cleared (Plan C P2, Ruling 26): its restore alert offers the vouch.
    public var restoreVouchOpen = false
    /// Final wave B1, Ruling 28: the open restore epochs as this snapshot read them (oldest first): the ones the Inbox shows,
    /// and the only ones its vouch clears.
    var restoreEpochIds: [String] = []
    /// C2b-carry (b): for each pending alert about a file refused for its structure whose name collides with another refused
    /// file's, that file and every file it could be taken for (`Store.fileVouchChoice`), shown side by side in the Inbox.
    public var fileVouchChoices: [String: [FileVouch]] = [:]
    /// Final review half B: the owner's paired clients by id → the name the owner gave each (revoked ones too), and the
    /// company's slug: the Inbox names a client-filed ask `your client <name>` with the command that confirms it.
    var clientNames: [String: String] = [:]
    var companySlug = ""

    public static let empty = WorkSnapshot()

    public init() {}

    public static func load(store: Store, companyId: String, limit: Int = 5000) throws -> WorkSnapshot {
        var w = WorkSnapshot()
        guard let company = try store.company(id: companyId) else { return w }
        let now = Date()
        w.items = try store.workItems(companyId: companyId, filter: WorkItemFilter(limit: limit))
        w.totalItems = try store.workItemCount(companyId: companyId)
        w.truncated = w.totalItems > w.items.count
        w.latestRuns = try store.latestVerifications(companyId: companyId)
        w.leases = try store.leases(companyId: companyId)
        w.openSprints = try store.sprints(companyId: companyId, statuses: Set(SprintStatus.open))

        let asks = try store.asks(companyId: companyId, statuses: [.pendingOwner, .approved])
        w.inbox = asks.filter { $0.status == .pendingOwner }
        w.fyi = asks.filter { $0.status == .approved && $0.fyi && $0.acknowledgedAt == nil }
        let cutoff = now.addingTimeInterval(-Double(recentDays) * 86_400)
        let fyiIds = Set(w.fyi.map(\.id))
        w.recentDecided = asks.filter { $0.status == .approved && !fyiIds.contains($0.id) && ($0.ownerDecidedAt ?? $0.updatedAt) >= cutoff }
            .sorted { ($0.ownerDecidedAt ?? $0.updatedAt) > ($1.ownerDecidedAt ?? $1.updatedAt) }
        for ask in w.inbox + w.fyi + w.recentDecided {
            w.displayTitles[ask.id] = try store.displayTitle(ask)
        }
        w.shownTitles = store.ownerShownTitles(companyId: companyId, asks: w.inbox + w.fyi + w.recentDecided)
        for ask in w.inbox where try store.documentChanged(ask) { w.changedDocuments.insert(ask.id) }

        w.stall = try store.stallReport(companyId: companyId)
        w.hold = try store.engineHold()
        w.orgIssues = try store.orgIssues(companyId: companyId).compactMap { r in
            r.id.map { OrgIssueRow(id: $0, kind: r.kind, detail: r.detail, agentId: r.agentId) }
        }
        w.reservedCategories = store.catalog.pack(company.packId)?.reservedCategories ?? []
        w.timeZone = store.ownerTimeZone()
        w.workspace = company.workspacePath
        w.companySlug = company.slug
        w.clientNames = Dictionary(try store.ownerClients().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        w.restoreEpochIds = try store.openRestoreEpochList(companyId: companyId).map(\.id)
        w.restoreVouchOpen = !w.restoreEpochIds.isEmpty
        for ask in w.inbox where Store.isFileVouchAlert(ask) {
            if let choice = try store.fileVouchChoice(alertAskId: ask.id), !choice.colliding.isEmpty {
                w.fileVouchChoices[ask.id] = [choice.file] + choice.colliding
            }
        }
        let info = try store.latestRateLimit()
        w.pacing = store.activePacing()
        w.pacedReserve = store.pacedReserve(company, preset: w.pacing)
        w.pace = store.pacedPace(company, preset: w.pacing, info: info, now: now)
        let dailyShare = store.dailyShareDisplay(company, preset: w.pacing, now: now)
        w.dailyShareClosure = dailyShare.closure
        w.dailyShareUnknown = dailyShare == .unknown
        w.costByMode = try store.costByMode(companyId: companyId, since: now.addingTimeInterval(-7 * 86_400))
        w.ultraAllowance = UltraAllowanceText.line(share: company.ultraShare, allowance: try store.ultraAllowance(companyId: companyId, now: now))
        if let reported = try store.latestProbe()?.reportedSubscription, let tier = PlanTier(reportedSubscription: reported),
           tier != store.planTier() {
            w.planMismatch = PlanTierText.mismatch(reported: tier, configured: store.planTier())
            w.planMismatchTiers = PlanMismatch(reported: tier, configured: store.planTier())
        }
        return w
    }
}

public enum UltraAllowanceText {
    /// `Ultra allowance 15% of share · used 40%` (`used —` until the calibration knows the share in $LE).
    public static func line(share: Double, allowance: (totalLE: Double, usedLE: Double, leftLE: Double)?) -> String {
        let used = allowance.map { $0.totalLE > 0 ? "\(Int((min(1, $0.usedLE / $0.totalLE) * 100).rounded()))%" : "100%" } ?? "—"
        return "Ultra allowance \(Int((share * 100).rounded()))% of share · used \(used)"
    }
}

/// G12a review: the plan the account reports and the one Brahma is set to.
public struct PlanMismatch: Equatable, Sendable {
    public var reported: PlanTier
    public var configured: PlanTier
}

public enum PlanTierText {
    /// The alert as drawn: engine words and two tier names (`EngineToken.planTier`).
    public static func shownMismatch(_ m: PlanMismatch) -> Shown {
        .engine("Claude reports a \(EngineToken.planTier(m.reported)) plan, but Brahma is set to \(EngineToken.planTier(m.configured)). Brahma keeps the lower plan's limits until you confirm your plan in Settings.")
    }

    public static func name(_ tier: PlanTier) -> String {
        switch tier {
        case .pro: "Pro"
        case .max5x: "Max 5x"
        case .max20x: "Max 20x"
        }
    }

    /// The plan-tier confirmation alert: Brahma keeps the lower of the two until the owner confirms.
    public static func mismatch(reported: PlanTier, configured: PlanTier) -> String {
        "Claude reports a \(name(reported)) plan, but Brahma is set to \(name(configured)). Brahma keeps the lower plan's limits "
            + "until you confirm your plan in Settings."
    }
}
