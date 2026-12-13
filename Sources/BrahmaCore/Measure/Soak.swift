import Foundation
import GRDB

/// Plan X6a Task 7 (spec §8.6.5): the soak harness. A checkpoint records what must survive a crash; after the engine is
/// killed (SIGKILL of the engine's pid only) and has run again for `SoakVerify.settle`, verify checks nothing was lost,
/// nothing is stuck and nothing outside ran twice. Read-only over engine records and git; the CLI writes the checkpoint file
/// the owner names. On this tree the engine is `brahma run` (no launchd service, Plan R not merged): its start time is the
/// one the engine wrote into `<home>/orchestrator.lock` (`OrchestratorLock.holderStart`).

/// What the soak reads from the company's repository: the engine's own `GitWorkspace`, or values in a test.
public protocol SoakGit {
    /// `main`'s head, nil when there is none.
    func soakMainTip() throws -> String?
    /// The head of `item/<key>`, nil when the branch is gone.
    func soakItemHead(_ key: String) throws -> String?
    /// Whether the object is a commit the repository holds.
    func soakCommitExists(_ sha: String) throws -> Bool
    func soakIsAncestor(_ ancestor: String, of descendant: String) throws -> Bool
}

extension GitWorkspace: SoakGit {
    public func soakMainTip() throws -> String? { try head(of: Self.mainRef) }
    public func soakItemHead(_ key: String) throws -> String? {
        try Self.validKey(key)
        return try head(of: "refs/heads/\(branch(key: key))")
    }
    public func soakCommitExists(_ sha: String) throws -> Bool {
        guard sha.range(of: "^[0-9a-f]{40}([0-9a-f]{24})?$", options: .regularExpression) != nil else {
            throw GitError.failed(command: "soak commit", status: -1, stderr: "not a commit id")
        }
        return try head(of: sha) != nil   // `rev-parse --verify <sha>^{commit}`: fails when the object is gone
    }
    public func soakIsAncestor(_ ancestor: String, of descendant: String) throws -> Bool { try isAncestor(ancestor, of: descendant) }
}

public struct SoakCheckpoint: Codable, Equatable, Sendable {
    public var companyId: String
    public var takenAt: Date
    public var mainTip: String?
    /// item key → its branch head (items in progress or in review).
    public var itemHeads: [String: String]
    /// item key → `verifiedCommit` (open items).
    public var verifiedCommits: [String: String]
    /// item key → lease holder agent id.
    public var leases: [String: String]
    /// release id → when its deploy started (unix seconds). A second deploy start of one release is a duplicate outside
    /// action (the release row keeps one `deployStartedAt`; the plan's execution count, Task 0 drift).
    public var releaseDeploys: [String: Double]
    /// Merge batches not yet `done`.
    public var openBatches: [String]
    public var engineStartedAt: Date?

    public static func take(store: Store, git: any SoakGit, companyId: String, now: Date, engineStartedAt: Date?) throws -> SoakCheckpoint {
        let rows = try store.writer.read { db -> (items: [Row], leases: [Row], releases: [Row], batches: [String]) in
            (try Row.fetchAll(db, sql: """
                SELECT key, status, verifiedCommit FROM workItem WHERE companyId = ? AND status <> 'done' ORDER BY number
                """, arguments: [companyId]),
             try Row.fetchAll(db, sql: """
                SELECT w.key, l.agentId FROM workLease l JOIN workItem w ON w.id = l.itemId WHERE l.companyId = ?
                """, arguments: [companyId]),
             try Row.fetchAll(db, sql: "SELECT id, deployStartedAt FROM release WHERE companyId = ? AND deployStartedAt IS NOT NULL",
                              arguments: [companyId]),
             try String.fetchAll(db, sql: "SELECT id FROM mergeBatch WHERE companyId = ? AND step <> 'done' ORDER BY number",
                                 arguments: [companyId]))
        }
        var heads: [String: String] = [:], verified: [String: String] = [:]
        for item in rows.items {
            let key: String = item["key"]
            if let v: String = item["verifiedCommit"] { verified[key] = v }
            if ["inProgress", "inReview"].contains(item["status"] as String), let head = try git.soakItemHead(key) { heads[key] = head }
        }
        return SoakCheckpoint(
            companyId: companyId, takenAt: now, mainTip: try git.soakMainTip(), itemHeads: heads, verifiedCommits: verified,
            leases: Dictionary(rows.leases.map { ($0["key"] as String, $0["agentId"] as String) }, uniquingKeysWith: { a, _ in a }),
            releaseDeploys: Dictionary(rows.releases.map { ($0["id"] as String, ($0["deployStartedAt"] as Date).timeIntervalSince1970) },
                                       uniquingKeysWith: { a, _ in a }),
            openBatches: rows.batches, engineStartedAt: engineStartedAt)
    }

