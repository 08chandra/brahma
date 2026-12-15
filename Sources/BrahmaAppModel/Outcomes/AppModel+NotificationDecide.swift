import Foundation
import BrahmaCore

/// Plan O Task O7 (spec §6.2.1, owner decision 5 revised): Approve and Deny on a desktop notice for a low-stakes ask.
///
/// - Posting (`planActions`): for each single-ask notice the engine's `NotificationActionPolicy` runs on the ask as stored
///   now, with the company's current display gate (a title or summary not shown exactly as written is open only). An
///   actionable notice is re-worded with engine text first (N2, N8): the title is `Decision waiting in <company>` and the
///   body leads with `<kind> · <risk> risk · from @<handle> (<role>)`, then the gated title, then the summary. A fresh 32-byte nonce
///   is kept in this process only (`NoticeNonces`, keyed by the request id), and the post token
///   (`NotificationActionPolicy.postToken`) over the version, the rendered title and body and that nonce goes in the banner.
///   A notice whose text is withheld (the G9 fallback) is never actionable (N5).
/// - Acting (`decideFromNotification`): the nonce for the request id (an app restart forgot every one), the ask re-read, the
///   policy run again on the current state, the text rendered again with the current gate and the token recomputed. Only
///   when all of that still matches does it call the Inbox's own `ownerDecide` (`acknowledgeChange: false`) under the app's
///   principal, and record `decided from a notification`. Anything else opens the app on the ask with one engine line.
@MainActor
public final class NoticeNonces {
    struct Entry { var askId: String; var nonce: Data; var issuedAt: Date }
    private var byRequest: [String: Entry] = [:]
    public static let size = 32
    /// O6/O7 review item 4: a nonce older than this is dropped (its banner can only open the app), and at most `cap` are kept.
    public static let lifetime: TimeInterval = 7 * 86_400
    public static let cap = 256

    nonisolated public init() {}

    /// A fresh nonce for `requestId` (bound to `askId`), replacing an older one (a re-post of the same banner id).
    func issue(_ requestId: String, askId: String, now: Date = Date()) -> Data {
        prune(now: now)
        var bytes = [UInt8](repeating: 0, count: Self.size)
        var rng = SystemRandomNumberGenerator()
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &rng) }
        let nonce = Data(bytes)
        byRequest[requestId] = Entry(askId: askId, nonce: nonce, issuedAt: now)
        while byRequest.count > Self.cap, let oldest = byRequest.min(by: { $0.value.issuedAt < $1.value.issuedAt })?.key {
            byRequest.removeValue(forKey: oldest)
        }
        return nonce
    }

    /// Takes (removes) the nonce for `requestId`, synchronously, so a second action on the same banner finds none: single
    /// use whatever the checks after it decide. Nil when there is none, it is too old, or it was issued for another ask.
    func take(_ requestId: String, askId: String, now: Date = Date()) -> Data? {
        guard let entry = byRequest.removeValue(forKey: requestId) else { return nil }
        guard entry.askId == askId, now.timeIntervalSince(entry.issuedAt) <= Self.lifetime else { return nil }
        return entry.nonce
    }

    func prune(now: Date) {
        byRequest = byRequest.filter { now.timeIntervalSince($0.value.issuedAt) <= Self.lifetime }
    }

    var count: Int { byRequest.count }
}

/// What a notification action came to.
public enum NotificationDecideResult: Equatable, Sendable {
    /// Decided through the Inbox's path; the ask as it is now.
    case decided(Ask)
    /// Not decided: the app opens on the ask with `Not decided from the notification: <reason>. Decide it here.`
    case openApp(String)
}

extension AppModel {
    /// The categories the poster registers (`UNNotificationPoster`).
    public nonisolated static let decideCategory = "brahma.ask.decide"
    public nonisolated static let openCategory = "brahma.ask.open"
    /// `activityEvent.text` of a decision made from a notification (spec §6.2.1 step 6).
    public nonisolated static let decidedFromNotification = NotificationActionPolicy.decidedText
    /// The owner note `ownerDecide` records.
    public nonisolated static let notificationNote = "from a notification"

