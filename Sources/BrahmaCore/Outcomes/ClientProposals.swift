import Foundation
import GRDB

/// Plan O Task O4 (spec §6.1.1 propose tools, decision 3; second review item 1): what the owner's paired client may file. Each
/// is filed as `Sender.ownerClient(id)` (never the owner), bounded like an individual contributor, born `taintedOrigin`, and
/// counted against the client's day quota in the same transaction. Agents see the text framed and untrusted until the owner
/// confirms it (`confirmClientProposal`, owner-only, in `ClientConfirm.swift`). Mentions in client text are inert, always.
public enum ClientProposalRefusal {
    static let quota = "this client's daily limit is reached; it resets tomorrow"
}

extension Store {
    /// Item types a client may file: no gate documents, nothing that carries a check or an assignee.
    public static let clientItemTypes: Set<WorkItemType> = [.task, .bug, .story]
    static let clientAskKinds: Set<AskKind> = [.other, .info]

    enum ClientCounter: String { case itemsToday, commentsToday, asksToday, readsToday }

    /// The owner's calendar day of `now` (read before a write: the time zone is a store read).
    func clientDay(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = ownerTimeZone(); formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }

    /// Checks and counts one use of `counter` for the client on `day` (`clientDay`), in the caller's transaction.
    func countClientUse(db: Database, clientId: String, counter: ClientCounter, limit: Int, day: String, now: Date) throws {
        guard let client = try OwnerClient.fetchOne(db, key: clientId), client.revokedAt == nil else {
            throw WorkError.forbidden("this client is not paired")
        }
        if client.day != day {
            try db.execute(sql: """
                UPDATE ownerClient SET day = ?, itemsToday = 0, commentsToday = 0, asksToday = 0, readsToday = 0 WHERE id = ?
                """, arguments: [day, clientId])
        }
        let used = try Int.fetchOne(db, sql: "SELECT \(counter.rawValue) FROM ownerClient WHERE id = ?", arguments: [clientId]) ?? 0
        guard used < limit else { throw WorkError.forbidden(ClientProposalRefusal.quota) }
        try db.execute(sql: "UPDATE ownerClient SET \(counter.rawValue) = \(counter.rawValue) + 1, lastUsedAt = ? WHERE id = ?",
                       arguments: [now, clientId])
    }

    private func requireClientRole() throws {
        guard ProcessRole.isOwnerClientProcess else {
            throw WorkError.forbidden("client proposals are filed only by the owner's client server")
        }
    }

    /// `file_item`: a backlog item with no check, no assignee and normal priority.
    public func proposeItemFromClient(companyId: String, title: String, description: String, type: WorkItemType,
                                      principal: OwnerClientPrincipal, sessionTaint: String? = nil,
                                      now: Date = Store.now()) throws -> WorkItem {
        try requireClientRole()
        let day = clientDay(now)
        guard Self.clientItemTypes.contains(type) else {
            throw WorkError.forbidden("a client files only \(Self.clientItemTypes.map(\.rawValue).sorted().joined(separator: ", ")) items")
        }
        return try writer.write { db in
            try countClientUse(db: db, clientId: principal.clientId, counter: .itemsToday, limit: OwnerClientQuota.items, day: day, now: now)
            var item = try createWorkItem(db: db, companyId: companyId, by: .ownerClient(principal.clientId),
                                          draft: WorkItemDraft(type: type, title: title, description: description, priority: 2,
                                                               status: .backlog), now: now)
            try db.execute(sql: """
                UPDATE workItem SET viaClientId = ?, taintedOrigin = 1, clientUnauthenticated = ?, clientTaintSource = ? WHERE id = ?
                """, arguments: [principal.clientId, principal.unauthenticated, sessionTaint, item.id])
            try db.execute(sql: """
                UPDATE workItemEvent SET viaClientId = ?, clientUnauthenticated = ?, taintedOrigin = 1, clientTaintSource = ?
                WHERE itemId = ? AND actorId = ?
                """, arguments: [principal.clientId, principal.unauthenticated, sessionTaint, item.id,
                                 Sender.ownerClientActorId(principal.clientId)])
            try Store.recordClientCall(db: db, clientId: principal.clientId, companyId: companyId, tool: "file_item", outcome: .ok,
                                       ref: item.key, now: now)
            item = try WorkItem.fetchOne(db, key: item.id) ?? item
            return item
        }
    }

