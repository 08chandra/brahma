import Foundation
import GRDB

/// What the owner reads before they confirm it (O19 fix round 3): the exact text of one row their client filed, and the digest a
/// confirmation of it names.
public struct ClientProposalText: Equatable, Sendable {
    public enum Kind: String, Sendable { case item, ask, comment }
    public struct Part: Equatable, Sendable {
        public let label: String
        public let text: String
    }
    public let kind: Kind
    /// The item's key, `A-<n>`, or `<KEY>#<event id>`.
    public let ref: String
    /// Every text the confirmation covers, as stored: an item's title and description, an ask's title and question, a comment.
    public let parts: [Part]
    /// An item whose title or description someone but the client changed after it was filed (`Store.clientTextEdited`).
    public let edited: Bool
    let rowId: String

    /// Of the row and its texts: the same words on another row have another digest, and no text can pass for two.
    public var digest: String {
        let fields = ["brahma client text 1", kind.rawValue, rowId] + parts.flatMap { [$0.label, $0.text] }
        return SHA256.hex(Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
    }
}

/// Plan O second review item 1 (decision 3 revised): the owner confirms what their client filed. Sets `clientConfirmedAt` on
/// the client's item (and its filing event), ask, or comment. Agents read an item's or a comment's text framed and untrusted
/// until then; nothing reads an ask's. The item's `taintedOrigin` and the sticky-taint trigger are not touched: confirming is the
/// owner's say-so on the words, not a vouch.
extension Store {
    static let clientTextChanged = "the text changed since you read it; read it again"

    /// The text `confirmClientProposal` confirms. `ref`: an item key, an ask ref (`A-n`), or `<KEY>#<event id>` for one comment.
    public func clientProposalText(companyId: String, ref: String) throws -> ClientProposalText {
        try writer.read { db in try Self.clientProposalText(db, companyId: companyId, ref: ref) }
    }

    static func clientProposalText(_ db: Database, companyId: String, ref: String) throws -> ClientProposalText {
        let text = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#") {
            let key = String(text[..<hash]).uppercased()
            guard let id = Int64(text[text.index(after: hash)...]),
                  let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == key).fetchOne(db),
                  let said = try String.fetchOne(db, sql: "SELECT text FROM workItemEvent WHERE id = ? AND itemId = ? AND viaClientId IS NOT NULL",
                                                 arguments: [id, item.id]) else {
                throw WorkError.notFound("no client comment \(Store.flat(text, max: 80))")
            }
            return ClientProposalText(kind: .comment, ref: "\(item.key)#\(id)", parts: [.init(label: "Comment", text: said)], edited: false,
                                      rowId: String(id))
        }
        if let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == text.uppercased()).fetchOne(db) {
            guard item.viaClientId != nil else { throw WorkError.invalid("\(item.key) was not filed by your client") }
            return ClientProposalText(kind: .item, ref: item.key, parts: [.init(label: "Title", text: item.title),
                                                                         .init(label: "Description", text: item.description)],
                                      edited: clientWords(db, item) == .changed, rowId: item.id)
        }
        let upper = text.uppercased()
        if upper.hasPrefix("A-"), let n = Int(upper.dropFirst(2)),
           let ask = try Ask.filter(Column("companyId") == companyId && Column("number") == n).fetchOne(db) {
            guard ask.viaClientId != nil else { throw WorkError.invalid("\(ask.ref) was not filed by your client") }
            var parts = [ClientProposalText.Part(label: "Title", text: ask.title), .init(label: "Question", text: ask.summary)]
            if let question = ask.payload?.question, question != ask.summary { parts.append(.init(label: "Question in full", text: question)) }
            if let details = ask.payload?.details { parts.append(.init(label: "Details", text: details)) }
            return ClientProposalText(kind: .ask, ref: ask.ref, parts: parts, edited: false, rowId: ask.id)
        }
        throw WorkError.notFound("no such item or ask")
    }

    /// Confirms the text the owner was shown: `shownDigest` is the `ClientProposalText.digest` of what their screen held. The row
    /// is read again in this transaction, and a text that changed in between is refused, nothing written.
    @discardableResult
    public func confirmClientProposal(companyId: String, ref: String, shownDigest: String, owner: OwnerPrincipal, now: Date = Store.now()) throws
        -> ClientProposalText {
        try ProcessRole.refuseInAgentProcess()
        _ = owner
        return try writer.write { db in
            let row = try Self.clientProposalText(db, companyId: companyId, ref: ref)
            guard row.digest == shownDigest else { throw WorkError.conflict(Self.clientTextChanged) }
            func confirm(_ sql: String) throws { try db.execute(sql: sql, arguments: [now, row.rowId]) }
            switch row.kind {
            case .comment:
                try confirm("UPDATE workItemEvent SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?")
            case .ask:
                try confirm("UPDATE ask SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?")
            case .item:
                try confirm("UPDATE workItem SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE id = ?")
                // The filing event quotes the title as it was filed: confirmed with it only while that is the title shown.
                if !row.edited {
                    try confirm("""
                        UPDATE workItemEvent SET clientConfirmedAt = COALESCE(clientConfirmedAt, ?) WHERE itemId = ? AND viaClientId IS NOT NULL AND kind = 'created'
                        """)
                }
            }
            return row
        }
    }

    /// Whether an item's title and description are still the words its client filed.
    enum ClientWords { case asFiled, changed }

    /// Whether anyone but the client that filed `item` changed its title or description since. False for an item no client filed.
    public func clientTextEdited(_ item: WorkItem) -> Bool {
        let words: ClientWords
        do { words = try writer.read { db in Self.clientWords(db, item) } } catch { words = .changed }
        return words == .changed
    }

    /// From the item's events (`updateWorkItem` records every such change as `edited title, …`). Events that can't be read, or
    /// that lack the client's filing, count as a change: the words are then not called the client's.
    static func clientWords(_ db: Database, _ item: WorkItem) -> ClientWords {
        guard let id = item.viaClientId else { return .asFiled }
        let client = Sender.ownerClientActorId(id)
        var filed = false
        do {
            for row in try Row.fetchAll(db, sql: "SELECT actorId, kind, text FROM workItemEvent WHERE itemId = ? AND kind IN ('created', 'edited')",
                                        arguments: [item.id]) {
                let byClient = row["actorId"] as String == client, text: String = row["text"]
                if row["kind"] as String == "created" { filed = filed || byClient; continue }
                guard !byClient, let fields = PathBytes.dropping(text, prefix: "edited ") else { continue }
                if fields.components(separatedBy: ", ").contains(where: { $0 == "title" || $0 == "description" }) { return .changed }
            }
        } catch { return .changed }
        return filed ? .asFiled : .changed
    }
}
