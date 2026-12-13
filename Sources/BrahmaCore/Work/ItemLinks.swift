import Foundation
import GRDB

/// Plan X6a Task 2: how one item relates to a landed one, for `measure`'s escape and revert rates. `regressionOf`: this item
/// fixes a defect that landed with the target. `revertOf`: this item reverts the target. Only a landed item of the same
/// company can be a target; an item is never linked to itself.
public enum ItemLinkKind: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case regressionOf, revertOf

    /// The CLI's spelling (`regression-of`, `revert-of`).
    public var cliName: String {
        switch self {
        case .regressionOf: return "regression-of"
        case .revertOf: return "revert-of"
        }
    }

    public init?(cliName: String) {
        guard let kind = Self.allCases.first(where: { $0.cliName == cliName.lowercased() }) else { return nil }
        self = kind
    }
}

public struct ItemLink: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workItemLink"

    public var companyId: String
    public var itemId: String
    public var kind: ItemLinkKind
    public var targetId: String
    /// `owner`, `system` or the agent id that made the link.
    public var createdBy: String
    public var createdAt: Date

    public init(companyId: String, itemId: String, kind: ItemLinkKind, targetId: String, createdBy: String, createdAt: Date) {
        self.companyId = companyId; self.itemId = itemId; self.kind = kind; self.targetId = targetId; self.createdBy = createdBy
        self.createdAt = createdAt
    }
}

extension Store {
    /// The `measureMeta` key that records when links began (written by `vX6a-measure`).
    static let linksSinceKey = "linksSince"

    /// The `measureMeta` key that records when the company's smoke check was set (unix seconds; X6a re-review minor 5):
    /// green-main leaves earlier landings out. Written by `setSmokeCheck` from Plan X6a on; absent for a check set before.
    static func smokeCheckSetKey(companyId: String) -> String { "smokeCheckSetAt:\(companyId)" }

    /// Plan X6a T5–T8 fix round 1 (MUST 1): records the full commit id of a `main` the owner (or the engine) adopted or
    /// accepted, in the same transaction as the record and its activity. The landing audit matches it exactly.
    static func recordMainAcceptance(_ db: Database, companyId: String, commit: String, kind: String, actor: String, now: Date) throws {
        try db.execute(sql: """
            INSERT INTO mainAcceptance (companyId, "commit", kind, actor, createdAt) VALUES (?, ?, ?, ?, ?)
            """, arguments: [companyId, commit, kind, actor, now])
    }

