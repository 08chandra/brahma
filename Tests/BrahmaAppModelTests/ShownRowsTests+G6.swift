import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G6 (D1): work, merge and release screens draw only gated `Shown` fields. Each test writes the text first, then stores
/// the value (so the engine's write-time redaction never saw it), polls, and expects the field withheld.
@MainActor @Suite(.scratch) struct ShownRowsG6Tests {
    nonisolated static let value = "abcdef" + "123456"

    static func storeValue(_ w: WorkWorld) async throws {
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: Self.value, isTest: false, vault: w.model.secretVault)
        await w.refresh()
    }

    static func rename(_ w: WorkWorld, _ agent: Agent, _ name: String) throws {
        try w.store.writer.write { db in try db.execute(sql: "UPDATE agent SET name = ? WHERE id = ?", arguments: [name, agent.id]) }
    }

    @Test func backlogFieldsAreGated() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        let dep = try w.item("waits on \(Self.value)")
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "pay with \(Self.value)", checkSpec: CheckSpec(command: "make test KEY=\(Self.value)"),
            ownerId: w.eng.id, team: "core"))
        try w.store.addDependency(itemId: item.id, dependsOn: dep.id, by: .owner)
        try Self.rename(w, w.eng, "eng-\(Self.value)")
        try await w.store.writer.write { db in
            try db.execute(sql: "UPDATE workItemEvent SET text = ? WHERE itemId = ?", arguments: ["note \(Self.value)", item.id])
        }
        await w.refresh()
        let before = try #require(w.model.backlogRows.first { $0.id == item.id })
        #expect(before.title.text == "pay with \(Self.value)", "drawn while no value is stored")

        try await Self.storeValue(w)
        let row = try #require(w.model.backlogRows.first { $0.id == item.id })
        #expect(row.title == .withheldLine && row.assignee == .withheldLine)
        #expect(row.checkLabel.text == "No check run yet" && !row.checkLabel.isWithheld, "engine words stay")
        #expect(row.actionKey == item.key, "the action value is kept raw")
        let fresh = try #require(w.model.item(key: item.key))
        let detail = await w.model.itemDetail(key: item.key)
        let card = w.model.itemCard(fresh, detail: detail, merge: nil)
        #expect(card.checkCommand == .withheldLine && card.row.title == .withheldLine)
        let d = try #require(card.detail)
        #expect(d.dependencies.map(\.title) == [.withheldLine])
        #expect(!d.events.isEmpty && d.events.allSatisfy { $0.text == .withheldLine })
        #expect(!"\(w.model.backlogRows)\(card)".contains(Self.value))
        // Values can't be read: every company field is withheld, the engine words stay.
        let unread = ShownRows.item(ItemRows.row(fresh, handles: [:], run: nil), gate: .unread)
        #expect(unread.title.isWithheld && unread.key.isWithheld && !unread.statusTitle.isWithheld && !unread.priorityLabel.isWithheld)
    }

    @Test func boardCardsAreGated() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        let item = try w.item("ship \(Self.value)")
        try await w.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'blocked', blockedReason = ?, sprintId = ? WHERE id = ?",
                           arguments: ["needs \(Self.value)", "s1", item.id])
        }
        await w.refresh()
        try await Self.storeValue(w)
        let blocked = try #require(w.model.boardColumns.first { $0.status == .blocked }?.rows.first)
        #expect(blocked.title == .withheldLine && blocked.blockedReason == .withheldLine && blocked.blockedLine == .withheldLine)
        #expect(w.model.boardColumns.map(\.title.text) == ["BACKLOG", "READY", "IN PROGRESS", "IN REVIEW", "BLOCKED", "DONE"])
        let row = ItemRows.row(item, handles: [:], run: nil, sprints: ["s1": "sprint \(Self.value)"])
        var r = row; r.sprintName = "sprint \(Self.value)"
        #expect(ShownRows.item(r, gate: w.model.displayGate(for: w.company.id)).sprintName == .withheldLine)
    }

    /// The engine words keep `CheckText.label`'s and the core titles' exact text.
    @Test func engineWordsMatchTheirStrings() {
        for status in WorkItemStatus.allCases {
            #expect(ShownRows.statusTitle(status).text == status.title && ShownRows.statusCaps(status).text == status.title.uppercased())
        }
        for s in MergeRequestStatus.allCases { #expect(ShownRows.mergeStatusTitle(s).text == s.title.uppercased()) }
        for s in ReleaseStatus.allCases { #expect(ShownRows.releaseStatusTitle(s).text == s.title.uppercased()) }
        for s: RollbackStatus in [.requested, .running, .succeeded, .failed, .interrupted] {
            #expect(ShownRows.rollbackTitle(s).text == ReleaseRows.rollbackTitle(s))
        }
        for t in EffortTier.allCases { #expect(ShownRows.tier(t).text == t.label && ShownRows.tierChip(t).text == "Tier " + t.label) }
        let statuses: [VerificationStatus?] = [nil] + VerificationStatus.allCases.map { $0 }
        for status in statuses {
            for flaky in [false, true] {
                for merging in [false, true] {
                    for hasCheck in [false, true] {
                        let i = CheckText.Inputs(status: status, flaky: flaky, merging: merging, hasCheck: hasCheck)
                        #expect(CheckText.shown(i).text == CheckText.label(status: status, flaky: flaky, mergeState: merging ? .pending : .none,
                                                                           hasCheck: hasCheck))
                    }
                }
            }
        }
        for i in WorkIntensity.allCases {
            for confirmed in [false, true] {
                let old = i == .auto ? nil : IntensityText.title(i) + (confirmed ? "" : " (unconfirmed)")
                #expect(ShownRows.intensityChip(i, confirmed: confirmed)?.text == old)
            }
        }
    }

    /// C's `gatedItemCard` expectations (FW-B6 item 18): every line `final`ed at 400 (the title at `SafeTitle.max`), the tail
    /// a block; the new card's text is the same, byte for byte.
    @Test func itemCardIsByteIdentical() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Checkout flow", checkSpec: CheckSpec(command: "swift test"), ownerId: w.eng.id, team: "core"))
        let dep = try w.item("Payments API")
        try w.store.addDependency(itemId: item.id, dependsOn: dep.id, by: .owner)
        await w.refresh()
        let fresh = try #require(w.model.item(key: item.key))
        let detail = try #require(await w.model.itemDetail(key: item.key))
        let tg = GlobalSearch.TextGate(knownValues: [(name: "V", value: Self.value)])
        let gate = DisplayGate(textGate: tg)
        let row = ItemRows.row(fresh, handles: w.model.handles, run: nil)
        let card = AppModel.gatedItemCard(item: fresh, row: row, detail: detail, merge: nil, gate: gate)
        func one(_ s: String) -> String { tg.final(s, max: 400) ?? RefBodies.withheldLine }
        #expect(card.row.title.text == tg.final(row.title, max: SafeTitle.max))
        #expect(card.row.assignee?.text == "@" + one(row.assignee ?? ""))
        #expect(card.row.team?.text == one("core") && card.checkCommand?.text == one("$ swift test"))
        #expect(card.detail?.dependencies.map(\.title.text) == detail.dependencies.map { one($0.title) })
        #expect(card.detail?.events.map(\.text.text) == detail.events.map { one($0.text.isEmpty ? $0.kind : $0.text) })
        #expect(card.detail?.events.map(\.actor.text) == detail.events.map { one($0.actor) })
        #expect(card.merge.branchLine.text == "—" && card.merge.diffLine.text == "—")
    }

    /// A quiet poll re-gates nothing (the memo); a value change re-gates.
    @Test func backlogProjectionReusesOnQuietPoll() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        for i in 0..<5 { try w.item("item \(i)") }
        await w.refresh()
        let first = w.model.backlogRows
        let gate = w.model.displayGate(for: w.company.id)
        _ = w.model.backlogRows
        #expect(w.model.backlogMemo.lastMade == 0, "the same gate and rows hit the memo")
        await w.refresh()
        #expect(w.model.backlogRows == first)
        #expect(w.model.backlogMemo.lastMade == 0, "a quiet poll keeps the memo")
        // G6–G9 fix round 1 (MUST 2): one row changed re-projects that row only.
        try w.item("item 5")
        await w.refresh()
        #expect(w.model.backlogRows.count == first.count + 1)
        #expect(w.model.backlogMemo.lastMade == 1)
        try await Self.storeValue(w)
        #expect(w.model.displayGate(for: w.company.id).fingerprint != gate.fingerprint)
        #expect(w.model.backlogRows.count == first.count + 1)
        #expect(w.model.backlogMemo.lastMade == first.count + 1, "a new token re-gates every row")
    }

    /// Re-review minor: the memo key is length-prefixed, so text holding the old delimiters (U+0001, U+0002) can't make two
    /// different rows share a key (and one row's cached projection be drawn for the other).
    @Test func memoKeyHasNoDelimiterCollisions() {
        let base = DisplayBenchTests.benchRows(1)[0]
        var a = base, b = base
        a.title = "x\u{1}y"; a.type = "z"
        b.title = "x"; b.type = "y\u{1}z"
        #expect(ShownRows.memoKey([a]) != ShownRows.memoKey([b]))
        var c = base, d = base
        c.assignee = nil
        d.assignee = "\u{2}"
        #expect(ShownRows.memoKey([c]) != ShownRows.memoKey([d]), "nil is not a text")
        var e = base, f = base
        e.reviewFlags = ["a", "b"]
        f.reviewFlags = ["a\u{3}b"]
        #expect(ShownRows.memoKey([e]) != ShownRows.memoKey([f]))
    }
}