    public enum NoticeRefusal {
        public static let restarted = "this notification can no longer decide it"
        public static let changed = "it changed since the notification"
        public static let unreadable = "the ask couldn't be read"
        public static let withheld = "its text can't be shown"
        public static let notDecided = "the decision was refused"
        /// Controller ruling (final review half B): a stored secret of some company can't be read.
        public static let held = "a stored secret can't be read, so its text can't be checked"
        /// `refusalLine(held)` as engine words: drawn as it is, so the reason shows exactly when the values can't be read.
        public static let heldLine: Shown =
            .engine("Not decided from the notification: a stored secret can't be read, so its text can't be checked. Decide it here.")
    }

    /// The engine line set on a refusal.
    nonisolated static func refusalLine(_ reason: String) -> String {
        "Not decided from the notification: \(reason). Decide it here."
    }

    // MARK: Posting

    /// Plans the action of each notice about to be posted: single-ask notices get the policy, the engine wording and a token;
    /// everything else is `openOnly`. `strict` is `noticeGate()` (every company's values); nil: open only, nothing added.
    func planActions(_ notice: GatedNotice, strict: DisplayGate?) async -> GatedNotice {
        var notice = notice
        notice.action = .openOnly(reason: NotificationActionPolicy.Reason.notPending)
        notice.postToken = nil
        guard let strict else {
            notice.action = .openOnly(reason: NoticeRefusal.held)
            return notice
        }
        guard notice.askIds.count == 1, notice.noticeIds.isEmpty, let askId = notice.askIds.first,
              notice.target == "ask:\(askId)", let companyId = notice.companyId else { return notice }
        guard let state = await notificationState(askId: askId), state.ask.companyId == companyId else {
            notice.action = .openOnly(reason: NoticeRefusal.unreadable)
            return notice
        }
        let gate = strict
        // A client-filed ask's banner says so first, whatever else it is (spec §6.2.2).
        if let client = state.clientName, !notice.isFallback {
            let body = gate.show("from your client " + client + "\n" + notice.body.text, multiline: true)
            if !body.isWithheld { notice.body = body }
        }
        guard !notice.isFallback, !notice.title.isWithheld, !notice.body.isWithheld else {
            notice.action = .openOnly(reason: NoticeRefusal.withheld)
            return notice
        }
        let action = state.action(gate: gate)
        guard case .actionable(let version) = action else {
            notice.action = action
            return notice
        }
        let text = Self.noticeText(state, gate: gate)
        guard !text.title.isWithheld, !text.body.isWithheld else {
            notice.action = .openOnly(reason: NoticeRefusal.withheld)
            return notice
        }
        let nonce = noticeNonces.issue(notice.id, askId: askId)
        notice.title = text.title
        notice.body = text.body
        notice.action = action
        notice.postToken = NotificationActionPolicy.postToken(askVersion: version, title: text.title.text, body: text.body.text, nonce: nonce)
        return notice
    }

    /// What the policy and the wording need, read now.
    struct NotificationState: Sendable {
        var ask: Ask
        var release: Release?
        var documentChanged: Bool
        var pack: IndustryPack?
        var engineStopped: Bool
        var enabled: Bool
        var companyName: String
        var requester: String
        var role: String?
        var clientName: String?

        /// The policy on this state, with the banner gated by `gate` (the company's current display gate): a title or
        /// summary it would not show exactly as written is open only (final review half B, spec N2).
        func action(gate: DisplayGate) -> NotificationAction {
            NotificationActionPolicy.decide(ask: ask, release: release, documentChanged: documentChanged, pack: pack,
                                            engineStopped: engineStopped, enabled: enabled, knownValues: gate.isRead ? gate.values : nil)
        }
    }

    /// Reads the ask and everything the policy takes; nil when any read fails (the caller refuses).
    func notificationState(askId: String) async -> NotificationState? {
        let store = self.store
        return try? await Task.detached { () throws -> NotificationState? in
            guard let ask = try store.ask(id: askId), let company = try store.company(id: ask.companyId) else { return nil }
            let release = try store.releases(companyId: ask.companyId).first { $0.askId == ask.id }
            let agent = try store.agent(id: ask.requesterId)
            let client = try ask.viaClientId.flatMap { try store.ownerClient(id: $0) }
            return NotificationState(ask: ask, release: release, documentChanged: try store.documentChanged(ask),
                                     pack: store.catalog.pack(company.packId), engineStopped: try store.engineStopped() != nil,
                                     enabled: try store.notificationActionsEnabled(), companyName: company.name,
                                     requester: agent?.name ?? "", role: agent?.role,
                                     clientName: ask.viaClientId == nil ? nil : (client?.name ?? "?"))
        }.value
    }

