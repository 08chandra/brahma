import Foundation
import BrahmaCore

// Plan G12b (ruling G-R11): what a view selects by (an agent, an item, a sprint, a message, a release) is an `EntityID`, and
// the model's raw selection stays internal; engine literals are `Shown.engine` or a `StaticString`; company text a view
// draws is a `CompanyText`.

extension Agent {
    /// The agent's identity for a selection (its engine id, never drawn).
    public var entityID: EntityID { EntityID(id) }
}

extension ShownItemRow {
    /// The item's identity for a selection (its key, never drawn).
    public var itemID: EntityID { EntityID(actionKey) }
}

extension AppModel {
    /// The agent the Agents tab inspects.
    public var selectedAgent: EntityID? {
        get { selectedAgentId.map(EntityID.init) }
        set { selectedAgentId = newValue?.raw }
    }
    public func detail(agent: EntityID, timeZone: TimeZone? = nil) -> AgentDetail? { detail(agentId: agent.raw, timeZone: timeZone) }
    public func isReplaying(agent: EntityID) -> Bool { isReplaying(agentId: agent.raw) }

    /// The item open in the backlog's detail pane.
    public var selectedItemID: EntityID? {
        get { selectedItemKey.map(EntityID.init) }
        set { selectedItemKey = newValue?.raw }
    }
    public func item(_ key: EntityID) -> WorkItem? { item(key: key.raw) }

    /// The board's sprint filter; nil shows every item.
    public var boardSprint: EntityID? {
        get { boardSprintId.map(EntityID.init) }
        set { boardSprintId = newValue?.raw }
    }
    /// The sprints the board's filter offers, as drawn.
    public var sprintPicks: [ShownChoice] { sprintChoices.map { ShownChoice(id: EntityID($0.id), shown: $0.name) } }

    /// The chat message to scroll to and tint (`ChatMessage.id`).
    public var highlightedMessage: EntityID? {
        get { highlightedMessageId.map(EntityID.init) }
        set { highlightedMessageId = newValue?.raw }
    }

    /// The preview pane's tab: the selected one, or the default when it is unknown (`PreviewTabs.resolve`). An engine tab id.
    public func resolvedPreviewTab(_ tabs: [PreviewTab]) -> String? { PreviewTabs.resolve(selectedPreviewTab, tabs) }

    /// Whether a launch target selected this release (`release:<ref>`).
    public func isLaunchSelected(_ row: ShownReleaseRow) -> Bool { row.releaseRef == selectedReleaseRef }

    /// The owner confirmed purging `ref` in the dialog (the purge refuses any other).
    public func confirmPurge(_ ref: WorkRef) { confirmPurge = ref.kind == .resource ? "F-\(ref.id)" : ref.canonical }
    /// The owner confirmed purging the library resource `ref` (`ShownResourceRow.actionRef`).
    public func confirmPurge(resource ref: String) { confirmPurge = ref }

    /// The ARTIFACTS tab's notice beside the list (the pinned artifact was deleted), through `gate`.
    public func shownArtifactNotice(_ gate: DisplayGate) -> Shown? { artifactNotice.map { gate.line($0, max: 400) } }

    /// `linkHandoffRefusal(_:companyId:)` for the selected company.
    public func linkHandoffRefusal(_ url: URL) async -> Shown? { await linkHandoffRefusal(url, companyId: selectedCompanyId) }

    /// The owner's requests line of the budget panel.
    public var gatedOwnerRequestsBudgetLine: CompanyText { CompanyText(ownerRequestsBudgetLine) }
}

extension CompanySummary {
    public var gatedInitials: CompanyText { CompanyText(initials) }
}

extension MainHealth {
    public var gatedTitle: CompanyText { CompanyText(title) }
}

extension AttachmentCard {
    public var gatedKindChip: CompanyText { CompanyText(kindChip) }
    public var gatedTitle: CompanyText { CompanyText(title) }
    /// The ref was purged (its locked chip says so).
    public var isPurged: Bool { meta == "purged" }
    /// The locked chip: `[PURGED <kind>]`, or `[LOCKED <kind> · ASK THE OWNER]`.
    public var gatedLockedChip: CompanyText {
        CompanyText(isPurged ? "[PURGED \(kindChip)]" : "[LOCKED \(kindChip) · ASK THE OWNER]")
    }
    public var gatedMeta: CompanyText { CompanyText(meta) }
}

