import Foundation
import BrahmaCore

/// The Inbox card of a `deploy` ask: the exact engine-composed commands the owner approves (agent text inside is shown with
/// `Text(verbatim:)`). Approval goes through `ownerDecide` only.
public struct DeployCard: Equatable, Sendable {
    var askId: String
    var ref: String
    var title: String
    /// "release <version>".
    var version: String
    /// sha7.
    var commit: String
    var provider: String
    /// "@handle".
    var proposer: String
    /// The ask's proposal, verbatim (else the plan's display).
    var commands: String
    var smokeLine: String
    public var mainHealth: MainHealth

    /// `shownTitle`: the ask's title as the owner is shown it (`WorkSnapshot.shownTitles`; final wave B4, item 6).
    public static func make(ask: Ask, shownTitle: String, release: Release?, health: MainHealth, handles: [String: String]) -> DeployCard? {
        guard ask.kind == .deploy, let release else { return nil }
        return DeployCard(askId: ask.id, ref: ask.ref, title: shownTitle, version: "release \(release.version)", commit: release.sha7,
                          provider: release.provider.title, proposer: "@" + (handles[release.proposedById] ?? release.proposedById),
                          commands: ask.payload?.proposal ?? release.plan.display, smokeLine: health.title, mainHealth: health)
    }
}

/// The Inbox card of a `humanTask` ask. Titles, steps, link titles, the reason and the post text are agent-controlled
/// (`Text(verbatim:)`); links render as their title and host plus Copy link (B6 fix round 1: never opened from Brahma).
public struct HumanTaskCard: Equatable, Sendable {
    var askId: String
    var ref: String
    var title: String
    /// "@handle", or "system" for an engine-filed task.
    var requester: String
    var itemKey: String?
    var reason: String
    var steps: [String]
    public var links: [HumanTaskLink]
    public var fields: [HumanTaskField]
    var postText: String?
    /// `HumanTaskPolicy.customFieldCaption` for a custom (agent-written) task.
    var caption: String?

    /// `shownTitle`: the ask's title as the owner is shown it (`WorkSnapshot.shownTitles`; final wave B4, item 6).
    public static func make(ask: Ask, shownTitle: String, handles: [String: String], itemKeys: [String: String]) -> HumanTaskCard? {
        guard let task = HumanTask.from(ask) else { return nil }
        let requester = ask.requesterId == "system" ? "system" : "@" + (handles[ask.requesterId] ?? ask.requesterId)
        return HumanTaskCard(askId: ask.id, ref: ask.ref, title: shownTitle, requester: requester,
                             itemKey: ask.itemId.flatMap { itemKeys[$0] }, reason: ask.summary, steps: task.steps, links: task.links,
                             fields: task.fields, postText: task.postText, caption: task.template == nil ? HumanTaskPolicy.customFieldCaption : nil)
    }

    /// Plan G final fix wave (MUST 1): a paste-back field's label (agent-written, `HumanTaskTools`) as drawn: the field's title
    /// and accessibility label, through the company's gate.
    public func shownLabel(_ field: HumanTaskField, gate: DisplayGate) -> Shown { gate.line(field.label, max: 400) }
}

/// The owner's paste-back values. Validation is the Store's own (`Store.checkedValues`, PR-39).
public struct HumanTaskForm: Equatable, Sendable {
    public var values: [String: String]
    /// The launch post as the owner edited it (posted from the owner's own account; never sent by the engine).
    var editedPost: String?

    public init(values: [String: String] = [:], editedPost: String? = nil) {
        self.values = values; self.editedPost = editedPost
    }

    /// The form for `card` from the card's field values (empty ones left out; the post only when the card has one). Every
    /// secret field's entry is removed from `values` each time, whether the form later validates or not, so a pasted key is
    /// not kept in view state longer than the submit (constraint: secrets are not held in view state).
    public static func make(_ card: HumanTaskCard, values: inout [String: String], editedPost: String?) -> HumanTaskForm {
        let form = HumanTaskForm(values: values.filter { !$0.value.isEmpty }, editedPost: card.postText == nil ? nil : editedPost)
        for field in card.fields where field.isSecret { values[field.name] = nil }
        return form
    }

    public func validate(_ card: HumanTaskCard) -> String? {
        let task = HumanTask(template: nil, title: card.title, steps: card.steps, links: card.links, fields: card.fields)
        do { _ = try Store.checkedValues(task, values) } catch let e as WorkError { return e.message } catch { return "\(error)" }
        return nil
    }
}