    /// The engine-led wording of an actionable notice (N2, N8): the title engine words and the company's name, the body the
    /// kind, the risk and the requester, then the owner-shown title, then the summary when there is one (the policy has
    /// checked both are shown exactly as written). Each is composed whole, then gated whole.
    nonisolated static func noticeText(_ state: NotificationState, gate: DisplayGate) -> (title: Shown, body: Shown) {
        let title = gate.line("Decision waiting in " + state.companyName, max: 100)
        let from: String
        if let client = state.clientName {
            from = "from your client " + client
        } else if state.ask.requesterId == "system" || state.requester.isEmpty {
            from = "from Brahma"
        } else {
            from = "from @" + state.requester + (state.role.map { " (" + $0 + ")" } ?? "")
        }
        let head = state.ask.kind.title + " · " + state.ask.risk.rawValue + " risk · " + from
        // N5: never act on what can't be shown: a title holding a value withholds the whole body.
        guard !gate.holds(state.ask.title), !gate.holds(state.ask.summary) else { return (title, .withheld) }
        let shownTitle = Store.ownerShownTitle(state.ask, knownValues: gate.values, max: NotificationActionPolicy.maxBannerText)
        let summary = state.ask.summary.isEmpty || state.ask.summary == state.ask.title
            ? "" : "\n" + state.ask.summary.replacingOccurrences(of: "\n", with: " ")
        let body = gate.show(head + "\n" + shownTitle.replacingOccurrences(of: "\n", with: " ") + summary, multiline: true)
        return (title, body)
    }

    // MARK: Acting

    /// Approve or Deny from a notification. The delegate calls only this; it never reaches the Store. The nonce is taken
    /// before any await (single use); every check passed, the decision is `decide(…, acknowledgeChange: false)`, the Inbox's
    /// own path, and the activity line is written after it, best effort (a failed audit write never undoes or hides the
    /// decision).
    public func decideFromNotification(requestId: String, askId: String, token: String, approve: Bool) async -> NotificationDecideResult {
        let nonce = noticeNonces.take(requestId, askId: askId)
        if let reason = await notificationRefusal(nonce: nonce, askId: askId, token: token) {
            errorMessage = Self.refusalLine(reason)
            return .openApp(reason)
        }
        guard let decided = await decide(askId: askId, approve: approve, note: Self.notificationNote, acknowledgeChange: false) else {
            // `decide` already put its own refusal in `errorMessage`; it is kept as it is.
            return .openApp(errorMessage ?? NoticeRefusal.notDecided)
        }
        let store = self.store, owner = self.owner
        await Task.detached {
            guard let owner else { return }
            do { try store.recordNotificationDecision(ask: decided, owner: owner) } catch {
                // Best effort: the decision stands. The engine log gets the ask's ref and the error's type only (no text).
                FileHandle.standardError.write(Data(Self.auditFailureLog(ref: decided.ref, error: error).utf8))
            }
        }.value
        return .decided(decided)
    }

    /// The engine-log line for an activity row that could not be written: the ref and the error's type, never its message.
    nonisolated static func auditFailureLog(ref: String, error: any Error) -> String {
        "brahma: \(ref) was decided from a notification, but its activity row couldn't be written (\(type(of: error)))\n"
    }

    /// The checks before a decision (spec §6.2.1 step 4): nil when every one passes, else the first refusal's reason.
    private func notificationRefusal(nonce: Data?, askId: String, token: String) async -> String? {
        guard let nonce else { return NoticeRefusal.restarted }
        guard let state = await notificationState(askId: askId) else { return NoticeRefusal.unreadable }
        // Controller ruling (final review half B): every company's values, read strictly now; one unreadable refuses.
        guard let gate = await noticeGate() else { return NoticeRefusal.held }
        switch state.action(gate: gate) {
        case .openOnly(let reason): return reason
        case .actionable(let version):
            let text = Self.noticeText(state, gate: gate)
            guard !text.title.isWithheld, !text.body.isWithheld else { return NoticeRefusal.withheld }
            let expected = NotificationActionPolicy.postToken(askVersion: version, title: text.title.text, body: text.body.text, nonce: nonce)
            return Self.constantTimeEqual(expected, token) ? nil : NoticeRefusal.changed
        }
    }

    nonisolated static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
