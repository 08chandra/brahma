import Foundation
import GRDB

/// The store's route slot (Plan S Task S10a): set in a turn's `brahma mcp` (`QueuedEngineRoute`), never in the engine or the
/// owner's CLI, whose stores do helper work directly (Ruling S10a-R2).
final class StoreRouteSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var route: (any EngineRoute)?
    func get() -> (any EngineRoute)? { lock.withLock { route } }
    func set(_ new: any EngineRoute) { lock.withLock { route = new } }
}

extension Store {
    /// The route this store's helper work takes instead of a helper (a turn's MCP server), or nil (do it here): always nil
    /// while this process serves a request itself (`servingEngineRequest`; one in-process store plays both sides in tests).
    public var engineRoute: (any EngineRoute)? { Self.servingEngineRequest ? nil : routeSlot.get() }

    /// Tests only: runs with a request's id right after the engine took it.
    nonisolated(unsafe) static var engineRequestAfterTake: ((String) -> Void)?

    /// Set while `serveEngineRequests` serves one request: the engine's side never goes through a route.
    @TaskLocal static var servingEngineRequest = false

    /// Sets the route (a turn's `brahma mcp`, at its start).
    public func useEngineRoute(_ route: any EngineRoute) { routeSlot.set(route) }

    /// How long a `working` request may stay so before the engine's start sweeps it (`unavailable`): the longest op's time
    /// (`worktreeCommit`'s 60 s) plus the pool's wait (30 s), with a margin.
    static let engineRequestStaleAfter: TimeInterval = 120

    /// Requests nobody collected are deleted after this long.
    static let engineRequestKeep: TimeInterval = 3600

    // MARK: Engine side

