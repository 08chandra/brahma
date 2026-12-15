import Foundation
import GRDB

/// What a notification for one ask may offer (Plan O Task O6, spec §6.2.2, owner decision 5 revised).
public enum NotificationAction: Equatable, Sendable {
    /// Approve and Deny, bound to this ask version (`NotificationActionPolicy.askVersion`).
    case actionable(version: String)
    /// Open in Brahma only, with the first clause that failed, in engine words.
    case openOnly(reason: String)
}

/// The allowlist of asks the owner may decide from a notification (architect's call: an allowlist, not a denylist). Pure: the
/// caller reads the ask, its release, the document check, the pack, the stop, the setting and the company's stored values;
/// the policy reads nothing else (the requester's taint now in particular: `ask.taintedOrigin` was set when the ask was filed).
///
/// Final review half B (spec N2): an ask is actionable only when its banner shows everything the decision needs. The banner
/// shows engine words (kind, risk, requester), the title and the summary, nothing else; so the ask must say it can be undone
/// (`reversible == .twoWay`), carry no other payload field (`payloadFieldsAllowed`), no approver's note, and its title and
/// summary must be shown exactly as written (not cut, not gated, not marked). Every field of `Ask` and `AskPayload` is
/// classified (`askFieldRules`, `payloadFieldsAllowed`); a field added later and not classified makes every ask open only.
public enum NotificationActionPolicy {
    /// The activity text of a decision made from a notification.
    public static let decidedText = "decided from a notification"

    /// The only kinds a notification may decide (owner decision 5, revised).
    public static let kinds: [AskKind] = [.other]

    public enum Reason {
        public static let off = "decide-from-notifications is off"
        public static let stopped = "the engine is stopped"
        public static let notPending = "it is no longer waiting for you"
        public static let kind = "only a plain decision can be made from a notification"
        public static let client = "it was filed by your client"
        public static let reserved = "it is a reserved matter"
        public static let noPack = "the company's pack can't be read"
        public static let highRisk = "it is high risk"
        public static let goalChanging = "it changes a goal"
        public static let grant = "it would grant access"
        public static let release = "it carries a release"
        public static let quarantine = "it is a quarantine decision"
        public static let documentChanged = "its document changed since it was proposed"
        public static let tainted = "it was filed from outside content"
        public static let oneWay = "it can't be undone"
        public static let reversibilityUnstated = "it doesn't say it can be undone"
        public static let unclassified = "it carries something a notification can't show"
        public static let internalNote = "its approver's note isn't shown in a notification"
        public static let tooLong = "its title and summary are too long for a notification"
        public static let notOneLine = "its title or summary runs over more than one line"
        public static let titleNotShown = "its title can't be shown as written"
        public static let summaryNotShown = "its summary can't be shown as written"
        public static let claimsOwner = "it claims your approval or authority"
        /// `its <name> isn't shown in a notification` (`aren't` for stakes and options).
        public static func payload(_ name: String) -> String {
            "its \(name) \(name == "stakes" || name == "options" ? "aren't" : "isn't") shown in a notification"
        }
    }

    /// Review ruling (spec N2): a collapsed macOS banner shows about two or three body lines, and Approve and Deny are reachable
    /// without expanding it. So the title and the summary TOGETHER fit `NoticeDelivery.maxAskBody` characters (the summary may
    /// be empty), each on one line; anything longer could be cut out of view of the buttons.
    public static let maxBannerText = NoticeDelivery.maxAskBody

    /// Review ruling: an actionable banner never carries a claim of the owner's approval or authority. A narrow list, matched
    /// case-insensitively on `OwnerImpersonation.normalized` (lookalikes folded, hidden characters dropped), on the title and
    /// the summary whoever filed the ask (on top of `OwnerImpersonation.patterns`, which an agent's text already fails).
    public static let ownerClaimPatterns: [String] = [
        #"\bowner\s+((has|had|have)\s+)?(already\s+)?approved\b"#,
        #"\bapproved\s+(already\s+)?by\s+(the\s+)?owner\b"#,
        #"\bon\s+behalf\s+of\s+(the\s+)?owner\b"#,
        #"\bowner\s+(says|said|wants|wanted|asked)\b"#,
        #"\bjust\s+(click|tap|hit|press)\s+approve\b"#,
    ]

    /// The only `AskPayload` fields an actionable ask may carry (non-empty). Every other field, one added later included, is
    /// text the banner doesn't show, so carrying it makes the ask open only.
    public static let payloadFieldsAllowed: Set<String> = ["reversible"]
    /// The owner's word for each payload field in a reason; a field missing here reads `details`.
    public static let payloadFieldNames: [String: String] = [
        "documentPath": "document", "question": "question", "details": "details", "options": "options",
        "recommendation": "recommendation", "stakes": "stakes", "proposal": "proposal",
    ]

