import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G9 (spec §6.8, D7): a desktop notice is gated at the moment of posting; a title or body that is withheld posts the
/// engine-only fallback, without the company's name when that is withheld too.
@MainActor @Suite(.scratch) struct GatedNoticeTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    static func notice(title: String = "Initech: Deploy", body: String) -> PostedNotice {
        PostedNotice(id: "ask-1-0", title: title, body: body, target: "ask:1", companyId: "c1", askIds: ["1"])
    }

    @Test func cleanNoticeIsPostedAsIs() {
        let g = GatedNotice.make(Self.notice(body: "approve the release"), gate: Self.gate, companyName: "Initech")
        #expect(!g.isFallback && g.title.text == "Initech: Deploy" && g.body.text == "approve the release")
        #expect(g.target == "ask:1" && g.askIds == ["1"] && g.companyId == "c1")
    }

    @Test func noticeBodyHoldingAValueFallsBack() {
        let g = GatedNotice.make(Self.notice(body: "the key is \(Self.value)"), gate: Self.gate, companyName: "Initech")
        #expect(g.isFallback && g.title.text == "Brahma: 1 item needs you in Initech" && g.body.text.isEmpty)
        let t = GatedNotice.make(Self.notice(title: "Initech: \(Self.value)", body: "x"), gate: Self.gate, companyName: "Initech")
        #expect(t.title.text == "Brahma: 1 item needs you in Initech")
    }

    @Test func companyNameHoldingAValueFallsBackFurther() {
        let g = GatedNotice.make(Self.notice(body: "the key is \(Self.value)"), gate: Self.gate, companyName: "Ini\(Self.value)")
        #expect(g.isFallback && g.title.text == "Brahma: 1 item needs you" && !g.title.text.contains(Self.value))
        let many = PostedNotice(id: "s", title: "t \(Self.value)", body: "b", target: "inbox", askIds: ["1", "2"], noticeIds: [3])
        #expect(GatedNotice.make(many, gate: Self.gate, companyName: nil).title.text == "Brahma: 3 items need you")
    }

    @Test func unreadGateFallsBack() {
        let g = GatedNotice.make(Self.notice(body: "plain"), gate: .unread, companyName: "Initech")
        #expect(g.isFallback && g.title.text == "Brahma: 1 item needs you")
    }

    /// The model re-gates at the poster with the gate at that moment (a value stored after the notice was queued).
    @Test func deliverNoticesPostsGatedNotices() async throws {
        let w = try await WorkWorld.make()
        var prefs = OwnerPrefs.defaults; prefs.quietEnabled = false
        try w.store.updateOwnerPrefs(prefs)
        try w.store.notifyOwner(companyId: w.company.id, title: "Backup", body: "token \(Self.value)")
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        let poster = FakePoster()
        w.model.poster = poster
        await w.model.deliverNotices()
        let posted = try #require(poster.posted.first)
        #expect(posted.isFallback && posted.title.text == "Brahma: 1 item needs you in Acme")
        #expect(!posted.title.text.contains(Self.value) && !posted.body.text.contains(Self.value))
    }
}
