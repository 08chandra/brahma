import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Final review half B: what the owner's MCP client filed is labelled `your client <name>` in the app, as the CLI and the turn
/// digest name it, and until the owner confirms it the line says so with the command that confirms it.
@Suite(.scratch) @MainActor struct ClientLabelTests {
    static func addClient(_ w: WorkWorld) async throws {
        try await w.store.writer.write { db in
            try db.execute(sql: "INSERT INTO ownerClient (id, name, tokenHash, createdAt) VALUES ('c1', 'laptop', 'x', ?)", arguments: [Date()])
        }
    }

    @Test func wording() {
        #expect(ClientLabel.who("laptop") == "your client laptop")
        #expect(ClientLabel.who(nil) == "your client")
        #expect(ClientLabel.line(ref: "A-7", companySlug: "acme", name: "laptop", confirmed: false)
                == "Filed by your client laptop, not confirmed by you. To confirm it: brahma items confirm-client acme A-7")
        #expect(ClientLabel.line(ref: "ACME-3", companySlug: "acme", name: "laptop", confirmed: true)
                == "Filed by your client laptop, confirmed by you.")
        #expect(ClientLabel.line(ref: "ACME-3", companySlug: "acme", name: "laptop", confirmed: true, edited: true)
                == "Filed by your client laptop, edited after filing and confirmed by you.")
    }

    @Test func inboxRowNamesTheClientAndTheConfirmCommand() async throws {
        let w = try await WorkWorld.make()
        try await Self.addClient(w)
        let a = try w.ask(.other, title: "Pick a colour", category: "design", risk: .low)
        try await w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET viaClientId = 'c1' WHERE id = ?", arguments: [a.id]) }
        await w.refresh()
        let row = try #require(InboxRows.make(w.model.work, handles: w.model.handles).first { $0.id.raw == a.id })
        #expect(row.requester == "your client laptop")
        #expect(row.clientLine == "Filed by your client laptop, not confirmed by you. To confirm it: brahma items confirm-client \(w.company.slug) \(a.ref)")
        #expect(row.isClientUnconfirmed)
        try await w.store.writer.write { db in try db.execute(sql: "UPDATE ask SET clientConfirmedAt = ? WHERE id = ?", arguments: [Date(), a.id]) }
        await w.refresh()
        let confirmed = try #require(InboxRows.make(w.model.work, handles: w.model.handles).first { $0.id.raw == a.id })
        #expect(confirmed.clientLine == "Filed by your client laptop, confirmed by you.")
        #expect(!confirmed.isClientUnconfirmed)
        // An agent's ask has neither.
        let plain = try w.ask(.other, title: "Another", category: "design", risk: .low)
        await w.refresh()
        let agentRow = try #require(InboxRows.make(w.model.work, handles: w.model.handles).first { $0.id.raw == plain.id })
        #expect(agentRow.clientLine == nil && agentRow.requester == "@eng-1")
    }

    @Test func itemDetailNamesTheClient() async throws {
        let w = try await WorkWorld.make()
        try await Self.addClient(w)
        let item = try w.item("Streak counter")
        try await w.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET viaClientId = 'c1' WHERE id = ?", arguments: [item.id])
            try db.execute(sql: """
                INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive, taintedOrigin, viaClientId)
                VALUES (?, ?, 'client:c1', 'commented', 'please hurry', ?, 0, 1, 'c1')
                """, arguments: [w.company.id, item.id, Date()])
        }
        await w.refresh()
        let detail = try #require(await w.model.itemDetail(key: item.key))
        #expect(detail.events.contains { $0.actor == "your client laptop" && $0.text == "please hurry" })
        #expect(detail.clientLine == "Filed by your client laptop, not confirmed by you. To confirm it: brahma items confirm-client \(w.company.slug) \(item.key)")
        let shown = ShownRows.itemDetail(detail, gate: DisplayGate(knownValues: []), timeZone: .current)
        #expect(shown.clientLine?.text == detail.clientLine)
        #expect(shown.clientUnconfirmed)
    }
}
