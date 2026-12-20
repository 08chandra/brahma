import Foundation
import GRDB

/// Plan X1 Task 5 (`"vX1-gateway"`): billing mode, providers, caps, gateway charges, model routes, capability probes, owner
/// prices, the pacing preset, the provider-policy switch and the unattended-subscription opt-in. Every company-owned lookup is
/// `WHERE companyId = ?`. The owner's settings refuse in an agent process (Ruling C6-4); the engine's own writes (charges,
/// probe records and requests) do not.
extension Store {
    // MARK: Billing

    public func billingMode(companyId: String) throws -> BillingMode {
        guard let company = try company(id: companyId) else { throw WorkError.notFound("no such company") }
        return company.billingMode
    }

    public func setBillingMode(_ mode: BillingMode, companyId: String, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            try Self.requireCompany(db, companyId)
            let old = try String.fetchOne(db, sql: "SELECT billingMode FROM company WHERE id = ?", arguments: [companyId])
            try db.execute(sql: "UPDATE company SET billingMode = ? WHERE id = ?", arguments: [mode.rawValue, companyId])
            // Task 15 fix-in (T14 minor): a switch away from the subscription releases the usage holds of the mode it leaves (the
            // subscription's gate, or a fallback's): they are not the new mode's, which the next tick evaluates afresh (a reached cap
            // holds them again). Once per switch, so a refused launch never relaunches in a loop.
            guard mode != .subscription, old != mode.rawValue else { return }
            let held = try Agent.filter(Column("companyId") == companyId && Column("state") == AgentState.blocked.rawValue).fetchAll(db)
            for agent in held {
                guard case .usageLimit? = agent.blocker else { continue }
                _ = try Store.transition(db: db, agentId: agent.id, to: .ready, now: now)
            }
        }
    }

    /// How many turns the company has run (any outcome): `brahma secret set`'s personal-mode nudge is for a company with none.
    public func turnCount(companyId: String) throws -> Int {
        try writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM turn WHERE companyId = ?", arguments: [companyId]) ?? 0 }
    }

    /// Whether the owner opted the company in to unattended runs on the subscription (Ruling 7′).
    public func unattendedSubscription(companyId: String) throws -> Bool {
        guard let company = try company(id: companyId) else { throw WorkError.notFound("no such company") }
        return company.unattendedSubscription
    }

    /// Records the opt-in with its time (`now`), or clears both.
    public func setUnattendedSubscription(_ on: Bool, companyId: String, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            try Self.requireCompany(db, companyId)
            try db.execute(sql: "UPDATE company SET unattendedSubscription = ?, unattendedSubscriptionAt = ? WHERE id = ?",
                           arguments: [on, on ? now : nil, companyId])
        }
    }

    /// The owner-wide provider-policy switch (Ruling 7b): off, no company runs a subscription turn. On by default.
    public func subscriptionAllowed() throws -> Bool {
        try writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT subscriptionAllowed FROM ownerSettings WHERE id = 1") ?? true
        }
    }

    public func setSubscriptionAllowed(_ allowed: Bool) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET subscriptionAllowed = ? WHERE id = 1", arguments: [allowed])
        }
    }

    // MARK: Pacing preset

    /// The owner-wide pacing preset; `conservative` when unset (or unreadable: the strictest preset).
    public func pacingPreset() throws -> PacingPresetName {
        try writer.read { db in try Store.pacingPresetName(db) }
    }

    /// In-transaction `pacingPreset()`.
    static func pacingPresetName(_ db: Database) throws -> PacingPresetName {
        try String.fetchOne(db, sql: "SELECT pacingPreset FROM ownerSettings WHERE id = 1").flatMap(PacingPresetName.init(rawValue:)) ?? .conservative
    }

    public func setPacingPreset(_ preset: PacingPresetName) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET pacingPreset = ? WHERE id = 1", arguments: [preset.rawValue])
        }
    }

    /// The daily share's baseline (Task 15): the weekly utilization at the first usage snapshot of the owner-calendar day
    /// `date` (`yyyy-MM-dd` in the owner's stored zone). Nil before any snapshot.
    public struct DayStart: Equatable, Sendable {
        public var util: Double
        public var date: String
    }

    public func dayStart() throws -> DayStart? {
        try writer.read { db in try Store.dayStart(db) }
    }

    static func dayStart(_ db: Database) throws -> DayStart? {
        guard let row = try Row.fetchOne(db, sql: "SELECT dayStartUtil, dayStartDate FROM ownerSettings WHERE id = 1"),
              let util = row["dayStartUtil"] as Double?, let date = row["dayStartDate"] as String? else { return nil }
        return DayStart(util: util, date: date)
    }

    /// Records the baseline from a usage snapshot observed `at` (`saveRateLimit`): the first snapshot of an owner-calendar day
    /// sets it; a later one only lowers it (the weekly window reset during the day). Unused share never carries over.
    static func recordDayStart(_ db: Database, util: Double, at: Date) throws {
        try ensureOwnerSettings(db)
        // The zone as `ownerTimeZone()` resolves it (an unknown id falls back the same way): never fails the snapshot.
        let id = try String.fetchOne(db, sql: "SELECT timeZone FROM ownerSettings WHERE id = 1")
        let zone = id.flatMap { TimeZone(identifier: $0) } ?? .current
        let day = DailyShare.day(at, timeZone: zone)
        if let current = try dayStart(db), current.date == day, util >= current.util { return }
        try db.execute(sql: "UPDATE ownerSettings SET dayStartUtil = ?, dayStartDate = ? WHERE id = 1", arguments: [util, day])
    }

    /// Items of the company that landed in main since `since` (Task 15's idle-day rule): the merge step's `merged` records
    /// (`finishMerge`, whichever path landed the item).
    public func landedCount(companyId: String, since: Date) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM workItemEvent WHERE companyId = ? AND kind = 'merged' AND createdAt >= ?",
                             arguments: [companyId, since]) ?? 0
        }
    }

    // MARK: Providers

    /// Every provider, by id.
    public func providers() throws -> [Provider] {
        try writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM provider ORDER BY id").map(Self.provider(from:)) }
    }

    public func provider(id: String) throws -> Provider? {
        try writer.read { db in try Row.fetchOne(db, sql: "SELECT * FROM provider WHERE id = ?", arguments: [id]).map(Self.provider(from:)) }
    }

    /// Adds an owner provider (never built-in, whatever `p.builtin` says). Makes no network call. Refused (fail closed, Rulings
    /// 60 and X1-38): an id outside `Provider.isValidId` or taken; a record `ProviderHost.validate` refuses — LAN, a base URL
    /// that is not `https://<host name>` on 443 without user info, query or fragment, an unknown adapter, or a key not bound
    /// to that host (the Anthropic key anywhere but Anthropic's, a non-provider key name, …) — or whose `host` is not the host
    /// its base URL pins; and a key name that is a test key in any company (test keys reach agents).
    public func addProvider(_ p: Provider) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        guard Provider.isValidId(p.id) else { throw WorkError.invalid(Provider.idRule) }
        switch ProviderHost.validate(baseURL: p.baseURL, adapter: AdapterId(rawValue: p.adapter), lan: p.lan, keySecret: p.keySecret) {
        case .failure(let refusal):
            throw WorkError.invalid(refusal.reason)
        case .success(let pinned):
            guard p.host == pinned else { throw WorkError.invalid("provider \(p.id)'s host must be its base URL's host (\(pinned))") }
        }
        try writer.write { db in
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM provider WHERE id = ?", arguments: [p.id]) == nil else {
                throw WorkError.conflict("provider \(p.id) already exists")
            }
            if let key = p.keySecret, let company = try String.fetchOne(db, sql: """
                SELECT c.name FROM secret s JOIN company c ON c.id = s.companyId WHERE s.name = ? AND s.isTest = 1 ORDER BY c.name LIMIT 1
                """, arguments: [key]) {
                throw WorkError.conflict("\(key) is a test key in \(company); a provider key must be engine-held "
                                         + "(brahma secret set <company> \(key), without --test)")
            }
            try db.execute(sql: """
                INSERT INTO provider (id, adapter, baseURL, host, keySecret, lan, builtin, createdAt) VALUES (?, ?, ?, ?, ?, ?, 0, ?)
                """, arguments: [p.id, p.adapter, p.baseURL.absoluteString, p.host, p.keySecret, p.lan, p.createdAt])
        }
    }

    /// Removes an owner provider. Refused for a built-in, and while any company's route or cap names it.
    public func removeProvider(id: String) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            guard let builtin = try Bool.fetchOne(db, sql: "SELECT builtin FROM provider WHERE id = ?", arguments: [id]) else {
                throw WorkError.notFound("no such provider: \(id)")
            }
            guard !builtin else { throw WorkError.forbidden("\(id) is a built-in provider and cannot be removed") }
            let routes = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM modelRoute WHERE provider = ?", arguments: [id]) ?? 0
            let caps = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM providerCap WHERE provider = ?", arguments: [id]) ?? 0
            guard routes == 0, caps == 0 else {
                throw WorkError.conflict("provider \(id) is still named by \(routes) route(s) and \(caps) cap(s); clear them first")
            }
            try db.execute(sql: "DELETE FROM provider WHERE id = ?", arguments: [id])
        }
    }

    /// Whether the company's secret `name` is flagged test (agents may be given it). The gateway refuses a provider key so
    /// flagged (defence in depth: `validateSecret` never makes one).
    public func isTestSecret(companyId: String, name: String) throws -> Bool {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT 1 FROM secret WHERE companyId = ? AND name = ? AND isTest = 1",
                             arguments: [companyId, name]) != nil
        }
    }

    /// The vault names of every provider's key: never injected into a turn or a check.
    public func providerKeyNames() throws -> Set<String> {
        try writer.read { db in Set(try String.fetchAll(db, sql: "SELECT keySecret FROM provider WHERE keySecret IS NOT NULL")) }
    }

    // MARK: Caps

    public func providerCaps(companyId: String, provider: String) throws -> ProviderCaps? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT monthlyUSD, dailyUSD FROM providerCap WHERE companyId = ? AND provider = ?",
                             arguments: [companyId, provider])
                .map { ProviderCaps(monthlyUSD: $0["monthlyUSD"], dailyUSD: $0["dailyUSD"] as Double) }
        }
    }

    /// Refused: a negative or non-finite cap, an unknown company or provider.
    public func setProviderCaps(_ caps: ProviderCaps, companyId: String, provider: String) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        guard [caps.monthlyUSD, caps.dailyUSD].allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw WorkError.invalid("caps must be zero or more dollars")
        }
        try writer.write { db in
            try Self.requireCompany(db, companyId)
            try Self.requireProvider(db, provider)
            try db.execute(sql: """
                INSERT INTO providerCap (companyId, provider, monthlyUSD, dailyUSD) VALUES (?, ?, ?, ?)
                ON CONFLICT(companyId, provider) DO UPDATE SET monthlyUSD = excluded.monthlyUSD, dailyUSD = excluded.dailyUSD
                """, arguments: [companyId, provider, caps.monthlyUSD, caps.dailyUSD])
        }
    }

    /// Where a company stands with one provider's caps now (Plan X1 Task 14): what `LaunchAuth`'s `providerOpen` and the usage
    /// step read (the key is the vault's to answer). The day and month are the owner's calendar, as the meter's.
    public func providerSpendState(companyId: String, provider: String, now: Date) throws -> ProviderSpendState {
        guard try self.provider(id: provider) != nil else { return .unknownProvider }
        guard let caps = try providerCaps(companyId: companyId, provider: provider) else { return .noCaps }
        let zone = ownerTimeZone()
        for (period, cap) in [(SpendPeriod.month, caps.monthlyUSD), (.day, caps.dailyUSD)] {
            let spent = try spend(companyId: companyId, provider: provider, period: period, now: now)
            // Not a dollar amount, or reached: closed (the meter refuses the same).
            guard cap.isFinite, cap >= 0, spent < cap else {
                let (_, end) = try Self.spendWindow(period, now: now, zone: zone)
                return .reached(period: period, spentUSD: spent, capUSD: cap, resetsAt: end)
            }
        }
        return .open
    }

    // MARK: Charges

    /// Records a gateway charge; returns its id. Refused: a negative or non-finite amount, negative token counts.
    @discardableResult
    public func recordCharge(_ c: GatewayCharge) throws -> Int64 {
        guard c.usd.isFinite, c.usd >= 0 else { throw WorkError.invalid("a charge is zero or more dollars") }
        guard [c.inputTokens, c.outputTokens, c.cacheReadTokens, c.cacheWriteTokens].allSatisfy({ $0 >= 0 }) else {
            throw WorkError.invalid("token counts are zero or more")
        }
        return try writer.write { db in
            try Self.requireCompany(db, c.companyId)
            try db.execute(sql: """
                INSERT INTO gatewayCharge (companyId, turnId, itemId, agentId, provider, model, inputTokens, outputTokens,
                  cacheReadTokens, cacheWriteTokens, usd, estimated, state, at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [c.companyId, c.turnId, c.itemId, c.agentId, c.provider, c.model, c.inputTokens, c.outputTokens,
                                 c.cacheReadTokens, c.cacheWriteTokens, c.usd, c.estimated, c.state.rawValue, c.at])
            return db.lastInsertedRowID
        }
    }

    /// The company's spend with one provider in the owner's day or month holding `now` (the owner's time zone,
    /// `ownerTimeZone()`): every charge, reservations included.
    public func spend(companyId: String, provider: String, period: SpendPeriod, now: Date) throws -> Double {
        let (start, end) = try Self.spendWindow(period, now: now, zone: ownerTimeZone())
        return try writer.read { db in
            try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(usd), 0) FROM gatewayCharge WHERE companyId = ? AND provider = ? AND at >= ? AND at < ?
                """, arguments: [companyId, provider, start, end]) ?? 0
        }
    }

    /// The owner-calendar day or month holding `now` in `zone`, as [start, end). Throws when the calendar has none: a
    /// guessed window could hold less than the month and let spend past a monthly cap (fail closed).
    static func spendWindow(_ period: SpendPeriod, now: Date, zone: TimeZone) throws -> (Date, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let unit: Calendar.Component = period == .day ? .day : .month
        guard let interval = calendar.dateInterval(of: unit, for: now) else {
            throw WorkError.invalid("no \(period.rawValue) holds \(now) in \(zone.identifier)")
        }
        return (interval.start, interval.end)
    }

    // MARK: Meter (Task 9)

    /// A provider's spend in one window, split by state: `committed` (settled and estimated charges) and `reserved` (open
    /// reservations, each at its estimate).
    struct SpendSplit: Equatable, Sendable {
        var committed: Double
        var reserved: Double
    }

    /// Records `c` as a reservation (`state = 'reserved'`) when `admit` lets it through, in one immediate transaction with the
    /// spend `admit` decided on, so two concurrent reservations can never both pass on the same spend. `admit` gets the
    /// company's caps for `c.provider` (nil when none are set) and the day's and month's spend (owner calendar in `zone`,
    /// windows holding `c.at`); it throws to refuse, and nothing is written. Returns the new row's id.
    func reserveCharge(_ c: GatewayCharge, zone: TimeZone,
                       admit: (ProviderCaps?, _ day: SpendSplit, _ month: SpendSplit) throws -> Void) throws -> Int64 {
        guard c.state == .reserved, c.usd.isFinite, c.usd >= 0 else { throw WorkError.invalid("a reservation is zero or more dollars") }
        guard [c.inputTokens, c.outputTokens, c.cacheReadTokens, c.cacheWriteTokens].allSatisfy({ $0 >= 0 }) else {
            throw WorkError.invalid("token counts are zero or more")
        }
        let day = try Self.spendWindow(.day, now: c.at, zone: zone)
        let month = try Self.spendWindow(.month, now: c.at, zone: zone)
        var id: Int64 = 0
        try writer.writeWithoutTransaction { db in
            try db.inTransaction(.immediate) {
                try Self.requireCompany(db, c.companyId)
                let caps = try Row.fetchOne(db, sql: "SELECT monthlyUSD, dailyUSD FROM providerCap WHERE companyId = ? AND provider = ?",
                                            arguments: [c.companyId, c.provider])
                    .map { ProviderCaps(monthlyUSD: $0["monthlyUSD"], dailyUSD: $0["dailyUSD"] as Double) }
                try admit(caps, try Self.spendSplit(db, c, day), try Self.spendSplit(db, c, month))
                try db.execute(sql: """
                    INSERT INTO gatewayCharge (companyId, turnId, itemId, agentId, provider, model, inputTokens, outputTokens,
                      cacheReadTokens, cacheWriteTokens, usd, estimated, state, at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [c.companyId, c.turnId, c.itemId, c.agentId, c.provider, c.model, c.inputTokens, c.outputTokens,
                                     c.cacheReadTokens, c.cacheWriteTokens, c.usd, c.estimated, c.state.rawValue, c.at])
                id = db.lastInsertedRowID
                return .commit
            }
        }
        return id
    }

    private static func spendSplit(_ db: Database, _ c: GatewayCharge, _ window: (Date, Date)) throws -> SpendSplit {
        let row = try Row.fetchOne(db, sql: """
            SELECT COALESCE(SUM(CASE WHEN state = 'reserved' THEN 0 ELSE usd END), 0) AS committed,
                   COALESCE(SUM(CASE WHEN state = 'reserved' THEN usd ELSE 0 END), 0) AS reserved
            FROM gatewayCharge WHERE companyId = ? AND provider = ? AND at >= ? AND at < ?
            """, arguments: [c.companyId, c.provider, window.0, window.1])
        return SpendSplit(committed: row?["committed"] ?? 0, reserved: row?["reserved"] ?? 0)
    }

    /// Settles an open reservation with the provider's usage and its cost. Only a `reserved` row changes, so a second settle
    /// (or one after `recoverReservations`) does nothing; returns whether the row changed.
    @discardableResult
    func settleCharge(id: Int64, usage: GatewayUsage, usd: Double) throws -> Bool {
        guard usd.isFinite, usd >= 0 else { throw WorkError.invalid("a charge is zero or more dollars") }
        return try writer.write { db in
            let before = try Self.reserved(id, db)
            try db.execute(sql: """
                UPDATE gatewayCharge SET state = 'settled', estimated = 0, usd = ?, inputTokens = ?, outputTokens = ?,
                  cacheReadTokens = ?, cacheWriteTokens = ?
                WHERE id = ? AND state = 'reserved'
                """, arguments: [usd, usage.inputTokens, usage.outputTokens, usage.cacheReadTokens, usage.cacheWriteTokens, id])
            guard db.changesCount > 0 else { return false }
            try Self.correctSums(db, before)
            return true
        }
    }

    /// Settles an open reservation as `estimated`: the request went out and no final usage came back. With `seen` (the usage
    /// read before the response ended early, costing `usd`, more than the reservation) the row takes that usage and amount;
    /// otherwise it keeps its reserved amount and tokens.
    @discardableResult
    func estimateCharge(id: Int64, seen: (usage: GatewayUsage, usd: Double)? = nil) throws -> Bool {
        if let seen { guard seen.usd.isFinite, seen.usd >= 0 else { throw WorkError.invalid("a charge is zero or more dollars") } }
        return try writer.write { db in
            let before = try Self.reserved(id, db)
            if let seen {
                try db.execute(sql: """
                    UPDATE gatewayCharge SET state = 'estimated', estimated = 1, usd = ?, inputTokens = ?, outputTokens = ?,
                      cacheReadTokens = ?, cacheWriteTokens = ?
                    WHERE id = ? AND state = 'reserved'
                    """, arguments: [seen.usd, seen.usage.inputTokens, seen.usage.outputTokens, seen.usage.cacheReadTokens,
                                     seen.usage.cacheWriteTokens, id])
            } else {
                try db.execute(sql: "UPDATE gatewayCharge SET state = 'estimated', estimated = 1 WHERE id = ? AND state = 'reserved'",
                               arguments: [id])
            }
            guard db.changesCount > 0 else { return false }
            try Self.correctSums(db, before)
            return true
        }
    }

    /// Deletes an open reservation whose request never left the gateway (Ruling 23: a refused request is never charged).
    @discardableResult
    func releaseReservation(id: Int64) throws -> Bool {
        try writer.write { db in
            let before = try Self.reserved(id, db)
            try db.execute(sql: "DELETE FROM gatewayCharge WHERE id = ? AND state = 'reserved'", arguments: [id])
            guard db.changesCount > 0 else { return false }
            try Self.correctSums(db, before)
            return true
        }
    }

    /// A reservation as it stood before it was settled.
    private static func reserved(_ id: Int64, _ db: Database) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT id, companyId, turnId, itemId, usd, at FROM gatewayCharge WHERE id = ?", arguments: [id])
    }

    /// A request can settle after its turn has closed (its answer reaches the turn before its charge does, and a turn can be
    /// stopped in the middle of one). What was summed by then holds the reservation's estimate:
    /// - the closed turn is summed again (an open one has no `meteredUSD` yet: its own end sums it);
    /// - the outcome fact of an item that landed after the reservation gets the difference (its sum is of that moment).
    private static func correctSums(_ db: Database, _ before: Row?) throws {
        guard let before else { return }
        if let turnId = before["turnId"] as String? {
            try db.execute(sql: """
                UPDATE turn SET meteredUSD = (SELECT COALESCE(SUM(usd), 0) FROM gatewayCharge WHERE turnId = turn.id)
                WHERE id = ? AND meteredUSD IS NOT NULL
                """, arguments: [turnId])
        }
        guard let itemId = before["itemId"] as String? else { return }
        let id: Int64 = before["id"], companyId: String = before["companyId"], at: DatabaseValue = before["at"], was: Double = before["usd"]
        let change = try (Double.fetchOne(db, sql: "SELECT usd FROM gatewayCharge WHERE id = ?", arguments: [id]) ?? 0) - was
        guard change != 0 else { return }
        try db.execute(sql: "UPDATE itemFact SET meteredUSD = MAX(0, meteredUSD + ?) WHERE itemId = ? AND companyId = ? AND completedAt >= ?",
                       arguments: [change, itemId, companyId, at])
    }

    /// Every reservation still open (left by a gateway that stopped or died before settling) becomes `estimated` at its
    /// reserved amount, so a `kill -9` never under-records spend. Returns how many changed.
    @discardableResult
    func recoverReservations() throws -> Int {
        try writer.write { db in
            try db.execute(sql: "UPDATE gatewayCharge SET state = 'estimated', estimated = 1 WHERE state = 'reserved'")
            return db.changesCount
        }
    }

    // MARK: Routes

    /// The company's routes: company, then role, then agent scope; by subject and class within each.
    public func routes(companyId: String) throws -> [ModelRoute] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM modelRoute WHERE companyId = ?
                ORDER BY CASE scope WHEN 'company' THEN 0 WHEN 'role' THEN 1 ELSE 2 END, subject, "class"
                """, arguments: [companyId]).map { row in
                    guard let scope = RouteScope(rawValue: row["scope"]) else {
                        throw WorkError.invalid("unreadable route scope \(row["scope"] as String)")
                    }
                    return ModelRoute(companyId: row["companyId"], scope: scope, subject: row["subject"], modelClass: row["class"],
                                      provider: row["provider"], model: row["model"])
                }
        }
    }

    /// Sets (or replaces) one route. Refused: a company route with a subject, a role or agent route without one, an empty class
    /// or model, an unknown company or provider.
    public func setRoute(_ r: ModelRoute) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try Self.checkRoute(r)
        try writer.write { db in try Self.setRoute(db, r) }
    }

    /// Sets `r` and queues its capability probe (Task 13) in one transaction (Plan X1 Task 12 fix round 1): both or neither.
    /// Returns the probe request's id. Refused as `setRoute` and `queueProbe` are.
    @discardableResult
    public func setRouteQueuingProbe(_ r: ModelRoute, requestedBy: String, now: Date = Store.now()) throws -> String {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try Self.checkRoute(r)
        return try writer.write { db in
            try Self.setRoute(db, r)
            return try Self.queueProbe(db, provider: r.provider, model: r.model, requestedBy: requestedBy, companyId: r.companyId, now: now)
        }
    }

    static func checkRoute(_ r: ModelRoute) throws {
        guard (r.scope == .company) == r.subject.isEmpty else {
            throw WorkError.invalid(r.scope == .company ? "a company route has no subject" : "a \(r.scope.rawValue) route names its \(r.scope.rawValue)")
        }
        guard !r.modelClass.isEmpty, !r.model.isEmpty else { throw WorkError.invalid("a route names a class and a model") }
    }

    static func setRoute(_ db: Database, _ r: ModelRoute) throws {
        try requireCompany(db, r.companyId)
        try requireProvider(db, r.provider)
        try db.execute(sql: """
            INSERT INTO modelRoute (companyId, scope, subject, "class", provider, model) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(companyId, scope, subject, "class") DO UPDATE SET provider = excluded.provider, model = excluded.model
            """, arguments: [r.companyId, r.scope.rawValue, r.subject, r.modelClass, r.provider, r.model])
    }

    /// Removes every class's route of one scope and subject.
    public func clearRoutes(companyId: String, scope: RouteScope, subject: String) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        try writer.write { db in
            try db.execute(sql: "DELETE FROM modelRoute WHERE companyId = ? AND scope = ? AND subject = ?",
                           arguments: [companyId, scope.rawValue, subject])
        }
    }

    /// Removes one class's route of one scope and subject (`brahma agent model <co> <handle> <class>=inherit`, Plan X1
    /// Task 12); returns whether one was there.
    @discardableResult
    public func clearRoute(companyId: String, scope: RouteScope, subject: String, modelClass: String) throws -> Bool {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        return try writer.write { db in
            try db.execute(sql: "DELETE FROM modelRoute WHERE companyId = ? AND scope = ? AND subject = ? AND \"class\" = ?",
                           arguments: [companyId, scope.rawValue, subject, modelClass])
            return db.changesCount > 0
        }
    }

    // MARK: Probes

    public func probeRecord(provider: String, model: String, adapterVersion: String, cliVersion: String) throws -> ModelProbeRecord? {
        try writer.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM modelProbe WHERE provider = ? AND model = ? AND adapterVersion = ? AND cliVersion = ?
                """, arguments: [provider, model, adapterVersion, cliVersion]).map(Self.probeRecord)
        }
    }

    /// Saves (or replaces) the record for its key. The engine's (and the owner's) write, never an agent process's (X1 final wave).
    public func saveProbe(_ r: ModelProbeRecord) throws {
        try ProcessRole.refuseInAgentProcess()
        let steps = String(decoding: try JSONEncoder().encode(r.steps), as: UTF8.self)
        try writer.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO modelProbe (provider, model, adapterVersion, cliVersion, level, steps, declaredContext, probedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [r.provider, r.model, r.adapterVersion, r.cliVersion, r.level.rawValue, steps, r.declaredContext,
                                 r.probedAt])
        }
    }

    /// Queues a probe of `model` and returns the request's id; a request for the same provider, model and company still queued
    /// is returned instead of a second one. Refused: an unknown provider or company.
    public func queueProbe(provider: String, model: String, requestedBy: String, companyId: String?,
                           now: Date = Store.now()) throws -> String {
        try ProcessRole.refuseInAgentProcess()  // X1 final wave: the owner's and the engine's queue, never an agent process's
        return try writer.write { db in
            try Self.queueProbe(db, provider: provider, model: model, requestedBy: requestedBy, companyId: companyId, now: now)
        }
    }

    static func queueProbe(_ db: Database, provider: String, model: String, requestedBy: String, companyId: String?,
                           now: Date) throws -> String {
        guard !model.isEmpty else { throw WorkError.invalid("a probe names a model") }
        try Self.requireProvider(db, provider)
        if let companyId { try Self.requireCompany(db, companyId) }
        if let queued = try String.fetchOne(db, sql: """
            SELECT id FROM modelProbeRequest WHERE provider = ? AND model = ? AND companyId IS ? AND status = ?
            ORDER BY createdAt, rowid LIMIT 1
            """, arguments: [provider, model, companyId, ModelProbeRequest.Status.queued.rawValue]) { return queued }
        let id = UUID().uuidString.lowercased()
        try db.execute(sql: """
            INSERT INTO modelProbeRequest (id, provider, model, requestedBy, companyId, status, createdAt) VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [id, provider, model, requestedBy, companyId, ModelProbeRequest.Status.queued.rawValue, now])
        return id
    }

    /// The open (queued or running) request for (provider, model, company), or nil.
    public func openProbeRequest(provider: String, model: String, companyId: String?) throws -> ModelProbeRequest? {
        try writer.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM modelProbeRequest WHERE provider = ? AND model = ? AND companyId IS ? AND status IN (?, ?)
                ORDER BY createdAt, rowid LIMIT 1
                """, arguments: [provider, model, companyId, ModelProbeRequest.Status.queued.rawValue,
                                 ModelProbeRequest.Status.running.rawValue]).map(Self.probeRequest)
        }
    }

    /// The first probe back-off step after a failed request, and its ceiling (Task 14's re-queue rule).
    public static let probeBackoffBase: TimeInterval = 3600
    public static let probeBackoffCap: TimeInterval = 24 * 3600

    /// Until when the engine queues no new probe of (provider, model, company): with `n` failed requests in a row (newest first,
    /// counted back to a `done` one or through the owner's own request, which starts the count over),
    /// the newest failure's time + `probeBackoffBase` × 2^(n−1), at most `probeBackoffCap`. Nil when the newest request did not
    /// fail. A request's time is when it was made (the table keeps no finish time; a probe runs minutes after it is queued).
    public func probeBackoff(provider: String, model: String, companyId: String?) throws -> Date? {
        let rows = try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT status, requestedBy, createdAt FROM modelProbeRequest WHERE provider = ? AND model = ? AND companyId IS ?
                ORDER BY createdAt DESC, rowid DESC LIMIT 64
                """, arguments: [provider, model, companyId])
        }
        var failures = 0
        var newest: Date?
        for row in rows {
            guard (row["status"] as String) == ModelProbeRequest.Status.failed.rawValue else { break }
            failures += 1
            if newest == nil { newest = row["createdAt"] }
            if (row["requestedBy"] as String) == "owner" { break }
        }
        guard failures > 0, let newest else { return nil }
        let delay = min(Self.probeBackoffBase * pow(2, Double(min(failures - 1, 16))), Self.probeBackoffCap)
        return newest.addingTimeInterval(delay)
    }

    /// The oldest queued request (a look, no claim: `claimNextQueuedProbe` is what the engine runs).
    public func nextQueuedProbe() throws -> ModelProbeRequest? {
        try writer.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT * FROM modelProbeRequest WHERE status = ? ORDER BY createdAt, rowid LIMIT 1
                """, arguments: [ModelProbeRequest.Status.queued.rawValue]) else { return nil }
            return try Self.probeRequest(row)
        }
    }

    /// Claims the oldest queued request for the engine: `queued` → `running` in one immediate transaction (Ruling 68), so the
    /// engine and the CLI's `--wait`, which both read the table, never see the same request as both queued and running.
    /// Nil when nothing is queued.
    public func claimNextQueuedProbe(skippingCompanies skipped: Set<String> = []) throws -> ModelProbeRequest? {
        var claimed: ModelProbeRequest?
        try writer.writeWithoutTransaction { db in
            try db.inTransaction(.immediate) {
                // Ruling 83: a skipped (taint-held) company's requests stay queued and do not block the younger ones.
                let rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM modelProbeRequest WHERE status = ? ORDER BY createdAt, rowid
                    """, arguments: [ModelProbeRequest.Status.queued.rawValue])
                guard let next = rows.first(where: { row in
                    let companyId: String? = row["companyId"]
                    return companyId.map { !skipped.contains($0) } ?? true
                }) else { return .commit }
                var request = try Self.probeRequest(next)
                try db.execute(sql: "UPDATE modelProbeRequest SET status = ? WHERE id = ? AND status = ?",
                               arguments: [ModelProbeRequest.Status.running.rawValue, request.id, ModelProbeRequest.Status.queued.rawValue])
                guard db.changesCount == 1 else { return .commit }
                request.status = .running
                claimed = request
                return .commit
            }
        }
        return claimed
    }

    /// Every `running` request goes back to `queued` (the engine starting: a run cut by a crash or a kill is not lost, the
    /// pattern of `requeueOrError`). Returns how many.
    public func requeueRunningProbes() throws -> Int {
        try writer.write { db in
            try db.execute(sql: "UPDATE modelProbeRequest SET status = ? WHERE status = ?",
                           arguments: [ModelProbeRequest.Status.queued.rawValue, ModelProbeRequest.Status.running.rawValue])
            return db.changesCount
        }
    }

    /// One request by id, or nil.
    public func probeRequest(id: String) throws -> ModelProbeRequest? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM modelProbeRequest WHERE id = ?", arguments: [id]).map(Self.probeRequest)
        }
    }

    /// Puts a running request back in the queue (the owner's stop cut its probe short: it runs again after the resume).
    /// Returns whether it was running.
    @discardableResult
    public func requeueProbe(id: String) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: "UPDATE modelProbeRequest SET status = ? WHERE id = ? AND status = ?",
                           arguments: [ModelProbeRequest.Status.queued.rawValue, id, ModelProbeRequest.Status.running.rawValue])
            return db.changesCount > 0
        }
    }

    /// Finishes an open (queued or running) request. Refused: `.queued`/`.running`, an unknown request, one already finished.
    public func finishProbeRequest(id: String, status: ModelProbeRequest.Status) throws {
        guard !status.isOpen else { throw WorkError.invalid("a probe request finishes done or failed") }
        try writer.write { db in
            guard let current = try String.fetchOne(db, sql: "SELECT status FROM modelProbeRequest WHERE id = ?", arguments: [id]) else {
                throw WorkError.notFound("no such probe request")
            }
            guard ModelProbeRequest.Status(rawValue: current)?.isOpen == true else { throw WorkError.conflict("the probe request is already \(current)") }
            try db.execute(sql: "UPDATE modelProbeRequest SET status = ? WHERE id = ?", arguments: [status.rawValue, id])
        }
    }

    /// Every open (queued or running) request, oldest first (`brahma providers`' PROBES section).
    public func openProbeRequests() throws -> [ModelProbeRequest] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM modelProbeRequest WHERE status IN (?, ?) ORDER BY createdAt, rowid
                """, arguments: [ModelProbeRequest.Status.queued.rawValue, ModelProbeRequest.Status.running.rawValue]).map(Self.probeRequest)
        }
    }

    /// T16 follow-up (Ruling 85): why the engine holds the model probes' smoke canary now (`ModelProbe.smokeCanaryHeld`), or nil.
    /// `brahma providers probe --wait` stops waiting with it.
    public func modelProbeBlocked() throws -> String? {
        try writer.read { db in try String.fetchOne(db, sql: "SELECT modelProbeBlocked FROM ownerSettings WHERE id = 1") }
    }

    /// The engine's reading (nil: not held). A new reason (`text` set and `notify`) also posts ONE owner-wide notice in the same
    /// transaction, so a reason is never recorded without its notice.
    public func setModelProbeBlocked(_ text: String?, notify: Bool = false, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET modelProbeBlocked = ? WHERE id = 1", arguments: [text])
            if let text, notify {
                try self.notifyOwner(db: db, companyId: nil, kind: .system, urgency: .normal, title: ModelProbe.smokeCanaryHeldTitle, body: text,
                                now: now)
            }
        }
    }

    // MARK: Doctor (Plan X1 Task 17)

    /// The running engine's gateway as it recorded it (nil: no engine, or one that recorded nothing yet).
    public func gatewayStatus() throws -> GatewayStatus? {
        try writer.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT gatewayPort, gatewayProblem FROM ownerSettings WHERE id = 1") else { return nil }
            if let port = row["gatewayPort"] as Int? { return .listening(port: port) }
            if let problem = row["gatewayProblem"] as String? { return .notRunning(problem) }
            return nil
        }
    }

    /// The engine's record of its gateway: set at its start, cleared (nil) at its shutdown.
    public func setGatewayStatus(_ status: GatewayStatus?) throws {
        try ProcessRole.refuseInAgentProcess()
        var port: Int?, problem: String?
        switch status {
        case .listening(let p)?: port = p
        case .notRunning(let why)?: problem = why
        case nil: break
        }
        try writer.write { db in
            try Store.ensureOwnerSettings(db)
            try db.execute(sql: "UPDATE ownerSettings SET gatewayPort = ?, gatewayProblem = ? WHERE id = 1", arguments: [port, problem])
        }
    }

    /// The gateway refused `provider/model` as unpriced at `at` (the latest refusal per model is kept).
    public func recordUnpricedRefusal(provider: String, model: String, at: Date) throws {
        try ProcessRole.refuseInAgentProcess()  // T17 fix round 1: the engine's record, never an agent's (Ruling C6-4)
        try writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO gatewayUnpriced (provider, model, at) VALUES (?, ?, ?)", arguments: [provider, model, at])
        }
    }

    /// Every (provider, model) the gateway refused as unpriced at or after `since`, sorted.
    public func unpricedRefusals(since: Date) throws -> [(provider: String, model: String)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT provider, model FROM gatewayUnpriced WHERE at >= ? ORDER BY provider, model", arguments: [since])
                .map { (provider: $0["provider"] as String, model: $0["model"] as String) }
        }
    }

    /// The distinct (provider, init model) of the gateway turns started at or after `since` whose `claude` reported a model at
    /// init, sorted.
    public func gatewayTurnInitModels(since: Date) throws -> [(provider: String, model: String)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT COALESCE(provider, ?) AS provider, initModel FROM turn
                WHERE authRoute = ? AND initModel IS NOT NULL AND startedAt >= ? ORDER BY 1, 2
                """, arguments: [LaunchAuth.anthropic, AuthRoute.gateway.rawValue, since])
                .map { (provider: $0["provider"] as String, model: $0["initModel"] as String) }
        }
    }

    /// Every probe record, by provider, model, then newest first (`brahma providers`' PROBES section).
    public func probeRecords() throws -> [ModelProbeRecord] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM modelProbe ORDER BY provider, model, probedAt DESC").map(Self.probeRecord)
        }
    }

    private static func probeRequest(_ row: Row) throws -> ModelProbeRequest {
        guard let status = ModelProbeRequest.Status(rawValue: row["status"]) else {
            throw WorkError.invalid("unreadable probe request status \(row["status"] as String)")
        }
        return ModelProbeRequest(id: row["id"], provider: row["provider"], model: row["model"], requestedBy: row["requestedBy"],
                                 companyId: row["companyId"], status: status, createdAt: row["createdAt"])
    }

    private static func probeRecord(_ row: Row) throws -> ModelProbeRecord {
        guard let level = ModelProbeLevel(rawValue: row["level"]) else {
            throw WorkError.invalid("unreadable probe level \(row["level"] as String)")
        }
        let steps = try JSONDecoder().decode([ProbeStepResult].self, from: Data((row["steps"] as String).utf8))
        return ModelProbeRecord(provider: row["provider"], model: row["model"], adapterVersion: row["adapterVersion"],
                                cliVersion: row["cliVersion"], level: level, steps: steps, declaredContext: row["declaredContext"],
                                probedAt: row["probedAt"])
    }

    // MARK: Prices

    /// The owner's price rows, by provider and model.
    public func priceRows() throws -> [PriceRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM priceRow ORDER BY provider, model").map {
                PriceRow(provider: $0["provider"], model: $0["model"], inPerMTok: $0["inPerMTok"], outPerMTok: $0["outPerMTok"],
                         cacheReadPerMTok: $0["cacheReadPerMTok"], cacheWritePerMTok: $0["cacheWritePerMTok"], setBy: $0["setBy"])
            }
        }
    }

    /// Sets (or replaces) the owner's price for one model. Refused: an empty provider, model or author, and any price
    /// `PriceBook.refusal(for:)` refuses (negative, non-finite or zero: the price book's one rule, Plan X1 Task 6).
    public func setPriceRow(_ p: PriceRow) throws {
        try ProcessRole.refuseInAgentProcess()  // Ruling C6-4: never from an agent process
        guard !p.provider.isEmpty, !p.model.isEmpty, !p.setBy.isEmpty else { throw WorkError.invalid("a price names its provider, model and author") }
        if let why = PriceBook.refusal(for: p) { throw WorkError.invalid(why) }
        try writer.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO priceRow (provider, model, inPerMTok, outPerMTok, cacheReadPerMTok, cacheWritePerMTok, setBy)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [p.provider, p.model, p.inPerMTok, p.outPerMTok, p.cacheReadPerMTok, p.cacheWritePerMTok, p.setBy])
        }
    }

    // MARK: Helpers

    private static func requireCompany(_ db: Database, _ companyId: String) throws {
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM company WHERE id = ?", arguments: [companyId]) != nil else {
            throw WorkError.notFound("no such company")
        }
    }

    private static func requireProvider(_ db: Database, _ id: String) throws {
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM provider WHERE id = ?", arguments: [id]) != nil else {
            throw WorkError.notFound("no such provider: \(id)")
        }
    }

    private static func provider(from row: Row) throws -> Provider {
        let text: String = row["baseURL"]
        guard let url = URL(string: text) else { throw WorkError.invalid("unreadable base URL for provider \(row["id"] as String)") }
        return Provider(id: row["id"], adapter: row["adapter"], baseURL: url, host: row["host"], keySecret: row["keySecret"],
                        lan: row["lan"], builtin: row["builtin"], createdAt: row["createdAt"])
    }
}