    /// `file_ask`: an `other` ask in an ordinary category, or an `info` question. Always waits for the owner: never decided
    /// internally or by an autonomy preset. Counted and filed in one transaction (fix round 1, C9): a refused ask (quota or
    /// otherwise) files nothing and uses none of the day's asks.
    public func fileClientAsk(companyId: String, kind: AskKind, category: String?, title: String, question: String,
                              principal: OwnerClientPrincipal, sessionTaint: String? = nil, now: Date = Store.now()) throws -> Ask {
        try requireClientRole()
        let day = clientDay(now)
        guard Self.clientAskKinds.contains(kind) else { throw WorkError.forbidden("a client files only other or info asks") }
        if kind == .other {
            guard let c = ReservedMatters.normalize(category), ReservedMatters.ordinary.contains(c) else {
                throw WorkError.forbidden("a client's ask names an ordinary category: \(ReservedMatters.ordinary.joined(separator: ", "))")
            }
        }
        let sender = Sender.ownerClient(principal.clientId)
        return try writer.write { db in
            try countClientUse(db: db, clientId: principal.clientId, counter: .asksToday, limit: OwnerClientQuota.asks, day: day, now: now)
            let filed: Ask
            if kind == .info {
                filed = try requestFromOwner(db: db, companyId: companyId, by: sender, title: title, question: question, details: nil,
                                             expiresInHours: nil, requestId: nil, quotaExempt: nil, now: now)
            } else {
                filed = try propose(db: db, companyId: companyId, by: sender, kind: .other, risk: .low,
                                    category: ReservedMatters.normalize(category), title: title, summary: question,
                                    payload: AskPayload(question: question), document: nil, itemId: nil, subjectId: nil,
                                    supersedes: nil, requestId: nil, decisionClass: .goalChanging, viaOwner: true, now: now)
            }
            var ask = try Ask.fetchOne(db, key: filed.id) ?? filed
            ask.viaClientId = principal.clientId
            ask.taintedOrigin = true
            ask.clientUnauthenticated = principal.unauthenticated
            ask.clientTaintSource = sessionTaint
            // Plan S S14 (item 5): what the tools echo of the ask is framed with its filing taint: a client's is always set.
            ask.filedTaint = sessionTaint ?? "the owner's client"
            ask.fyi = false
            try ask.update(db)
            try Store.recordClientCall(db: db, clientId: principal.clientId, companyId: companyId, tool: "file_ask", outcome: .ok,
                                       ref: ask.ref, now: now)
            return ask
        }
    }

    /// `comment`: a plain comment, at most `OwnerClientQuota.commentMax` characters; its @mentions wake no one. Counted and
    /// filed in one transaction (C9): a refused comment leaves nothing and uses none of the day's comments.
    public func commentFromClient(companyId: String, itemKey: String, text: String, principal: OwnerClientPrincipal,
                                  sessionTaint: String? = nil, now: Date = Store.now()) throws -> WorkItemEvent {
        try requireClientRole()
        let day = clientDay(now)
        guard text.count <= OwnerClientQuota.commentMax else {
            throw WorkError.invalid("the comment is longer than \(OwnerClientQuota.commentMax) characters")
        }
        guard let item = try workItem(companyId: companyId, key: itemKey) else { throw WorkError.notFound("no such work item") }
        return try writer.write { db in
            try countClientUse(db: db, clientId: principal.clientId, counter: .commentsToday, limit: OwnerClientQuota.comments, day: day, now: now)
            var event = try commentWorkItem(db: db, id: item.id, by: .ownerClient(principal.clientId), text: text, now: now)
            try db.execute(sql: """
                UPDATE workItemEvent SET viaClientId = ?, clientUnauthenticated = ?, taintedOrigin = 1, clientTaintSource = ? WHERE id = ?
                """, arguments: [principal.clientId, principal.unauthenticated, sessionTaint, event.id])
            try Store.recordClientCall(db: db, clientId: principal.clientId, companyId: companyId, tool: "comment", outcome: .ok,
                                       ref: item.key, now: now)
            event.viaClientId = principal.clientId; event.clientUnauthenticated = principal.unauthenticated; event.taintedOrigin = true
            event.clientTaintSource = sessionTaint
            return event
        }
    }
}
