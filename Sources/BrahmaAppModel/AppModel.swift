import Foundation
import Observation
import BrahmaCore
import BrahmaEngineClient

@MainActor @Observable
public final class AppModel {
    public private(set) var store: Store
    public let paths: BrahmaPaths
    @ObservationIgnored let clock: @Sendable () -> Date

    public private(set) var snapshot: Snapshot = .empty
    /// Plan O Task O18: bumped when something the Results read changed (`OutcomeStamp`, read with the snapshot while Mission
    /// Control is shown), never by a poll that found nothing new; the Results strip refreshes with it (`ResultsModel.refreshKey`).
    private(set) var outcomeGeneration = 0
    @ObservationIgnored private var outcomeStamp: (companyId: String, value: OutcomeStamp)?
    public private(set) var loaded = false
    public private(set) var activity: [ActivityEvent] = []
    private(set) var selectedCompanyId: String?
    public private(set) var sidebarSelection: SidebarItem = .missionControl
    /// The open channel or DM, nil for every other sidebar selection.
    public private(set) var chat: ChatModel?
    var selectedAgentId: String?
    public var presentedSheet: AppSheet?
    /// The last error, raw (Plan G11: drawn only as `shownError`, gated against every company's values).
    var errorMessage: String?
    /// Plan O Task O7: the per-banner nonces of actionable notices, in this process's memory only (a restart forgets them).
    @ObservationIgnored let noticeNonces = NoticeNonces()
    /// A test seam: sees every `decide` call's arguments and the principal it runs under (O6/O7 review item 2).
    @ObservationIgnored var decideObserver: ((_ askId: String, _ approve: Bool, _ note: String, _ acknowledgeChange: Bool,
                                              _ owner: OwnerPrincipal?) -> Void)?
    /// A standing startup warning (e.g. the dev/demo owner-key store is in use), shown above the detail pane (raw; drawn as
    /// `shownStartupNotice`).
    var startupNotice: String?
    /// Shown while this process cannot read every secret (agents are paused), or (Plan G2, owner decision 2) while a company's
    /// stored values can't be read for display: "Load secrets" asks the owner (`loadSecrets`). Drawn as `shownSecretsBanner`.
    internal(set) var secretsBanner: String?
    /// Plan G11: the app-wide gate (`appWideGate`), cached on the companies' gate tokens.
    @ObservationIgnored var appWideGateCache: (key: String, gate: DisplayGate)?
    /// Plan G2 (spec §6.4): each company's display gate (`displayGate(for:)`), observed: a change redraws every screen.
    public internal(set) var displayGates: [String: DisplayGate] = [:]
    /// The `Store.secretsVersion()` the gates were built at.
    @ObservationIgnored var displayGateVersion: String?
    @ObservationIgnored var displayGateGeneration = 0
    /// The generation of the read last published (`refreshDisplayGates`).
    @ObservationIgnored var displayGatePublishedGeneration = 0
    /// G fix round 1: when an unread company's values are read again (`refreshDisplayGates`), and the current backoff.
    @ObservationIgnored var displayGateRetryAt: Date?
    @ObservationIgnored var displayGateRetryDelay: TimeInterval = 0
    /// Plan G6 (spec §9): the backlog's and the merge queue's projections, one memo slot each.
    @ObservationIgnored let backlogMemo = ShownRowMemo<ShownItemRow>()
    @ObservationIgnored let mergeMemo = ShownMemo<[ShownMergeRow]>()
    /// Ruling G-R (a): `displayGates` as last published, for code off the main actor (`makeCardMaker`).
    @ObservationIgnored let displayGateBox = DisplayGateBox()
    /// The interactive secret store for the owner's Load secrets action, Company › Settings › Secrets and the phone-alert
    /// credentials (set by the app; nil in tests unless given).
    @ObservationIgnored public var ownerSecretVault: (any SecretVault)? {
        didSet { settings.vault = ownerSecretVault }
    }
    /// Provides a requested secret (`Store.provideSecret`, Task 4-wire, through `StoreSecretProvider`). Nil makes the card say
    /// the build cannot provide secrets.
    @ObservationIgnored public var secretProvider: (any SecretProviding)? = StoreSecretProvider()
    /// The owner's `preventSleep` pref (the menu's "Prevent sleep while agents run"); refreshed every tick.
    public internal(set) var preventSleep = OwnerPrefs.defaults.preventSleep
    /// Plan S Task S7c (B17): the owner's hold on claude updates (the menu's "Hold claude updates for agents") and the
    /// tested/installed line under it (`ClaudeBuildHold`); refreshed every tick.
    public internal(set) var holdClaudeUpdates = false
    /// Raw (it carries the installed CLI's `--version` output): drawn only as `shownClaudeBuildLine`.
    var claudeBuildLine: String?
    /// The installed CLI's `--version`, per build (`cliKey`): asked again only when the build changes.
    @ObservationIgnored var claudeVersionCache: (cliKey: String, version: String?)?
    public var activityFilter: ActivityFilter = .all
    /// The item open in the backlog's detail pane (`item:<KEY>`).
    var selectedItemKey: String?
    /// Backlog: also list Done items.
    public var showDoneItems = false
    /// Board: only this sprint's items; nil shows them all.
    var boardSprintId: String?
    public private(set) var search: SearchModel
    /// Settings › Backups.
    public private(set) var backups: BackupsModel
    /// Inbox › Grants and the access cards.
    public private(set) var access: AccessModel
    /// Company › Settings.
    public private(set) var settings: SettingsModel
    /// The Company › Settings panel to scroll to (the view clears it once scrolled).
    public var settingsScroll: SettingsSection?
    /// Plan O Task O12: the approvals page's panel to scroll to (`approvals:<section>`), cleared once scrolled.
    public var approvalsScroll: ApprovalsSection?
    /// Plan O Task O12: bumped by the approvals page's "Change it": the top bar's Autonomy control draws attention to itself.
    public var autonomyAttention = 0
    /// Company › Settings › BILLING and MODELS, Budget › PACING and the agent inspector's MODEL row (Plan X1 Task 18).
    public private(set) var billing: BillingModel
    /// Company › Settings › LANDING and ISSUES (Plan X8 Task 10).
    public private(set) var pr: PRModel
    /// Inbox › Digest.
    public private(set) var digest: DigestModel
    /// The message to scroll to and tint after opening a search hit; the chat view clears it after 2 s.
    var highlightedMessageId: String?
    /// The preview pane's tab (a `PreviewTabID`); nil or an unknown id shows the default tab.
    var selectedPreviewTab: String?
    /// The artifact the ARTIFACTS tab shows (`selectArtifact`); nil or a deleted one shows the newest.
    var selectedArtifactId: String?
    /// Artifact id → the owner's "PHONE FRAME" choice for a video (Plan 4a); unset keeps `VideoLayout`'s detection. Per company.
    public var phoneFrameOverride: [String: Bool] = [:]
    /// Artifact ids whose page the owner let run scripts ("Enable scripts for this artifact", `setArtifactScripts`): an agent's,
    /// an outside or a tainted HTML artifact runs without them otherwise (`ArtifactScripts`). Read-only outside the model, kept
    /// for this session and company only, never stored, and written by no agent path.
    public internal(set) var scriptEnabledArtifacts: Set<String> = []
    /// An artifact older than the snapshot's newest ones, opened by `artifact:AR-n` (`openArtifact(number:)`); per company.
    var pinnedArtifact: PinnedArtifact?
    /// Plan G4: the ARTIFACTS tab's one rendered body and its key (`artifactBody`), and the request counter that keeps the latest.
    @ObservationIgnored var artifactBodyMemo: (key: ArtifactMemoKey, body: RefBody)?
    @ObservationIgnored var artifactBodyGeneration = 0
    /// Shown in the ARTIFACTS tab beside the list (never in its place): the pinned artifact was deleted outside the app
    /// (`checkPinnedArtifact`). Cleared by the next artifact pick, tab pick or a refresh that has something selected.
    var artifactNotice: String?
    /// Bumped by every artifact selection, so a lookup result that lands after the owner picked something else is dropped.
    @ObservationIgnored var artifactSelectionGeneration = 0
    /// Surface id → the parsed OpenAPI copy of a running backend (`refreshOpenAPI`, through `RendererCaps.parse`).
    var openAPICache: [String: OpenAPICacheEntry] = [:]
    /// How a running backend's OpenAPI copy is parsed: `defaultOpenAPIParser` (the hardened read under `RendererCaps.parse`);
    /// tests inject one on a manual clock.
    @ObservationIgnored var openAPIParser: @Sendable (OpenAPICopy) async throws -> [OpenAPIOperation]? = AppModel.defaultOpenAPIParser
    /// The agent whose turn stream some view observes (`observeTurnStream`); loaded off-main per tick only while set.
    var turnStreamAgentId: String?
    var turnStreamCache: TurnStreamCache?
    /// The ask a notification banner pointed at (set by `ask:<id>`); the Inbox calls it out.
    var highlightedAskId: String?
    /// The release a launch target selected (`release:<ref>`); Work › Releases opens its inspector until the owner picks a row.
    var selectedReleaseRef: String?
    /// The secret store this app was booted with (`Booted.secretVault`; a `MemoryVault` in tests): resource drops scan against
    /// its values (`Store.knownSecretValues`) and store a dropped file as a secret through it.
    public let secretVault: any SecretVault
    /// Where the resource drops keep the owner's advisory acknowledgments (`advisoryAck.<companyId>`): `.standard` in the app.
    @ObservationIgnored public var dropDefaults: any DefaultsStore = AppDefaults.store
    /// The resource the owner confirmed purging in the library's dialog (`purge(resource:)` refuses any other).
    var confirmPurge: String?
    /// Work › Handbook of the selected company (`ensureHandbook()` makes it; dropped when the company or store changes).
    public internal(set) var handbook: HandbookModel?
    /// Work › Budget › STORAGE (`ensureStorage()` makes it; it follows the selected company and keeps its per-company cache).
    public internal(set) var storage: StorageModel?
    /// Plan X6a Task 8: Budget › MEASURE, made when Budget is first opened.
    public internal(set) var measure: MeasureModel?
    /// How the storage meter sizes the disk (`LiveFileSizing` in the app; tests inject one that touches nothing).
    @ObservationIgnored public var storageSizing: any FileSizing = LiveFileSizing()
    /// The open replay: an agent's day (People › agent inspector › REPLAY) or an item's history (Work › item inspector ›
    /// HISTORY). Dropped when the company or store changes.
    public internal(set) var replay: ReplayModel?