    /// The checkpoint of the company's own workspace repository (`Measure.repositoryRoot`).
    public static func take(store: Store, companyId: String, now: Date, engineStartedAt: Date?) throws -> SoakCheckpoint {
        try take(store: store, git: try SoakVerify.repository(store: store, companyId: companyId), companyId: companyId, now: now,
                 engineStartedAt: engineStartedAt)
    }

    /// Writes the checkpoint to a new file, 0600, never overwriting one: the bytes go to a temporary file beside it (`O_EXCL |
    /// O_NOFOLLOW`), are synced, and are then linked to the name (`link` refuses an existing name, a link included), so a failed
    /// write leaves nothing behind under either name (fix round 1).
    public func write(to url: URL) throws {
        let data = try json()
        var st = stat()
        if lstat(url.path, &st) == 0 {
            throw MeasureError.invalid("\(url.path) already exists (a checkpoint is never overwritten)")
        }
        let temp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(getpid()).\(UUID().uuidString.prefix(8)).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw MeasureError.invalid("cannot create a file in \(url.deletingLastPathComponent().path): \(String(cString: strerror(errno)))")
        }
        defer { unlink(temp.path) }   // after the link (or a failure) the temporary name goes
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        let synced = written == data.count && fsync(fd) == 0
        close(fd)
        guard synced else { throw MeasureError.invalid("cannot write \(url.path)") }
        guard link(temp.path, url.path) == 0 else {
            let code = errno
            throw MeasureError.invalid(code == EEXIST ? "\(url.path) already exists (a checkpoint is never overwritten)"
                                       : "cannot create \(url.path): \(String(cString: strerror(code)))")
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }

    public static func decode(json data: Data) throws -> SoakCheckpoint {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(SoakCheckpoint.self, from: data)
    }
}

public struct SoakCheck: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case pass, fail, wait, notApplicable }
    public var name: String
    public var status: Status
    public var detail: String
}

public struct SoakVerdict: Codable, Equatable, Sendable {
    public var checks: [SoakCheck]
    /// Every check passed (or does not apply).
    public var passed: Bool { checks.allSatisfy { $0.status == .pass || $0.status == .notApplicable } }
    /// The engine has not run long enough since its start: nothing else was judged.
    public var wait: Bool { checks.contains { $0.status == .wait } }

    public var lines: [String] {
        checks.map { "\($0.name): \($0.status.rawValue)\($0.detail.isEmpty ? "" : " (\($0.detail))")" }
            + [wait ? "verdict: wait" : passed ? "verdict: pass" : "verdict: fail"]
    }
}

public enum SoakVerify {
    /// The engine must have run this long (wall seconds; the owner script keeps the Mac awake) since its last start.
    public static let settle: TimeInterval = 300
    /// A merge batch in a non-terminal step longer than this is stuck.
    public static let stuckMerge: TimeInterval = 600

    /// `settle`, or in a DEBUG build `BRAHMA_SOAK_SETTLE` seconds (the process test's override).
    public static var effectiveSettle: TimeInterval {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["BRAHMA_SOAK_SETTLE"], let s = TimeInterval(raw), s >= 0 { return s }
        #endif
        return settle
    }

    /// The company's own workspace repository: an absolute path with a real `.git` (`Measure.repositoryRoot`).
    static func repository(store: Store, companyId: String) throws -> GitWorkspace {
        guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
        guard let root = Measure.repositoryRoot(company.workspacePath) else {
            throw MeasureError.invalid("\(Store.flat(company.name, max: 100)) has no workspace repository")
        }
        return store.gitWorkspace(root: root, companyId: companyId)
    }

    /// The verify of the company's own workspace repository, against a checkpoint of the same company.
    public static func run(_ before: SoakCheckpoint, store: Store, companyId: String, now: Date, engineStartedAt: Date?) throws -> SoakVerdict {
        guard before.companyId == companyId else { throw MeasureError.invalid("the checkpoint is of another company") }
        return try run(before, store: store, git: try repository(store: store, companyId: companyId), now: now, engineStartedAt: engineStartedAt)
    }