/// What the Inbox shows for a pending `deploy` or `humanTask` ask whose live card can't be built (I3): never the generic card,
/// whose Approve would skip the exact commands and the main-health gate.
public enum LiveCardFallback: Equatable, Sendable {
    /// A deploy ask without its release record: read-only, Reject only.
    case deployUnavailable
    /// A human task whose payload doesn't parse: Can't do… only (the core decline does not read the payload).
    case humanTaskUnreadable

    /// nil when the row has its card, isn't pending, or is another kind (the generic card applies).
    public static func `for`(row: InboxRow, deployCard: DeployCard?, humanTaskCard: HumanTaskCard?) -> LiveCardFallback? {
        guard row.section == .pending else { return nil }
        switch row.kind {
        case .deploy: return deployCard == nil ? .deployUnavailable : nil
        case .humanTask: return humanTaskCard == nil ? .humanTaskUnreadable : nil
        default: return nil
        }
    }

    public func title(ref: String) -> String {
        switch self {
        case .deployUnavailable: "DEPLOY · \(ref): release record unavailable"
        case .humanTaskUnreadable: "HUMAN TASK · \(ref): task details unreadable"
        }
    }

    public var canApprove: Bool { false }
    public var canReject: Bool { self == .deployUnavailable }
    public var canDecline: Bool { self == .humanTaskUnreadable }
}

/// Rulings FW-B6-3/3b: which card an Inbox row, or an ask ref's body, draws from its gated card (`AppModel.gatedAskCard`). The
/// Inbox passes a gated card for every deploy, human-task and access-request row; a ref body passes one for every ask.
public enum InboxCardChoice: Equatable, Sendable {
    /// A pending deploy, human task or access request whose stored-value check hasn't run, or can't: its ref only, no actions.
    case unchecked
    case access(AccessCard, readOnly: Bool)
    case deploy(DeployCard, readOnly: Bool)
    case humanTask(HumanTaskCard, readOnly: Bool)
    /// A pending deploy or human task without its live card (I3): Reject or Can't do… only.
    case liveFallback(LiveCardFallback, row: InboxRow)
    /// A pending access request without its card: read-only, details unavailable (never the generic card's Approve).
    case accessUnavailable(row: InboxRow)
    /// Re-review 2, I-C: read-only (no Send file / Can't provide) when a field of the gated row is withheld; the view also
    /// locks it when the engine's own file-request card withholds a field (`FileRequestCard.withholds`).
    case fileRequest(row: InboxRow, readOnly: Bool)
    /// I-C: read-only (no Provide… / Deny…) when a field of the gated row is withheld.
    case secretRequest(row: InboxRow, readOnly: Bool)
    /// The generic card; `readOnly` (a field of the gated row or card withheld) hides its decide, answer and vouch actions.
    case generic(row: InboxRow, readOnly: Bool)

    static let liveKinds: Set<AskKind> = [.deploy, .humanTask, .grant]

    public static func choose(row: InboxRow, gated: RefAskCard?, isFileRequest: Bool) -> InboxCardChoice {
        let pending = row.section == .pending
        // FW-B6-3b (a) and re-review 2 I-A: every row is drawn only from its gated card; without one (the stored values not
        // read yet, or unreadable) no row falls back to its raw text or a decidable card.
        guard gated != nil else { return .unchecked }
        let shown = gated?.row ?? row
        // FW-B6-3b (b): a withheld field of the gated row or live card makes every card drawn from it read-only.
        let readOnly = !(gated?.actionable ?? true)
        if pending {
            switch row.kind {
            case .grant:
                if let a = gated?.access { return .access(a, readOnly: readOnly) }
                return .accessUnavailable(row: shown)
            case .deploy:
                if let d = gated?.deploy { return .deploy(d, readOnly: readOnly) }
                return .liveFallback(.deployUnavailable, row: shown)
            case .humanTask:
                if let t = gated?.task { return .humanTask(t, readOnly: readOnly) }
                return .liveFallback(.humanTaskUnreadable, row: shown)
            case .request:
                return isFileRequest ? .fileRequest(row: shown, readOnly: readOnly) : .secretRequest(row: shown, readOnly: readOnly)
            default:
                break
            }
        }
        return .generic(row: shown, readOnly: readOnly)
    }

    /// Whether the drawn card offers a deciding action: Approve, a human task's Done, a secret request's Provide…, a file
    /// request's Send file.
    public var offersApprove: Bool {
        switch self {
        case .unchecked, .accessUnavailable, .liveFallback: false
        case .access(_, let readOnly), .deploy(_, let readOnly), .humanTask(_, let readOnly), .fileRequest(_, let readOnly),
             .secretRequest(_, let readOnly): !readOnly
        case .generic(let row, let readOnly): !readOnly && row.canDecide
        }
    }
}