    /// The agent map of the selected company (live), or the installed demo (`--map-demo`); `ensureMapController()` makes it.
    public private(set) var mapController: MapController?
    /// The map is shown in its own window rather than in Mission Control.
    public var mapPoppedOut = false
    /// Optional people data for live maps (none in 4b).
    @ObservationIgnored public var mapPeopleProvider: (any MapPeopleProviding)? = nil
    /// The vault a live map's poll reloads the redactor from. Nil means `secretVault`, the app's non-interactive vault
    /// (`mapVault`). Tests set it, or give the model a `MemoryVault`/`FileVault`; never a Keychain-backed one.
    @ObservationIgnored public var mapSecretVault: (any SecretVault)? = nil
    /// Between `closeStore()` and a successful `reopenStore()`: `store` is closed, so no live map may be built over it.
    @ObservationIgnored private var storeClosed = false
    /// Ruling FW-B6-11 (5): the search's locked-vault notice was raised in the current locked period.
    @ObservationIgnored private var searchNoticeRaised = false

    /// Plan C: the preview's OPENED slot and its history (per company, `PreviewNavStore`).
    public internal(set) var previewNav = PreviewNav()
    /// Plan C: the body of the opened ref (rendered off-main; nil while it loads or with nothing open).
    public internal(set) var openedBody: RefBody?
    /// Plan C: the ref open in chat's inspector split, and its body.
    public internal(set) var chatInspector: OpenedRef?
    public internal(set) var inspectorBody: RefBody?
    /// Plan C: the search-and-ask bar (atop the preview, and the ⌘K palette).
    public private(set) var showBar: ShowBarModel
    /// Plan C: the owner's open show requests, as waiting chips (refreshed every tick).
    public internal(set) var waitingChips: [WaitingChip] = []
    /// Plan C: answers opened in the background since the owner last looked at the OPENED tab.
    public internal(set) var autoOpenBadge = 0
    /// Plan C: the "owner requests" Budget line's numbers.
    public internal(set) var ownerRequestUsage: OwnerRequestUsage?
    /// Bumped by every open, so a body rendered for a ref the owner has since left is dropped.
    @ObservationIgnored var openGeneration = 0
    @ObservationIgnored let showFiles = FileIndexCache()
    @ObservationIgnored let showCommits = CommitIndexCache()
    /// The archive and PDF reader renders and shares pass to the gate (`Orchestrator.gateArchives` in the app; tests inject one).
    @ObservationIgnored public var refArchives: @Sendable (Store, BrahmaPaths, String) -> any ArchiveReader = {
        Orchestrator.gateArchives(store: $0, paths: $1, companyId: $2)
    }
    /// Ruling C6-2(b): the owner principal every owner-only Store call takes; established for this process at init (nil in a
    /// turn's process: every owner action then refuses with the generic text).
    @ObservationIgnored public var owner: OwnerPrincipal? = { OwnerPrincipal.enterOwnerProcess(); return try? OwnerPrincipal.mint() }() {
        didSet { access.owner = owner; settings.owner = owner; billing.owner = owner }   // X1-49: the submodels' writes follow it
    }
    /// Where `PreviewNav` is kept (`.standard` in the app; tests give a suite of their own).
    @ObservationIgnored public var navDefaults: any DefaultsStore = AppDefaults.store
    /// Plan C C6b: the live changes engine over `store` (one loop per observed item and compare; rebuilt with the store).
    @ObservationIgnored public private(set) var liveChanges: LiveChanges
    /// Plan C C6b: the CHANGES tab's model for the selected company (nil with none selected). It streams only while the tab or a
    /// live diff in the OPENED tab is visible (`updateChangesVisibility`).
    public internal(set) var changes: ChangesTabModel?