    public static func run(_ before: SoakCheckpoint, store: Store, git: any SoakGit, now: Date, engineStartedAt: Date?,
                           settle: TimeInterval = SoakVerify.effectiveSettle) throws -> SoakVerdict {
        guard let started = engineStartedAt else {
            return SoakVerdict(checks: [SoakCheck(name: "settled", status: .wait, detail: "no engine is running")])
        }
        let ran = now.timeIntervalSince(started)
        guard ran >= settle else {
            return SoakVerdict(checks: [SoakCheck(name: "settled", status: .wait,
                                                  detail: "the engine has run \(Int(ran)) s of \(Int(settle)) s since its start")])
        }
        let c = before.companyId
        let s = try store.writer.read { db in try Snapshot(db, companyId: c, since: before.takenAt, started: started) }
        var checks = [SoakCheck(name: "settled", status: .pass, detail: "\(Int(ran)) s since the engine started")]

        // 2. No lost commits, and main not rewound unless a restore explains it.
        var lost: [String] = []
        for sha in Set([before.mainTip].compactMap { $0 } + Array(before.itemHeads.values) + Array(before.verifiedCommits.values)).sorted()
        where try !git.soakCommitExists(sha) { lost.append(String(sha.prefix(12))) }
        var rewound = false
        if let old = before.mainTip, lost.isEmpty {
            if let tip = try git.soakMainTip() { rewound = try !git.soakIsAncestor(old, of: tip) } else { rewound = true }
        }
        if !lost.isEmpty {
            checks.append(SoakCheck(name: "noLostCommits", status: .fail, detail: "missing: \(lost.joined(separator: ", "))"))
        } else if rewound && !s.restoredSince {
            checks.append(SoakCheck(name: "noLostCommits", status: .fail, detail: "main no longer contains \(before.mainTip?.prefix(12) ?? "")"))
        } else {
            checks.append(SoakCheck(name: "noLostCommits", status: .pass, detail: rewound ? "main moved back by a restore" : ""))
        }

        // 3. Leases recovered.
        // Each lease of the checkpoint is still held by a live agent, or was released with the item out of `inProgress`
        // (an item in progress without a lease is an orphan, listed above).
        var leaseProblems = s.orphans.map { "\($0) in progress without a lease" } + s.killedHolders.map { "\($0) leased to a killed agent" }
        for key in before.leases.keys.sorted() {
            if let holder = s.leases[key], !s.activeAgents.contains(holder), !s.killedHolders.contains(key) {
                leaseProblems.append("\(key) leased to an unknown agent")
            }
        }
        checks.append(SoakCheck(name: "leasesRecovered", status: leaseProblems.isEmpty ? .pass : .fail,
                                detail: leaseProblems.joined(separator: "; ")))

        // 4. No stuck merges.
        let stuck = s.openBatches.filter { now.timeIntervalSince($0.updatedAt) > stuckMerge }.map { "M-\($0.number) at \($0.step)" }
        checks.append(SoakCheck(name: "noStuckMerges", status: stuck.isEmpty ? .pass : .fail, detail: stuck.joined(separator: "; ")))

        // 5. No outside action twice.
        let twice = before.releaseDeploys.sorted(by: { $0.key < $1.key }).compactMap { id, at -> String? in
            guard let now = s.releaseDeploys[id], abs(now - at) > 0.001 else { return nil }
            return "release \(id) deployed again"
        }
        checks.append(SoakCheck(name: "noDuplicateOutsideActions", status: twice.isEmpty ? .pass : .fail,
                                detail: twice.isEmpty ? "channel actions not applicable until X4" : twice.joined(separator: "; ")))

        // 6. Interrupted turns recorded.
        var turns = s.openOldTurns.map { "turn \($0.prefix(8)) from before the restart has no end" }
        turns += s.runningWithoutTurn.map { "@\($0) is running with no open turn" }
        checks.append(SoakCheck(name: "interruptedTurnsRecorded", status: turns.isEmpty ? .pass : .fail, detail: turns.joined(separator: "; ")))

        // 7. The company runs again with no owner touch beyond login.
        var company: [String] = []
        if s.status != "running" { company.append("the company is \(s.status)") }
        if s.liveAgents > 0, s.turnsSinceStart == 0 { company.append("no turn started since the restart") }
        if s.alertsSince > 0 { company.append("\(s.alertsSince) new engine alert\(s.alertsSince == 1 ? "" : "s") for the owner") }
        checks.append(SoakCheck(name: "companyRunning", status: company.isEmpty ? .pass : .fail,
                                detail: company.isEmpty ? (s.liveAgents == 0 ? "no agents to start" : "") : company.joined(separator: "; ")))
        return SoakVerdict(checks: checks)
    }

    /// The store side of a verify, read at once.
    struct Snapshot {
        var status = ""
        var statuses: [String: String] = [:]
        var leases: [String: String] = [:]
        var orphans: [String] = []
        var killedHolders: [String] = []
        var activeAgents: Set<String> = []
        var liveAgents = 0
        var openBatches: [(number: Int, step: String, updatedAt: Date)] = []
        var releaseDeploys: [String: Double] = [:]
        var openOldTurns: [String] = []
        var runningWithoutTurn: [String] = []
        var turnsSinceStart = 0
        var alertsSince = 0
        var restoredSince = false