extension PreviewViewport {
    public var gatedTitle: CompanyText { CompanyText(title) }
}

extension AgentNowModel {
    /// The Request a file sheet's agent (its handle without `@`) and default item: engine action values, gated where drawn.
    public var requestFileDefaults: (handle: String, item: String?) { (actionHandle, actionItem) }
}

extension OpenOrigin {
    public var gatedAnsweredBy: CompanyText? { answeredBy.map(CompanyText.init) }
}

extension ReplayModel {
    /// An agent's day is replayed (nil day: an item's history).
    public var hasDay: Bool { day != nil }
}

extension EngineStatus {
    /// The status as the smoke harness prints it (engine words).
    public var engineLabel: StaticString {
        switch self {
        case .starting: "starting"
        case .service: "service"
        case .suspended: "suspended"
        case .waitingForLock: "waitingForLock"
        case .stopping: "stopping"
        case .stopped: "stopped"
        case .updatePending: "updatePending"
        case .olderElsewhere: "olderElsewhere"
        case .newerEngine: "newerEngine"
        case .otherBuild: "otherBuild"
        case .crashLoop: "crashLoop"
        case .failed: "failed"
        }
    }
}

extension ItemForm {
    /// The item's type (the picker's value).
    public var itemType: WorkItemType {
        get { WorkItemType(rawValue: type) }
        set { type = newValue.rawValue }
    }
}

extension MergeSettingsForm {
    public var gatedBatchSize: CompanyText { CompanyText(batchSize) }
    /// The batch size as the stepper reads it (the default when what was typed is not a number).
    public var batchSizeValue: Int {
        get { Int(batchSize.trimmingCharacters(in: .whitespaces)) ?? MergeSettings.defaultBatchSize }
        set { batchSize = String(newValue) }
    }
}

extension CompanyForm {
    /// The org-size caveat (engine words), nil under the threshold.
    public var shownWarning: Shown? { warning == nil ? nil : .engine("Org sizes over 50 are experimental.") }
}

extension StartupRestore.Outcome {
    public var gatedSnapshotName: CompanyText { CompanyText(snapshotName) }
}

extension SettingsModel {
    /// The role overrides' choices (this company's role ids), as drawn through `gate`.
    public func roleChoices(_ gate: DisplayGate) -> [ShownChoice] { roles.map { ShownChoice(id: EntityID($0), shown: gate.line($0)) } }
    /// Owner-added and built-in domains (Bash egress, or WebFetch with `web`): company text, gated where drawn.
    public func gatedDomains(web: Bool) -> [CompanyText] { (web ? webDomains : domains).map(CompanyText.init) }
    public func gatedDefaultDomains(web: Bool) -> [CompanyText] { (web ? defaultWebDomains : defaultDomains).map(CompanyText.init) }
    public var gatedToolchainPaths: [CompanyText] { toolchainPaths.map(CompanyText.init) }
    public func removeDomain(_ domain: CompanyText, web: Bool) async { await removeDomain(domain.raw, web: web) }
}

extension ResourceDropModel {
    /// The scope chooser's team and item choices (each drawn with `shownChoice(_:)`).
    public var teamScopes: [ScopeChoice] { teamChoices.map { .team($0) } }
    public var itemScopes: [ScopeChoice] { itemChoices.map { .item($0) } }
    /// A team or item choice as drawn (the team's name or the item's key, gated).
    public func shownChoice(_ choice: ScopeChoice) -> Shown {
        switch choice {
        case .team(let t): displayGate.line(t)
        case .item(let k): displayGate.line(k)
        case .company: .engine("Company")
        case .contextDefault: .engine("This conversation's default")
        }
    }
}

extension MemoryBrowserModel {
    /// Filter by the agent with engine id `id` (nil: every agent).
    public func filterAgent(_ id: String?) { filter.agentId = id }
    /// The agent filter's label: `prefix` and the agent's handle, or `none`.
    public func shownAgentPick(prefix: String, none: Shown) -> Shown { shownPick(id: filter.agentId, in: agents, prefix: prefix, none: none) }
}

extension HandbookModel {
    /// Whether the page at `path` (an engine path, any case) is the one shown.
    public func isSelected(path: String) -> Bool { selection?.lowercased() == path.lowercased() }
    public func isSelected(_ row: ShownHandbookTreeRow) -> Bool { isSelected(path: row.path) }
    public func select(_ row: ShownHandbookTreeRow) async { await select(row.path) }
    public func select(_ hit: ShownHandbookHitRow) async { await select(hit.target) }
}


