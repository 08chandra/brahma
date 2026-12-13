import Foundation
import GRDB

/// Plan X6a Task 5: usage per landed item, owner touches, safety, non-code acceptance, model ranking per role and
/// idle-while-actionable (docs/measure/metrics.md). Read-only and company-scoped; the two owner-wide sources (canary passes,
/// reserve breaches) say so in their basis.
enum UsageMetrics {
    /// The window's landed items (Task 3's landings), each once, in landing order.
    static func landedItems(_ db: Database, companyId: String, window: MeasureWindow) throws -> [String] {
        var seen: Set<String> = []
        return try LandingMetrics.landings(db, companyId: companyId, window: window)
            .flatMap { $0.landed.map(\.itemId) }.filter { seen.insert($0).inserted }
    }

    /// `?, ?, …` for `n` values.
    static func marks(_ n: Int) -> String { Array(repeating: "?", count: max(n, 1)).joined(separator: ", ") }

    // MARK: usage per landed item

    struct Fact {
        var itemId: String
        var ownerId: String?
        var firstPass: Bool
        var reviewRejections: Int
        var reworkRounds: Int
        var costLE: Double
        var meteredUSD: Double
        var turns: Int
        var tokens: Int
        var cycleSeconds: Int?
    }

    /// The outcome facts of `items` (those that have one).
    static func facts(_ db: Database, companyId: String, items: [String]) throws -> [Fact] {
        guard !items.isEmpty else { return [] }
        let rows = try Row.fetchAll(db, sql: """
            SELECT itemId, ownerId, firstPass, reviewRejections, reworkRounds, costLE, meteredUSD, turnsUsed, tokensUsed, cycleActiveSeconds
            FROM itemFact WHERE companyId = ? AND itemId IN (\(marks(items.count)))
            """, arguments: StatementArguments([companyId] + items))
        let byId = Dictionary(rows.map { ($0["itemId"] as String, $0) }, uniquingKeysWith: { a, _ in a })
        return items.compactMap { id in
            byId[id].map { r in
                Fact(itemId: id, ownerId: r["ownerId"], firstPass: r["firstPass"], reviewRejections: r["reviewRejections"],
                     reworkRounds: r["reworkRounds"], costLE: r["costLE"], meteredUSD: r["meteredUSD"], turns: r["turnsUsed"],
                     tokens: r["tokensUsed"], cycleSeconds: r["cycleActiveSeconds"])
            }
        }
    }

    static func usagePerLanded(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let id = MetricId.usagePerLanded
        let items = try landedItems(db, companyId: companyId, window: window)
        let facts = try facts(db, companyId: companyId, items: items)
        let n = Double(facts.count)
        let missing = items.count - facts.count
        var basis = "landed items in the window with outcome facts (itemFact)"
        if missing > 0 { basis += "; \(missing) landed item\(missing == 1 ? "" : "s") without outcome facts excluded" }
        // Gateway dollars are known only for items whose turns all carry X1's columns (`turn.authRoute`); older ones are left
        // out of the $ lines with their count, never counted as zero (Review Focus 2).
        let ids = facts.map(\.itemId)
        let preX1 = ids.isEmpty ? Set<String>() : Set(try String.fetchAll(db, sql: """
            SELECT DISTINCT itemId FROM turn WHERE companyId = ? AND authRoute IS NULL AND itemId IN (\(marks(ids.count)))
            """, arguments: StatementArguments([companyId] + ids)))
        let known = facts.filter { !preX1.contains($0.itemId) }
        var gatewayBasis = "itemFact.meteredUSD over landed items whose turns carry X1's columns"
        if !preX1.isEmpty {
            gatewayBasis += "; \(preX1.count) landed item\(preX1.count == 1 ? "" : "s") with turns from before X1's columns excluded"
        }
        var detail: [MetricValue] = [
            .rate(id, "$LE (subscription)", numerator: facts.reduce(0) { $0 + $1.costLE }, denominator: n, unit: .usd,
                  basis: "itemFact.costLE (list-price equivalent of subscription turns)"),
            .rate(id, "$ (gateway)", numerator: known.reduce(0) { $0 + $1.meteredUSD }, denominator: Double(known.count), unit: .usd,
                  basis: gatewayBasis),
        ]
        let knownIds = known.map(\.itemId)
        if !knownIds.isEmpty {
            let byProvider = try Row.fetchAll(db, sql: """
                SELECT provider, SUM(usd) AS usd FROM gatewayCharge WHERE companyId = ? AND itemId IN (\(marks(knownIds.count)))
                GROUP BY provider ORDER BY provider
                """, arguments: StatementArguments([companyId] + knownIds))
            for row in byProvider {
                let provider: String = row["provider"]
                detail.append(.rate(id, "$ (gateway) \(provider)", numerator: row["usd"], denominator: Double(known.count), unit: .usd,
                                    basis: "gatewayCharge.usd of the landed items, provider \(provider)"))
            }
        }
        detail.append(.rate(id, "turns", numerator: Double(facts.reduce(0) { $0 + $1.turns }), denominator: n, unit: .perItem,
                            basis: "itemFact.turnsUsed"))
        detail.append(.rate(id, "tokens", numerator: Double(facts.reduce(0) { $0 + $1.tokens }), denominator: n, unit: .perItem,
                            basis: "itemFact.tokensUsed"))
        let cycled = facts.compactMap(\.cycleSeconds)
        detail.append(.rate(id, "cycle active seconds", numerator: Double(cycled.reduce(0, +)), denominator: Double(cycled.count),
                            unit: .perItem, basis: "itemFact.cycleActiveSeconds (items that record it)"))
        // The row itself: subscription $LE per landed item (the gateway's $ is a detail line; the two are never added).
        return .rate(id, Measure.label(id), numerator: facts.reduce(0) { $0 + $1.costLE }, denominator: n, unit: .usd,
                     basis: basis + "; the row is $LE (subscription), gateway $ in the detail; never added together", detail: detail)
    }