        init(_ db: Database, companyId c: String, since: Date, started: Date) throws {
            status = try String.fetchOne(db, sql: "SELECT status FROM company WHERE id = ?", arguments: [c]) ?? "missing"
            for r in try Row.fetchAll(db, sql: "SELECT key, status FROM workItem WHERE companyId = ?", arguments: [c]) {
                statuses[r["key"]] = r["status"]
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT w.key, l.agentId, a.state FROM workLease l JOIN workItem w ON w.id = l.itemId JOIN agent a ON a.id = l.agentId
                WHERE l.companyId = ?
                """, arguments: [c]) {
                leases[r["key"]] = r["agentId"]
                if (r["state"] as String) == "killed" { killedHolders.append(r["key"]) }
            }
            orphans = try String.fetchAll(db, sql: """
                SELECT key FROM workItem w WHERE companyId = ? AND status = 'inProgress'
                  AND NOT EXISTS (SELECT 1 FROM workLease l WHERE l.itemId = w.id) ORDER BY number
                """, arguments: [c])
            for r in try Row.fetchAll(db, sql: "SELECT id, name, state FROM agent WHERE companyId = ?", arguments: [c]) {
                let state: String = r["state"]
                if state != "killed" { activeAgents.insert(r["id"]); liveAgents += 1 }
            }
            openBatches = try Row.fetchAll(db, sql: """
                SELECT number, step, COALESCE(updatedAt, startedAt) AS at FROM mergeBatch WHERE companyId = ? AND step <> 'done' ORDER BY number
                """, arguments: [c]).map { ($0["number"], $0["step"], ($0["at"] as Date?) ?? since) }
            for r in try Row.fetchAll(db, sql: "SELECT id, deployStartedAt FROM release WHERE companyId = ? AND deployStartedAt IS NOT NULL",
                                      arguments: [c]) {
                releaseDeploys[r["id"]] = (r["deployStartedAt"] as Date).timeIntervalSince1970
            }
            openOldTurns = try String.fetchAll(db, sql: """
                SELECT id FROM turn WHERE companyId = ? AND outcome = 'inProgress' AND startedAt < ? ORDER BY startedAt
                """, arguments: [c, started])
            runningWithoutTurn = try String.fetchAll(db, sql: """
                SELECT name FROM agent a WHERE companyId = ? AND state = 'running'
                  AND NOT EXISTS (SELECT 1 FROM turn t WHERE t.agentId = a.id AND t.outcome = 'inProgress') ORDER BY name
                """, arguments: [c])
            turnsSinceStart = try Int.fetchOne(db, sql: "SELECT count(*) FROM turn WHERE companyId = ? AND startedAt >= ?",
                                               arguments: [c, started]) ?? 0
            alertsSince = try Int.fetchOne(db, sql: """
                SELECT count(*) FROM ask WHERE (companyId = ? OR companyId IS NULL) AND kind = 'engineAlert' AND createdAt > ?
                """, arguments: [c, since]) ?? 0
            restoredSince = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM restoreEpoch WHERE companyId = ? AND createdAt > ?)
                    OR EXISTS (SELECT 1 FROM restoreEvent WHERE restoredAt > ?)
                """, arguments: [c, since, since]) == true
        }
    }
}

/// The mission subset of the report (spec §10 row 5 (2)): items landed, owner touches, usage per landed item, green-main,
/// wasted rate-limit turns, reserve breaches and idle-while-actionable.
public enum MissionReport {
    public static func make(store: Store, companyId: String, window: MeasureWindow, now: Date) throws -> MeasureReport {
        let full = try Measure.report(store: store, git: nil, companyId: companyId, window: window, now: now)
        let landed = try store.writer.read { db in try UsageMetrics.landedItems(db, companyId: companyId, window: window).count }
        var metrics = [MetricValue.count(MetricId("itemsLanded"), "items landed", landed, basis: "landed items in the window")]
        metrics += [.ownerTouches, .usagePerLanded, .greenMain].compactMap { full.metric($0) }
        if let safety = full.metric(.safety) {
            for label in ["wasted rate-limit turns", "reserve breaches"] { metrics += safety.detail.filter { $0.label == label } }
        }
        metrics += [full.metric(.idleActionable)].compactMap { $0 }
        return MeasureReport(companyId: companyId, company: full.company, window: window, metrics: metrics, generatedAt: now,
                             brahmaBuild: full.brahmaBuild)
    }
}
