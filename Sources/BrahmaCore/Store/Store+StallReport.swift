import Foundation
import GRDB

extension Store {
    /// Why this company has little or nothing running, read in one transaction. `memory` is the orchestrator's own reading
    /// (a CLI process has none).
    public func stallReport(companyId: String, now: Date = Store.now(), memory: MemoryPressure = .normal) throws -> StallReport {
        // Plan X1 Task 14 (fix round 1): a fallback company whose subscription is closed runs on its key while its anthropic caps
        // are open — the subscription's gate and pace are not what holds it then (as the usage step decides).
        let onKey = try fallbackOnKey(companyId: companyId, now: now)
        // Plan X1 Task 15: the usage step's view under the pacing preset (its threshold, reserve and burst).
        let preset = activePacing()
        let weeklyShare = weeklyShare()
        let input = try writer.read { db -> StallInput in
            guard let company = try Company.fetchOne(db, key: companyId) else { throw StoreError.notFound }
            var input = StallInput()
            let active = try Store.activeNow(db: db, companyId: companyId)
            let live = try Agent.filter(Column("companyId") == companyId && Column("state") != AgentState.killed.rawValue).fetchAll(db)
            input.running = live.filter { $0.state == .running }.count
            for a in live { input.stateCounts[a.state.rawValue, default: 0] += 1 }
            input.companyPaused = company.status == .paused
            input.stoppedSince = try Store.engineStopped(db)?.since
            if let hold = try EngineHold.fetchOne(db, key: 1) {
                input.hold = StallHold(reason: hold.reason.rawValue, detail: hold.detail, since: hold.since)
            }
            input.memory = memory
            if let json = try String.fetchOne(db, sql: "SELECT report FROM engineProbe WHERE id = 1"),
               let report = try? JSONDecoder().decode(DoctorReport.self, from: Data(json.utf8)), !report.ok {
                input.doctorOk = false
                input.doctorDetail = report.items.first { $0.status == .fail }.map { "\($0.name): \($0.detail)" } ?? "failed"
            }
            let info = try Store.latestRateLimit(db: db)
            input.usage = UsageGate.evaluateFiveHour(info, mode: company.usageMode, now: now, threshold: preset.fiveHourThreshold(company.usageMode))
            input.overageAllowed = info.map { $0.overageStatus == "allowed" || $0.isUsingOverage } ?? false
            input.pace = UsageGate.pace(info, reserve: preset.reserve(today: company.ownerReserve ?? (1 - weeklyShare)), now: now,
                                        burst: preset.weeklyBurst)
            // Plan X1 Task 14: an api-key company never waits on the subscription (its caps are said below).
            if company.billingMode == .apiKey || onKey { input.usage = .open; input.pace = nil; input.overageAllowed = false }

            var groups: [String: Int] = [:]
            for a in live where a.state == .blocked {
                // A read that fails fails the report, as before the shared helper.
                if let target = try StallExplainer.blockerTarget(a.blocker, ownerWord: "you",
                                                                  handle: { id in try Agent.fetchOne(db, key: id)?.name }) {
                    groups[target, default: 0] += 1
                }
            }
            input.blockerGroups = groups.map { StallBlockerGroup(target: $0.key, count: $0.value) }
            let waiting = try Store.ownerAskWait(db, companyId: companyId)
            input.ownerAskCount = waiting.count
            input.oldestOwnerAsk = waiting.oldest ?? 0
            for row in try DeadlockRecord.filter(Column("companyId") == companyId && Column("resolvedAt") == nil)
                .order(Column("id")).fetchAll(db) {
                input.deadlocks.append(try row.memberIds.map { try Agent.fetchOne(db, key: $0)?.name ?? "?" })
            }
            let ready = try WorkItem.filter(Column("companyId") == companyId
                                            && Column("status") == WorkItemStatus.ready.rawValue).order(Column("number")).fetchAll(db)
            input.readyItems = ready.count
            for item in ready {
                // Only the path rules: a Ready item the dispatch pass skips because another one is still in progress or in review.
                if let why = try pathRefusal(db, item: item) {
                    input.readyHeldBack += 1
                    if input.readyHeldBackExample == nil { input.readyHeldBackExample = why }
                }
            }
            let leased = Set(try String.fetchAll(db, sql: "SELECT agentId FROM workLease WHERE companyId = ?", arguments: [companyId]))
            input.idleAgents = live.filter { ($0.state == .ready || $0.state == .sleeping) && !$0.paused && !leased.contains($0.id) }.count
            let blocked = try WorkItem.filter(Column("companyId") == companyId
                                              && Column("status") == WorkItemStatus.blocked.rawValue).fetchAll(db)
            let long = blocked.compactMap { item in item.blockedSinceActive.map { (item, active - $0) } }
                .filter { $0.1 >= Liveness.blockedLong }
            input.longBlockedCount = long.count
            if let oldest = long.max(by: { $0.1 < $1.1 }) { input.oldestBlockedKey = oldest.0.key; input.oldestBlockedAge = oldest.1 }
            return input
        }
        var report = StallExplainer.explain(input, timeZone: ownerTimeZone(), now: now)
        // Plan X1 Task 15: a closed daily share (conservative pacing), in plain words, first among the usage reasons.
        // The persisted closure the engine made (Ruling 77): named even while the latest reading has no weekly figure.
        if let company = try company(id: companyId),
           let text = dailyShareDisplay(company, preset: preset, now: now).text(formatTime: { formatTime($0) }) {
            report.reasons.insert(text, at: 0)
        }
        // Ruling 80: the unattended hold the engine applies (the owner away, a subscription company without the opt-in), first.
        if let company = try company(id: companyId), let text = unattendedHoldText(company) { report.reasons.insert(text, at: 0) }
        // Round-1 re-review: the preset's turn ceiling, when it is full and this company runs nothing.
        if let ceiling = preset.concurrency, input.running == 0 {
            let total = try writer.read { db in
                try Agent.filter(Column("state") == AgentState.running.rawValue).fetchCount(db)
            }
            if total >= ceiling {
                report.reasons.append("pacing \(preset.name.rawValue): at most \(ceiling) turns at once across all companies (\(total) running)")
            }
        }
        // Plan X1 Task 14: billing — the provider policy, and every reached cap (`<provider> daily cap reached ($x of $y); resets
        // <time>`), a usage closure of the company's gateway turns.
        report.reasons.append(contentsOf: try billingReasons(companyId: companyId, now: now))
        // Plan X8 Task 4: a pull request that waits on GitHub (a failing check, a review) or is held says why.
        report.reasons.append(contentsOf: try prWaitLines(companyId: companyId))
        // Task 14u (F9): an approved Ultra run that has not started says why.
        let waiting = (try? writer.read { db in try itemsWaitingForUltra(db: db, companyId: companyId) }) ?? []
        if !waiting.isEmpty {
            let why = ultraStatus(companyId: companyId, fingerprint: nil, now: now)
            if !why.isEmpty { report.reasons.append("Ultra for \(waiting.joined(separator: ", ")) waits: \(why.joined(separator: "; "))") }
        }
        // Plan X1 Task 17: each waiting agent's gateway reason (its route's model, the route's caps, api-key's anthropic caps). Last
        // (T17 fix round 1): `brahma status` prints the first reason, so every state that had one before keeps it first.
        report.reasons.append(contentsOf: try gatewayWaitReasons(companyId: companyId, now: now))
        return report
    }

