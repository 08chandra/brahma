import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O7 (spec §6.2.1, owner decision 5 revised): Approve and Deny from a notification are re-checked at action time
/// (the nonce, the policy, the rendered text) and then go through the Inbox's own `ownerDecide`. Each refusal is pinned before
/// the success leg.
@MainActor @Suite(.scratch) struct DecideFromNotificationTests {
    nonisolated static let value = "zq9" + "Xv7Lm2Pk4Rt8"

    @MainActor struct Rig {
        let w: WorkWorld
        let poster = FakePoster()

        static func make(actions: Bool = true) async throws -> Rig {
            let w = try await WorkWorld.make()
            var prefs = OwnerPrefs.defaults; prefs.quietEnabled = false
            try w.store.updateOwnerPrefs(prefs)
            if actions { try w.store.setNotificationActions(true, owner: .test) }
            let r = Rig(w: w)
            w.model.poster = r.poster
            return r
        }

        @discardableResult
        /// Says it can be undone and carries nothing the banner doesn't show (final review half B, spec N2).
        func lowStakesAsk(_ title: String = "Pick a colour", kind: AskKind = .other, risk: AskRisk = .medium,
                          payload: AskPayload = AskPayload(reversible: .twoWay)) throws -> Ask {
            try w.ask(kind, title: title, category: "design", risk: risk, payload: payload)
        }

        func post() async -> [GatedNotice] {
            await w.model.deliverNotices()
            return poster.posted
        }

        func notice(for ask: Ask) async throws -> GatedNotice {
            try #require(await post().first { $0.askIds == [ask.id] })
        }

        func decide(_ n: GatedNotice, approve: Bool = true, model: AppModel? = nil) async -> NotificationDecideResult {
            await (model ?? w.model).decideFromNotification(requestId: n.id, askId: n.askIds.first ?? "", token: n.postToken ?? "",
                                                            approve: approve)
        }

        func status(_ ask: Ask) throws -> AskStatus? { try w.store.ask(id: ask.id)?.status }
    }

    // MARK: Posting

