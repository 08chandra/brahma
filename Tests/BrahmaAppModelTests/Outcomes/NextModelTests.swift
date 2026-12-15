import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O14 (spec §6.6, E4): the What next button and the Inbox card of a `next` ask, as drawn. Option text is gated;
/// the button's reason is engine text; choosing goes through `Store.ownerChoose`.
@MainActor @Suite(.scratch) struct NextModelTests {
    @MainActor struct Rig {
        let w: WorkWorld
        let item: WorkItem
        init() async throws {
            w = try await WorkWorld.make()
            item = try w.item("Checkout")
        }

        /// The concierge's answer to a fresh request, filed by the engine; returns the request.
        @discardableResult
        func file(recommended: Int = 1, tainted: Bool = false) async throws -> ShowRequest {
            let r = try w.store.requestNextTasks(companyId: w.company.id, owner: .test)
            _ = try #require(try w.store.beginConciergeRun(r, now: Date()))
            if tainted { try w.store.markConciergeTainted(companyId: w.company.id, requestId: r.id, source: "ref:msg:hostile") }
            let options = [NextTasks.Option(title: "Harden checkout", why: "Checkout fails under load [1].", refs: [item.key]),
                           NextTasks.Option(title: "Ship the cart", why: "The cart is half done [1].", refs: [item.key])]
            _ = try w.store.answerProposeNext(companyId: w.company.id, requestId: r.id, options: options, recommended: recommended,
                                              knownValues: [], now: Date())
            await w.refresh()
            return r
        }

        /// The pending `next` row, else the latest.
        var row: InboxRow? {
            let rows = w.model.inboxRows.filter { $0.kind == .next }
            return rows.first { $0.section == .pending } ?? rows.first
        }
        var ask: Ask? { w.model.work.inbox.first { $0.kind == .next } }
    }

    @Test func optionsGated() async throws {
        let r = try await Rig()
        try await r.file()
        let row = try #require(r.row)
        let card = NextModel.card(row: row, ask: r.ask, gate: DisplayGate(knownValues: [("SECRET", "Harden checkout")]))
        #expect(card.options.count == 2)
        #expect(card.options[0].title.isWithheld)
        #expect(!card.options[1].title.isWithheld && card.options[1].title.text == "Ship the cart")
        #expect(card.options[1].why.text == "The cart is half done [1].")
        #expect(card.options[1].sources.text == "Sources: \(r.item.key)")
        // Values not read: every option's company text withheld (fail closed).
        let unread = NextModel.card(row: row, ask: r.ask, gate: .unread)
        #expect(unread.options.allSatisfy { $0.title.isWithheld && $0.why.isWithheld && $0.sources.isWithheld })
    }

    @Test func recommendedMarked() async throws {
        let r = try await Rig()
        try await r.file(recommended: 2)
        let card = NextModel.card(row: try #require(r.row), ask: r.ask, gate: DisplayGate(knownValues: []))
        #expect(card.options.map(\.recommended) == [false, true])
        #expect(card.options.map(\.number) == [1, 2])
        // Fix round: by the engine's number, not by matching the label (the label still names option 2 here).
        let id = try #require(r.ask?.id)
        try await r.w.store.writer.write { db in
            try db.execute(sql: "UPDATE ask SET payload = replace(payload, 'Recommended: option 2', 'Recommended: option 1') WHERE id = ?",
                           arguments: [id])
        }
        await r.w.refresh()
        let byNumber = NextModel.card(row: try #require(r.row), ask: r.ask, gate: DisplayGate(knownValues: []))
        #expect(byNumber.options.map(\.recommended) == [true, false])
    }

    @Test func chooseCallsOwnerChoose() async throws {
        let r = try await Rig()
        try await r.file()
        let model = NextModel(app: r.w.model)
        let row = try #require(r.row)
        let key = await model.choose(row: row, option: 2)
        let item = try #require(try r.w.store.workItems(companyId: r.w.company.id).first { $0.title == "Ship the cart" })
        #expect(key == item.key)
        #expect(item.authorId == ConciergeCaps.agentId && item.status == .backlog)
        #expect(try r.w.store.ask(id: row.idText)?.status == .approved)
        #expect(r.row?.section != .pending, "no longer waiting once chosen")
        // Reject all creates nothing.
        try await r.file()
        let before = try r.w.store.workItems(companyId: r.w.company.id).count
        #expect(await model.choose(row: try #require(r.row), option: nil) == nil)
        #expect(try r.w.store.workItems(companyId: r.w.company.id).count == before)
        #expect(try r.w.store.asks(companyId: r.w.company.id).filter { $0.kind == .next }.map(\.status).sorted { $0.rawValue < $1.rawValue }
                == [.approved, .rejected])
    }

    @Test func buttonDisabledWhileOpen() async throws {
        let r = try await Rig()
        let model = NextModel(app: r.w.model)
        await model.refresh()
        #expect(model.button().enabled && model.button().reason == nil)
        #expect(model.button().label.text == "What next?")
        #expect(await model.ask())
        #expect(!model.button().enabled)
        #expect(model.button().reason?.text == "The concierge is working on your options")
        // Filed: the reason names the ask.
        let req = try #require(try await r.w.store.writer.read { db in try ShowRequest.fetchOne(db, sql: "SELECT * FROM showRequest WHERE kind = 'next'") })
        _ = try #require(try r.w.store.beginConciergeRun(req, now: Date()))
        _ = try r.w.store.answerProposeNext(companyId: r.w.company.id, requestId: req.id,
                                            options: [NextTasks.Option(title: "A", why: "Because [1].", refs: [r.item.key]),
                                                      NextTasks.Option(title: "B", why: "Because [1].", refs: [r.item.key])],
                                            recommended: 1, knownValues: [], now: Date())
        await model.refresh()
        let ask = try #require(try r.w.store.asks(companyId: r.w.company.id).first { $0.kind == .next })
        #expect(model.button().reason?.text == "Answer \(ask.ref) in your Inbox first")
        // The daily cap: the reason says so.
        _ = try r.w.store.ownerChoose(askId: ask.id, option: nil, owner: .test)
        for _ in 0..<2 {
            let x = try r.w.store.requestNextTasks(companyId: r.w.company.id, owner: .test)
            try r.w.store.cancelShowRequest(companyId: r.w.company.id, id: x.id, now: Date(), owner: .test)
        }
        await model.refresh()
        #expect(!model.button().enabled)
        #expect(model.button().reason?.text == "Asked 3 times today; try again tomorrow")
    }

    @Test func taintedAskShowsMarker() async throws {
        let clean = try await Rig()
        try await clean.file()
        #expect(NextModel.card(row: try #require(clean.row), ask: clean.ask, gate: DisplayGate(knownValues: [])).tainted == nil)
        let r = try await Rig()
        try await r.file(tainted: true)
        let card = NextModel.card(row: try #require(r.row), ask: r.ask, gate: DisplayGate(knownValues: []))
        #expect(card.tainted?.text == "Read from outside content: check the sources before choosing")
        // No ask record to read (fail closed): marked.
        #expect(NextModel.card(row: try #require(r.row), ask: nil, gate: DisplayGate(knownValues: [])).tainted != nil)
    }
}