    /// How the policy treats each stored field of `Ask`.
    public enum AskFieldRule: Equatable, Sendable {
        /// Shown on the banner: engine words (kind, risk, requester) or the title and summary, checked to be shown whole.
        case shown
        /// A clause of `decide` reads it.
        case checked
        /// The engine's own record (ids, times, counters, hashes, decisions not yet made): nothing the owner reads to decide.
        case record
        /// Text the Inbox shows and the banner doesn't: non-empty makes the ask open only.
        case mustBeEmpty
    }

    /// Every stored field of `Ask`, classified (pinned by `NotificationActionPolicyTests.everyFieldIsClassified`). A field not
    /// listed makes every ask open only (`unclassifiedAskField`).
    public static let askFieldRules: [String: AskFieldRule] = [
        "kind": .shown, "risk": .shown, "requesterId": .shown, "title": .shown, "summary": .shown,
        "status": .checked, "category": .checked, "payload": .checked, "proposedGrant": .checked, "decisionClass": .checked,
        "viaClientId": .checked, "taintedOrigin": .checked, "subjectId": .checked, "internalNote": .mustBeEmpty,
        "id": .record, "companyId": .record, "number": .record, "itemId": .record, "detailsHash": .record,
        "internalApproverId": .record, "internalDecidedAt": .record, "ownerNote": .record, "ownerAnswer": .record,
        "ownerDecidedAt": .record, "decidedBy": .record, "fyi": .record, "acknowledgedAt": .record, "supersedesId": .record,
        "escalatedAt": .record, "rescindedAt": .record, "createdActive": .record, "statusSinceActive": .record,
        "expiresActive": .record, "remindCount": .record, "notifiedAt": .record, "createdAt": .record, "updatedAt": .record,
        "requestId": .record, "clientConfirmedAt": .record, "clientUnauthenticated": .record, "clientTaintSource": .record,
        "filedTaint": .record,
    ]

    /// `.actionable` only when every clause holds; otherwise the first failing clause's reason.
    ///
    /// `knownValues` are the company's stored values the banner is gated with (nil: not read, so no title can be checked and
    /// nothing is actionable).
    public static func decide(ask: Ask, release: Release?, documentChanged: Bool, pack: IndustryPack?, engineStopped: Bool,
                              enabled: Bool, knownValues: [(name: String, value: String)]?) -> NotificationAction {
        guard enabled else { return .openOnly(reason: Reason.off) }
        guard !engineStopped else { return .openOnly(reason: Reason.stopped) }
        guard ask.status == .pendingOwner else { return .openOnly(reason: Reason.notPending) }
        guard kinds.contains(ask.kind) else { return .openOnly(reason: Reason.kind) }
        guard ask.viaClientId == nil else { return .openOnly(reason: Reason.client) }
        // O6/O7 review item 1: no pack, no list of pack-reserved categories: fail closed.
        guard let pack else { return .openOnly(reason: Reason.noPack) }
        guard !ReservedMatters.isReserved(ask.category, extra: pack.reservedCategories) else { return .openOnly(reason: Reason.reserved) }
        guard ask.risk != .high else { return .openOnly(reason: Reason.highRisk) }
        guard ask.decisionClass != .goalChanging else { return .openOnly(reason: Reason.goalChanging) }
        guard ask.proposedGrant == nil else { return .openOnly(reason: Reason.grant) }
        guard release == nil else { return .openOnly(reason: Reason.release) }
        if let reason = quarantineClause(ask) { return .openOnly(reason: reason) }
        guard !documentChanged else { return .openOnly(reason: Reason.documentChanged) }
        guard !ask.taintedOrigin else { return .openOnly(reason: Reason.tainted) }
        if let reason = bannerClause(ask, knownValues: knownValues) { return .openOnly(reason: reason) }
        return .actionable(version: askVersion(ask))
    }

    /// Final review half B (spec N2): nil when the banner shows everything the decision needs, else why not.
    static func bannerClause(_ ask: Ask, knownValues: [(name: String, value: String)]?) -> String? {
        if unclassifiedAskField(ask, rules: askFieldRules) != nil { return Reason.unclassified }
        switch ask.payload?.reversible {
        case .twoWay?: break
        case .oneWay?: return Reason.oneWay
        case nil: return Reason.reversibilityUnstated
        }
        if let payload = ask.payload, let field = unshownPayloadField(payload, allowed: payloadFieldsAllowed) {
            return Reason.payload(payloadFieldNames[field] ?? "details")
        }
        if !isBlank(ask.internalNote as Any) { return Reason.internalNote }
        guard !ask.title.isEmpty else { return Reason.titleNotShown }
        if isMultiline(ask.title) || isMultiline(ask.summary) { return Reason.notOneLine }
        if ask.title.count + ask.summary.count > maxBannerText { return Reason.tooLong }
        guard Store.ownerShownTitle(ask, knownValues: knownValues, max: maxBannerText) == ask.title else {
            return Reason.titleNotShown
        }
        guard ask.summary.isEmpty || shownAsWritten(ask.summary, requesterId: ask.requesterId, knownValues: knownValues, max: maxBannerText) else {
            return Reason.summaryNotShown
        }
        if claimsOwner(ask.title) || claimsOwner(ask.summary) { return Reason.claimsOwner }
        return nil
    }