    /// At the engine's start: requests an earlier engine left `working` (it stopped mid-op) become `unavailable` (their
    /// requester stops waiting), and every `pending` one too (no token of an earlier engine is held: none could be proven).
    @discardableResult
    public func sweepStaleEngineRequests(now: Date) throws -> Int {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE engineRequest SET status = 'unavailable', finishedAt = ?
                WHERE (status = 'working' AND takenAt < ?) OR status = 'pending'
                """, arguments: [now, now.addingTimeInterval(-Self.engineRequestStaleAfter)])
            return db.changesCount
        }
    }

    /// The pump's periodic sweep (S10a fix round 1): `working` rows taken more than `engineRequestStaleAfter` ago (an engine
    /// that died mid-request leaves none, but a stuck op could) become unavailable; their callers have timed out by then.
    @discardableResult
    func sweepStaleWorkingEngineRequests(now: Date) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "UPDATE engineRequest SET status = 'unavailable', finishedAt = ? WHERE status = 'working' AND takenAt < ?",
                           arguments: [now, now.addingTimeInterval(-Self.engineRequestStaleAfter)])
            return db.changesCount
        }
    }

    /// The most requests of one company served in one tick (S10a fix round 1): one company cannot starve the others.
    static let engineRequestsPerCompany = 5
    /// The most requests served in one tick, all companies together.
    public static let engineRequestsPerTick = 20
    /// The most pending rows one tick looks at (a flood of rows is refused a scan at a time, never read whole).
    static let engineRequestScanLimit = 2000

    /// The engine's side of the route (its request pump): every pending request, oldest first, at most `limit`, served at most
    /// `HelperPool.capacity` at a time. Each is taken (`working`), then proven: its turn's token is held by this engine
    /// (`engineTokens`), the HMAC of its id, op and arguments verifies, the id was not served before, and the turn holds its
    /// live credential for exactly the row's company and agent (so the agent is the credential's, never the request's word).
    /// An unproven request gets a bare `refused` and nothing is done. A proven one is dispatched (`engineServe`), and its
    /// outcome sealed under the token into `result`, status `answered`. Fire-and-forget ops' rows are deleted once served.
    /// Returns how many were served.
    ///
    /// The order and the caps (S10a re-review, after the recovery): the pending rows are put in the order this engine first
    /// saw them (`engineTokens.sequence`, its own counter: neither a row's `createdAt` nor its rowid, which a writer can
    /// choose), and only then capped, `engineRequestsPerCompany` per company and `limit` in all. The company a row counts
    /// against is the one the engine issued its turn's credential for: a row of a turn this engine never issued, or naming
    /// another company or agent than it was issued for, is refused at once and takes no slot. Denial of service only: the
    /// proof (`serveOne`) still decides what is done.
    @discardableResult
    public func serveEngineRequests(now: Date, limit: Int = Store.engineRequestsPerTick) throws -> Int {
        try writer.write { db in
            // Old rows go; so do rows dated in the future (no MCP server writes those: never served, never kept).
            try db.execute(sql: "DELETE FROM engineRequest WHERE createdAt < ? OR createdAt > ?",
                           arguments: [now.addingTimeInterval(-Self.engineRequestKeep), now.addingTimeInterval(Self.engineRequestStaleAfter)])
        }
        try sweepStaleWorkingEngineRequests(now: now)
        pruneEngineTokens()
        struct Candidate { var id: String; var companyId: String; var agentId: String; var turnId: String }
        let candidates = try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, companyId, agentId, turnId FROM engineRequest WHERE status = 'pending' ORDER BY rowid LIMIT ?",
                             arguments: [Self.engineRequestScanLimit]).map {
                Candidate(id: $0["id"], companyId: $0["companyId"], agentId: $0["agentId"], turnId: $0["turnId"])
            }
        }
        // Rows first seen in the same tick are numbered in insert order; a row seen before keeps its number, so a row added
        // later under a lower rowid never goes ahead of one already waiting.
        let order = engineTokens.sequence(candidates.map(\.id))
        var perCompany: [String: Int] = [:]
        var chosen: [String] = [], unproven: [String] = []
        for c in candidates.sorted(by: { order[$0.id, default: .max] < order[$1.id, default: .max] }) {
            guard let issued = engineTokens.issued(turnId: c.turnId), issued.companyId == c.companyId, issued.agentId == c.agentId else {
                unproven.append(c.id)
                continue
            }
            guard chosen.count < max(0, limit), perCompany[issued.companyId, default: 0] < Self.engineRequestsPerCompany else { continue }
            perCompany[issued.companyId, default: 0] += 1
            chosen.append(c.id)
        }
        if !unproven.isEmpty {
            try writer.write { db in
                for id in unproven {
                    try db.execute(sql: "UPDATE engineRequest SET status = 'refused', finishedAt = ? WHERE id = ? AND status = 'pending'",
                                   arguments: [now, id])
                }
            }
        }
        var taken: [PendingEngineRequest] = []
        for id in chosen {
            let request = try writer.write { db -> PendingEngineRequest? in
                try db.execute(sql: "UPDATE engineRequest SET status = 'working', takenAt = ? WHERE id = ? AND status = 'pending'",
                               arguments: [now, id])
                guard db.changesCount > 0 else { return nil }
                return try Row.fetchOne(db, sql: "SELECT * FROM engineRequest WHERE id = ?", arguments: [id]).map { PendingEngineRequest(row: $0) }
            }
            if let request { taken.append(request); Self.engineRequestAfterTake?(request.id) }
        }
        let gate = DispatchSemaphore(value: HelperPool.capacity)
        let served = taken
        DispatchQueue.concurrentPerform(iterations: served.count) { i in
            gate.wait(); defer { gate.signal() }
            Self.$servingEngineRequest.withValue(true) { serveOne(served[i], now: now) }
        }
        return taken.count
    }

    struct PendingEngineRequest: Sendable {
        var id: String, companyId: String, agentId: String, turnId: String, op: String, args: String, proof: String?
        init(row: Row) {
            id = row["id"]; companyId = row["companyId"]; agentId = row["agentId"]; turnId = row["turnId"]; op = row["op"]
            args = row["args"]; proof = row["proof"]
        }
    }

    private func serveOne(_ r: PendingEngineRequest, now: Date) {
        // The company a failure is traced to: the issued one, once the request is proven (never the row's word).
        var traceCompany: String?
        func finish(status: String, result: Data?) {
            do {
                try writer.write { db in
                    // Only a row this engine took (`working`): a withdrawn or swept one keeps its status.
                    try db.execute(sql: "UPDATE engineRequest SET status = ?, result = ?, finishedAt = ? WHERE id = ? AND status = 'working'",
                                   arguments: [status, result, Store.now(), r.id])
                }
            } catch {
                if let traceCompany {
                    refTrace(companyId: traceCompany, "an engine request's answer couldn't be written (\(Store.flat("\(error)", max: 200)))", now: now)
                }
            }
        }
        // The proof, before anything is read on the request's word.
        let digest = EngineProof.argsDigest(companyId: r.companyId, agentId: r.agentId, turnId: r.turnId, op: r.op, args: r.args)
        // S10a fix round 1 (MUST 2): the company and agent are the ones the engine issued the credential for (in memory),
        // never the row's word; a row naming others refuses.
        guard let issued = engineTokens.issued(turnId: r.turnId), issued.companyId == r.companyId, issued.agentId == r.agentId,
              EngineProof.verify(token: issued.token, requestId: r.id, op: r.op, argsDigest: digest, proof: r.proof),
              engineTokens.claim(turnId: r.turnId, requestId: r.id) else {
            finish(status: "refused", result: nil)
            return
        }
        let token = issued.token, companyId = issued.companyId, agentId = issued.agentId
        traceCompany = companyId
        let answer: EngineAnswer
        do {
            guard try turnCredentialIsLive(turnId: r.turnId, companyId: companyId, agentId: agentId) else {
                throw EngineRouteError.refused(code: "ended", message: "this turn has ended; its tools no longer work")
            }
            guard let op = EngineOp(rawValue: r.op) else { throw EngineRouteError.refused(code: "badRequest", message: "unknown engine op") }
            let result = try engineServe(op, args: Data(r.args.utf8), companyId: companyId, agentId: agentId, turnId: r.turnId,
                                         argsDigest: digest, now: now)
            answer = EngineAnswer(status: "done", result: result)
        } catch let e as EngineRouteError {
            switch e {
            case .refused(let code, let message): answer = EngineAnswer(status: "refused", code: code, message: message)
            case .unavailable(let why): answer = EngineAnswer(status: "unavailable", message: why)
            }
        } catch {
            refTrace(companyId: companyId, "an engine request couldn't be served (\(Store.flat("\(error)", max: 200)))", now: now)
            answer = EngineAnswer(status: "unavailable", message: "the engine could not do it")
        }
        if EngineOp(rawValue: r.op)?.fireAndForget == true {
            do {
                try writer.write { db in try db.execute(sql: "DELETE FROM engineRequest WHERE id = ? AND status = 'working'", arguments: [r.id]) }
            } catch {
                refTrace(companyId: companyId, "a served engine request couldn't be deleted", now: now)
            }
            return
        }
        do {
            let sealed = try EngineProof.seal(try EngineRequests.encode(answer), token: token, requestId: r.id, op: r.op, argsDigest: digest)
            finish(status: EngineProof.answered, result: sealed)
        } catch {
            finish(status: "unavailable", result: nil)
        }
    }

    /// Forgets the raw tokens of turns that ended.
    func pruneEngineTokens() {
        do {
            try engineTokens.prune { turnId in try writer.read { db in try Self.turnCredentialIsLive(db, turnId: turnId) } }
        } catch {
            // Nothing pruned this time: a kept token still answers only while its turn's credential is live (`serveOne`).
            return
        }
    }

    // MARK: Dispatch

    /// One proven request of `agentId` (the credential's agent), with the subjects and every check re-derived here.
    func engineServe(_ op: EngineOp, args: Data, companyId: String, agentId: String, turnId: String, argsDigest: String,
                     now: Date) throws -> Data {
        func decode<A: Decodable>(_ type: A.Type) throws -> A {
            do { return try JSONDecoder().decode(A.self, from: args) } catch {
                throw EngineRouteError.refused(code: "badRequest", message: "the request's arguments could not be read")
            }
        }
        switch op {
        case .worktreeDiff:
            let a = try decode(EngineDiffArgs.self)
            return try EngineRequests.encode(try engineWorktreeDiff(a, companyId: companyId, agentId: agentId))
        case .worktreeStatus:
            let a = try decode(EngineStatusArgs.self)
            return try EngineRequests.encode(try engineWorktreeStatus(a, companyId: companyId, agentId: agentId))
        case .commitWorktree:
            let a = try decode(EngineCommitArgs.self)
            return try EngineRequests.encode(try engineCommitWorktree(a, companyId: companyId, agentId: agentId))
        case .publishArtifact:
            let a = try decode(EnginePublishArgs.self)
            return try EngineRequests.encode(try enginePublishArtifact(a, companyId: companyId, agentId: agentId, turnId: turnId,
                                                                      argsDigest: argsDigest, now: now))
        case .removeWorktree:
            let a = try decode(EngineRemoveArgs.self)
            try engineRemoveWorktree(a, companyId: companyId, agentId: agentId)
            return Data("{}".utf8)
        }
    }

    /// The item `key` of this company whose live content `agentId` may read (C5b-5: its lease holder, else its assignee, and
    /// its reviewer), or the refusal.
    private func liveItem(_ key: String, companyId: String, agentId: String) throws -> WorkItem {
        let readable = try writer.read { db -> WorkItem? in
            guard let item = try RefAccess.item(db, companyId, key) else { return nil }
            return try RefAccess.liveDiffSubject(db, companyId, item).readerSet?.contains(agentId) == true ? item : nil
        }
        guard let readable else { throw EngineRouteError.refused(code: "notFound", message: Self.refUnavailable) }
        return readable
    }

    private func engineWorkspace(_ companyId: String) throws -> URL {
        guard let company = try company(id: companyId) else { throw EngineRouteError.refused(code: "notFound", message: "no such company") }
        return URL(fileURLWithPath: company.workspacePath, isDirectory: true)
    }

    func engineWorktreeDiff(_ a: EngineDiffArgs, companyId: String, agentId: String) throws -> EngineDiffResult {
        let item = try liveItem(a.key, companyId: companyId, agentId: agentId)
        do {
            // The base: a commit the item's branch or `main` reaches (what every compare mode resolves to).
            let git = try refGit(try engineWorkspace(companyId))
            let base = try git.verifyRev(a.base, reachableFrom: ["item/\(item.key)", "main"])
            // S10a fix round 1: a skip size the helper would refuse is clamped (a negative one means "skip nothing big").
            let skip = a.patchSkipOver.map { min(max($0, 0), HelperLimits.WorktreeDiff.maxChangedBytes) }
            let diff = try worktreeDiffBlocking(companyId: companyId, key: item.key, against: base, patchSkipOver: skip,
                                                context: a.context, caller: .agent(agentId))
            return EngineDiffResult(diff)
        } catch let e as SafeGitError {
            throw EngineRouteError.refused(code: Self.code(e), message: Self.message(e))
        }
    }

    func engineWorktreeStatus(_ a: EngineStatusArgs, companyId: String, agentId: String) throws -> EngineStatusResult {
        let workspace = try engineWorkspace(companyId)
        let git = gitWorkspace(root: workspace, companyId: companyId)
        let subject: WorktreeStatusSubject
        let head: String?
        if let key = a.key {
            let item = try liveItem(key, companyId: companyId, agentId: agentId)
            subject = .item(key: item.key)
            head = try git.head(of: "refs/heads/item/\(item.key)")
        } else {
            guard let agent = try agent(id: agentId), agent.companyId == companyId else {
                throw EngineRouteError.refused(code: "notFound", message: "not in your company")
            }
            subject = .root
            head = try git.head(of: "HEAD")
        }
        guard let head else { throw EngineRouteError.refused(code: "status", message: "the checkout has no head commit") }
        do {
            return EngineStatusResult(dirty: try worktreeIsDirtyBlocking(companyId: companyId, subject: subject, head: head, caller: .agent(agentId)))
        } catch GitError.failed(_, _, let stderr) {
            throw EngineRouteError.refused(code: "status", message: stderr)
        }
    }

    /// The holder's worktree committed on its item branch: only for the lease holder, a submit only while the item is in
    /// progress, a release-time commit never for an item in review. The message is the engine's (from `purpose` and the
    /// item's round). Under the item's key lock, where the lease and the status are checked again; the branch's swap against
    /// the tip the engine resolved is the last guard. Nil commit: nothing to commit.
    func engineCommitWorktree(_ a: EngineCommitArgs, companyId: String, agentId: String) throws -> EngineCommitResult {
        do { try GitWorkspace.validKey(a.key) } catch { throw EngineRouteError.refused(code: "notFound", message: "no such work item") }
        func checked() throws -> WorkItem {
            guard let item = try workItem(companyId: companyId, key: a.key) else {
                throw EngineRouteError.refused(code: "notFound", message: "no such work item")
            }
            guard try lease(itemId: item.id)?.agentId == agentId else {
                throw EngineRouteError.refused(code: "notHeld", message: "you do not hold \(item.key)")
            }
            switch a.purpose {
            case .submit where item.status != .inProgress:
                throw EngineRouteError.refused(code: "status", message: "\(item.key) is \(item.status.title.lowercased()), not in progress")
            case .release where item.status == .inReview || item.mergeState != .none:
                throw EngineRouteError.refused(code: "status", message: "\(item.key) is in review or merging; nothing is committed")
            default:
                return item
            }
        }
        let item = try checked()
        let git = gitWorkspace(root: try engineWorkspace(companyId), companyId: companyId)
        guard git.hasCheckout(key: item.key) else {
            throw EngineRouteError.refused(code: "missing", message: "your worktree for \(item.key) is missing; release the item and claim it again")
        }
        let message = a.purpose == .submit ? "\(item.key): submit round \(item.reviewRound + 1)" : "\(item.key): auto-commit before release"
        do {
            let made = try git.commitItem(key: item.key, message: message) { _ = try checked() }
            return EngineCommitResult(parent: made?.parent, commit: made?.commit)
        } catch let e as GitError {
            throw EngineRouteError.refused(code: "git", message: "\(e)")
        }
    }

    /// Plan S Task S11: `publish_artifact` from inside a turn. The engine takes nothing but the path, title and item from the
    /// request: the base is the agent's own leased worktree, else the workspace (derived here, from the lease); the path must
    /// be relative, without NUL, `.` or `..` parts (and `Store.publishArtifact` confines it again); who may publish, the rate,
    /// the quota and the taint (`taintAt`/`currentTaint`, with the flag file) are the store's, read now, never the request's.
    /// Within one turn the same request (op and arguments digest) over the same staged bytes publishes once: a repeat answers
    /// the earlier artifact (Ruling R3), serialized per engine so two copies served at once cannot both record.
    func enginePublishArtifact(_ a: EnginePublishArgs, companyId: String, agentId: String, turnId: String, argsDigest: String,
                               now: Date) throws -> EnginePublishResult {
        try Self.validPublishPath(a.path)
        let workspace = try engineWorkspace(companyId)
        var base = workspace
        if let lease = try lease(agentId: agentId), lease.companyId == companyId, let held = try workItem(id: lease.itemId),
           held.companyId == companyId {
            base = gitWorkspace(root: workspace, companyId: companyId).worktreePath(key: held.key)
        }
        return try Self.enginePublishLock.withLock {
            final class Noted: @unchecked Sendable { var key: String? }
            let noted = Noted()
            var hooks = ArtifactPublishHooks()
            hooks.existing = { [engineTokens] digest in
                guard let digest else { return nil }
                let key = "\(EngineOp.publishArtifact.rawValue)|\(argsDigest)|\(digest)"
                noted.key = key
                guard let number = engineTokens.publishedArtifact(turnId: turnId, key: key) else { return nil }
                return try self.artifact(companyId: companyId, number: number)
            }
            do {
                let artifact = try publishArtifact(companyId: companyId, by: .agent(agentId), sourcePath: a.path, title: a.title,
                                                   itemKey: a.item, baseDirectory: base, now: now, hooks: hooks)
                if let key = noted.key { engineTokens.notePublished(turnId: turnId, key: key, number: artifact.number) }
                return EnginePublishResult(number: artifact.number)
            } catch let e as WorkError {
                throw EngineRouteError.refused(code: "publish", message: e.message)
            }
        }
    }

    /// One engine publish at a time (the per-turn dedupe's check and note are one step).
    static let enginePublishLock = NSLock()

    /// A publish path from a request: relative, not empty, no NUL, no `.` or `..` part (split on bytes).
    static func validPublishPath(_ path: String) throws {
        let bytes = Array(path.utf8)
        let parts = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true)
        let dot = [UInt8(ascii: ".")], dotdot = dot + dot
        guard !bytes.isEmpty, bytes.count <= 4096, bytes.first != UInt8(ascii: "/"), !bytes.contains(0), !parts.isEmpty,
              !parts.contains(where: { Array($0) == dot || Array($0) == dotdot }) else {
            throw EngineRouteError.refused(code: "publish", message: "the path must name a file or folder inside your worktree or the workspace")
        }
    }

    /// Ruling S10a-R5: the worktree of an item the agent released, unless a lease holds it again (the engine's removal,
    /// with its auto-commit recorded).
    func engineRemoveWorktree(_ a: EngineRemoveArgs, companyId: String, agentId: String) throws {
        do { try GitWorkspace.validKey(a.key) } catch { return }
        // S10a re-review: only the item's owner asks for its removal here. A holder's release has given the lease up by the
        // time it asks (and a leased worktree is never removed), so any other agent's request does nothing: that worktree
        // is left to the orchestrator's orphan-worktree sweep (`Orchestrator+Leases`), which removes unleased ones.
        guard let item = try workItem(companyId: companyId, key: a.key), item.ownerId == agentId else { return }
        let git = gitWorkspace(root: try engineWorkspace(companyId), companyId: companyId)
        _ = try removeItemWorktree(git: git, companyId: companyId, key: a.key)
    }

    static func code(_ e: SafeGitError) -> String {
        switch e {
        case .tooManyChanges(let files, let bytes): "tooManyChanges \(files) \(bytes)"
        case .badRef: "badRef"
        case .badRev: "badRev"
        case .unreachable: "unreachable"
        default: "io"
        }
    }

    static func message(_ e: SafeGitError) -> String {
        if case .io(let m) = e { return m }
        return "\(e)"
    }

    /// A route refusal of a diff as the `SafeGitError` a local diff would have thrown; anything else is unavailable (never an
    /// empty diff).
    static func safeGitError(_ e: EngineRouteError) -> SafeGitError {
        switch e {
        case .refused(let code, let message):
            let parts = code.split(separator: " ")
            switch parts.first {
            case "tooManyChanges": return .tooManyChanges(files: parts.count > 1 ? Int(parts[1]) ?? 0 : 0, bytes: parts.count > 2 ? Int(parts[2]) ?? 0 : 0)
            case "badRef": return .badRef
            case "badRev": return .badRev
            case "unreachable": return .unreachable
            default: return .io(message)
            }
        case .unavailable:
            return .io("the worktree diff is \(e)")
        }
    }
}
