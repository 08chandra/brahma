import Foundation
import BrahmaCore

/// Shows a banner to the owner. `post` returns true once the system accepted it; false (a failure) means the asks and
/// notices behind that banner are not marked delivered and are planned again later. `canPost` false (not authorized)
/// skips planning altogether.
@MainActor
public protocol NotificationPosting: AnyObject {
    var canPost: Bool { get }
    /// Plan G9: only a `GatedNotice` reaches the poster (gated at the moment of posting).
    func post(_ notice: GatedNotice) async -> Bool
}

extension AppModel {
    /// Plans owner notifications over the asks waiting without a banner and the undelivered notices (quiet hours, urgency
    /// and batching are `NoticeDelivery.plan`), posts them, then marks delivered what is behind each banner that posted.
    /// A failed banner keeps its asks and notices due (a failed summary keeps all of its members); banner ids are stable,
    /// so a retry replaces a copy instead of adding one. Nothing is planned while the poster cannot post.
    public func deliverNotices() async {
        guard let poster, poster.canPost, !delivering else { return }
        delivering = true
        defer { delivering = false }
        let store = self.store, now = Date()
        do {
            let plan: DeliveryPlan = try await Task.detached {
                NoticeDelivery.plan(dueAsks: try store.dueAskNotices(), notices: try store.undeliveredNotices(),
                                    prefs: try store.ownerPrefs(), now: now, tz: store.ownerTimeZone())
            }.value
            var failed: [PostedNotice] = []
            // Controller ruling (final review half B): every banner is gated with every company's stored values, read strictly
            // once for this pass; nil (a secret can't be read) posts engine words only, never actionable.
            let strict = plan.post.isEmpty ? nil : await noticeGate()
            for notice in plan.post {
                // Plan G9: re-gated at the poster, with the values fresh at this moment.
                let gated = await planActions(gatedNotice(notice, strict: strict), strict: strict)  // Plan O O7: Approve/Deny or Open only
                if !(await poster.post(gated)) { failed.append(notice) }
            }
            let marks = plan.marks(failed: failed)
            guard !(marks.asks.isEmpty && marks.notices.isEmpty) else { return }
            try await Task.detached {
                try store.markAskNotified(planned: marks.asks, now: now)
                try store.markNoticesDelivered(ids: marks.notices, now: now)
            }.value
        } catch {
            report(error)
        }
    }

    /// Plan G9: the notice as posted, gated with `strict` (controller ruling, final review half B: every company's stored
    /// values, read strictly by `noticeGate`), its company's name gated with it. Nil `strict` (a stored secret of any company
    /// can't be read): `GatedNotice.held`, engine words only. A summary across companies with no company known is withheld.
    func gatedNotice(_ notice: PostedNotice, strict: DisplayGate?) -> GatedNotice {
        guard let strict else { return GatedNotice.held(notice) }
        if let companyId = notice.companyId {
            let name = snapshot.companies.first { $0.id.raw == companyId }?.company.name
            return GatedNotice.make(notice, gate: strict, companyName: name)
        }
        return GatedNotice.make(notice, gate: snapshot.companies.isEmpty ? .unread : strict, companyName: nil)
    }

    /// Controller ruling (final review half B): the gate every desktop notice is posted and acted on with: every company's
    /// stored values, each secret read (`DisplayGateReader.allCompaniesStrict`, the CLI's rule), without a Keychain prompt.
    /// Nil when any stored secret can't be read.
    func noticeGate() async -> DisplayGate? {
        await DisplayGateReader.allCompaniesStrictNow(store: store, vault: secretVault)
    }
}