    /// The app's connection to the engine service (Plan R Task 19: the app runs no engine of its own). Set by the app delegate.
    public var engine: EngineConnection?
    /// Settings › Engine's log tail (raw: drawn through the app-wide gate, `engineSettings`).
    var engineLogLines: [String] = []
    /// A Load secrets is running (review B5): the button's second press is told so instead of starting another.
    @ObservationIgnored var secretsLoadRunning = false
    /// Runs after each tick that read the database without error.
    @ObservationIgnored public var afterTick: (@MainActor () async -> Void)?
    /// Posts owner banners. Nil in headless runs and before the app has set one up: nothing is delivered or marked then.
    @ObservationIgnored public var poster: (any NotificationPosting)?
    @ObservationIgnored var ticksSinceDelivery = 0
    @ObservationIgnored var delivering = false

    @ObservationIgnored private var cursor: Int64 = 0
    @ObservationIgnored private var ticksSinceSnapshot = 0
    @ObservationIgnored private var ticksSinceBilling = 0
    /// Billing was just reread (by a write, or a settings change): the next tick does not reread it again.
    @ObservationIgnored private var billingJustReloaded = false
    /// Plan X6a: the MEASURE panel's tick cadence and whether new activity made it stale.
    @ObservationIgnored private var ticksSinceMeasure = 0
    @ObservationIgnored private var measureStale = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// The DB-read error of the current failure streak; an identical one is not re-raised every tick.
    @ObservationIgnored private var lastDBError: String?

    private static let activityCap = 500
    /// Owner notices are planned on every 4th tick (about every 2 s at the default poll).
    static let deliveryEvery = 4