    /// The asks waiting for the owner, and how long the oldest has: company-active seconds since it reached the owner
    /// (`statusSinceActive`), so a paused company, an engine hold or a closed app never ages it, and time spent with the
    /// company's own approvers first is not the owner's. The one definition: the WHY bar (`stallReport`) and the Results'
    /// Approvals (`OutcomeSummary`) both read it.
    static func ownerAskWait(_ db: Database, companyId: String) throws -> (count: Int, oldest: TimeInterval?) {
        let row = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS n, MIN(statusSinceActive) AS since FROM ask WHERE companyId = ? AND status = 'pendingOwner'
            """, arguments: [companyId])
        guard let since: Double = row?["since"] else { return (row?["n"] ?? 0, nil) }
        return (row?["n"] ?? 0, max(0, try Store.activeNow(db: db, companyId: companyId) - since))
    }

    /// Whether a fallback company runs on its key now: its subscription closed (the five-hour gate, or the provider policy off)
    /// and its anthropic caps open (`Orchestrator.billingStep`'s `gatewayOpen`).
    func fallbackOnKey(companyId: String, now: Date) throws -> Bool {
        guard let company = try company(id: companyId), company.billingMode == .fallback else { return false }
        let allowed = try subscriptionAllowed()
        let fiveHour = UsageGate.evaluateFiveHour(try latestRateLimit(), mode: company.usageMode, now: now,
                                                  threshold: activePacing().fiveHourThreshold(company.usageMode))
        guard !allowed || fiveHour != .open else { return false }
        return try providerSpendState(companyId: companyId, provider: LaunchAuth.anthropic, now: now) == .open
    }

    /// The billing lines of `brahma why`: the provider policy when it holds the company's subscription turns, and each provider
    /// whose cap the company reached.
    func billingReasons(companyId: String, now: Date) throws -> [String] {
        guard let company = try company(id: companyId) else { return [] }
        var reasons: [String] = []
        if company.billingMode != .apiKey, try !subscriptionAllowed() {
            reasons.append(LaunchAuth.policyOff + " (brahma settings provider-policy subscription on)")
        }
        for p in try providers() where try providerCaps(companyId: companyId, provider: p.id) != nil {
            let state = try providerSpendState(companyId: companyId, provider: p.id, now: now)
            guard state.resetsAt != nil, let text = state.reason(provider: p.id, companySlug: company.slug, timeZone: ownerTimeZone()) else { continue }
            reasons.append(text)
        }
        return reasons
    }

    /// `brahma why`'s per-agent gateway lines (`GatewayStall`): every agent of the company that waits — ready, or blocked by a
    /// usage limit or a refused launch's retry — and whose gateway route, caps or billing holds it. The probe record named is
    /// the newest current one for (provider, model) (the engine's version key is not known here).
    func gatewayWaitReasons(companyId: String, now: Date) throws -> [String] {
        guard let company = try company(id: companyId) else { return [] }
        let routes = try self.routes(companyId: companyId)
        let agents = try writer.read { db in
            try Agent.filter(Column("companyId") == companyId && Column("state") != AgentState.killed.rawValue).order(Column("name")).fetchAll(db)
        }.filter { a in
            switch (a.state, a.blocker) {
            case (.ready, _), (.blocked, .usageLimit?), (.blocked, .retry?): return true
            default: return false
            }
        }
        guard !agents.isEmpty, !routes.isEmpty || company.billingMode == .apiKey else { return [] }
        var spend: [String: ProviderSpendState] = [:]
        for p in Set(routes.map(\.provider)).union([LaunchAuth.anthropic]) {
            spend[p] = try providerSpendState(companyId: companyId, provider: p, now: now)
        }
        var records: [String: ModelProbeRecord] = [:]
        for r in try probeRecords() where r.isCurrent(now: now) {
            let key = PriceBook.key(provider: r.provider, model: r.model)
            if records[key].map({ $0.probedAt < r.probedAt }) ?? true { records[key] = r }
        }
        let book = PriceBook(owner: try priceRows())
        let known = spend, probes = records
        let inputs = GatewayStall.Inputs(company: company, routes: routes, spend: { known[$0] ?? .unknownProvider },
                                         probe: { probes[PriceBook.key(provider: $0, model: $1)] },
                                         priced: { book.price(provider: $0, model: $1) != nil }, timeZone: ownerTimeZone())
        return agents.compactMap { GatewayStall.line(agent: $0, inputs) }
    }
}