extension RefBodies {
    /// `saveName(title:kind:)` of a held title.
    public static func saveName(title: CompanyText?, kind: WorkRefKind) -> String { saveName(title: title?.raw ?? "", kind: kind) }
}

extension ChatMessage {
    /// The sender's monogram (the handle's first two characters, upper case), gated where drawn.
    public var gatedMonogram: CompanyText { CompanyText(String(senderHandle.prefix(2)).uppercased()) }
}

extension ChatModel {
    /// The sender's role (its color).
    public func role(of item: ChatMessage) -> String? { role(of: item.senderHandle) }
    /// The next send replies in a thread.
    public var isReplying: Bool { replyTo != nil }
    /// Accepts the first @mention suggestion for the draft (⇥); false when there is none.
    public func acceptFirstMention() -> Bool {
        guard let first = mentionSuggestions.first else { return false }
        acceptMention(first)
        return true
    }
}

extension AppModel {
    /// Opens the thread `chat`'s next send replies in, beside the conversation.
    public func openReplyThread(_ chat: ChatModel) async {
        guard let id = chat.replyTo else { return }
        await openInInspector(WorkRef(kind: .thread, id: id), messageId: id)
    }
}

extension SettingsModel {
    /// `setProfile(_:role:confirmed:)` for a role the override picker chose.
    public func setProfile(_ profile: PermissionProfile, role: EntityID, confirmed: Bool = false) async -> Bool {
        await setProfile(profile, role: role.raw, confirmed: confirmed)
    }
}

extension PreviewTab {
    /// The tab's title (`LIVE` or the surface's name), its status chip, help and accessibility label, through `gate`.
    public func shownTitle(_ gate: DisplayGate) -> Shown { gate.line(title, max: 400) }
    public func shownStatus(_ gate: DisplayGate) -> Shown { gate.line(statusTitle) }
    public func shownHelp(_ gate: DisplayGate) -> Shown { gate.line("\(title) · \(statusTitle)", max: 400) }
    public func shownAccessibilityLabel(_ gate: DisplayGate) -> Shown { gate.line("\(title), \(statusTitle)", max: 400) }
}

extension ChatModel {
    /// The next send no longer replies in a thread.
    public func cancelReply() { replyTo = nil }
}

extension LiveCardFallback {
    /// `title(ref:)` of a held ref.
    public func title(ref: CompanyText) -> CompanyText { CompanyText(title(ref: ref.raw)) }
}

extension SettingsModel {
    public func removeToolchainPath(_ path: CompanyText) async { await removeToolchainPath(path.raw) }
}

extension MergeSettingsForm {
    /// The sheet's text fields (prefilled from the stored settings: Ruling G-R15).
    public enum Field: Sendable, Hashable, CaseIterable { case mainCheckCommand, timeoutSeconds }
    public subscript(field: Field) -> String {
        get { switch field { case .mainCheckCommand: mainCheckCommand; case .timeoutSeconds: timeoutSeconds } }
        set { switch field { case .mainCheckCommand: mainCheckCommand = newValue; case .timeoutSeconds: timeoutSeconds = newValue } }
    }
}

extension RefItemCard {
    /// "Open in backlog" for this item.
    public var openTarget: SelectTarget { .item(key: actionKey) }
}

extension AppModel {
    /// Opens the chat message a footer line names.
    public func openInChat(_ line: RefFooterLine) async {
        guard let id = line.messageId else { return }
        await openInChat(messageId: id)
    }
}

extension ShownReplayEntry {
    /// The entry opens a transcript.
    public var opensTranscript: Bool { transcriptTurnId != nil }
}

extension ReplayModel {
    /// Opens `entry`'s transcript (an entry with none: nothing).
    @discardableResult
    public func openTranscript(_ entry: ShownReplayEntry) async -> String? {
        guard let turnId = entry.transcriptTurnId else { return nil }
        return await openTranscript(turnId: turnId)
    }
}

extension PreviewGuards {
    /// The WebKit content-rule JSON the artifact view compiles (`artifactRuleList`): engine-written rules, never drawn.
    public static func artifactContentRules() -> String { artifactRuleList }
}