    public init(store: Store, paths: BrahmaPaths, secretVault: any SecretVault, clock: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.paths = paths
        self.secretVault = secretVault
        self.clock = clock
        self.liveChanges = LiveChanges(store: store)
        self.search = SearchModel(store: store, secretVault: secretVault)
        self.backups = BackupsModel(store: store, paths: paths)
        self.access = AccessModel(store: store, owner: owner)
        self.settings = SettingsModel(store: store, owner: owner)
        self.billing = BillingModel(store: store, owner: owner, clock: clock)
        self.pr = PRModel(store: store)
        self.digest = DigestModel(store: store, secretVault: secretVault)
        self.showBar = ShowBarModel(backend: .empty)
        wireSubmodels()
    }

    /// The per-company models follow the selection and refresh the snapshot after a change.
    private func wireSubmodels() {
        access.afterChange = { [weak self] in await self?.tick(forceSnapshot: true) }
        // X1-48: a settings change (a secret stored or removed above all) changes the values Billing's strings are gated
        // against: reread it (its refusals gated again) whether or not a panel shows it.
        settings.afterChange = { [weak self] in
            await self?.billing.reload(rereadingValues: true)
            self?.billingJustReloaded = true
            await self?.tick(forceSnapshot: true)
        }
        // T18 re-review minor 2: the write already reread Billing; the tick it forces does not read it again.
        billing.afterChange = { [weak self] in
            self?.billingJustReloaded = true
            await self?.tick(forceSnapshot: true)
        }
        settings.vault = ownerSecretVault
        pr.afterChange = { [weak self] in await self?.tick(forceSnapshot: true) }
        pr.owner = owner
        access.companyId = selectedCompanyId
        settings.companyId = selectedCompanyId
        billing.companyId = selectedCompanyId
        pr.companyId = selectedCompanyId
        digest.companyId = selectedCompanyId
        // Plan G2: the digest is drawn through the selected company's observed gate.
        digest.useGate({ [weak self] in self?.displayGate(for: self?.digest.companyId) ?? .unread },
                       refresh: { [weak self] in await self?.refreshDisplayGates() })
        // Ruling G-R (a): search gates its memory groups through the company's display gate, fresh.
        search.useGate { [weak self] companyId in await self?.freshDisplayGate(for: companyId) ?? .unread }
    }

    public var selectedCompany: CompanySummary? {
        snapshot.companies.first { $0.id.raw == selectedCompanyId }
    }

    public var sidebar: SidebarSections {
        SidebarSections(channels: snapshot.channels, unread: snapshot.unreadByChannel)
    }

    public var filteredActivity: [ActivityEvent] {
        activityFilter == .all ? activity : activity.filter { activityFilter.includes($0.kind) }
    }