/// Plan G6: the merge queue's rows, header and help, gated.
@MainActor @Suite(.scratch) struct MergeShownTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    @Test func rowsHeaderAndHelpAreGated() {
        let bounced = MergePresentationTests.request(5, .bounced) { $0.failure = .conflict; $0.conflictFiles = ["secrets/\(Self.value).env"] }
        let rows = MergeRows.make(MergePresentationTests.snapshot(recent: [bounced]), itemKeys: MergePresentationTests.items,
                                  itemTitles: ["i1": "rotate \(Self.value)"], holders: MergePresentationTests.holders,
                                  handles: MergePresentationTests.handles, timeZone: MergePresentationTests.tz)
        let row = ShownRows.merge(rows[0], gate: Self.gate, timeZone: MergePresentationTests.tz, lines: LineCache(gate: Self.gate))
        #expect(row.title == .withheldLine && row.detail == .withheldLine && row.accessibility == .withheldLine)
        #expect(row.statusTitle.text == "BOUNCED" && row.ref.text == "M-5" && row.when.text == "2027-01-15 08:05")
        var snap = MergePresentationTests.snapshot(hold: "main check \(Self.value) failed")
        snap.settings.mainCheck = CheckSpec(command: "make KEY=\(Self.value)")
        snap.settings.strategy = .ff
        let header = ShownRows.mergeHeader(MergeHeader.make(snap), openCount: 0, gate: Self.gate)
        #expect(header.title.text == "QUEUE HELD" && header.held == .withheldLine && header.detail == .withheldLine)
        #expect(header.mainCheck == .withheldLine && !header.main.isWithheld && header.hasMainCheck)
        #expect(!"\(row)\(header)".contains(Self.value))
    }
}