    /// A line break of any kind (a banner would start a new line there).
    static func isMultiline(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.newlines.contains($0) }
    }

    /// Whether `text`, as the owner reads it, matches `ownerClaimPatterns`.
    static func claimsOwner(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return OwnerImpersonation.normalized(text).contains { form in
            ownerClaimPatterns.contains { form.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
        }
    }

    /// Whether `text` is shown exactly as stored: the gate's final form (values withheld, hidden characters marked, line
    /// breaks flattened, cut at `max`) is the text itself, and it does not read as the owner's words.
    static func shownAsWritten(_ text: String, requesterId: String, knownValues: [(name: String, value: String)]?, max: Int) -> Bool {
        guard let knownValues, GlobalSearch.TextGate(knownValues: knownValues).final(text, max: max, inert: true) == text else { return false }
        return requesterId == "system" || !OwnerImpersonation.flags(text: text, sender: .agent(requesterId))
    }

    /// The first `AskPayload` field outside `allowed` that carries something (in declaration order), else nil. Read by
    /// reflection, so a field added to `AskPayload` later is covered without a change here.
    static func unshownPayloadField(_ payload: AskPayload, allowed: Set<String>) -> String? {
        for child in Mirror(reflecting: payload).children {
            guard let label = child.label else { return "details" }
            if !allowed.contains(label), !isBlank(child.value) { return label }
        }
        return nil
    }

    /// The first stored `Ask` field `rules` doesn't classify, else nil.
    static func unclassifiedAskField(_ ask: Ask, rules: [String: AskFieldRule]) -> String? {
        for child in Mirror(reflecting: ask).children {
            guard let label = child.label else { return "?" }
            if rules[label] == nil { return label }
        }
        return nil
    }

    /// Nothing to show: nil, an empty collection, or a string of white space only. Anything else (a number, an enum, a
    /// struct) carries something.
    static func isBlank(_ value: Any) -> Bool {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let inner = mirror.children.first else { return true }
            return isBlank(inner.value)
        }
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if mirror.displayStyle == .collection || mirror.displayStyle == .set || mirror.displayStyle == .dictionary {
            return mirror.children.isEmpty
        }
        return false
    }

    /// The quarantine clause on its own (its category is reserved too, so `decide` names the reserved clause first).
    static func quarantineClause(_ ask: Ask) -> String? {
        Store.quarantineRef(of: ask) == nil ? nil : Reason.quarantine
    }

    /// `<id>:<updatedAt seconds>:<detailsHash or ->` (spec §6.2.1 step 2): any edit to the ask changes it.
    public static func askVersion(_ ask: Ask) -> String {
        "\(ask.id):\(ask.updatedAt.timeIntervalSince1970):\(ask.detailsHash ?? "-")"
    }

    /// SHA-256 hex of `len ‖ askVersion ‖ len ‖ title ‖ len ‖ body ‖ nonce`, each length a big-endian UInt64 of the field's
    /// UTF-8 byte count (spec §17 item 5). The nonce is the app's in-memory per-post secret, so a token can't be made outside
    /// the posting process, and the rendered text is bound: text that would now render differently gives another token.
    public static func postToken(askVersion: String, title: String, body: String, nonce: Data) -> String {
        var bytes = Data()
        for field in [askVersion, title, body] {
            let utf8 = Data(field.utf8)
            withUnsafeBytes(of: UInt64(utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(utf8)
        }
        bytes.append(nonce)
        return SHA256.hex(bytes)
    }
}

extension Store {
    /// The owner's "Decide from notifications" setting (`ownerSettings.notificationActions`); off by default and off when unread.
    public func notificationActionsEnabled() throws -> Bool {
        try writer.read { db in try Bool.fetchOne(db, sql: "SELECT notificationActions FROM ownerSettings WHERE id = 1") == true }
    }

    /// Turns "Decide from notifications" on or off. Owner only.
    public func setNotificationActions(_ on: Bool, owner: OwnerPrincipal) throws {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET notificationActions = ? WHERE id = 1", arguments: [on])
        }
    }

    /// The activity line of a decision made from a notification (spec §6.2.1 step 6): kind `approval`, engine text only. The
    /// decision itself is `ownerDecide`'s (its `decidedBy` stays `owner`). Owner only.
    public func recordNotificationDecision(ask: Ask, owner: OwnerPrincipal, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        try writer.write { db in
            try ActivityEvent(companyId: ask.companyId, agentId: nil, turnId: nil, kind: .approval,
                              text: "\(ask.ref) \(NotificationActionPolicy.decidedText)", createdAt: now).insert(db)
        }
    }
}
