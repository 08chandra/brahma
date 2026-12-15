import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a: store-only builders for `measure` tests (companies, items, landings, runs, facts, events, audits). Every row is
/// written with plain SQL at fixed times, so a test states exactly the history it measures. No git, no process.
final class MeasureFixtures: @unchecked Sendable {
    let store: Store
    /// A fixed "now" for windows: 2026-06-30 12:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_782_820_800)
    static let day: TimeInterval = 86_400
    private var counter = 0
    private var numbers: [String: Int] = [:]

    init(store: Store? = nil) throws { self.store = try store ?? Store.inMemory() }

    static func at(daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * day) }
    /// The last 28 days before `now`.
    static var window: MeasureWindow { MeasureWindow(since: at(daysAgo: 28), until: now) }

    /// Sets when links began (the record `vX6a-measure` writes), so the fixture's past counts as linked history.
    func linksSince(_ date: Date) throws {
        try exec("UPDATE measureMeta SET value = ? WHERE key = 'linksSince'", [String(date.timeIntervalSince1970)])
    }

    func exec(_ sql: String, _ args: StatementArguments = []) throws {
        try store.writer.write { try $0.execute(sql: sql, arguments: args) }
    }

    /// A deterministic 40-hex commit id.
    func sha() -> String {
        counter += 1
        return String(format: "%040x", counter)
    }

    private func next(_ scope: String) -> Int {
        numbers[scope, default: 0] += 1
        return numbers[scope] ?? 1
    }

    @discardableResult
    func company(_ name: String, createdAt: Date = at(daysAgo: 400), mainCheck: String? = "make check", smokeCheck: String? = nil)
        throws -> String {
        let id = "co-\(name.lowercased())"
        try exec("""
            INSERT INTO company (id, name, slug, goal, workspacePath, status, usageMode, priorityWeight, createdAt, mainCheck, smokeCheck)
            VALUES (?, ?, ?, 'g', ?, 'running', 'balanced', 1, ?, ?, ?)
            """, [id, name, name.lowercased(), "/nonexistent/\(name.lowercased())", createdAt, try mainCheck.map(Self.check),
                  try smokeCheck.map(Self.check)])
        return id
    }

    /// A check as the company row stores it (JSON).
    static func check(_ command: String) throws -> String {
        String(decoding: try JSONEncoder().encode(CheckSpec(command: command)), as: UTF8.self)
    }

    struct Item { let id: String; let key: String }

    @discardableResult
    func item(_ companyId: String, type: String = "task", at: Date = at(daysAgo: 30)) throws -> Item {
        let n = next("item:\(companyId)")
        let prefix = companyId.replacingOccurrences(of: "co-", with: "").uppercased()
        let item = Item(id: "\(companyId)-item-\(n)", key: "\(prefix)-\(n)")
        try exec("""
            INSERT INTO workItem (id, companyId, number, key, type, title, status, authorId, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, ?, 'ready', 'system', ?, ?)
            """, [item.id, companyId, n, item.key, type, "Item \(n)", at, at])
        return item
    }

    /// How a landing's main check went on the landed candidate.
    enum MainRun { case none, passed, passedOnRetry, failedFirstThenNothing }

    struct Landing {
        let batchId: String
        let number: Int
        let landCommit: String
        let base: String
        let requestIds: [String]
        let landed: [Item]
    }

    /// One landing: a batch of `items` (all landed unless `notLanded` names some), its main run(s) and, when given, its merge
    /// smoke. `enqueued` gives each request's `enqueuedAt` (default: one hour before the landing).
    @discardableResult
    func land(_ companyId: String, _ items: [Item], at: Date, mainRun: MainRun = .passed, smoke: String? = nil,
              enqueued: [Date]? = nil, notLanded: Set<String> = [], chain: (base: String, candidates: [String])? = nil) throws -> Landing {
        let n = next("batch:\(companyId)")
        let batchId = "\(companyId)-batch-\(n)"
        let base = chain?.base ?? sha()
        var requestIds: [String] = [], candidates: [String: String] = [:], landedIds: [String] = [], landed: [Item] = []
        var landCommit = base
        for (index, item) in items.enumerated() {
            let r = next("request:\(companyId)")
            let requestId = "\(companyId)-request-\(r)"
            let candidate = chain?.candidates[index] ?? sha()
            requestIds.append(requestId)
            candidates[requestId] = candidate
            let isLanded = !notLanded.contains(item.id)
            if isLanded { landedIds.append(requestId); landed.append(item); landCommit = candidate }
            let queued = enqueued?[index] ?? at.addingTimeInterval(-3600)
            try exec("""
                INSERT INTO mergeRequest (id, companyId, itemId, number, status, headCommit, baseCommit, candidateCommit, mergedCommit,
                batchId, enqueuedAt, startedAt, finishedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [requestId, companyId, item.id, r, isLanded ? "merged" : "bounced", sha(), base, candidate,
                      isLanded ? candidate : nil, batchId, queued, queued, at])
            if isLanded {
                try exec("UPDATE workItem SET status = 'done', mergedCommit = ?, baseCommit = ?, doneAt = ? WHERE id = ?",
                         [candidate, base, at, item.id])
            }
        }
        let json: (Any) throws -> String = { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }
        try exec("""
            INSERT INTO mergeBatch (id, companyId, number, base, step, requestIds, candidates, landCommit, landedIds, startedAt, updatedAt, finishedAt)
            VALUES (?, ?, ?, ?, 'done', ?, ?, ?, ?, ?, ?, ?)
            """, [batchId, companyId, n, base, try json(requestIds), try json(candidates), landedIds.isEmpty ? nil : landCommit,
                  try json(landedIds), at.addingTimeInterval(-600), at, at])
        let owner = requestIds[max(0, (requestIds.firstIndex(of: landedIds.last ?? "") ?? 0))]
        switch mainRun {
        case .none: break
        case .passed:
            try run(companyId, batchId: batchId, requestId: owner, candidate: landCommit, kind: "main", status: "passed", attempt: 1, at: at)
        case .passedOnRetry:
            try run(companyId, batchId: batchId, requestId: owner, candidate: landCommit, kind: "main", status: "failed", attempt: 1, at: at)
            try run(companyId, batchId: batchId, requestId: owner, candidate: landCommit, kind: "main", status: "passed", attempt: 2,
                    flaky: true, at: at)
        case .failedFirstThenNothing:
            try run(companyId, batchId: batchId, requestId: owner, candidate: landCommit, kind: "main", status: "failed", attempt: 1, at: at)
        }
        if let smoke {
            try exec("""
                INSERT INTO mainSmokeRun (id, companyId, "commit", status, reason, createdAt, finishedAt) VALUES (?, ?, ?, ?, 'merge', ?, ?)
                """, ["smoke-\(batchId)", companyId, landCommit, smoke, at, at])
        }
        return Landing(batchId: batchId, number: n, landCommit: landCommit, base: base, requestIds: requestIds, landed: landed)
    }

    func run(_ companyId: String, batchId: String?, requestId: String?, candidate: String?, kind: String, status: String,
             attempt: Int = 1, flaky: Bool = false, at: Date) throws {
        try exec("""
            INSERT INTO mergeRun (id, companyId, batchId, requestId, candidateCommit, kind, status, attempt, flaky, startedAt, finishedAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, ["run-\(sha())", companyId, batchId, requestId, candidate, kind, status, attempt, flaky, at, at])
    }

    func verificationRun(_ companyId: String, _ item: Item, status: String, flaky: Bool = false, at: Date) throws {
        try exec("""
            INSERT INTO verificationRun (id, companyId, itemId, checkRevision, "commit", command, timeoutSeconds, purpose, status, flaky,
            createdAt, finishedAt) VALUES (?, ?, ?, 1, ?, 'make check', 60, 'submit', ?, ?, ?, ?)
            """, ["vrun-\(sha())", companyId, item.id, sha(), status, flaky, at, at])
    }

    func fact(_ companyId: String, _ item: Item, firstPass: Bool, reviewRejections: Int = 0, at: Date, ownerId: String? = nil,
              costLE: Double = 0, meteredUSD: Double = 0, turns: Int = 0, tokens: Int = 0, cycleSeconds: Int? = nil,
              reworkRounds: Int = 0) throws {
        try exec("""
            INSERT INTO itemFact (itemId, companyId, type, tier, firstPass, reviewRejections, completedAt, ownerId, costLE, meteredUSD,
            turnsUsed, tokensUsed, cycleActiveSeconds, reworkRounds) VALUES (?, ?, 'task', 'm', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [item.id, companyId, firstPass, reviewRejections, at, ownerId, costLE, meteredUSD, turns, tokens, cycleSeconds,
                  reworkRounds])
    }

    func event(_ companyId: String, _ item: Item, _ kind: WorkEventKind, at: Date) throws {
        try exec("""
            INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive) VALUES (?, ?, 'system', ?, '', ?, 0)
            """, [companyId, item.id, kind.rawValue, at])
    }

    /// A link as `create_work_item`, the owner or the engine made it (`by`: `owner`, `system` or an agent id).
    /// What `finishMerge(.merged)` writes when nothing of an approved item was ahead of `main` (an empty submit): done, with
    /// `mergedCommit` set, but no merge request and no batch. Not a landing (X6a final review MUST 1).
    func completedWithNothingAhead(_ item: Item, at: Date) throws {
        try exec("UPDATE workItem SET status = 'done', mergedCommit = ?, doneAt = ? WHERE id = ?", [sha(), at, item.id])
    }

    /// Lands an existing item through the merge queue (a merged request in a done batch) in any store: for tests that make
    /// items through the store's API and need a landed link target. Ids are random; numbers follow the company's highest.
    static func queueLand(_ store: Store, companyId: String, itemId: String, at: Date = Date()) throws {
        try store.writer.write { db in
            let commit = String(repeating: "e", count: 40), base = String(repeating: "f", count: 40)
            let requestId = "req-\(UUID().uuidString)", batchId = "batch-\(UUID().uuidString)"
            let r = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM mergeRequest WHERE companyId = ?", arguments: [companyId]) ?? 0) + 1
            let b = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM mergeBatch WHERE companyId = ?", arguments: [companyId]) ?? 0) + 1
            try db.execute(sql: """
                INSERT INTO mergeRequest (id, companyId, itemId, number, status, headCommit, baseCommit, candidateCommit, mergedCommit,
                batchId, enqueuedAt, startedAt, finishedAt) VALUES (?, ?, ?, ?, 'merged', ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [requestId, companyId, itemId, r, commit, base, commit, commit, batchId, at, at, at])
            try db.execute(sql: """
                INSERT INTO mergeBatch (id, companyId, number, base, step, requestIds, candidates, landCommit, landedIds, startedAt, updatedAt, finishedAt)
                VALUES (?, ?, ?, ?, 'done', ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [batchId, companyId, b, base, "[\"\(requestId)\"]", "{\"\(requestId)\":\"\(commit)\"}", commit,
                                 "[\"\(requestId)\"]", at, at, at])
            try db.execute(sql: "UPDATE workItem SET status = 'done', mergedCommit = ? WHERE id = ?", arguments: [commit, itemId])
        }
    }

    func link(_ companyId: String, _ item: Item, _ kind: ItemLinkKind, _ target: Item, by: String = "owner", at: Date) throws {
        try exec("INSERT INTO workItemLink (companyId, itemId, kind, targetId, createdBy, createdAt) VALUES (?, ?, ?, ?, ?, ?)",
                 [companyId, item.id, kind.rawValue, target.id, by, at])
    }

    func audit(_ companyId: String, _ item: Item, verdict: String, at: Date, followUp: Item? = nil) throws {
        try exec("""
            INSERT INTO reviewAudit (itemId, companyId, sampledActive, auditedAt, verdict, followUpId) VALUES (?, ?, 0, ?, ?, ?)
            """, [item.id, companyId, at, verdict, followUp?.id])
    }

    // MARK: Task 5 builders

    /// An agent of the company (`role`, `model`); returns its id.
    @discardableResult
    func agent(_ companyId: String, _ name: String, role: String = "engineer", model: String = "sonnet", state: String = "ready",
               blocker: String? = nil, paused: Bool = false) throws -> String {
        let id = "\(companyId)-agent-\(name)"
        try exec("""
            INSERT INTO agent (id, companyId, name, role, model, sessionId, sessionStarted, state, blocker, paused, createdAt)
            VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?)
            """, [id, companyId, name, role, model, UUID().uuidString, state, blocker, paused, MeasureFixtures.at(daysAgo: 300)])
        return id
    }

    /// A finished turn. `authRoute` nil: a turn from before X1's columns.
    @discardableResult
    func turn(_ companyId: String, agentId: String, item: Item? = nil, kind: String = "work", outcome: String = "succeeded", at: Date,
              authRoute: String? = "subscription", provider: String? = nil, routedModel: String? = nil, modelsUsed: String? = nil)
        throws -> String {
        let id = "turn-\(sha())"
        try exec("""
            INSERT INTO turn (id, agentId, companyId, startedAt, endedAt, outcome, kind, itemId, authRoute, provider, routedModel, modelsUsed)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [id, agentId, companyId, at, at.addingTimeInterval(60), outcome, kind, item?.id, authRoute, provider, routedModel,
                  modelsUsed])
        return id
    }

    func charge(_ companyId: String, item: Item? = nil, provider: String = "openai", model: String = "gpt-x", usd: Double, at: Date) throws {
        try exec("""
            INSERT INTO gatewayCharge (companyId, itemId, provider, model, usd, at) VALUES (?, ?, ?, ?, ?, ?)
            """, [companyId, item?.id, provider, model, usd, at])
    }

    func cap(_ companyId: String, provider: String = "openai", daily: Double, monthly: Double) throws {
        try exec("INSERT INTO providerCap (companyId, provider, monthlyUSD, dailyUSD) VALUES (?, ?, ?, ?)", [companyId, provider, monthly, daily])
    }

    /// An ask decided at `decidedAt` by `decidedBy` (`owner`, `policy:<autonomy>`, …).
    func ask(_ companyId: String, decidedBy: String, decidedAt: Date) throws {
        let n = next("ask:\(companyId)")
        try exec("""
            INSERT INTO ask (id, companyId, number, kind, risk, requesterId, title, status, ownerDecidedAt, decidedBy, createdAt, updatedAt)
            VALUES (?, ?, ?, 'approval', 'low', 'agent', 'Ask', 'approved', ?, ?, ?, ?)
            """, ["\(companyId)-ask-\(n)", companyId, n, decidedAt, decidedBy, decidedAt, decidedAt])
    }

    /// A message from `senderId` in the company's `general` channel.
    func message(_ companyId: String, from senderId: String, at: Date) throws {
        let channel = "\(companyId)-general"
        try exec("INSERT OR IGNORE INTO channel (id, companyId, name, kind, createdAt) VALUES (?, ?, 'general', 'channel', ?)",
                 [channel, companyId, MeasureFixtures.at(daysAgo: 300)])
        try exec("INSERT INTO message (id, companyId, channelId, senderId, text, createdAt) VALUES (?, ?, ?, ?, 'hi', ?)",
                 ["msg-\(sha())", companyId, channel, senderId, at])
    }

    /// `count` single-item landings spread over the window (1 day ago, then every half day), each with an outcome fact built
    /// by `fact` (nil: none).
    @discardableResult
    func landed(_ companyId: String, _ count: Int, fact: ((Item, Int) throws -> Void)? = nil) throws -> [Item] {
        try (0..<count).map { n in
            let at = MeasureFixtures.at(daysAgo: 1 + Double(n) * 0.5)
            let item = try self.item(companyId, at: at.addingTimeInterval(-7200))
            try land(companyId, [item], at: at)
            try fact?(item, n)
            return item
        }
    }
}