    /// Selected company's agent id → handle, plus "owner" → "owner".
    public var handles: [String: String] {
        var map = Dictionary(snapshot.agents.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        map["owner"] = "owner"; map["system"] = "system"
        return map
    }

    /// The owner's time zone, read with the last snapshot (every calendar-facing string uses it).
    public var ownerTimeZone: TimeZone { snapshot.work.timeZone }

    var usageLine: String {
        var line = UsageText.line(snapshot.usage, now: clock(), timeZone: ownerTimeZone)
        if let pace = UsageText.pace(snapshot.work.pace) { line += " · " + pace }
        line += " · pacing \(snapshot.work.pacing.name.rawValue)"
        return line
    }

    var usageGateLine: String? {
        guard let mode = selectedCompany?.company.usageMode else { return nil }
        return UsageText.gateLine(snapshot.usage, mode: mode, now: clock(), timeZone: ownerTimeZone, preset: snapshot.work.pacing,
                                  reserve: snapshot.work.pacedReserve, dailyShareReopens: snapshot.work.dailyShareClosure?.reopensAt,
                                  dailyShareUnknown: snapshot.work.dailyShareUnknown)
    }

    // MARK: Restore

    /// Stops polling and closes this model's database connections, so a restore can replace the file. Any use of the old
    /// `store` fails until `reopenStore()`.
    public func closeStore() async {
        stopPolling()
        chat = nil
        // A live map reads this store: it stops for good, and the next `ensureMapController()` after `reopenStore()` builds
        // one whose cursors start at the restored database's maxima.
        storeClosed = true
        dropLiveMapController()
        // The map's vacancy sheets act on the company and store they were opened for.
        if presentedSheet?.isCompanyBound == true { presentedSheet = nil }
        let store = self.store
        try? await Task.detached { try store.close() }.value
    }

    /// Opens the database again (after a restore), starts from a clean snapshot and re-seeds the activity cursor from the
    /// current maximum, so no event of the restored database is replayed or skipped.
    public func reopenStore() async {
        let (path, backupsDir, catalog, paths) = (paths.database.path, paths.backupsDir, store.catalog, self.paths)
        let build = engine?.build ?? BuildStamp(version: "", build: BuildStamp.devBuild)
        do {
            // Plan S step 0 fix round 1: a restored database is never reopened over a source tree.
            try SourceTreeGuard.check(paths: paths)
            // Plan R Task 19 (ruling 8): the service is the only migrator; a restored database it has not migrated yet is
            // waited for, and migrated here only with the engine suspended (`ClientStore`).
            let reopened = try await Task.detached {
                try ClientStore.open(path: path, catalog: catalog, backupsDir: backupsDir, paths: paths, build: build)
            }.value
            store = reopened
            // Anything built or installed over the closed store while it was away is dropped; the next ensure builds a
            // controller over `reopened`, its cursors at the restored database's maxima.
            storeClosed = false
            changes?.stop()
            changes = nil
            liveChanges = LiveChanges(store: reopened)
            dropLiveMapController()
            search = SearchModel(store: reopened, secretVault: secretVault)
            backups = BackupsModel(store: reopened, paths: paths)
            access = AccessModel(store: reopened, owner: owner)
            settings = SettingsModel(store: reopened, owner: owner)
            let shownBilling = billing
            billing = BillingModel(store: reopened, owner: owner, clock: clock)
            billing.adoptViewers(of: shownBilling)   // T18 re-review minor 3: the panels still showing it keep it reread
            pr = PRModel(store: reopened)
            digest = DigestModel(store: reopened, secretVault: secretVault)
            handbook = nil
            storage = nil
            measure = nil
            replay = nil
            wireSubmodels()
            snapshot = .empty
            activity = []
            loaded = false
            await load()
            startPolling()
        } catch {
            report(error)
        }
    }

    /// Restores the database from `snapshot` (Plan R Task 19, ruling 11): the model's store is closed, the engine service is
    /// suspended around the restore (`EngineSuspension.withEngineSuspended`, async: its socket I/O on a thread of its own,
    /// the restore itself off the main actor), and the store reopened once the service resumed on the restored database
    /// (it migrates it, ruling 8). The store is reopened even when the restore fails. A restored database always carries the
    /// owner's stop (`RestoreCarry`, final review I3), so the engine runs nothing until the owner resumes it.
    @discardableResult
    public func restore(from snapshot: URL) async throws -> RestoreOutcome {
        await closeStore()
        let paths = self.paths, vault = self.secretVault, restoring = self.restoring
        var failure: (any Error)?
        var outcome: RestoreOutcome?
        do {
            outcome = try await restoring(paths, snapshot, vault)
        } catch { failure = error }
        await reopenStore()
        if let failure { throw failure }
        return outcome!
    }

    /// The restore itself (tests replace it): the service suspended around it, the work on a detached task.
    @ObservationIgnored var restoring: @Sendable (BrahmaPaths, URL, any SecretVault) async throws -> RestoreOutcome = AppModel.restoreSuspended

    nonisolated static func restoreSuspended(paths: BrahmaPaths, snapshot: URL, vault: any SecretVault) async throws -> RestoreOutcome {
        let service = BackupService(paths: paths)
        // Planned before the suspension: its probe is a probe (a lock this process holds would read as another engine's).
        let plan = try await Task.detached { try service.planRestore(snapshot: snapshot) }.value
        do {
            return try await EngineSuspension.withEngineSuspended(paths: service.lockPaths, reason: "restore",
                                                                  ownerKey: { try OwnerProofKey.fromFile(paths: paths) }) { lock in
                try await Task.detached {
                    // Ruling FW-29b follow-up (b): the app's vault lets the restore scrub purged names' redacted spellings too.
                    let redactor = BackupService.purgeRedactor(database: paths.database, vault: vault)
                    // Files a restore that has not finished left half back are put back with this one.
                    return try service.restore(plan, holding: lock, withFiles: service.owesFiles(plan), redactor: redactor)
                }.value
            }
        } catch OrchestratorLockError.alreadyRunning {
            throw RestoreError.engineRunning
        } catch let error as OrchestratorLockError {
            throw RestoreError.failed("cannot take the engine lock: \(error)")
        }
    }

    // MARK: Loading and polling

    public func load() async {
        let store = self.store
        do {
            let (cursor, firstId) = try await Task.detached {
                (try store.maxEventId(), try store.companies().first?.id)
            }.value
            self.cursor = cursor
            // A live map of another company (one built over a reopened store before this reload) is not this selection's.
            if firstId != selectedCompanyId { dropLiveMapController() }
            if handbook?.companyId != firstId { handbook = nil }
            selectedCompanyId = firstId
            access.companyId = firstId
            settings.companyId = firstId
            billing.companyId = firstId
            pr.companyId = firstId
            digest.companyId = firstId
            cleanRenderScratch(all: true)
            if let firstId { loadPreviewNav(companyId: firstId) }
            try await reloadSelected()
            loaded = true
        } catch {
            report(error)
        }
    }

    public func tick(forceSnapshot: Bool = false) async {
        refreshSecrets()
        await refreshPreventSleep()
        await refreshClaudeUpdates()
        let store = self.store
        let start = cursor
        do {
            let events: [ActivityEvent] = try await Task.detached {
                var all: [ActivityEvent] = []
                var cur = start
                var batch: [ActivityEvent]
                repeat {
                    batch = try store.events(afterId: cur, limit: 500)
                    all += batch
                    cur = batch.last?.id ?? cur
                } while batch.count == 500
                return all
            }.value
            if let last = events.last?.id { cursor = max(cursor, last) }
            // Selection may have changed during the await: filter by the current company and skip anything
            // the selection reload already put in the feed.
            let newest = activity.last?.id ?? 0
            let mine = events.filter { $0.companyId == selectedCompanyId && ($0.id ?? 0) > newest }
            if !mine.isEmpty {
                activity += mine
                if activity.count > Self.activityCap { activity.removeFirst(activity.count - Self.activityCap) }
            }
            if events.contains(where: { $0.kind == .message && $0.companyId == selectedCompanyId }) {
                await chat?.refresh()
            }
            ticksSinceSnapshot += 1
            if forceSnapshot || !events.isEmpty || ticksSinceSnapshot >= 4 {
                try await refreshSnapshot()
            }
            // X1-48: Billing while shown, at the snapshot's cadence (PROVIDER SPEND and the probe results move on their own).
            ticksSinceBilling += 1
            if billingJustReloaded {
                billingJustReloaded = false
                ticksSinceBilling = 0
            } else if billing.isShown, forceSnapshot || ticksSinceBilling >= 4 {
                ticksSinceBilling = 0
                await billing.reload()
            }
            // Plan X6a Task 8 (fix round 1, MUST 2): MEASURE while shown, when the selected company's work or usage moved, at
            // Billing's cadence; the reload runs detached and coalesced, never awaited here.
            if let measure, measure.isShown {
                if MeasureModel.refreshes(on: events, companyId: selectedCompanyId) { measureStale = true }
                ticksSinceMeasure += 1
                if measureStale, ticksSinceMeasure >= 4 {
                    ticksSinceMeasure = 0
                    measureStale = false
                    measure.requestReload()
                }
            }
            if turnStreamAgentId != nil { await refreshTurnStream() }
            await refreshCollab()
            lastDBError = nil
            ticksSinceDelivery += 1
            if ticksSinceDelivery >= Self.deliveryEvery {
                ticksSinceDelivery = 0
                await deliverNotices()
            }
            await afterTick?()
        } catch {
            report(error)
        }
    }

    public func startPolling(interval: Duration = .milliseconds(500)) {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Selection

    public func selectCompany(_ id: String) async {
        dropLiveMapController()
        // The map's vacancy sheets act on the company they were opened for.
        if presentedSheet?.isCompanyBound == true { presentedSheet = nil }
        selectedCompanyId = id
        access.companyId = id
        settings.companyId = id
        billing.companyId = id
        pr.companyId = id
        digest.companyId = id
        settings.pendingFull = nil
        sidebarSelection = .missionControl
        chat = nil
        selectedAgentId = nil
        selectedItemKey = nil
        selectedPreviewTab = nil
        selectedArtifactId = nil
        pinnedArtifact = nil
        artifactNotice = nil
        phoneFrameOverride = [:]
        scriptEnabledArtifacts = []
        openAPICache = [:]
        stopObservingTurnStream()
        boardSprintId = nil
        activity = []
        search.reset()
        searchNoticeRaised = false
        highlightedMessageId = nil
        handbook = nil
        replay = nil
        loadPreviewNav(companyId: id)
        do { try await reloadSelected() } catch { report(error) }
    }

    public func select(_ item: SidebarItem) {
        sidebarSelection = item
        if item == .budget { ensureStorage() }
        let target: ChatTarget?
        switch item {
        case .channel(let id): target = .channel(id: id)
        case .dm(let handle): target = .dm(handle: handle)
        default: target = nil
        }
        guard let target, let companyId = selectedCompanyId else {
            chat = nil
            return
        }
        if chat?.target == target { return }
        let model = ChatModel(store: store, companyId: companyId, target: target)
        model.drops = dropContext(for: target).map { ResourceDropModel(app: self, context: $0, defaults: dropDefaults) }
        model.cardMaker = makeCardMaker(companyId: companyId)
        model.displayGate = { [weak self] in self?.displayGate(for: companyId) ?? .unread }
        chat = model
        Task { await model.refresh() }
    }

    /// Applies a launch/automation target, resolving names against the current snapshot.
    public func apply(_ target: SelectTarget) {
        switch target {
        case .missionControl: select(.missionControl)
        case .activity: select(.activity)
        case .agents: select(.agents)
        case .backlog: select(.backlog)
        case .board: select(.board)
        case .inbox: select(.inbox)
        case .backups: select(.settingsBackups)
        case .grants: select(.inboxGrants)
        case .digest: select(.inboxDigest)
        case .companySettings: select(.companySettings)
        case .approvals: select(.approvals)
        case .setup: select(.missionControl)
        case .results: select(.missionControl)
        case .backlogDone:
            showDoneItems = true
            select(.backlog)
        case .approvalsSection(let section):
            select(.approvals)
            approvalsScroll = section
        case .settingsSection(let section):
            select(.companySettings)
            settingsScroll = section
        case .releases: select(.releases)
        case .mergeQueue: select(.mergeQueue)
        case .resources: select(.resources)
        case .budget: select(.budget)
        case .replayAgent(let handle, let day):
            select(.agents)
            guard let agent = snapshot.agents.first(where: { $0.name.lowercased() == handle }) else {
                errorMessage = "No agent @\(handle)"
                return
            }
            selectedAgentId = agent.id
            openReplay(agentId: agent.id, day: day)
        case .replayItem(let key):
            select(.backlog)
            selectedItemKey = key
            openReplay(itemKey: key)
        case .handbook: openHandbook(tab: .pages)
        case .memory: openHandbook(tab: .memory)
        case .kb(let path): openHandbook(tab: .pages, page: path)
        case .release(let ref):
            select(.releases)
            selectedReleaseRef = ref
        case .preview(let name):
            select(.missionControl)
            if name == PreviewTabID.live || name == PreviewTabID.artifacts {
                selectPreviewTab(name)
            } else if let s = snapshot.preview.surfaces.first(where: { $0.name.lowercased() == name }) {
                selectPreviewTab(PreviewTabID.surface(s.id))
            } else {
                errorMessage = "No preview \(name)"
            }
        case .artifact(let number):
            // In the snapshot: shown at once. Older than its newest ones: looked up and pinned (`openArtifact`), off-main.
            select(.missionControl)
            if let a = snapshot.preview.artifacts.first(where: { $0.number == number }) {
                selectArtifact(a)
            } else {
                Task { await openArtifact(number: number) }
            }
        case .ask(let id):
            select(.inbox)
            highlightedAskId = id
        case .item(let key):
            select(.backlog)
            selectedItemKey = key
        case .agent(let handle):
            select(.agents)
            selectedAgentId = snapshot.agents.first { $0.name.lowercased() == handle }?.id
        case .channel(let name):
            if let c = snapshot.channels.first(where: { $0.name.lowercased() == name }) {
                select(.channel(id: c.id))
            } else {
                errorMessage = "No channel #\(name)"
            }
        case .dm(let handle): select(.dm(handle: handle))
        case .search(let q):
            search.query = q
            Task { await runSearch() }
        case .sheet(let s):
            // The vacancy sheets act through the live map: it is made and started under them (its seats load on its first
            // poll), as the map's own menu has it.
            switch s {
            case .vacancy, .fillVacancy:
                select(.missionControl)
                ensureMapController()?.start()
            default: break
            }
            presentedSheet = s
        case .map:
            select(.missionControl)
            _ = ensureMapController()
        case .ref(let companyId, let canonical):
            // View-only: the company is selected and the ref opened; nothing is asked, shared, granted or spent.
            Task { await applyRef(companyId: companyId, canonical: canonical) }
        case .find(let query):
            openShow(presentation: .overlay)
            showBar.query = query
            Task { await showBar.update(query: query) }
        case .changes(let key):
            // The board, or that item's live diff vs main, on the CHANGES tab (the key is selected first, so the stream starts on it).
            select(.missionControl)
            if let key { changes?.select(key) }
            selectPreviewTab(PreviewTabID.changes)
        }
    }

    // MARK: Map

    /// The current map controller: the existing one (an installed demo included), else a new live one for the selected
    /// company over the current `store` (read now: `reopenStore()` replaces it), else nil when no company is selected.
    public func ensureMapController() -> MapController? {
        if let mapController {
            // A live controller over a store this model no longer uses, or of a company it no longer shows, is never handed out.
            if mapController.isSynthetic
                || (mapController.liveStore === store && mapController.companyId == selectedCompanyId) { return mapController }
            dropLiveMapController()
        }
        guard !storeClosed, let id = selectedCompanyId else { return nil }
        let controller = MapController(source: .live(store: store, companyId: id), people: mapPeopleProvider,
                                       vault: mapVault, clock: clock)
        controller.gateLookup = { [weak self] in self?.displayGate(for: id) ?? .unread }
        controller.sync(snapshot: snapshot)
        mapController = controller
        return controller
    }

    /// The vault a live map reloads the redactor from: `mapSecretVault`, else the app's own non-interactive vault.
    var mapVault: (any SecretVault)? { mapSecretVault ?? secretVault }

    /// The pop-out map window closed: the map is no longer shown elsewhere, so the flag clears and the controller stops
    /// polling and drops its queue (it keeps its model current without queuing until it starts again, at the then-current
    /// maxima). An inline panel that is mounted restarts it from its `mapPoppedOut` change (`start()` is idempotent).
    public func mapWindowClosed() {
        mapPoppedOut = false
        mapController?.stop()
    }

    /// Installs a controller (the `--map-demo` path), invalidating any previous one.
    public func installMapController(_ c: MapController) {
        if let old = mapController, old !== c { old.invalidate() }
        mapController = c
    }

    /// A live controller belongs to one company and one store: it is invalidated and dropped. A synthetic one stays.
    private func dropLiveMapController() {
        guard let c = mapController, !c.isSynthetic else { return }
        c.invalidate()
        mapController = nil
    }

    // MARK: Search

    /// Runs the current search query against the selected company.
    public func runSearch() async {
        guard let companyId = selectedCompanyId else { return }
        do {
            try await search.run(companyId: companyId)
            // Ruling FW-B6-11 (5): raised once per locked period, not on every search while the values stay unreadable.
            if let notice = search.notice {
                if !searchNoticeRaised { errorMessage = notice }
                searchNoticeRaised = true
            } else if !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchNoticeRaised = false   // the values were read: the locked period is over
            }
        } catch {
            // Plan G5 (Plan C carry): the error's words can carry the query or an agent's text; the assembled line is gated.
            errorMessage = await freshDisplayGate(for: companyId).line("Search failed: \(error)", max: 400).text
        }
    }

    /// Opens the hit's conversation, loads back to the message and highlights it.
    public func open(_ hit: SearchHit) async {
        select(hit.target)
        guard let chat else { return }
        await chat.refresh()
        await chat.ensureLoaded(messageId: hit.idText)
        highlightedMessageId = hit.idText
        search.query = ""
    }

    // MARK: Actions

    public func createCompany(_ form: CompanyForm) async throws -> Company {
        if let message = form.validate() { throw FormError.invalid(message) }
        let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = form.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = self.store, root = paths.workspaces
        let count = form.agentCount, packId = form.packId, mode = form.usageMode
        let source: RepoSource?
        if case .repo(let text) = form.source { source = try RepoSource.parse(text) } else { source = nil }
        let paths = self.paths
        // Task 14: the engine's own fetch, refused (size, file count, LFS, reserved names, links) before the company exists. It
        // and everything after it run on the import's blocking threads, never on the cooperative pool (fix round 1, I3); a
        // task cancelled before the company is created creates nothing and leaves nothing staged.
        try Task.checkCancellation()
        let staged = try await RepoImport.offPool { try source.map { try RepoImport.stage($0, paths: paths) } }
        if Task.isCancelled { staged?.discard(); throw CancellationError() }
        let company = try await RepoImport.offPool { () -> Company in
            defer { staged?.discard() }
            // The seat budget follows the plan tier (`Store.seatBudget()`); the rest of the shape waits as vacancies.
            let seats = store.seatBudget()
            var company = try store.createCompany(name: name, goal: goal, workspacesRoot: root, packId: packId, importing: staged)
            if count > 0, let pack = store.catalog.pack(packId) {
                let plan = try OrgGenerator.generate(goal: goal, count: count, pack: pack)
                let staffed = OrgGenerator.staff(plan: plan, pack: pack, readyWidth: 0, seatBudget: seats)
                try store.applyOrg(companyId: company.id, plan: staffed.seated, pack: pack, vacancies: staffed.vacancies)
            }
            if let staged { _ = try RepoImport.onboard(store: store, company: company, staged: staged) }
            if mode != company.usageMode { company = try store.updateCompany(id: company.id) { $0.usageMode = mode } }
            return company
        }
        await selectCompany(company.id)
        return company
    }

    public func setUsageMode(_ mode: UsageMode) async {
        guard let id = selectedCompanyId else { return }
        await mutate(id) { $0.usageMode = mode }
    }

    public func setCompanyRunning(_ running: Bool, companyId: String) async {
        await mutate(companyId) { $0.status = running ? .running : .paused }
    }

    // MARK: Internals

    private func mutate(_ companyId: String, _ change: @escaping @Sendable (inout Company) -> Void) async {
        let store = self.store
        do {
            _ = try await Task.detached { try store.updateCompany(id: companyId, change) }.value
            await tick(forceSnapshot: true)
        } catch {
            report(error)
        }
    }

    private func reloadSelected() async throws {
        let store = self.store
        let id = selectedCompanyId
        let recent: [ActivityEvent] = try await Task.detached {
            guard let id else { return [] }
            return try store.recentEvents(companyId: id, limit: 200)
        }.value
        // Keep the cursor ahead of anything already loaded so a tick never replays it.
        if let last = recent.last?.id, last > cursor { cursor = last }
        guard id == selectedCompanyId else { return }
        activity = recent
        try await refreshSnapshot()
    }

    private func refreshSnapshot() async throws {
        let store = self.store
        let id = selectedCompanyId
        let outcomeCompany = sidebarSelection == .missionControl ? id : nil
        let lastStamp = outcomeStamp.flatMap { $0.companyId == outcomeCompany ? $0.value : nil }
        let (new, stamp) = try await Task.detached {
            // Read before the Results are: a change in between moves the next poll's stamp.
            let stamp = outcomeCompany.flatMap {
                try? OutcomeStamp.read(store: store, companyId: $0, after: lastStamp, now: Store.now(), tz: store.ownerTimeZone())
            }
            return (try Snapshot.load(store: store, selectedCompanyId: id), stamp)
        }.value
        guard id == selectedCompanyId else { return }  // selection changed mid-load: the stale snapshot is dropped
        if new != snapshot { snapshot = new }
        if let outcomeCompany, stamp == nil || stamp != lastStamp {
            // A stamp that can't be read counts as a change: the strip is never left stale on a guess.
            outcomeStamp = stamp.map { (outcomeCompany, $0) }
            outcomeGeneration &+= 1
        } else if let outcomeCompany, let stamp {
            outcomeStamp = (outcomeCompany, stamp)          // equal, but the next read starts at its last event
        }
        // Plan G2: the display gates follow the stored values (and the company set) before anything is drawn from the snapshot.
        await refreshDisplayGates()
        refreshOpenAPI()
        await checkPinnedArtifact()
        // The deleted-artifact notice lasts until something is selected again (a pick, a tab, or a refresh that left one selected).
        if artifactNotice != nil, selectedArtifactId != nil { artifactNotice = nil }
        if let c = mapController, c.companyId == id { c.sync(snapshot: snapshot) }
        ticksSinceSnapshot = 0
        // The Handbook follows the database only while it is shown (its lists are read on demand, never kept in the snapshot).
        if sidebarSelection == .handbook, let handbook, handbook.companyId == id { await handbook.refresh() }
    }

    func report(_ error: Error) {
        let message = "Couldn't read the Brahma database: \(error)"
        // A persistent failure would otherwise re-raise the alert every 500 ms after the owner dismissed it.
        guard message != lastDBError else { return }
        lastDBError = message
        errorMessage = message
    }
}
