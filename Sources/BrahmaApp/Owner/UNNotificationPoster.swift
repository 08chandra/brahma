import Foundation
import UserNotifications
import BrahmaCore
import BrahmaAppModel

/// Banners through the system notification center. Banners are grouped per company (`threadIdentifier`); a click opens
/// the main window and applies the banner's target (`ask:<id>` selects the Inbox and that ask, `inbox` the Inbox).
/// While notifications are not authorized `canPost` is false, so the model plans and marks nothing; the setting is
/// re-read at most every `recheckEvery` of awake time, so a later grant in System Settings still announces what is waiting.
@MainActor
final class UNNotificationPoster: NSObject, NotificationPosting, UNUserNotificationCenterDelegate {
    private let model: AppModel
    private var center: UNUserNotificationCenter?
    private var authorized = false
    private var lastCheck: SuspendingClock.Instant?
    private var checking = false
    static let recheckEvery: Duration = .seconds(60)
    var openMainWindow: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    /// Does nothing outside a real app bundle (a bare `swift run` binary has no notification center) or when `prompt`
    /// is false (smoke and snapshot runs must not raise a system dialog).
    func start(prompt: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        guard prompt else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor [weak self] in self?.authorized = granted }
        }
        model.poster = self
    }

    var canPost: Bool {
        if !authorized { recheckAuthorization() }
        return authorized && center != nil
    }

    /// Re-reads the authorization (no prompt), at most once per `recheckEvery`.
    private func recheckAuthorization() {
        guard let center, !checking else { return }
        let now = AwakeTime.now
        if let last = lastCheck, last.advanced(by: Self.recheckEvery) > now { return }
        lastCheck = now
        checking = true
        Task { @MainActor [weak self] in
            let status = await center.notificationSettings().authorizationStatus
            self?.authorized = status == .authorized || status == .provisional
            self?.checking = false
        }
    }

    // MARK: Plan O Task O7: actions

    nonisolated static let approveAction = "brahma.ask.approve"
    nonisolated static let denyAction = "brahma.ask.deny"
    nonisolated static let openAction = "brahma.ask.open-app"

    /// `brahma.ask.decide`: Approve and Deny, both needing the Mac unlocked (N1), Deny also destructive; the body is hidden on
    /// a locked screen behind engine text (N8). `brahma.ask.open`: Open in Brahma only.
    static var categories: Set<UNNotificationCategory> {
        let approve = UNNotificationAction(identifier: approveAction, title: "Approve", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: denyAction, title: "Deny", options: [.authenticationRequired, .destructive])
        let open = UNNotificationAction(identifier: openAction, title: "Open in Brahma", options: [.foreground])
        let decide = UNNotificationCategory(identifier: AppModel.decideCategory, actions: [approve, deny], intentIdentifiers: [],
                                            hiddenPreviewsBodyPlaceholder: "Decision waiting", options: [.hiddenPreviewsShowTitle])
        let openOnly = UNNotificationCategory(identifier: AppModel.openCategory, actions: [open], intentIdentifiers: [],
                                              hiddenPreviewsBodyPlaceholder: "Brahma", options: [])
        return [decide, openOnly]
    }

    /// Plan G9 (D7): the system's title and body come only from the `GatedNotice`'s `Shown` text.
    /// Plan O Task O7: an actionable notice carries the decide category, the ask id and its post token (the nonce stays in
    /// the app); every other notice the open category.
    func post(_ notice: GatedNotice) async -> Bool {
        guard authorized, let center else { return false }
        let content = UNMutableNotificationContent()
        content.setText(notice)
        content.sound = .default
        content.threadIdentifier = notice.companyId ?? "brahma"
        var info: [String: String] = ["target": notice.target, "companyId": notice.companyId ?? ""]
        if case .actionable = notice.action, let token = notice.postToken, let askId = notice.askIds.first {
            content.categoryIdentifier = AppModel.decideCategory
            info["askId"] = askId
            info["token"] = token
        } else {
            content.categoryIdentifier = AppModel.openCategory
        }
        content.userInfo = info
        do {
            try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A banner is shown even while Brahma is frontmost: the Inbox may not be on screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// True when the model decided it (every check passed); false opens the app.
    private func decideFromBanner(requestId: String, askId: String, token: String, approve: Bool) async -> Bool {
        let result = await model.decideFromNotification(requestId: requestId, askId: askId, token: token, approve: approve)
        if case .decided = result { return true }
        return false
    }

    /// Plan O Task O7: Approve or Deny goes only to `AppModel.decideFromNotification`, which re-checks everything; this
    /// delegate never calls the Store. Any refusal, and every other response, opens the app on the target.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let target = info["target"] as? String ?? "inbox"
        let companyId = (info["companyId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let action = response.actionIdentifier
        if action == Self.approveAction || action == Self.denyAction {
            let requestId = response.notification.request.identifier
            let askId = info["askId"] as? String ?? ""
            let token = info["token"] as? String ?? ""
            if await decideFromBanner(requestId: requestId, askId: askId, token: token, approve: action == Self.approveAction) { return }
            await MainActor.run {
                openMainWindow()
                Task { @MainActor in
                    if let companyId { await model.selectCompany(companyId) }
                    model.apply(askId.isEmpty ? (SelectTarget(target) ?? .inbox) : .ask(id: askId))
                }
            }
            return
        }
        await MainActor.run {
            openMainWindow()
            Task { @MainActor in
                if let companyId { await model.selectCompany(companyId) }
                model.apply(SelectTarget(target) ?? .inbox)
            }
        }
    }
}
