import Foundation
import BrahmaCore

/// Plan G9 (spec §6.8, D7): a desktop notice as posted. Built from the engine's `PostedNotice` with the company's display
/// gate at the moment of posting (a posted notice persists in Notification Center): a title or body that is withheld (it
/// holds a value, or the values can't be read) posts the engine-only fallback `Brahma: <n> item(s) need(s) you in <company>`,
/// and `… need(s) you` when the company's name is withheld too (PushDispatcher's fallback-to-counts rule).
/// `UNNotificationPoster` sets the system's title and body only from `title.text` and `body.text`.
public struct GatedNotice: Equatable, Sendable {
    /// The banner's stable id (a retry replaces a copy), never drawn.
    public var id: String
    public var title: Shown
    public var body: Shown
    /// What a click opens (`ask:<id>`, `inbox`): an action value, never drawn.
    public var target: String
    public var companyId: String?
    /// The asks and notices behind it (marked delivered only when it posted).
    public var askIds: [String]
    public var noticeIds: [Int64]

    /// Whether the fallback was posted in place of the title and body.
    public var isFallback: Bool

    /// `gate` is the notice's company's (for a summary across companies, a gate that withholds what any company's values
    /// hold: `AppModel.noticeGate`); `companyName` is that company's name, nil for a summary.
    public static func make(_ notice: PostedNotice, gate: DisplayGate, companyName: String?) -> GatedNotice {
        let title = gate.line(notice.title, max: 400)
        let body = gate.show(notice.body, multiline: true)
        guard title.isWithheld || body.isWithheld else {
            return GatedNotice(id: notice.id, title: title, body: body, target: notice.target, companyId: notice.companyId,
                               askIds: notice.askIds, noticeIds: notice.noticeIds, isFallback: false)
        }
        return GatedNotice(id: notice.id, title: fallback(count: notice.askIds.count + notice.noticeIds.count, companyName: companyName, gate: gate),
                           body: .empty, target: notice.target, companyId: notice.companyId, askIds: notice.askIds,
                           noticeIds: notice.noticeIds, isFallback: true)
    }

    /// `Brahma: 1 item needs you in Initech`, `Brahma: 3 items need you`.
    static func fallback(count: Int, companyName: String?, gate: DisplayGate) -> Shown {
        let n = max(1, count)
        if let companyName, !companyName.isEmpty {
            let line = n == 1 ? "Brahma: 1 item needs you in " + companyName : "Brahma: \(n) items need you in " + companyName
            let shown = gate.line(line, max: 400)
            if !shown.isWithheld { return shown }
        }
        return n == 1 ? .engine("Brahma: 1 item needs you") : .engine("Brahma: \(n) items need you")
    }
}