/// Plan G6: the releases' rows and the rollback alert, gated.
@MainActor @Suite(.scratch) struct ReleaseShownTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    @Test func rowsAndRollbackAlertAreGated() throws {
        var snap = ReleasesSnapshot.empty
        snap.releases = [try ReleaseFixtures.release(3, .deployed) {
            $0.version = "v-\(Self.value)"; $0.deployURL = "https://\(Self.value).acme.pages.dev"
        }]
        let raw = try #require(ReleaseRows.make(snap, handles: ["a1": "devops-1"]).first)
        let row = ShownRows.release(raw, gate: Self.gate, timeZone: TimeZone(identifier: "UTC")!)
        #expect(row.version == .withheldLine && row.urlHost == .withheldLine && row.rollbackAlertTitle == .withheldLine)
        #expect(row.openURL == nil && row.openText == .withheldLine, "Open is never offered for a URL holding a value")
        #expect(row.ref.text == "R-3" && row.statusTitle.text == "DEPLOYED" && row.releaseRef == "R-3")
        #expect(!"\(row)".contains(Self.value))
        let clean = ShownRows.release(raw, gate: DisplayGate(knownValues: [("K", "zzzz" + "99999999")]), timeZone: TimeZone(identifier: "UTC")!)
        #expect(clean.rollbackAlertTitle.text == "Roll back release v-\(Self.value)?")
        #expect(ShownRows.release(raw, gate: .unread, timeZone: .current).version.isWithheld)
    }
}
