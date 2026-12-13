import Foundation
import GRDB

/// Plan O second review item 1 (decision 3 revised): the owner confirms what their client filed. Sets `clientConfirmedAt` on
/// the client's item (and its filing event), ask, or comment. Agents read the text framed and untrusted until then. The item's
/// `taintedOrigin` and the sticky-taint trigger are not touched: confirming is the owner's say-so on the words, not a vouch.
extension Store {
    public enum ConfirmedClientRow: Equatable, Sendable { case item(String), ask(String), comment(Int64) }

    /// `ref`: an item key, an ask ref (`A-n`), or `<KEY>#<event id>` for one comment.
    @discardableResult
    public func confirmClientProposal(companyId: String, ref: String, owner: OwnerPrincipal, now: Date = Store.now()) throws
        -> ConfirmedClientRow {
        try ProcessRole.refuseInAgentProcess()
        _ = owner
        let text = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        return try writer.write { db in
            if let hash = text.firstIndex(of: "#") {
                let key = String(text[..<hash]).uppercased()
                guard let id = Int64(text[text.index(after: hash)...]),
                      let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == key).fetchOne(db),
                      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM workItemEvent WHERE id = ? AND itemId = ? AND viaClientId IS NOT NULL",
                                       arguments: [id, item.id]) == 1 else {
                    throw WorkError.notFound("no client comment \(Store.flat(text, max: 80))")
                }
                try db.execute(sql: "UPDATE workItemEvent SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?", arguments: [now, id])
                return .comment(id)
            }
            if let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == text.uppercased()).fetchOne(db) {
                guard item.viaClientId != nil else { throw WorkError.invalid("\(item.key) was not filed by your client") }
                try db.execute(sql: "UPDATE workItem SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?", arguments: [now, item.id])
                try db.execute(sql: """
                    UPDATE workItemEvent SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE itemId = ? AND viaClientId IS NOT NULL AND kind = 'created'
                    """, arguments: [now, item.id])
                return .item(item.key)
            }
            let upper = text.uppercased()
            if upper.hasPrefix("A-"), let n = Int(upper.dropFirst(2)),
               let ask = try Ask.filter(Column("companyId") == companyId && Column("number") == n).fetchOne(db) {
                guard ask.viaClientId != nil else { throw WorkError.invalid("\(ask.ref) was not filed by your client") }
                try db.execute(sql: "UPDATE ask SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?", arguments: [now, ask.id])
                return .ask(ask.ref)
            }
            throw WorkError.notFound("no such item or ask")
        }
    }
}
