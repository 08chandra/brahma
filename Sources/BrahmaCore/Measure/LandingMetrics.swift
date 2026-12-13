import Foundation
import GRDB

/// Plan X6a Task 3: green-main, first-pass and queue health over the window's landings (docs/measure/metrics.md), plus the
/// PR first-push CI pass rate (Plan X8 Task 11, Ruling X8-56). Read-only, company-scoped.
enum LandingMetrics {
    /// One move of `main` by the merge queue in the window.
    struct Landing: Equatable {
        var batchId: String
        var number: Int
        var base: String?
        var landCommit: String
        var at: Date
        /// Request ids of the batch, in order.
        var requestIds: [String]
        /// requestId → candidate commit.
        var candidates: [String: String]
        /// The landed requests that are `merged`, in batch order.
        var landed: [LandedRequest]
    }

    struct LandedRequest: Equatable {
        var requestId: String
        var itemId: String
        var key: String
        var enqueuedAt: Date?
        var mergedCommit: String?
    }

    /// The batch steps at which `main` has moved (a batch at `checked` has its `landCommit` but has not landed).
    static let landedSteps = ["landed", "recorded", "cleaned", "done"]

    /// The company's landings in the window, by landing time: a batch with `landCommit` at a landed step and at least one landed
    /// request that is `merged` (Task 0's definition).
    static func landings(_ db: Database, companyId: String, window: MeasureWindow) throws -> [Landing] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, number, base, landCommit, COALESCE(finishedAt, updatedAt) AS at, requestIds, candidates, landedIds
            FROM mergeBatch
            WHERE companyId = ? AND landCommit IS NOT NULL AND step IN ('landed', 'recorded', 'cleaned', 'done')
              AND COALESCE(finishedAt, updatedAt) >= ? AND COALESCE(finishedAt, updatedAt) <= ?
            ORDER BY COALESCE(finishedAt, updatedAt), number
            """, arguments: [companyId, window.since, window.until])
        var out: [Landing] = []
        for row in rows {
            let requestIds = try decode([String].self, row["requestIds"])
            let landedIds = try decode([String].self, row["landedIds"])
            let candidates = try decode([String: String].self, row["candidates"])
            let merged = try Row.fetchAll(db, sql: """
                SELECT r.id, r.itemId, w.key, r.enqueuedAt, r.mergedCommit FROM mergeRequest r JOIN workItem w ON w.id = r.itemId
                WHERE r.companyId = ? AND r.status = 'merged' AND r.id IN (SELECT value FROM json_each(?))
                """, arguments: [companyId, row["landedIds"] as String? ?? "[]"])
            let byId = Dictionary(merged.map { ($0["id"] as String, $0) }, uniquingKeysWith: { a, _ in a })
            let landed = landedIds.compactMap { id -> LandedRequest? in
                guard let r = byId[id] else { return nil }
                return LandedRequest(requestId: id, itemId: r["itemId"], key: r["key"], enqueuedAt: r["enqueuedAt"], mergedCommit: r["mergedCommit"])
            }
            guard !landed.isEmpty, let at: Date = row["at"], let landCommit: String = row["landCommit"] else { continue }
            out.append(Landing(batchId: row["id"], number: row["number"], base: row["base"], landCommit: landCommit, at: at,
                               requestIds: requestIds, candidates: candidates, landed: landed))
        }
        return out
    }

    static func decode<T: Decodable>(_ type: T.Type, _ text: String?) throws -> T {
        try JSONDecoder().decode(T.self, from: Data((text ?? "null").utf8))
    }

    // MARK: green-main

    static func greenMain(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let label = Measure.label(.greenMain)
        let hasSmoke = try Bool.fetchOne(db, sql: "SELECT smokeCheck IS NOT NULL FROM company WHERE id = ?", arguments: [companyId]) == true
        var measured = 0, green = 0, unmeasured = 0, beforeSmoke = 0
        var detail: [MetricValue] = []
        // X6a re-review minor 5 and the final fix wave: a landing from before the smoke check was set had no smoke to run. Only
        // that is waived ("no merge smoke run", "not finished"); its main run is judged like any other, and a failed or
        // errored merge smoke still keeps it from green.
        let smokeSince = hasSmoke ? try Store.smokeCheckSetAt(db, companyId: companyId) : nil
        for landing in try landings(db, companyId: companyId, window: window) {
            // X6a final review MUST 2: a merge smoke that failed or errored on the landed commit is a red main, whatever the
            // smoke check says now (changed, cleared, or set after the landing): never green and never left out.
            let verdict = try smokeVerdict(db, companyId: companyId, commit: landing.landCommit)
            let red = verdict == Self.smokeFailed || verdict == Self.smokeError
            let smokeWaived = !red && smokeSince.map { landing.at < $0 } == true
            let runs = try Row.fetchAll(db, sql: """
                SELECT status, attempt, flaky FROM mergeRun WHERE companyId = ? AND batchId = ? AND kind = 'main' AND candidateCommit = ?
                """, arguments: [companyId, landing.batchId, landing.landCommit])
            guard !runs.isEmpty || red else { unmeasured += 1; continue }
            measured += 1
            if smokeWaived { beforeSmoke += 1 }
            var why: [String] = []
            let firstPassed = runs.contains { ($0["attempt"] as Int) == 1 && ($0["status"] as String?) == "passed" && !($0["flaky"] as Bool) }
            if runs.isEmpty {
                why.append("no main check run")
            } else if runs.contains(where: { $0["flaky"] as Bool }) { why.append("main check flaky") } else if !firstPassed {
                why.append(runs.contains { ($0["attempt"] as Int) > 1 } ? "main check passed only on a retry" : "main check did not pass")
            }
            if red || (hasSmoke && !smokeWaived), let verdict { why.append(verdict) }
            if why.isEmpty { green += 1 } else { detail.append(.note(.greenMain, "M-\(landing.number)", why.joined(separator: "; "))) }
        }
        var basis = "landings in the window with a main check run on the landed candidate"
        if unmeasured > 0 { basis += "; \(unmeasured) landing\(unmeasured == 1 ? "" : "s") without a main check run excluded" }
        if hasSmoke { basis += "; a merge smoke that failed, errored, did not finish or never ran is not green" }
        basis += "; a landing whose merge smoke failed or errored is never green and never excluded, whatever the smoke check is now"
        if beforeSmoke > 0 {
            basis += "; \(beforeSmoke) landing\(beforeSmoke == 1 ? "" : "s") from before the smoke check was set judged on the main run only"
        }
        if hasSmoke, smokeSince == nil { basis += "; the time the smoke check was set is not recorded (set before Plan X6a)" }
        if !hasSmoke { basis += "; no smoke check configured (main run only)" }
        basis += try prModeNote(db, companyId: companyId)
        return .rate(.greenMain, label, numerator: Double(green), denominator: Double(measured), basis: basis, detail: detail)
    }

    /// A red merge smoke: never green, never excluded (X6a final review MUST 2).
    static let smokeFailed = "merge smoke failed", smokeError = "merge smoke error"

    /// Why the landed commit's merge smoke keeps the landing from green, nil when it passed (fix round 2). Only a pass with no
    /// failed or errored run beside it is green: an error, a run not finished and no run at all are each not green, never
    /// counted as a pass.
    static func smokeVerdict(_ db: Database, companyId: String, commit: String) throws -> String? {
        let statuses = Set(try String.fetchAll(db, sql: """
            SELECT status FROM mainSmokeRun WHERE companyId = ? AND reason = 'merge' AND "commit" = ?
            """, arguments: [companyId, commit]))
        if statuses.contains(MainSmokeStatus.failed.rawValue) { return smokeFailed }
        if statuses.contains(MainSmokeStatus.error.rawValue) { return smokeError }
        if statuses.contains(MainSmokeStatus.passed.rawValue) { return nil }
        if statuses.isEmpty { return "no merge smoke run" }
        return "merge smoke not finished"
    }

    /// Fix round 2: in PR mode the batch is done, and dated, when the engine hands the pull request off; GitHub merges it later.
    /// The landing-based rows say so whenever the company lands through pull requests or has done so.
    static func prModeNote(_ db: Database, companyId: String) throws -> String {
        let pr = try Bool.fetchOne(db, sql: """
            SELECT landing = ? OR EXISTS (SELECT 1 FROM prLanding WHERE companyId = ?) FROM company WHERE id = ?
            """, arguments: [LandingMode.pr.rawValue, companyId, companyId])
        return pr == true ? "; PR-mode landings are dated at hand-off" : ""
    }

    // MARK: first-pass

    static func firstPass(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        let items = try landings(db, companyId: companyId, window: window).flatMap { $0.landed.map(\.itemId) }
        var passed = 0, counted = 0
        for itemId in Set(items) {
            guard let first = try Bool.fetchOne(db, sql: "SELECT firstPass FROM itemFact WHERE companyId = ? AND itemId = ?",
                                                arguments: [companyId, itemId]) else { continue }
            counted += 1
            if first { passed += 1 }
        }
        let missing = Set(items).count - counted
        var basis = "landed items in the window: no check failure and no review rejection (itemFact.firstPass)"
        if missing > 0 { basis += "; \(missing) landed item\(missing == 1 ? "" : "s") without outcome facts excluded" }
        basis += try prModeNote(db, companyId: companyId)
        return .rate(.firstPass, Measure.label(.firstPass), numerator: Double(passed), denominator: Double(counted), basis: basis)
    }

    // MARK: queue health

    static func queueHealth(_ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        var durations: [Double] = []
        for landing in try landings(db, companyId: companyId, window: window) {
            for r in landing.landed { if let queued = r.enqueuedAt { durations.append(max(0, landing.at.timeIntervalSince(queued))) } }
        }
        let n = durations.count
        let (median, p95) = (Self.median(durations), Self.percentile(durations, 0.95))
        let basis = "approval (enqueuedAt) to land, wall seconds: companyActivity keeps no per-time history"
            + (try prModeNote(db, companyId: companyId))
        let isolations = try Int.fetchOne(db, sql: """
            SELECT count(*) FROM mergeBatch b, json_each(b.requestIds) r
            WHERE b.companyId = ? AND json_array_length(b.requestIds) >= 2
              AND COALESCE(b.finishedAt, b.updatedAt) >= ? AND COALESCE(b.finishedAt, b.updatedAt) <= ?
              AND r.value NOT IN (SELECT value FROM json_each(b.landedIds))
              AND EXISTS (SELECT 1 FROM mergeRun m WHERE m.companyId = b.companyId AND m.batchId = b.id AND m.requestId = r.value
                          AND m.status = 'failed')
            """, arguments: [companyId, window.since, window.until]) ?? 0
        let finished = ["passed", "failed", "timedOut", "inconclusive"]
        let flake = try Row.fetchOne(db, sql: """
            SELECT count(*) AS runs, COALESCE(SUM(flaky), 0) AS flaky FROM (
                SELECT flaky FROM mergeRun WHERE companyId = ? AND status IN (?, ?, ?, ?) AND finishedAt >= ? AND finishedAt <= ?
                UNION ALL
                SELECT flaky FROM verificationRun WHERE companyId = ? AND status IN (?, ?, ?, ?) AND finishedAt >= ? AND finishedAt <= ?)
            """, arguments: StatementArguments(Self.flakeArguments(companyId, finished, window)))
        let runs: Int = flake?["runs"] ?? 0, flaky: Int = flake?["flaky"] ?? 0
        let detail: [MetricValue] = [
            .seconds(.queueHealth, "median approval to land", median, n: n, basis: basis),
            .seconds(.queueHealth, "p95 approval to land", p95, n: n, basis: basis + "; nearest rank"),
            .count(.queueHealth, "bisect isolations", isolations,
                   basis: "requests of a batch of 2 or more isolated by a failed check and not landed"),
            .rate(.queueHealth, "flake rate", numerator: Double(flaky), denominator: Double(runs),
                  basis: "flaky runs over finished mergeRun and verificationRun runs in the window"),
        ]
        return .seconds(.queueHealth, Measure.label(.queueHealth), median, n: n, basis: "median " + basis, detail: detail)
    }

    static func flakeArguments(_ companyId: String, _ statuses: [String], _ window: MeasureWindow) -> [any DatabaseValueConvertible] {
        let one: [any DatabaseValueConvertible] = [companyId] + statuses.map { $0 as any DatabaseValueConvertible } + [window.since, window.until]
        return one + one
    }

    static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted(), mid = s.count / 2
        return s.count % 2 == 0 ? (s[mid - 1] + s[mid]) / 2 : s[mid]
    }

    /// Nearest rank: the smallest value with at least `p` of the values at or below it.
    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let rank = Int((p * Double(s.count)).rounded(.up))
        return s[min(max(rank, 1), s.count) - 1]
    }

    // MARK: PR first-push CI pass rate (X8)

    static func prFirstPushPassRate(_ db: Database, companyId: String) throws -> MetricValue {
        let label = Measure.label(.prFirstPushPassRate)
        let row = try Row.fetchOne(db, sql: """
            SELECT COALESCE(SUM(firstPushPassed), 0) AS passed, COALESCE(SUM(firstPushFailed), 0) AS failed FROM prLanding WHERE companyId = ?
            """, arguments: [companyId])
        let passed: Int = row?["passed"] ?? 0, failed: Int = row?["failed"] ?? 0
        let landing = try String.fetchOne(db, sql: "SELECT landing FROM company WHERE id = ?", arguments: [companyId])
        if passed + failed == 0, landing != LandingMode.pr.rawValue {
            return .notApplicable(.prFirstPushPassRate, label, "the company lands locally, not through pull requests")
        }
        return .rate(.prFirstPushPassRate, label, numerator: Double(passed), denominator: Double(passed + failed),
                     basis: "PR landings with a judged first push, all time (prLanding keeps no judged-at time)", target: 0.9)
    }
}