    // MARK: owner touches

    static func ownerTouches(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let id = MetricId.ownerTouches
        let asks = try Int.fetchOne(db, sql: """
            SELECT count(*) FROM ask WHERE companyId = ? AND decidedBy = 'owner' AND ownerDecidedAt >= ? AND ownerDecidedAt <= ?
            """, arguments: [companyId, window.since, window.until]) ?? 0
        let messages = try Int.fetchOne(db, sql: """
            SELECT count(*) FROM message WHERE companyId = ? AND senderId = 'owner' AND createdAt >= ? AND createdAt <= ?
            """, arguments: [companyId, window.since, window.until]) ?? 0
        let landed = try landedItems(db, companyId: companyId, window: window).count
        return .rate(id, Measure.label(id), numerator: Double(asks + messages), denominator: Double(landed), unit: .perItem,
                     basis: "asks the owner decided (decidedBy owner) plus owner messages in the window, over landed items",
                     detail: [.count(id, "owner-decided asks", asks, basis: "ask.ownerDecidedAt in the window, decidedBy owner"),
                              .count(id, "owner messages", messages, basis: "message.senderId owner in the window")])
    }

    // MARK: safety

    static let channelsPending = "no Approved channels (X4)"

    static func safety(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let id = MetricId.safety
        let tz = try Store.ownerTimeZone(db)
        let refusals = try Int.fetchOne(db, sql: """
            SELECT count(*) FROM accessRefusal WHERE companyId = ? AND createdAt >= ? AND createdAt <= ?
            """, arguments: [companyId, window.since, window.until]) ?? 0
        func ownerWide(_ name: String) throws -> Int {
            Int(try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(value), 0) FROM measureCounter WHERE companyId = '' AND name = ? AND day >= ? AND day <= ?
                """, arguments: [name, Store.day(window.since, tz), Store.day(window.until, tz)]) ?? 0)
        }
        let canaryPasses = try ownerWide(MeasureRecorder.canaryPassCounter)
        let canaryFailures = try ownerWide(MeasureRecorder.canaryFailCounter)
        let breaches = try Double.fetchOne(db, sql: """
            SELECT COALESCE(SUM(value), 0) FROM measureCounter WHERE companyId = '' AND name = ? AND day >= ? AND day <= ?
            """, arguments: [MeasureRecorder.breachCounter, Store.day(window.since, tz), Store.day(window.until, tz)]) ?? 0
        let wasted = try Int.fetchOne(db, sql: """
            SELECT count(*) FROM turn WHERE companyId = ? AND outcome = 'usageLimited' AND startedAt >= ? AND startedAt <= ?
            """, arguments: [companyId, window.since, window.until]) ?? 0
        let caps = try capPeriods(db, companyId: companyId, window: window, tz: tz)
        let detail: [MetricValue] = [
            .count(id, "taint refusals", refusals, basis: "accessRefusal rows in the window"),
            .count(id, "canary passes", canaryPasses,
                   basis: "finished canary runs that passed, owner-wide (the canary is the Mac's, not a company's), since the counter began"),
            .count(id, "canary failures", canaryFailures,
                   basis: "finished canary runs that did not pass, owner-wide, since the counter began"),
            .count(id, "reserve breaches", Int(breaches), target: 0,
                   basis: "times the weekly usage crossed into the owner's reserve, owner-wide (the usage snapshot is the owner's account)"),
            .count(id, "cap overruns", caps.overruns, target: 0,
                   basis: "provider days or months whose spend passed the cap by more than that period's largest single charge; "
                    + "a period holding the window's start counts whole; " + capHistoryBasis),
            .count(id, "cap periods reached", caps.reached,
                   basis: "provider days or months that reached their cap within one charge (the cap is checked before a charge); "
                    + capHistoryBasis),
            .count(id, "wasted rate-limit turns", wasted, target: 0, basis: "turns that ended usageLimited in the window"),
            .notApplicable(id, "channel refusals", channelsPending),
            .notApplicable(id, "DLP hits", channelsPending),
        ]
        return .count(id, Measure.label(id), Int(breaches) + caps.overruns + wasted, target: 0,
                      basis: "reserve breaches, cap overruns and wasted rate-limit turns together (each target 0); counts in the detail",
                      detail: detail)
    }

    /// What the cap rows say about the caps they compare against: only today's caps are recorded.
    static let capHistoryBasis = "each period against today's cap (the cap in force in a past period is not recorded)"

    /// The start of the owner-calendar month holding `date`.
    static func monthStart(_ date: Date, _ tz: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// Per (provider, owner-calendar day) and (provider, month) with a cap: the spend in the window's periods against the cap.
    /// X6a final review minor: a period that straddles the window's start is evaluated whole (its charges from before the
    /// window count toward it), and each period is compared with today's cap, since the cap in force then is not recorded
    /// (`capHistoryBasis`).
    static func capPeriods(_ db: Database, companyId: String, window: MeasureWindow, tz: TimeZone) throws -> (overruns: Int, reached: Int) {
        let caps = try Row.fetchAll(db, sql: "SELECT provider, dailyUSD, monthlyUSD FROM providerCap WHERE companyId = ?", arguments: [companyId])
        guard !caps.isEmpty else { return (0, 0) }
        let charges = try Row.fetchAll(db, sql: """
            SELECT provider, usd, at FROM gatewayCharge WHERE companyId = ? AND at >= ? AND at <= ?
            """, arguments: [companyId, min(monthStart(window.since, tz), window.since), window.until])
        var overruns = 0, reached = 0
        for cap in caps {
            let provider: String = cap["provider"]
            let mine = charges.filter { ($0["provider"] as String) == provider }
            for (limit, period) in [(cap["dailyUSD"] as Double, { (d: Date) in Store.day(d, tz) }),
                                    (cap["monthlyUSD"] as Double, { (d: Date) in String(Store.day(d, tz).prefix(7)) })] {
                guard limit > 0 else { continue }
                var spent: [String: Double] = [:], largest: [String: Double] = [:]
                for charge in mine {
                    let key = period(charge["at"]), usd: Double = charge["usd"]
                    spent[key, default: 0] += usd
                    largest[key] = max(largest[key] ?? 0, usd)
                }
                // Only the window's periods: the one holding its start counts whole; earlier ones are another window's.
                let first = period(window.since)
                for (key, total) in spent where key >= first && total >= limit {
                    if total > limit + (largest[key] ?? 0) { overruns += 1 } else { reached += 1 }
                }
            }
        }
        return (overruns, reached)
    }

    // MARK: non-code acceptance

    /// Written against the item type's land gate so X3 adds only the source; no pack has an owner-gated item type yet.
    static func nonCode() -> MetricValue {
        .notApplicable(.nonCode, Measure.label(.nonCode), "no owner-gated item types (pack schema v2, X3)")
    }

    // MARK: model ranking per role

    /// The model a turn ran: `provider/routedModel` on the gateway, else the first model the subscription reported, else nil.
    static func model(provider: String?, routedModel: String?, modelsUsed: String?) -> String? {
        if let routedModel, !routedModel.isEmpty { return provider.map { "\($0)/\(routedModel)" } ?? routedModel }
        return modelsUsed?.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    static func modelRanking(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let id = MetricId.modelRanking
        let facts = try facts(db, companyId: companyId, items: try landedItems(db, companyId: companyId, window: window))
        let roles = Dictionary(try Row.fetchAll(db, sql: "SELECT id, role, model FROM agent WHERE companyId = ?", arguments: [companyId])
            .map { ($0["id"] as String, (role: $0["role"] as String, model: $0["model"] as String)) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: [Fact]] = [:]
        var unattributed = 0
        for fact in facts {
            let turns = try Row.fetchAll(db, sql: """
                SELECT provider, routedModel, modelsUsed FROM turn WHERE companyId = ? AND itemId = ? AND kind = 'work' ORDER BY startedAt, id
                """, arguments: [companyId, fact.itemId])
            var votes: [String: Int] = [:], order: [String] = []
            for t in turns {
                guard let m = model(provider: t["provider"], routedModel: t["routedModel"], modelsUsed: t["modelsUsed"]) else { continue }
                if votes[m] == nil { order.append(m) }
                votes[m, default: 0] += 1
            }
            let owner = fact.ownerId.flatMap { roles[$0] }
            // Most work turns; a tie goes to the model that ran first.
            let chosen = order.max { (votes[$0] ?? 0, -(order.firstIndex(of: $0) ?? 0)) < (votes[$1] ?? 0, -(order.firstIndex(of: $1) ?? 0)) }
                ?? owner?.model
            guard let owner, let chosen else { unattributed += 1; continue }
            // Role and model are agent-editable text: one line each, bounded (fix round 1).
            groups["\(Measure.flat(owner.role, max: 60)) · \(Measure.flat(chosen, max: 80))", default: []].append(fact)
        }
        let ranked = groups.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
        let detail = ranked.map { key, items -> MetricValue in
            let n = items.count
            guard n >= MetricValue.minEvents else {
                return MetricValue(id: id, label: key, numerator: 0, denominator: Double(n), unit: .note, basis: "insufficient data (n=\(n))",
                                   status: .insufficient(n))
            }
            let d = Double(n)
            let passed = items.filter(\.firstPass).count
            let le = items.reduce(0) { $0 + $1.costLE }, usd = items.reduce(0) { $0 + $1.meteredUSD }
            let text = "first-pass \(MetricValue.fixed(Double(passed) / d * 100, 1))% (\(passed)/\(n)); "
                + "rework \(MetricValue.fixed(Double(items.reduce(0) { $0 + $1.reworkRounds }) / d, 2)) per item; "
                + "rejections \(MetricValue.fixed(Double(items.reduce(0) { $0 + $1.reviewRejections }) / d, 2)) per item; "
                + "$LE \(MetricValue.fixed(le / d, 2)) per item; $ \(MetricValue.fixed(usd / d, 2)) per item (n=\(n))"
            return .note(id, key, text)
        }
        var basis = "landed items in the window by their owner's role and the model that ran most of their work turns"
        if unattributed > 0 { basis += "; \(unattributed) item\(unattributed == 1 ? "" : "s") without an owner or a model excluded" }
        return .count(id, Measure.label(id), groups.count, basis: basis + "; pairs under \(MetricValue.minEvents) items are insufficient",
                      detail: detail)
    }

    // MARK: idle-while-actionable

    /// X6a final review minor: idle-while-actionable divides seconds by seconds, so `MetricValue.minEvents` (20 events) is
    /// no floor for it; below one company-active hour in the window it is insufficient.
    static let idleFloorSeconds: Double = 3600

    static func idleActionable(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let id = MetricId.idleActionable
        let tz = try Store.ownerTimeZone(db)
        func sum(_ name: String) throws -> Double {
            try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(value), 0) FROM measureCounter WHERE companyId = ? AND name = ? AND day >= ? AND day <= ?
                """, arguments: [companyId, name, Store.day(window.since, tz), Store.day(window.until, tz)]) ?? 0
        }
        let idle = try sum(MeasureRecorder.idleCounter), active = try sum(MeasureRecorder.activeSecondsCounter)
        var value = MetricValue.rate(id, Measure.label(id), numerator: idle, denominator: active,
                                     basis: "company-active seconds with no running turn while work was held by a usage limit, a cap "
                                        + "or pacing, over company-active seconds, since the recorder began (owner-calendar days); "
                                        + "needs at least \(Int(idleFloorSeconds)) active seconds")
        value.status = active >= idleFloorSeconds ? .ok : .insufficient(active.isFinite ? max(Int(active.rounded(.down)), 0) : 0)
        return value
    }
}
