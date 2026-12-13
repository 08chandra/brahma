import Foundation
import GRDB

/// Plan X6a Task 4: review catch, escape and revert rates (docs/measure/metrics.md). Links count from the day `vX6a-measure`
/// was applied; a window that starts earlier states it. Read-only, company-scoped.
enum ReviewMetrics {
    /// What the link-based rates say about history from before links existed (Review Focus 2).
    static func linkBasis(_ db: Database, window: MeasureWindow) throws -> String? {
        guard let since = try Store.linksSince(db) else { return "links since an unknown date (the record is missing)" }
        guard window.since < since else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return "links since \(f.string(from: since)) (vX6a-measure)"
    }

    static func join(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: "; ") }

    /// Fix round 1, should-fix 4: the link-based rates divide by items landed after links began; earlier ones could never
    /// carry a link, so they leave the denominator (and the basis says how many). Unknown start: nothing is left out.
    static func afterLinksBegan(_ db: Database, _ ranges: [LandedRange]) throws -> (kept: [LandedRange], note: String?) {
        guard let since = try Store.linksSince(db) else { return (ranges, nil) }
        let kept = ranges.filter { $0.landedAt >= since }
        let dropped = Set(ranges.map(\.itemId)).subtracting(kept.map(\.itemId)).count
        guard dropped > 0 else { return (kept, nil) }
        return (kept, "\(dropped) item\(dropped == 1 ? "" : "s") landed before links began excluded")
    }

    /// Caught: `changesRequested` events in the window followed by a later `submitted` event on the same item.
    static func caught(_ db: Database, companyId: String, window: MeasureWindow) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT count(*) FROM workItemEvent c
            WHERE c.companyId = ? AND c.kind = 'changesRequested' AND c.createdAt >= ? AND c.createdAt <= ?
              AND EXISTS (SELECT 1 FROM workItemEvent s WHERE s.companyId = c.companyId AND s.itemId = c.itemId AND s.kind = 'submitted'
                          AND (s.createdAt > c.createdAt OR (s.createdAt = c.createdAt AND s.id > c.id)))
            """, arguments: [companyId, window.since, window.until]) ?? 0
    }

    /// A link as `measure` counts it (fix round 1, should-fix 2).
    struct CountedLink {
        var itemId: String
        var itemKey: String
        var targetId: String
        var targetKey: String
        var createdBy: String
        var createdAt: Date
        /// When the linking item landed (its first landed merge request), nil when it has not landed through the queue.
        var itemLandedAt: Date?
        /// Whether the linking item has landed (`mergedCommit` set).
        var itemLanded: Bool

        /// `owner`, `engine` or `agent`.
        var who: String { Self.who(createdBy) }
        var byAgent: Bool { who == "agent" }

        static func who(_ createdBy: String) -> String {
            switch createdBy {
            case Sender.owner.id: return "owner"
            case Sender.system.id: return "engine"
            default: return "agent"
            }
        }

        /// When the link counts: an agent's once its item has landed (nil until then), the owner's and the engine's when made.
        var countsAt: Date? {
            guard byAgent else { return createdAt }
            guard itemLanded else { return nil }
            return max(createdAt, itemLandedAt ?? createdAt)
        }

        /// When the revert took effect: the linking item's landing, else the link.
        var revertAt: Date { itemLandedAt ?? createdAt }
    }

    /// The company's links of `kind`, oldest first, the linking item's landing time beside each.
    static func links(_ db: Database, companyId: String, kind: ItemLinkKind) throws -> [CountedLink] {
        try Row.fetchAll(db, sql: """
            SELECT l.itemId, i.key AS itemKey, l.targetId, t.key AS targetKey, l.createdBy, l.createdAt,
                   i.mergedCommit IS NOT NULL AS itemLanded,
                   (SELECT MIN(COALESCE(b.finishedAt, b.updatedAt)) FROM mergeRequest r JOIN mergeBatch b ON b.id = r.batchId
                    WHERE r.companyId = l.companyId AND r.itemId = l.itemId AND r.status = 'merged' AND b.companyId = r.companyId
                      AND b.landCommit IS NOT NULL AND b.step IN ('landed', 'recorded', 'cleaned', 'done')) AS itemLandedAt
            FROM workItemLink l JOIN workItem i ON i.id = l.itemId JOIN workItem t ON t.id = l.targetId
            WHERE l.companyId = ? AND l.kind = ? AND t.companyId = l.companyId AND i.companyId = l.companyId
            ORDER BY l.createdAt, l.rowid
            """, arguments: [companyId, kind]).map { row in
            CountedLink(itemId: row["itemId"], itemKey: row["itemKey"], targetId: row["targetId"], targetKey: row["targetKey"],
                        createdBy: row["createdBy"], createdAt: row["createdAt"], itemLandedAt: row["itemLandedAt"],
                        itemLanded: row["itemLanded"])
        }
    }

    /// Who made the counted links, and how many agent links wait for their item to land.
    static func linkAuthors(_ counted: [CountedLink], waiting: Int) -> String {
        let n = { (who: String) in counted.filter { $0.who == who }.count }
        var text = "links: owner \(n("owner")), agents \(n("agent")), engine \(n("engine"))"
        if waiting > 0 { text += "; agent links count once their item lands (\(waiting) waiting)" }
        return text
    }

    struct Escape: Equatable {
        var targetId: String
        var targetKey: String
        /// `A-12 regressionOf A-7`, `audit of A-7 failed`.
        var sources: [String]
    }

    /// Escaped defects in the window, one per landed target item: `regressionOf` links that count in the window (an agent's
    /// once its item has landed) plus failed audits in the window (`reviewAudit.verdict = 'failed'`); an audit's follow-up
    /// link to the same item is the same defect. `authors` says who made the counted links.
    static func escapes(_ db: Database, companyId: String, window: MeasureWindow) throws -> [Escape] {
        try escapesWithAuthors(db, companyId: companyId, window: window).escapes
    }

    static func escapesWithAuthors(_ db: Database, companyId: String, window: MeasureWindow) throws -> (escapes: [Escape], authors: String) {
        var byTarget: [String: Escape] = [:]
        var order: [String] = []
        func add(_ targetId: String, _ targetKey: String, _ source: String) {
            if byTarget[targetId] == nil { order.append(targetId); byTarget[targetId] = Escape(targetId: targetId, targetKey: targetKey, sources: []) }
            byTarget[targetId]?.sources.append(source)
        }
        let all = try links(db, companyId: companyId, kind: .regressionOf)
        var counted: [CountedLink] = []
        var waiting = 0
        for link in all {
            guard let at = link.countsAt else {
                if link.createdAt <= window.until { waiting += 1 }
                continue
            }
            guard window.contains(at) else { continue }
            counted.append(link)
        }
        for link in counted.sorted(by: { ($0.countsAt ?? $0.createdAt) < ($1.countsAt ?? $1.createdAt) }) {
            add(link.targetId, link.targetKey, "\(link.itemKey) regressionOf \(link.targetKey) (\(link.who))")
        }
        let audits = try Row.fetchAll(db, sql: """
            SELECT a.itemId, w.key FROM reviewAudit a JOIN workItem w ON w.id = a.itemId
            WHERE a.companyId = ? AND a.verdict = 'failed' AND a.auditedAt >= ? AND a.auditedAt <= ? ORDER BY a.auditedAt, a.rowid
            """, arguments: [companyId, window.since, window.until])
        for row in audits { add(row["itemId"], row["key"], "audit of \(row["key"] as String) failed") }
        return (order.compactMap { byTarget[$0] }, linkAuthors(counted, waiting: waiting))
    }

    static func reviewCatch(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let caught = try caught(db, companyId: companyId, window: window)
        let (escaped, authors) = try escapesWithAuthors(db, companyId: companyId, window: window)
        let basis = join(["caught: change requests followed by a resubmission; escaped: regressionOf links and failed audits, one per landed item",
                          authors, try linkBasis(db, window: window)])
        return .rate(.reviewCatch, Measure.label(.reviewCatch), numerator: Double(caught), denominator: Double(caught + escaped.count),
                     basis: basis, detail: escaped.map { .note(.reviewCatch, $0.targetKey, "escaped: " + $0.sources.joined(separator: "; ")) })
    }

    static func escapeRate(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let (all, authors) = try escapesWithAuthors(db, companyId: companyId, window: window)
        let (kept, excluded) = try afterLinksBegan(db, try landedRanges(db, companyId: companyId, window: window))
        let landed = Set(kept.map(\.itemId))
        // Only escapes of the denominator's items: the rate never passes 100%.
        let escaped = all.filter { landed.contains($0.targetId) }
        let basis = join(["escaped defects (regressionOf links and failed audits in the window) of items landed in the window, over those items",
                          excluded, authors, try linkBasis(db, window: window)])
        return .rate(.escapeRate, Measure.label(.escapeRate), numerator: Double(escaped.count), denominator: Double(landed.count),
                     basis: basis, detail: escaped.map { .note(.escapeRate, $0.targetKey, $0.sources.joined(separator: "; ")) })
    }

    /// The window's landed items as ranges: each landed request's change runs from the previous candidate of its batch (or
    /// the batch's base for the first) to its own candidate.
    static func landedRanges(_ db: Database, companyId: String, window: MeasureWindow) throws -> [LandedRange] {
        try LandingMetrics.landings(db, companyId: companyId, window: window).flatMap { landing -> [LandedRange] in
            landing.landed.compactMap { r -> LandedRange? in
                guard let index = landing.requestIds.firstIndex(of: r.requestId), let merged = landing.candidates[r.requestId] else { return nil }
                let base = index == 0 ? landing.base : landing.candidates[landing.requestIds[index - 1]]
                guard let base else { return nil }
                return LandedRange(itemId: r.itemId, key: r.key, base: base, merged: merged, landedAt: landing.at)
            }
        }
    }

    /// What the revert rate needs from the store, read in one go so the git scan runs after the read has ended (fix round 1,
    /// MUST 1: a refused repository makes the store write an owner alert, and a write inside a read is a GRDB precondition).
    struct RevertInputs {
        /// The window's landed items (the denominator).
        var landed: [LandedRange]
        /// Landings from the window's start to 14 days past its end: what the detector pairs.
        var candidates: [LandedRange]
        /// `revertOf` links, oldest first.
        var links: [CountedLink]
        var linkBasis: String?
        /// How many landed items were left out for landing before links began.
        var excluded: String?
    }

    static func revertInputs(_ db: Database, companyId: String, window: MeasureWindow) throws -> RevertInputs {
        let (landed, excluded) = try afterLinksBegan(db, try landedRanges(db, companyId: companyId, window: window))
        let later = MeasureWindow(since: window.since, until: window.until.addingTimeInterval(RevertDetector.window))
        let links = try links(db, companyId: companyId, kind: .revertOf)
        return RevertInputs(landed: landed, candidates: try landedRanges(db, companyId: companyId, window: later), links: links,
                            linkBasis: try linkBasis(db, window: window), excluded: excluded)
    }

    /// Reverted: the window's landed items that are the target of a `revertOf` link, or that the detector pairs with a later
    /// landed item within 14 days (scanning landings up to 14 days past the window's end). Each item once. Runs git through
    /// `detector`: never call it inside a store read.
    static func revertRate(_ inputs: RevertInputs, detector: RevertDetector?) -> MetricValue {
        let label = Measure.label(.revertRate)
        let landed = inputs.landed
        let landedIds = Set(landed.map(\.itemId))
        var reverted: [String: String] = [:]   // item id → how
        var order: [String] = []
        let keys = Dictionary(landed.map { ($0.itemId, $0.key) }, uniquingKeysWith: { a, _ in a })
        let landedAt = Dictionary(landed.map { ($0.itemId, $0.landedAt) }, uniquingKeysWith: { a, _ in a })
        var counted: [CountedLink] = []
        var waiting = 0
        for link in inputs.links {
            let target = link.targetId
            guard let targetLanded = landedAt[target] else { continue }
            guard link.countsAt != nil else { waiting += 1; continue }
            // Like a detected revert: at or after the target's landing (a revert that landed first reverts nothing; X6a
            // re-review minor 4) and within 14 days of it.
            let after = link.revertAt.timeIntervalSince(targetLanded)
            guard after >= 0, after <= RevertDetector.window, reverted[target] == nil else { continue }
            counted.append(link)
            reverted[target] = "\(link.itemKey) reverts \(keys[target] ?? target) (linked, \(link.who))"
            order.append(target)
        }
        var scanNote: String?
        if let detector {
            let candidates = inputs.candidates
            let allKeys = Dictionary(candidates.map { ($0.itemId, $0.key) }, uniquingKeysWith: { a, _ in a })
            do {
                let (pairs, stoppedAt) = try detector.inversePairs(candidates)
                for pair in pairs where landedIds.contains(pair.reverted) && reverted[pair.reverted] == nil {
                    reverted[pair.reverted] = "\(allKeys[pair.by] ?? pair.by) reverts \(allKeys[pair.reverted] ?? pair.reverted) (exact inverse)"
                    order.append(pair.reverted)
                }
                scanNote = stoppedAt.map { "revert scan stopped at \($0)" }
            } catch {
                // A commit the history no longer holds (a restore moved main back) or a refused repository: the scan is
                // stated as not done, never counted as "no reverts".
                scanNote = "exact-inverse detection not run (git: \(Measure.flat("\(error)", max: 120))); linked reverts only"
            }
        } else {
            scanNote = "exact-inverse detection not run (no repository); linked reverts only"
        }
        let basis = join(["landed items in the window reverted within 14 days (revertOf links or an exact inverse diff)",
                          inputs.excluded, scanNote, linkAuthors(counted, waiting: waiting), inputs.linkBasis])
        return .rate(.revertRate, label, numerator: Double(order.count), denominator: Double(landedIds.count), basis: basis,
                     detail: order.compactMap { id in reverted[id].map { .note(.revertRate, keys[id] ?? id, $0) } })
    }
}