    /// When the company's smoke check was set, nil when not recorded.
    static func smokeCheckSetAt(_ db: Database, companyId: String) throws -> Date? {
        try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [smokeCheckSetKey(companyId: companyId)])
            .flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
    }

    /// The owner links `itemKey` to `targetKey` (both of `companyId`), recorded as `owner`. Refuses an item or target not in
    /// the company (not found), a target that never landed, and a self-link. Linking twice changes nothing. Takes the owner
    /// principal (fix round 1, should-fix 3): an agent links only through its own new item (`createWorkItem(links:)`).
    public func linkItem(companyId: String, itemKey: String, kind: ItemLinkKind, targetKey: String, owner: OwnerPrincipal,
                         now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            let item = try Self.linkEnd(db, companyId: companyId, key: itemKey)
            try linkRecorded(db, companyId: companyId, item: item, kind: kind, targetKey: targetKey, by: Sender.owner.id, now: now)
        }
    }

    /// The owner removes the link `itemKey` → `targetKey` of `kind` (fix round 1, should-fix 2): not found when there is none.
    public func unlinkItem(companyId: String, itemKey: String, kind: ItemLinkKind, targetKey: String, owner: OwnerPrincipal,
                           now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            let item = try Self.linkEnd(db, companyId: companyId, key: itemKey)
            let target = try Self.linkEnd(db, companyId: companyId, key: targetKey)
            try db.execute(sql: "DELETE FROM workItemLink WHERE companyId = ? AND itemId = ? AND kind = ? AND targetId = ?",
                           arguments: [companyId, item.id, kind, target.id])
            guard db.changesCount > 0 else {
                throw WorkError.notFound("no link \(item.key) \(kind.cliName) \(target.key)")
            }
            try recordItemEvent(db: db, item: item, actor: Sender.owner.id, kind: .unlinked, text: "\(kind.cliName) \(target.key)", now: now)
        }
    }

    /// Creates a work item and its links in one write: a refused link fails the whole call and nothing is created.
    @discardableResult
    public func createWorkItem(companyId: String, by sender: Sender, draft: WorkItemDraft, links: [(kind: ItemLinkKind, targetKey: String)],
                               now: Date = Store.now()) throws -> (item: WorkItem, links: [ItemLink]) {
        // An owner link recorded from an agent's process would be a forgery; so would a link under the engine's name, which
        // links only through its own path (`insertLink(_:companyId:itemId:...)`, an audit follow-up). An agent sender must be
        // an active agent of the company (`resolveActor`, inside the write).
        try ProcessRole.refuseForgedOwner(sender)
        if case .system = sender, !links.isEmpty { throw WorkError.forbidden("the engine records its links itself") }
        return try writer.write { db in
            // Every target first, so a refusal names it before anything is written.
            for link in links { _ = try Self.linkTarget(db, companyId: companyId, key: link.targetKey) }
            let created = try createWorkItem(db: db, companyId: companyId, by: sender, draft: draft, now: now)
            let made = try links.map { try linkRecorded(db, companyId: companyId, item: created, kind: $0.kind, targetKey: $0.targetKey,
                                                        by: sender.id, now: now) }
            return (created, made)
        }
    }

    /// The links of `kind` made in the window (by `createdAt`), oldest first.
    public func itemLinks(companyId: String, kind: ItemLinkKind, in window: MeasureWindow) throws -> [ItemLink] {
        try writer.read { db in try Self.itemLinks(db, companyId: companyId, kind: kind, in: window) }
    }

    static func itemLinks(_ db: Database, companyId: String, kind: ItemLinkKind, in window: MeasureWindow) throws -> [ItemLink] {
        try ItemLink.fetchAll(db, sql: """
            SELECT * FROM workItemLink WHERE companyId = ? AND kind = ? AND createdAt >= ? AND createdAt <= ? ORDER BY createdAt, rowid
            """, arguments: [companyId, kind, window.since, window.until])
    }

    /// When links began (`vX6a-measure` applied), or nil when the record is gone.
    public func linksSince() throws -> Date? {
        try writer.read { db in try Self.linksSince(db) }
    }

    static func linksSince(_ db: Database) throws -> Date? {
        try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [linksSinceKey])
            .flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
    }

    /// Adds `delta` to the company's counter `name` for `day` (`YYYY-MM-DD`, owner calendar). `companyId` '' is owner-wide.
    public func addCounter(companyId: String, name: String, day: String, delta: Double) throws {
        guard Self.isDay(day) else { throw WorkError.invalid("a counter day is YYYY-MM-DD") }
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO measureCounter (companyId, name, day, value) VALUES (?, ?, ?, ?)
                ON CONFLICT (companyId, name, day) DO UPDATE SET value = value + excluded.value
                """, arguments: [companyId, name, day, delta])
        }
    }

    /// The sum of the counter over the window's days, in the owner's calendar.
    public func counters(companyId: String, name: String, in window: MeasureWindow) throws -> Double {
        let (from, to) = (Self.day(window.since, ownerTimeZone()), Self.day(window.until, ownerTimeZone()))
        return try writer.read { db in
            try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(value), 0) FROM measureCounter WHERE companyId = ? AND name = ? AND day >= ? AND day <= ?
                """, arguments: [companyId, name, from, to]) ?? 0
        }
    }

    /// `date` as an owner-calendar day, `YYYY-MM-DD`.
    public static func day(_ date: Date, _ tz: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func isDay(_ s: String) -> Bool { s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }

    // MARK: db-level

    /// Inserts the link and, when it is new, records a `linked` event on the linking item (X6a re-review minor 7). Linking
    /// twice changes nothing and records nothing.
    @discardableResult
    func linkRecorded(_ db: Database, companyId: String, item: WorkItem, kind: ItemLinkKind, targetKey: String, by actor: String,
                      now: Date) throws -> ItemLink {
        let target = try Self.linkTarget(db, companyId: companyId, key: targetKey)
        let existed = try Self.linkExists(db, itemId: item.id, kind: kind, targetId: target.id)
        let link = try Self.insertLink(db, companyId: companyId, item: item, kind: kind, targetKey: targetKey, by: actor, now: now)
        if !existed { try recordItemEvent(db: db, item: item, actor: actor, kind: .linked, text: "\(kind.cliName) \(target.key)", now: now) }
        return link
    }

    static func linkExists(_ db: Database, itemId: String, kind: ItemLinkKind, targetId: String) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM workItemLink WHERE itemId = ? AND kind = ? AND targetId = ?)",
                          arguments: [itemId, kind, targetId]) == true
    }

    /// The linking item: in the company, or not found.
    static func linkEnd(_ db: Database, companyId: String, key: String) throws -> WorkItem {
        let wanted = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == wanted).fetchOne(db) else {
            throw WorkError.notFound("no such work item \(flat(wanted, max: 40))")
        }
        return item
    }

    /// SQL for when the item `itemId` (an SQL expression) of company `companyId` (another) first landed through the merge
    /// queue: its earliest merged request in a batch at a landed step with a land commit; NULL when it never did. X6a final
    /// review MUST 1: `mergedCommit` alone is not a landing. `finishMerge(.merged)` also sets it when nothing of an approved
    /// item was ahead of `main` (`completeIfAlreadyInMain`), so an empty submit, approved, would otherwise count as landed.
    static func queueLandedAtSQL(itemId: String, companyId: String) -> String {
        """
        (SELECT MIN(COALESCE(b.finishedAt, b.updatedAt)) FROM mergeRequest r JOIN mergeBatch b ON b.id = r.batchId
         WHERE r.companyId = \(companyId) AND r.itemId = \(itemId) AND r.status = 'merged' AND b.companyId = r.companyId
           AND b.landCommit IS NOT NULL AND b.step IN ('landed', 'recorded', 'cleaned', 'done'))
        """
    }

    /// When the item first landed through the merge queue, nil when it never did (`queueLandedAtSQL`).
    static func queueLandedAt(_ db: Database, companyId: String, itemId: String) throws -> Date? {
        try Date.fetchOne(db, sql: "SELECT \(queueLandedAtSQL(itemId: "?", companyId: "?"))", arguments: [companyId, itemId])
    }

    /// A link target: in the company (else not found) and landed through the merge queue (`queueLandedAt`; X6a final review
    /// MUST 1: an item completed with nothing ahead of `main` changed nothing, so nothing of it can regress or be reverted).
    static func linkTarget(_ db: Database, companyId: String, key: String) throws -> WorkItem {
        let target = try linkEnd(db, companyId: companyId, key: key)
        guard target.mergedCommit != nil, try queueLandedAt(db, companyId: companyId, itemId: target.id) != nil else {
            throw WorkError.invalid("\(target.key) has not landed; only landed items can regress or be reverted")
        }
        return target
    }

    @discardableResult
    static func insertLink(_ db: Database, companyId: String, item: WorkItem, kind: ItemLinkKind, targetKey: String, by actor: String,
                           now: Date) throws -> ItemLink {
        let target = try linkTarget(db, companyId: companyId, key: targetKey)
        guard target.id != item.id else { throw WorkError.invalid("\(item.key) cannot be linked to itself") }
        if try reaches(db, companyId: companyId, from: target.id, to: item.id) {
            throw WorkError.invalid("linking \(item.key) to \(target.key) would make a cycle of links")
        }
        return try insertLink(db, companyId: companyId, itemId: item.id, kind: kind, targetId: target.id, by: actor, now: now)
    }

    /// Whether `to` is reachable from `from` along the company's links (either kind): a link `to` → `from` would close a cycle.
    static func reaches(_ db: Database, companyId: String, from: String, to: String) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            WITH RECURSIVE reach(id) AS (
                SELECT ? UNION SELECT l.targetId FROM workItemLink l JOIN reach r ON l.itemId = r.id WHERE l.companyId = ?)
            SELECT EXISTS (SELECT 1 FROM reach WHERE id = ?)
            """, arguments: [from, companyId, to]) == true
    }

    /// The engine's own link (an audit follow-up): no landed check beyond the caller's. Linking twice changes nothing.
    @discardableResult
    static func insertLink(_ db: Database, companyId: String, itemId: String, kind: ItemLinkKind, targetId: String, by actor: String,
                           now: Date) throws -> ItemLink {
        let link = ItemLink(companyId: companyId, itemId: itemId, kind: kind, targetId: targetId, createdBy: actor, createdAt: now)
        try db.execute(sql: """
            INSERT OR IGNORE INTO workItemLink (companyId, itemId, kind, targetId, createdBy, createdAt) VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [link.companyId, link.itemId, link.kind, link.targetId, link.createdBy, link.createdAt])
        return link
    }
}