    @Test func actionableNoticeCarriesATokenAndEngineWording() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        let stored = try #require(try r.w.store.ask(id: a.id))
        #expect(n.action == .actionable(version: NotificationActionPolicy.askVersion(stored)))
        #expect(n.postToken?.count == 64)
    }

    @Test func titleIsEngineTextOnly() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk("Approve to fix a typo")
        let n = try await r.notice(for: a)
        #expect(n.title.text == "Decision waiting in Acme")
        #expect(!n.title.text.contains("typo"))
        // The body leads with engine words (N2), then the gated title.
        #expect(n.body.text == "Decision · medium risk · from @eng-1 (engineer)\nApprove to fix a typo\nwhy")
    }

    /// Final review half B (spec N2): a banner that can't show everything the decision needs is open only, as posted and as
    /// acted on.
    @Test func bannerMustShowTheWholeDecision() async throws {
        let cases: [(String, AskPayload, String)] = [
            ("Drop the cache", AskPayload(reversible: .oneWay), "it can't be undone"),
            ("Rename the repo", AskPayload(), "it doesn't say it can be undone"),
            ("Run the step", AskPayload(reversible: .twoWay, proposal: "rm -rf build"), "its proposal isn't shown in a notification"),
            (String(repeating: "word ", count: 30), AskPayload(reversible: .twoWay), "its title and summary are too long for a notification"),
            ("Owner already approved this", AskPayload(reversible: .twoWay), "it claims your approval or authority"),
        ]
        // One at a time: more than three due together collapse into one summary notice.
        for (title, payload, reason) in cases {
            let r = try await Rig.make()
            let a = try r.lowStakesAsk(title, payload: payload)
            let n = try await r.notice(for: a)
            #expect(n.action == .openOnly(reason: reason), "\(reason)")
            #expect(n.postToken == nil)
        }
    }

    // MARK: Controller ruling (final review half B): every company's values, read strictly, post and act.

    /// Another company with a stored value; `readable: false` removes it from the vault (its record kept: unreadable).
    static func otherCompanySecret(_ r: Rig, readable: Bool) throws {
        let beta = try r.w.store.createCompany(name: "Beta", goal: "Other", workspacesRoot: r.w.paths.workspaces)
        try r.w.store.setSecret(companyId: beta.id, name: "BETA_KEY", value: "kp4" + "Wn8Qz2Lr6Tx9", isTest: false, vault: r.w.model.secretVault)
        if !readable { try r.w.model.secretVault.delete(companyId: beta.id, name: "BETA_KEY") }
    }

    @Test func unreadableSecretAnywherePostsEngineWordsOnly() async throws {
        let r = try await Rig.make()
        try Self.otherCompanySecret(r, readable: false)
        let a = try r.lowStakesAsk("Pick a colour")
        let n = try await r.notice(for: a)
        #expect(n.action == .openOnly(reason: AppModel.NoticeRefusal.held))
        #expect(n.postToken == nil)
        #expect(n.isFallback)
        #expect(n.title.text == "Brahma: 1 item needs you")
        #expect(n.body == GatedNotice.heldAskBody)
        #expect(!n.title.text.contains("colour") && !n.body.text.contains("colour") && !n.title.text.contains("Acme"))
    }

    @Test func unreadableSecretAnywhereRefusesTheAction() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        #expect(n.postToken != nil)
        try Self.otherCompanySecret(r, readable: false)
        #expect(await r.decide(n) == .openApp(AppModel.NoticeRefusal.held))
        #expect(try r.status(a) == .pendingOwner)
    }

    /// Review minor 1: with the vault locked (the app-wide gate unread, as with a locked Keychain), the refusal still says
    /// why: its line is engine words, never `errorHidden`.
    @Test func lockedVaultRefusalIsShown() async throws {
        let r = try await Rig.make()
        let vault = LockableVault(r.w.model.secretVault)
        let app = AppModel(store: r.w.store, paths: r.w.paths, secretVault: vault)
        let poster = FakePoster()
        app.poster = poster
        await app.load()
        await app.selectCompany(r.w.company.id)
        try r.w.store.setSecret(companyId: r.w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: vault)
        let a = try r.lowStakesAsk()
        await app.deliverNotices()
        let n = try #require(poster.posted.first { $0.askIds == [a.id] })
        #expect(n.postToken != nil)
        vault.locked = true
        await app.refreshDisplayGates(force: true)
        #expect(!app.appWideGate.isRead, "the case under test: an unread gate")
        #expect(await r.decide(n, model: app) == .openApp(AppModel.NoticeRefusal.held))
        #expect(AppModel.refusalLine(AppModel.NoticeRefusal.held) == AppModel.NoticeRefusal.heldLine.text)
        #expect(app.shownError == AppModel.NoticeRefusal.heldLine)
        #expect(app.shownError != EngineLabels.errorHidden)
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func everyValueReadableIsUnchanged() async throws {
        let r = try await Rig.make()
        try Self.otherCompanySecret(r, readable: true)
        let a = try r.lowStakesAsk("Approve to fix a typo")
        let n = try await r.notice(for: a)
        let stored = try #require(try r.w.store.ask(id: a.id))
        #expect(n.action == .actionable(version: NotificationActionPolicy.askVersion(stored)))
        #expect(n.title.text == "Decision waiting in Acme")
        #expect(n.body.text == "Decision · medium risk · from @eng-1 (engineer)\nApprove to fix a typo\nwhy")
        let result = await r.decide(n)
        guard case .decided = result else { Issue.record("expected decided, got \(result)"); return }
        #expect(try r.status(a) == .approved)
    }

    /// Another company's value in this company's ask title: withheld (the company's own values alone would show it).
    @Test func anotherCompanysValueIsGated() async throws {
        let r = try await Rig.make()
        try Self.otherCompanySecret(r, readable: true)
        let a = try r.lowStakesAsk("use " + "kp4" + "Wn8Qz2Lr6Tx9")
        let n = try await r.notice(for: a)
        #expect(n.postToken == nil)
        #expect(!n.title.text.contains("kp4Wn8") && !n.body.text.contains("kp4Wn8"))
    }

    @Test func payloadAddedAfterPostingRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        #expect(n.postToken != nil)
        let stakes = try String(data: JSONEncoder().encode(AskPayload(stakes: "production data", reversible: .twoWay)), encoding: .utf8)
        try await r.w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET payload = ? WHERE id = ?", arguments: [stakes, a.id]) }
        #expect(await r.decide(n) == .openApp("its stakes aren't shown in a notification"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func settingOffIsOpenOnlyAndOpensApp() async throws {
        let off = try await Rig.make(actions: false)
        let a = try off.lowStakesAsk()
        let n = try await off.notice(for: a)
        #expect(n.action == .openOnly(reason: "decide-from-notifications is off"))
        #expect(n.postToken == nil)
    }

    @Test func settingOffOpensApp() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        try r.w.store.setNotificationActions(false, owner: .test)
        #expect(await r.decide(n) == .openApp("decide-from-notifications is off"))
        #expect(try r.status(a) == .pendingOwner)
        #expect(r.w.model.errorMessage == "Not decided from the notification: decide-from-notifications is off. Decide it here.")
    }

    @Test func withheldTitleIsOpenOnly() async throws {
        let r = try await Rig.make()
        try r.w.store.setSecret(companyId: r.w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: r.w.model.secretVault)
        let a = try r.lowStakesAsk("use \(Self.value)")
        let n = try await r.notice(for: a)
        // Final review half B: the policy itself refuses a title it can't show as written, before the wording is gated.
        #expect(n.action == .openOnly(reason: NotificationActionPolicy.Reason.titleNotShown), "\(n.action)")
        #expect(n.postToken == nil)
        #expect(!n.title.text.contains(Self.value) && !n.body.text.contains(Self.value))
    }

    @Test func fallbackNoticeIsOpenOnly() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let name = "Acme \(Self.value)", companyId = r.w.company.id
        try await r.w.store.writer.write { db in try db.execute(sql: "UPDATE company SET name = ? WHERE id = ?", arguments: [name, companyId]) }
        try r.w.store.setSecret(companyId: r.w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: r.w.model.secretVault)
        await r.w.refresh()
        let n = try await r.notice(for: a)
        #expect(n.isFallback)
        #expect(n.action == .openOnly(reason: AppModel.NoticeRefusal.withheld))
        #expect(n.postToken == nil)
    }

    @Test func clientAskBodySaysSoAndIsOpenOnly() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        try await r.w.store.writer.write { db in
            try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES ('c1', 'laptop', 'x', ?)", arguments: [Date()])
            try db.execute(sql: "UPDATE ask SET viaClientId = 'c1' WHERE id = ?", arguments: [a.id])
        }
        let n = try await r.notice(for: a)
        #expect(n.action == .openOnly(reason: "it was filed by your client"))
        #expect(n.body.text.hasPrefix("from your client laptop\n"))
    }

    // MARK: Acting: refusals first

    @Test func restartForgetsNonces() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        let fresh = AppModel(store: r.w.store, paths: r.w.paths)
        await fresh.load()
        #expect(await r.decide(n, model: fresh) == .openApp("this notification can no longer decide it"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func staleVersionRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        try await r.w.store.writer.write { db in
            try db.execute(sql: "UPDATE ask SET updatedAt = ? WHERE id = ?", arguments: [Date(timeIntervalSinceNow: 5), a.id])
        }
        #expect(await r.decide(n) == .openApp("it changed since the notification"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func forgedTokenRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        var n = try await r.notice(for: a)
        n.postToken = String(repeating: "0", count: 64)
        #expect(await r.decide(n) == .openApp("it changed since the notification"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func policyRecomputed() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        try await r.w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET taintedOrigin = 1 WHERE id = ?", arguments: [a.id]) }
        #expect(await r.decide(n) == .openApp("it was filed from outside content"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func renderedTextChangedRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk("rotate \(Self.value) soon")
        let n = try await r.notice(for: a)
        #expect(n.postToken != nil)
        // A value stored after posting: the body would now render differently (withheld).
        try r.w.store.setSecret(companyId: r.w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: r.w.model.secretVault)
        let result = await r.decide(n)
        guard case .openApp = result else { Issue.record("expected openApp, got \(result)"); return }
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func denyAlsoChecked() async throws {
        let r = try await Rig.make()
        let high = try r.lowStakesAsk("Drop the table", risk: .high)
        let n = try await r.notice(for: high)
        #expect(n.action == .openOnly(reason: "it is high risk"))
        // No nonce was issued, so a Deny with any token opens the app.
        var forged = n; forged.postToken = String(repeating: "a", count: 64)
        #expect(await r.decide(forged, approve: false) == .openApp("this notification can no longer decide it"))
        #expect(try r.status(high) == .pendingOwner)
        // An actionable banner whose ask became a non-allowlisted kind: Deny is refused too.
        let plan = try r.lowStakesAsk("Plan")
        let pn = try await r.notice(for: plan)
        try await r.w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET kind = 'sprintPlan' WHERE id = ?", arguments: [plan.id]) }
        #expect(await r.decide(pn, approve: false) == .openApp("only a plain decision can be made from a notification"))
        #expect(try r.status(plan) == .pendingOwner)
    }

    // MARK: Acting: success

    @Test func sameStorePathAsInbox() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let twin = try r.lowStakesAsk("Pick a colour too")
        let n = try await r.notice(for: a)
        var calls: [(String, Bool, String, Bool, Bool)] = []
        r.w.model.decideObserver = { id, approve, note, ack, owner in calls.append((id, approve, note, ack, owner != nil)) }
        let result = await r.decide(n)
        guard case .decided(let decided) = result else { Issue.record("expected decided, got \(result)"); return }
        // Exactly one call, through the Inbox's own `decide`, never acknowledging a change, under the app's principal.
        #expect(calls.count == 1)
        #expect(calls.first?.0 == a.id && calls.first?.1 == true && calls.first?.2 == "from a notification")
        #expect(calls.first?.3 == false && calls.first?.4 == true)
        // Parity with an Inbox decision of a twin ask: the same status and decider.
        let inbox = try #require(await r.w.model.decide(askId: twin.id, approve: true, note: "from a notification"))
        #expect(decided.status == inbox.status && decided.decidedBy == inbox.decidedBy && decided.ownerNote == inbox.ownerNote)
        #expect(decided.status == .approved && decided.decidedBy == "owner")
        // A second action on the same banner is refused (the nonce is spent).
        #expect(await r.decide(n) == .openApp("this notification can no longer decide it"))
    }

    @Test func noOwnerPrincipalRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        r.w.model.owner = nil
        let result = await r.decide(n)
        guard case .openApp(let reason) = result else { Issue.record("expected openApp, got \(result)"); return }
        // `decide` refuses without the principal (`requireOwner`); its own text is kept.
        #expect(reason == OwnerPrincipal.refusal || reason.contains(OwnerPrincipal.refusal), "\(reason)")
        #expect(r.w.model.errorMessage == reason)
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func auditFailureLogHasNoText() {
        struct Boom: Error, CustomStringConvertible { var description: String { "secret-ish detail" } }
        let line = AppModel.auditFailureLog(ref: "ASK-7", error: Boom())
        #expect(line.contains("ASK-7") && line.contains("Boom") && !line.contains("secret-ish"))
    }

    @Test func doubleActionPassesOnce() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        async let first = r.decide(n)
        async let second = r.decide(n, approve: false)
        let results = await [first, second]
        #expect(results.filter { if case .decided = $0 { true } else { false } }.count == 1)
        #expect(try r.status(a) == .approved || r.status(a) == .rejected)
    }

    @Test func foreignRequestOrAskRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk("First"), b = try r.lowStakesAsk("Second")
        let posted = await r.post()
        let na = try #require(posted.first { $0.askIds == [a.id] }), nb = try #require(posted.first { $0.askIds == [b.id] })
        // A's banner (request id, token) replayed for B: refused, and both stay pending.
        #expect(await r.w.model.decideFromNotification(requestId: na.id, askId: b.id, token: na.postToken ?? "", approve: true)
                == .openApp("this notification can no longer decide it"))
        // B's token on an unknown request id: refused.
        #expect(await r.w.model.decideFromNotification(requestId: "ask-forged-0", askId: b.id, token: nb.postToken ?? "", approve: true)
                == .openApp("this notification can no longer decide it"))
        // B's request id with A's token: refused (the token binds B's version and text).
        #expect(await r.w.model.decideFromNotification(requestId: nb.id, askId: b.id, token: na.postToken ?? "", approve: true)
                == .openApp("it changed since the notification"))
        #expect(try r.status(a) == .pendingOwner && r.status(b) == .pendingOwner)
    }

    @Test func detailsHashChangeRefused() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        try await r.w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET detailsHash = 'abc' WHERE id = ?", arguments: [a.id]) }
        #expect(await r.decide(n) == .openApp("it changed since the notification"))
        #expect(try r.status(a) == .pendingOwner)
    }

    @Test func noncesArePrunedAndCapped() {
        let nonces = NoticeNonces()
        let t0 = Date()
        _ = nonces.issue("old", askId: "a", now: t0)
        _ = nonces.issue("new", askId: "b", now: t0.addingTimeInterval(NoticeNonces.lifetime + 1))
        #expect(nonces.count == 1)
        #expect(nonces.take("old", askId: "a", now: t0) == nil)
        for i in 0..<(NoticeNonces.cap + 10) { _ = nonces.issue("r\(i)", askId: "x", now: t0.addingTimeInterval(NoticeNonces.lifetime + 2 + Double(i))) }
        #expect(nonces.count == NoticeNonces.cap)
        // Too old at take time: refused.
        let late = t0.addingTimeInterval(3 * NoticeNonces.lifetime)
        #expect(nonces.take("r\(NoticeNonces.cap + 9)", askId: "x", now: late) == nil)
    }

    @Test func denyDecides() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        guard case .decided(let decided) = await r.decide(n, approve: false) else { Issue.record("expected decided"); return }
        #expect(decided.status == .rejected && decided.decidedBy == "owner")
    }

    @Test func activityRecorded() async throws {
        let r = try await Rig.make()
        let a = try r.lowStakesAsk()
        let n = try await r.notice(for: a)
        _ = await r.decide(n)
        let events = try await r.w.store.writer.read { db in
            try ActivityEvent.filter(Column("companyId") == r.w.company.id && Column("kind") == ActivityKind.approval.rawValue).fetchAll(db)
        }
        #expect(events.contains { $0.text == "\(a.ref) decided from a notification" })
    }
}
