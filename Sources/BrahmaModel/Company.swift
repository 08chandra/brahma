import Foundation
import GRDB
import BrahmaSafety
import BrahmaFoundation

public enum UsageMode: String, Codable, CaseIterable, Sendable { case low, balanced, max }

public enum CompanyStatus: String, Codable, Sendable { case running, paused }

public struct Company: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "company"

    public var id: String
    public var name: String
    public var slug: String
    public var goal: String
    public var workspacePath: String
    public var status: CompanyStatus
    public var usageMode: UsageMode
    public var priorityWeight: Int
    public var createdAt: Date
    public var packId: String = "software"
    public var packVersion: Int = 1
    /// Share of the weekly allowance kept for the owner; nil means the owner-wide setting (`1 - weeklyShare`).
    public var ownerReserve: Double? = nil
    /// How much the owner is asked (Task 11a); changing it never touches asks already waiting.
    public var autonomy: AutonomyPreset = .important
    /// The head of `refs/heads/main` the engine expects: recorded at ensureRepo, after each engine merge and when the owner
    /// accepts main. Claims and merges refuse while `main` is anything else (`Store.checkMain`).
    public var mainCommit: String? = nil
    /// The head the engine is about to move `main` to, written before the move. A crash between moving `main` and recording
    /// it leaves `main` here; the guard then accepts it and records it (`Store.checkMain`).
    public var pendingMainCommit: String? = nil
    /// Auto-approved items that landed in `main` (9c); every one is audited.
    public var autoMergeCount: Int = 0
    /// Risk-tiered auto-merge (9c) for this company: off until the owner switches it on (`Store.setAutoMergeSmall`, the CLI
    /// `brahma company set <company> auto-merge-small on`). The owner-wide switch (`Store.setAutoMerge`) must be on as well.
    public var autoMergeSmall: Bool = false
    /// The completion rule new sprints use unless the plan names one (the pack's `defaultCadence` at creation).
    public var cadence: CadenceKind = .sprint

    // Sandbox (5-lite, `"v5-sandbox"`). Changed only through `Store.updateSandbox`, which validates them; `updateCompany` keeps
    // the stored values.
    /// The company's default profile for every agent turn.
    public var permissionProfile: PermissionProfile = .sandboxed
    /// Role id → profile, overriding `permissionProfile` for that role.
    public var roleProfiles: [String: PermissionProfile] = [:]
    /// Owner-added Bash egress domains (on top of `CompanyNetwork.defaultRegistries`).
    public var allowedDomains: [String] = []
    /// Owner-added WebFetch domains (on top of the registries and `CompanyNetwork.defaultDocs`).
    public var webDomains: [String] = []
    /// Whether agent processes may listen on loopback (dev servers, test fixtures). In a sandboxed turn they may then connect to
    /// whatever listens on it, too.
    public var allowLocalBinding: Bool = true
    /// The owner closed the company's network (`"vN-closed-network"`): sandboxed turns, checks and previews have no host of the lists
    /// above and no local listening; the lists are kept for when it is opened again. Grants still add their hosts.
    package var networkClosed: Bool = false
    /// Extra read-only toolchain paths (absolute or `~/…`), readable on every turn when they exist.
    public var toolchainReadPaths: [String] = []
    /// The share of the company's weekly share (in $LE) its Ultra runs may use (`"v5-modes"`, Task 14u). Changed only by
    /// `Store.setUltraShare` (the owner's `brahma settings ultra-share`); `updateCompany` keeps the stored value.
    public var ultraShare: Double = UltraCaps.max5x.share

    // Smoke check on main (Plan L, `"vL-release"`). Changed only through `Store.setSmokeCheck` and the engine's smoke runs;
    // `updateCompany` keeps the stored values.
    /// The command the engine runs on every new `main` (and before every deploy); nil: none, and deploys are blocked.
    public var smokeCheck: CheckSpec? = nil
    /// The ops agent who set `smokeCheck` (its runs carry that agent's `BRAHMA_AGENT_ID`).
    public var smokeCheckSetById: String? = nil
    /// The open system bug filed when main went red (`"Main is red at <sha7>: smoke check failed"`), until a green run.
    public var redBugItemId: String? = nil

    // Start from an existing repo (Plan L Task 14, `"vL-import"`). Set once, at creation; `updateCompany` keeps the stored values.
    /// The folder or https URL the workspace was imported from (any userinfo stripped); nil for a greenfield company.
    public var importedFrom: String? = nil
    /// `main` as the import left it.
    public var importedCommit: String? = nil

    // Merge queue (Plan 4a, `"v4a-merge"`). Changed only through the owner-checked setters and the engine's merge writes;
    // `updateCompany` keeps the stored values. (`mainCommit` above predates 4a.)
    /// The check run on every merge candidate besides the item's own pinned check; nil: none.
    public var mainCheck: CheckSpec? = nil
    /// The ops agent who set `mainCheck` (its runs carry that agent's `BRAHMA_AGENT_ID`).
    public var mainCheckSetById: String? = nil
    /// How many approved items one merge batch carries (`MergeSettings.batchRange`).
    public var mergeBatchSize: Int = MergeSettings.defaultBatchSize
    public var mergeStrategy: MergeStrategy = .ff
    /// Why the merge queue is held (an engine-written reason); nil: running.
    public var mergeHold: String? = nil

    // Billing (Plan X1, `"vX1-gateway"`). Changed only through `Store.setBillingMode` and `Store.setUnattendedSubscription`
    // (owner-only); `updateCompany` keeps the stored values.
    /// How the company's turns are paid for.
    public var billingMode: BillingMode = .subscription
    /// The owner's recorded opt-in to unattended runs on the subscription (Ruling 7′); off: unattended runs need an API key.
    public var unattendedSubscription: Bool = false
    /// When the opt-in was recorded; nil while it is off.
    public var unattendedSubscriptionAt: Date? = nil
    // PR mode (Plan X8, `"vX5-pr"`). Changed only through `Store.setLanding` (the owner's `brahma company landing`);
    // `updateCompany` keeps the stored values.
    /// How approved items reach `main`: the local fast-forward, or a pushed branch and a pull request.
    public var landing: LandingMode = .local
    /// In PR mode, whether the engine merges a mergeable PR itself (needs a `merge-pr` grant); off: the owner merges on GitHub.
    public var engineMerge: Bool = false

    /// The profile a turn of an agent with this role runs under: the role's override, else the company's.
    public func profile(forRole role: String) -> PermissionProfile { roleProfiles[role] ?? permissionProfile }

    /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
    package init(
        id: String,
        name: String,
        slug: String,
        goal: String,
        workspacePath: String,
        status: CompanyStatus,
        usageMode: UsageMode,
        priorityWeight: Int,
        createdAt: Date,
        packId: String = "software",
        packVersion: Int = 1,
        ownerReserve: Double? = nil,
        autonomy: AutonomyPreset = .important,
        mainCommit: String? = nil,
        pendingMainCommit: String? = nil,
        autoMergeCount: Int = 0,
        autoMergeSmall: Bool = false,
        cadence: CadenceKind = .sprint,
        permissionProfile: PermissionProfile = .sandboxed,
        roleProfiles: [String: PermissionProfile] = [:],
        allowedDomains: [String] = [],
        webDomains: [String] = [],
        allowLocalBinding: Bool = true,
        networkClosed: Bool = false,
        toolchainReadPaths: [String] = [],
        ultraShare: Double = UltraCaps.max5x.share,
        smokeCheck: CheckSpec? = nil,
        smokeCheckSetById: String? = nil,
        redBugItemId: String? = nil,
        importedFrom: String? = nil,
        importedCommit: String? = nil,
        mainCheck: CheckSpec? = nil,
        mainCheckSetById: String? = nil,
        mergeBatchSize: Int = MergeSettings.defaultBatchSize,
        mergeStrategy: MergeStrategy = .ff,
        mergeHold: String? = nil,
        billingMode: BillingMode = .subscription,
        unattendedSubscription: Bool = false,
        unattendedSubscriptionAt: Date? = nil,
        landing: LandingMode = .local,
        engineMerge: Bool = false
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.goal = goal
        self.workspacePath = workspacePath
        self.status = status
        self.usageMode = usageMode
        self.priorityWeight = priorityWeight
        self.createdAt = createdAt
        self.packId = packId
        self.packVersion = packVersion
        self.ownerReserve = ownerReserve
        self.autonomy = autonomy
        self.mainCommit = mainCommit
        self.pendingMainCommit = pendingMainCommit
        self.autoMergeCount = autoMergeCount
        self.autoMergeSmall = autoMergeSmall
        self.cadence = cadence
        self.permissionProfile = permissionProfile
        self.roleProfiles = roleProfiles
        self.allowedDomains = allowedDomains
        self.webDomains = webDomains
        self.allowLocalBinding = allowLocalBinding
        self.networkClosed = networkClosed
        self.toolchainReadPaths = toolchainReadPaths
        self.ultraShare = ultraShare
        self.smokeCheck = smokeCheck
        self.smokeCheckSetById = smokeCheckSetById
        self.redBugItemId = redBugItemId
        self.importedFrom = importedFrom
        self.importedCommit = importedCommit
        self.mainCheck = mainCheck
        self.mainCheckSetById = mainCheckSetById
        self.mergeBatchSize = mergeBatchSize
        self.mergeStrategy = mergeStrategy
        self.mergeHold = mergeHold
        self.billingMode = billingMode
        self.unattendedSubscription = unattendedSubscription
        self.unattendedSubscriptionAt = unattendedSubscriptionAt
        self.landing = landing
        self.engineMerge = engineMerge
    }
}
