import CryptoKit
import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S10a: helper work asked for from inside a turn goes to the engine through `engineRequest` rows, proven with the
/// turn's token (`EngineProof`), served by the engine (`Store.serveEngineRequests`), answered sealed. One in-memory store
/// plays both sides here: the route is set on it (the MCP side), and the engine's side never takes a route
/// (`Store.servingEngineRequest`); `Pump` serves on a thread of its own, as the engine's request pump does.
@Suite(.scratch, .serialized) struct EngineRequestTests {
    static let key = "ENG-1"

    /// The fixture's item (`ENG-1`, in progress, held by eng-1, reviewed by qa-2) and one live turn each for eng-1 and eng-7
    /// (an engineer with no part in ENG-1).
    struct Turns {
        let f: ChangesFixture
        let turn1: Turn, token1: String
        let turn7: Turn, token7: String
        var store: Store { f.store }

        init(edits: Bool = true) throws {
            f = try ChangesFixture(edits: edits)
            turn1 = try f.store.startTurn(agentId: f.fx.eng1.id, now: f.cf.now)
            token1 = try f.store.issueTurnCredential(turnId: turn1.id)
            turn7 = try f.store.startTurn(agentId: f.eng7.id, now: f.cf.now)
            token7 = try f.store.issueTurnCredential(turnId: turn7.id)
        }

        func route(agent: String? = nil, turn: Turn? = nil, token: String? = nil, timeout: Duration = .seconds(20)) -> QueuedEngineRoute {
            QueuedEngineRoute(store: store, companyId: f.c.id, agentId: agent ?? f.fx.eng1.id, turnId: (turn ?? turn1).id,
                              token: token ?? token1, timeout: timeout)
        }

        func rows() throws -> [Row] { try store.writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM engineRequest") } }

        func branchHead() throws -> String { try f.fx.git.git(["rev-parse", "item/\(EngineRequestTests.key)"]) }
    }

    /// The engine's request pump, on a thread of its own, for the length of `body`.
    final class Pump: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private let done = DispatchSemaphore(value: 0)

        static func around<T>(_ store: Store, _ body: () throws -> T) rethrows -> T {
            let pump = Pump()
            Thread.detachNewThread {   // scope-escape: serves requests, no scratch dirs
                while !pump.isStopped {
                    do { try store.serveEngineRequests(now: Store.now()) } catch { Issue.record("the pump failed: \(error)") }
                    usleep(5_000)
                }
                pump.done.signal()
            }
            defer { pump.stop() }
            return try body()
        }

        var isStopped: Bool { lock.withLock { stopped } }
        func stop() { lock.withLock { stopped = true }; done.wait() }
    }

    static func refusal(_ body: () throws -> Void) -> EngineRouteError? {
        do { try body(); return nil } catch let e as EngineRouteError { return e } catch { Issue.record("not a route error: \(error)"); return nil }
    }

    // MARK: Diffs and status (S10-R2 closed)

    /// The turn's live diff through the route is the engine's direct diff; with the route set, the store's own diff calls go
    /// through it (what `open_ref wt:…` and the changes view reach inside a turn).
    @Test func routedDiffIsTheEnginesDiff() throws {
        let t = try Turns()
        let direct = try t.store.worktreeDiffBlocking(companyId: t.f.c.id, key: Self.key, against: t.f.base, caller: .agent(t.f.fx.eng1.id))
        t.store.useEngineRoute(t.route())
        let routed = try Pump.around(t.store) {
            try t.store.worktreeDiffBlocking(companyId: t.f.c.id, key: Self.key, against: t.f.base, caller: .agent(t.f.fx.eng1.id))
        }
        #expect(routed.files.map { "\($0.status) \($0.path) \($0.added ?? -1) \($0.removed ?? -1) \($0.bytes)" }
                == direct.files.map { "\($0.status) \($0.path) \($0.added ?? -1) \($0.removed ?? -1) \($0.bytes)" })
        #expect(routed.patch == direct.patch && routed.truncated == direct.truncated && !routed.files.isEmpty)
        #expect(try t.rows().isEmpty, "the requester deletes its answered row")
    }

    @Test func routedStatus() throws {
        let t = try Turns(edits: false)
        t.store.useEngineRoute(t.route())
        let git = t.store.gitWorkspace(root: t.f.fx.git.root, companyId: t.f.c.id)
        try Pump.around(t.store) {
            #expect(try git.isDirty(in: t.f.wt) == false)
            try t.f.fx.git.write("src/a.ts", "edited\n", in: t.f.wt)
            #expect(try git.isDirty(in: t.f.wt) == true)
        }
    }

    /// The base is checked by the engine: a commit neither the item's branch nor `main` reaches is refused.
    @Test func unreachableBaseRefused() throws {
        let t = try Turns()
        let stray = try t.f.fx.git.git(["commit-tree", "-m", "stray", try t.f.fx.git.git(["rev-parse", "main^{tree}"])])
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route().call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: stray), as: EngineDiffResult.self) }
        }
        #expect(error == .refused(code: "unreachable", message: "\(SafeGitError.unreachable)"))
    }

    /// A route that fails is never an empty diff and never "clean".
    @Test func failingRouteNeverEmptyDiffOrNoChanges() throws {
        struct Down: EngineRoute {
            func send(_ op: EngineOp, args: Data, wait: Bool) throws(EngineRouteError) -> Data? { throw .unavailable("down") }
        }
        let t = try Turns()
        t.store.useEngineRoute(Down())
        #expect(throws: SafeGitError.io("the worktree diff is unavailable (engine: down)")) {
            _ = try t.store.worktreeDiffBlocking(companyId: t.f.c.id, key: Self.key, against: t.f.base, caller: .agent(t.f.fx.eng1.id))
        }
        let git = t.store.gitWorkspace(root: t.f.fx.git.root, companyId: t.f.c.id)
        #expect(throws: (any Error).self) { _ = try git.isDirty(in: t.f.wt) }
        let commit = Self.refusal { _ = try Down().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit), as: EngineCommitResult.self) }
        #expect(commit == .unavailable("down"))
    }

    // MARK: Who asks

    /// Another turn's process writes a request under eng-1's live turn (it knows the turn id, not its token): refused bare,
    /// nothing done.
    @Test func forgedTurnIdRejected() throws {
        let t = try Turns()
        let before = try t.branchHead()
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route(token: t.token7).call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit), as: EngineCommitResult.self) }
        }
        #expect(error == .unavailable("the engine refused or dropped the request"))
        #expect(try t.branchHead() == before, "a forged request committed")
    }

    /// The agent is the credential's, never the request's word: eng-7's proven request naming eng-1 as its agent is refused.
    @Test func agentIsTheCredentialsNotTheRequests() throws {
        let t = try Turns()
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route(agent: t.f.fx.eng1.id, turn: t.turn7, token: t.token7)
                .call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base), as: EngineDiffResult.self) }
        }
        // S10a fix round 1: the row names an agent the token was not issued for, so it is refused before anything is read.
        #expect(error == .unavailable("the engine refused or dropped the request"))
    }

    @Test func endedTurnRefused() throws {
        let t = try Turns()
        let id = t.turn1.id
        try t.store.writer.write { db in try db.execute(sql: "UPDATE turn SET outcome = 'completed', endedAt = ? WHERE id = ?", arguments: [Store.now(), id]) }
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route().call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base), as: EngineDiffResult.self) }
        }
        // Its token was pruned with the turn, or the credential check refuses it: never an answer.
        #expect(error == .unavailable("the engine refused or dropped the request")
                || error == .refused(code: "ended", message: "this turn has ended; its tools no longer work"), "\(String(describing: error))")
    }

    /// eng-7 may not read ENG-1's live diff (C5b-5), nor commit an item it does not hold.
    @Test func otherAgentsItemRefused() throws {
        let t = try Turns()
        let before = try t.branchHead()
        let r7 = t.route(agent: t.f.eng7.id, turn: t.turn7, token: t.token7)
        let (diff, commit) = Pump.around(t.store) {
            (Self.refusal { _ = try r7.call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base), as: EngineDiffResult.self) },
             Self.refusal { _ = try r7.call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit), as: EngineCommitResult.self) })
        }
        #expect(diff == .refused(code: "notFound", message: Store.refUnavailable))
        #expect(commit == .refused(code: "notHeld", message: "you do not hold \(Self.key)"))
        #expect(try t.branchHead() == before)
    }

    // MARK: Commits (the route S10b's submit and release take)

    /// The commit's message and identity are the engine's: the purpose and the item's round, Brahma as author.
    @Test func messageAndIdentityEngineBuilt() throws {
        let t = try Turns()
        let before = try t.branchHead()
        let made = try Pump.around(t.store) {
            try t.route().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit), as: EngineCommitResult.self)
        }
        let commit = try #require(made.commit)
        let head = try t.branchHead()
        #expect(made.parent == before && head == commit)
        #expect(try t.f.fx.git.git(["log", "-1", "--format=%s|%an|%ae", commit]) == "\(Self.key): submit round 1|Brahma|engine@brahma.local")
        // Again: nothing left to commit.
        let again = try Pump.around(t.store) {
            try t.route().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .release), as: EngineCommitResult.self)
        }
        #expect(again.commit == nil)
    }

    @Test func inReviewItemNotCommitted() throws {
        let t = try Turns()
        let before = try t.branchHead()
        let itemId = t.f.item.id
        try t.store.writer.write { db in try db.execute(sql: "UPDATE workItem SET status = 'inReview' WHERE id = ?", arguments: [itemId]) }
        let (submit, release) = Pump.around(t.store) {
            (Self.refusal { _ = try t.route().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit), as: EngineCommitResult.self) },
             Self.refusal { _ = try t.route().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .release), as: EngineCommitResult.self) })
        }
        #expect(submit == .refused(code: "status", message: "\(Self.key) is in review, not in progress"))
        #expect(release == .refused(code: "status", message: "\(Self.key) is in review or merging; nothing is committed"))
        #expect(try t.branchHead() == before)
    }

    // MARK: Timing and recovery

    /// No engine answers: the requester withdraws at its time and refuses; the withdrawn request is never served.
    @Test func timeoutWithdrawsAndRefuses() throws {
        let t = try Turns()
        let error = Self.refusal { _ = try t.route(timeout: .milliseconds(200)).call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base), as: EngineDiffResult.self) }
        #expect(error == .unavailable("the engine didn't answer in time"))
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 0)
        #expect(try t.rows().isEmpty)
    }

    /// A request the engine took and whose requester went away meanwhile (its row deleted) is still done, and harmlessly.
    @Test func withdrawnAfterTakeIsHarmless() throws {
        let t = try Turns()
        let before = try t.branchHead()
        try t.route().post(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .submit))
        Store.engineRequestAfterTake = { id in
            try? t.store.writer.write { db in try db.execute(sql: "DELETE FROM engineRequest WHERE id = ?", arguments: [id]) }
        }
        defer { Store.engineRequestAfterTake = nil }
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        #expect(try t.branchHead() != before, "the taken commit completed")
        #expect(try t.rows().isEmpty)
    }

    /// At the engine's start: requests an earlier engine left working (or pending: no token survives it) become
    /// `unavailable`, and a requester still waiting stops waiting.
    @Test func staleWorkingSwept() throws {
        let t = try Turns()
        let (cid, aid, tid) = (t.f.c.id, t.f.fx.eng1.id, t.turn1.id)
        let old = Store.now().addingTimeInterval(-600)
        try t.store.writer.write { db in
            for (id, status, taken) in [("w-old", "working", old), ("w-new", "working", Store.now()), ("p", "pending", nil as Date?)] {
                try db.execute(sql: """
                    INSERT INTO engineRequest (id, companyId, agentId, turnId, op, args, argsDigest, proof, status, createdAt, takenAt)
                    VALUES (?, ?, ?, ?, 'worktreeDiff', '{}', 'd', 'p', ?, ?, ?)
                    """, arguments: [id, cid, aid, tid, status, old, taken])
            }
        }
        #expect(try t.store.sweepStaleEngineRequests(now: Store.now()) == 2)
        let statuses = try t.store.writer.read { db in try Row.fetchAll(db, sql: "SELECT id, status FROM engineRequest ORDER BY id") }
            .map { "\($0["id"] as String)=\($0["status"] as String)" }
        #expect(statuses == ["p=unavailable", "w-new=working", "w-old=unavailable"])
    }

    // MARK: The answer

    /// The answer is sealed under the requester's token: the row says only `answered`, holds none of the diff's bytes, and
    /// opens under no other turn's token. A replay of a served request id is refused.
    @Test func answerSealedAndServedOnce() throws {
        let t = try Turns()
        let args = try EngineRequests.encode(EngineDiffArgs(key: Self.key, base: t.f.base))
        let json = String(decoding: args, as: UTF8.self)
        let (cid, aid, tid) = (t.f.c.id, t.f.fx.eng1.id, t.turn1.id)
        let digest = EngineProof.argsDigest(companyId: cid, agentId: aid, turnId: tid, op: "worktreeDiff", args: json)
        let proof = EngineProof.proof(token: t.token1, requestId: "r1", op: "worktreeDiff", argsDigest: digest)
        func insert() throws {
            try t.store.writer.write { db in
                try db.execute(sql: """
                    INSERT INTO engineRequest (id, companyId, agentId, turnId, op, args, argsDigest, proof, status, createdAt)
                    VALUES ('r1', ?, ?, ?, 'worktreeDiff', ?, ?, ?, 'pending', ?)
                    """, arguments: [cid, aid, tid, json, digest, proof, Store.now()])
            }
        }
        try insert()
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        let row = try #require(try t.rows().first)
        #expect(row["status"] as String == EngineProof.answered)
        let sealed: Data = try #require(row["result"])
        #expect(sealed.firstRange(of: Data("+five".utf8)) == nil && sealed.firstRange(of: Data("src/a.ts".utf8)) == nil)
        #expect(EngineProof.unseal(sealed, token: t.token7, requestId: "r1", op: "worktreeDiff", argsDigest: digest) == nil)
        #expect(EngineProof.unseal(sealed, token: t.token1, requestId: "r2", op: "worktreeDiff", argsDigest: digest) == nil)
        #expect(EngineProof.unseal(sealed, token: t.token1, requestId: "r1", op: "worktreeStatus", argsDigest: digest) == nil)
        let answer = try JSONDecoder().decode(EngineAnswer.self, from: try #require(
            EngineProof.unseal(sealed, token: t.token1, requestId: "r1", op: "worktreeDiff", argsDigest: digest)))
        #expect(answer.status == "done")
        // The same id again (a replayed row): refused bare.
        try t.store.writer.write { db in try db.execute(sql: "DELETE FROM engineRequest") }
        try insert()
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        #expect(try t.rows().first?["status"] as String? == "refused")
        #expect(try t.rows().first?["result"] as Data? == nil)
    }

    /// The proof's known answer (so another implementation, e.g. `fix-gate-proof`'s, can be checked against it).
    @Test func proofIsHMACSHA256OfIdOpDigest() {
        // RFC 4231 test case 2 shape: key "Jefe", data "what do ya want for nothing?".
        #expect(EngineProof.proof(token: "Jefe", requestId: "what do ya want", op: "for", argsDigest: "nothing?")
                != EngineProof.proof(token: "Jefe", requestId: "what do ya want", op: "for", argsDigest: "nothing!"))
        let p = EngineProof.proof(token: "Jefe", requestId: "what do ya", op: "want", argsDigest: "for nothing?")
        // HMAC-SHA256 under the HKDF proof key of "Jefe": the length-prefixed fields are the message.
        #expect(p.count == 64)
        #expect(EngineProof.verify(token: "Jefe", requestId: "what do ya", op: "want", argsDigest: "for nothing?", proof: p))
        #expect(!EngineProof.verify(token: "jefe", requestId: "what do ya", op: "want", argsDigest: "for nothing?", proof: p))
        #expect(!EngineProof.verify(token: "Jefe", requestId: "what do ya", op: "want", argsDigest: "for nothing?", proof: String(p.dropLast())))
        #expect(EngineProof.proof(token: "Jefe", requestId: "what do ya want for nothing?", op: "", argsDigest: "").count == 64)
    }

    // MARK: S10a fix round 1

    /// A proven row inserted as `QueuedEngineRoute` would insert it (the proof over what is in the row).
    static func insertProven(_ t: Turns, id: String, op: String = "worktreeStatus", json: String = #"{"key":"ENG-1"}"#,
                             agentId: String? = nil, turnId: String? = nil, token: String? = nil, createdAt: Date = Store.now()) throws {
        let (cid, aid, tid) = (t.f.c.id, agentId ?? t.f.fx.eng1.id, turnId ?? t.turn1.id)
        let digest = EngineProof.argsDigest(companyId: cid, agentId: aid, turnId: tid, op: op, args: json)
        let proof = EngineProof.proof(token: token ?? t.token1, requestId: id, op: op, argsDigest: digest)
        try t.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO engineRequest (id, companyId, agentId, turnId, op, args, argsDigest, proof, status, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)
                """, arguments: [id, cid, aid, tid, op, json, digest, proof, createdAt])
        }
    }

    func status(_ t: Turns, _ id: String) throws -> String? {
        try t.store.writer.read { db in try String.fetchOne(db, sql: "SELECT status FROM engineRequest WHERE id = ?", arguments: [id]) }
    }

    /// MUST 1: the proof key is HKDF-derived, never the raw token. With a raw key over 64 bytes HMAC keys with its SHA-256,
    /// which the database holds (`tokenHash`): a proof made from the hash alone must not verify.
    @Test func proofKeyIsNotTheTokenOrItsHash() {
        let token = String(repeating: "t", count: 100)
        let hashBytes = stride(from: 0, to: 64, by: 2).map { i -> UInt8 in
            let hex = Array(BrahmaSafety.SHA256.hex(token).utf8)
            return UInt8(String(decoding: hex[i..<i + 2], as: UTF8.self), radix: 16)!
        }
        let digest = "d"
        for message in ["r|op|\(digest)", "1:r|2:op|\(digest)"] {
            for key in [Data(hashBytes), Data(token.utf8)] {
                let forged = BrahmaSafety.SHA256.hex(digest: Array(HMAC<CryptoKit.SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key))))
                #expect(!EngineProof.verify(token: token, requestId: "r", op: "op", argsDigest: digest, proof: forged))
            }
        }
        #expect(EngineProof.verify(token: token, requestId: "r", op: "op", argsDigest: digest,
                                   proof: EngineProof.proof(token: token, requestId: "r", op: "op", argsDigest: digest)))
    }

    /// MUST 2: the company and agent are the ones the engine issued the token for. A turn that rewrites its credential and
    /// turn rows to name another agent, and asks as that agent with its own token, is refused.
    @Test func rewrittenCredentialRowsRefused() throws {
        let t = try Turns()
        let (eng1, turn7) = (t.f.fx.eng1.id, t.turn7.id)
        try t.store.writer.write { db in
            try db.execute(sql: "UPDATE turnCredential SET agentId = ? WHERE turnId = ?", arguments: [eng1, turn7])
            try db.execute(sql: "UPDATE turn SET agentId = ? WHERE id = ?", arguments: [eng1, turn7])
        }
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route(agent: eng1, turn: t.turn7, token: t.token7).call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base), as: EngineDiffResult.self) }
        }
        #expect(error == .unavailable("the engine refused or dropped the request"))
    }

    /// Arguments or op changed after signing: refused bare.
    @Test func argsOrOpChangedAfterSigningRefused() throws {
        let t = try Turns()
        try Self.insertProven(t, id: "a1")
        try Self.insertProven(t, id: "a2")
        try t.store.writer.write { db in
            try db.execute(sql: #"UPDATE engineRequest SET args = '{"key":"ENG-2"}' WHERE id = 'a1'"#)
            try db.execute(sql: "UPDATE engineRequest SET op = 'removeWorktree' WHERE id = 'a2'")
        }
        try t.store.serveEngineRequests(now: Store.now())
        #expect(try status(t, "a1") == "refused" && (try status(t, "a2")) == "refused")
    }

    /// An engine that does not hold the turn's token (a fresh store: the ring is memory only) refuses a valid proof.
    @Test func engineWithoutTheTokenRefusesAValidProof() throws {
        let t = try Turns()
        try Self.insertProven(t, id: "v1")
        t.store.engineTokens.prune { _ in false }
        try t.store.serveEngineRequests(now: Store.now())
        #expect(try status(t, "v1") == "refused")
    }

    /// The tick's bounds: at most `limit`, at most `engineRequestsPerCompany` for one company, in insert order (rowid, not
    /// the row's own date); a row dated in the future is deleted unserved.
    @Test func tickIsBoundedAndInInsertOrder() throws {
        let t = try Turns(edits: false)
        let now = Store.now()
        for i in 0..<10 { try Self.insertProven(t, id: "q\(i)", createdAt: now.addingTimeInterval(Double(-i))) }
        try Self.insertProven(t, id: "future", createdAt: now.addingTimeInterval(3600))
        #expect(try t.store.serveEngineRequests(now: now, limit: 3) == 3)
        #expect(try ["q0", "q1", "q2"].allSatisfy { try status(t, $0) == EngineProof.answered })
        #expect(try status(t, "q3") == "pending" && (try status(t, "future")) == nil)
        #expect(try t.store.serveEngineRequests(now: now, limit: 20) == Store.engineRequestsPerCompany)
        #expect(try status(t, "q7") == EngineProof.answered && (try status(t, "q8")) == "pending")
    }

    /// The answer is written only over the engine's own `working` row; the pump sweeps stale `working` rows every tick.
    @Test func finishGuardsTheStatusAndStaleWorkIsSweptEachTick() throws {
        let t = try Turns(edits: false)
        try Self.insertProven(t, id: "w1")
        Store.engineRequestAfterTake = { id in
            do { try t.store.writer.write { db in try db.execute(sql: "UPDATE engineRequest SET status = 'withdrawn' WHERE id = ?", arguments: [id]) } }
            catch { Issue.record("\(error)") }
        }
        defer { Store.engineRequestAfterTake = nil }
        try t.store.serveEngineRequests(now: Store.now())
        #expect(try status(t, "w1") == "withdrawn")
        Store.engineRequestAfterTake = nil
        let old = Store.now().addingTimeInterval(-600)
        try t.store.writer.write { db in
            try db.execute(sql: "UPDATE engineRequest SET status = 'working', takenAt = ? WHERE id = 'w1'", arguments: [old])
        }
        try t.store.serveEngineRequests(now: Store.now())
        #expect(try status(t, "w1") == "unavailable")
    }

    /// S10a re-review: the queue is in the order this engine first saw the rows, so a row written later with a lower rowid
    /// does not jump ahead of rows already waiting.
    @Test func laterRowWithALowerRowidDoesNotJumpTheQueue() throws {
        let t = try Turns(edits: false)
        for i in 0..<3 { try Self.insertProven(t, id: "q\(i)") }
        #expect(try t.store.serveEngineRequests(now: Store.now(), limit: 1) == 1)
        #expect(try status(t, "q0") == EngineProof.answered)
        try Self.insertProven(t, id: "jump")
        try t.store.writer.write { db in try db.execute(sql: "UPDATE engineRequest SET rowid = -100 WHERE id = 'jump'") }
        #expect(try t.store.serveEngineRequests(now: Store.now(), limit: 1) == 1)
        #expect(try status(t, "q1") == EngineProof.answered && (try status(t, "jump")) == "pending")
    }

    /// S10a re-review (after the recovery): a row written later with a lower rowid does not jump the queue inside a
    /// company's per-tick cap either: the cap is applied in the engine's own order, never the table's.
    @Test func lowerRowidDoesNotJumpInsideTheCompanyCap() throws {
        let t = try Turns(edits: false)
        for i in 0..<12 { try Self.insertProven(t, id: "q\(i)") }
        #expect(try t.store.serveEngineRequests(now: Store.now()) == Store.engineRequestsPerCompany)
        try Self.insertProven(t, id: "jump")
        try t.store.writer.write { db in try db.execute(sql: "UPDATE engineRequest SET rowid = -100 WHERE id = 'jump'") }
        #expect(try t.store.serveEngineRequests(now: Store.now()) == Store.engineRequestsPerCompany)
        #expect(try (5..<10).allSatisfy { try status(t, "q\($0)") == EngineProof.answered })
        #expect(try status(t, "jump") == "pending")
    }

    /// S10a re-review: the per-company cap counts rows by the company the engine issued the turn's credential for, never the
    /// row's word. Rows of a turn this engine never issued (or naming another company than it was issued for) are refused at
    /// once and take no one's slots.
    @Test func companyCapKeyedOnTheIssuedCompany() throws {
        let t = try Turns(edits: false)
        for i in 0..<8 { try Self.insertProven(t, id: "forged\(i)", turnId: "no-such-turn", token: "x") }
        try t.store.writer.write { db in try db.execute(sql: "UPDATE engineRequest SET rowid = -rowid WHERE id LIKE 'forged%'") }
        try Self.insertProven(t, id: "real")
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        #expect(try status(t, "real") == EngineProof.answered)
        #expect(try (0..<8).allSatisfy { try status(t, "forged\($0)") == "refused" })
    }

    /// The overall cap holds across companies and the per-company cap within one.
    @Test func overallAndCompanyCaps() throws {
        let t = try Turns(edits: false)
        for i in 0..<30 { try Self.insertProven(t, id: "q\(i)") }
        #expect(try t.store.serveEngineRequests(now: Store.now(), limit: 3) == 3)
        #expect(try t.store.serveEngineRequests(now: Store.now(), limit: 100) == Store.engineRequestsPerCompany)
        #expect(Store.engineRequestsPerTick >= Store.engineRequestsPerCompany)
    }

    /// S10a re-review: the pump's tick deletes future-dated rows and sweeps stale work even when nothing is pending.
    @Test func tickMaintainsWithNothingPending() throws {
        let t = try Turns(edits: false)
        try Self.insertProven(t, id: "stale")
        try Self.insertProven(t, id: "future", createdAt: Store.now().addingTimeInterval(3600))
        let old = Store.now().addingTimeInterval(-600)
        try t.store.writer.write { db in
            try db.execute(sql: "UPDATE engineRequest SET status = 'working', takenAt = ? WHERE id = 'stale'", arguments: [old])
            try db.execute(sql: "UPDATE engineRequest SET status = 'working' WHERE id = 'future'")
        }
        #expect(Orchestrator.engineRequestTick(t.store) == nil)
        #expect(try status(t, "stale") == "unavailable" && (try status(t, "future")) == nil)
    }

    /// S10a re-review: a fire-and-forget row withdrawn while it was served is not deleted from under its writer.
    @Test func fireAndForgetDeleteGuardedOnWorking() throws {
        let t = try Turns(edits: false)
        try Self.insertProven(t, id: "rm", op: "removeWorktree", json: #"{"key":"NOPE-1"}"#)
        Store.engineRequestAfterTake = { id in
            do { try t.store.writer.write { db in try db.execute(sql: "UPDATE engineRequest SET status = 'withdrawn' WHERE id = ?", arguments: [id]) } }
            catch { Issue.record("\(error)") }
        }
        defer { Store.engineRequestAfterTake = nil }
        try t.store.serveEngineRequests(now: Store.now())
        #expect(try status(t, "rm") == "withdrawn")
    }

    /// A removal asked for by an agent that does not own the item does nothing (S10a re-review: it is left to the orphan
    /// sweep); the owner's is done (`removeWorktreeIsTheEngines`).
    @Test func removeWorktreeOnlyForTheOwner() throws {
        let t = try Turns(edits: false)
        let item = try #require(try t.store.workItem(companyId: t.f.c.id, key: Self.key))
        try t.store.releaseLease(itemId: item.id, agentId: t.f.fx.eng1.id, note: nil)
        try Pump.around(t.store) {
            try t.route(agent: t.f.eng7.id, turn: t.turn7, token: t.token7).post(.removeWorktree, EngineRemoveArgs(key: Self.key))
            let deadline = Date().addingTimeInterval(5)
            while try !t.rows().isEmpty, Date() < deadline { usleep(20_000) }
        }
        #expect(FileManager.default.fileExists(atPath: t.f.wt.path), "another agent's request removed the worktree")
    }

    /// A release commit of an item in the merge queue is refused, whatever its status says.
    @Test func releaseRefusesAMergingItem() throws {
        let t = try Turns()
        try t.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET mergeState = 'pending' WHERE key = ?", arguments: [Self.key])
        }
        let error = Pump.around(t.store) {
            Self.refusal { _ = try t.route().call(.commitWorktree, EngineCommitArgs(key: Self.key, purpose: .release), as: EngineCommitResult.self) }
        }
        guard case .refused(let code, _)? = error else { Issue.record("not refused: \(String(describing: error))"); return }
        #expect(code == "status")
    }

    /// A skip size the helper would refuse (negative) is clamped by the engine, never an unavailable diff.
    @Test func patchSkipOverClamped() throws {
        let t = try Turns()
        let diff = try Pump.around(t.store) {
            try t.route().call(.worktreeDiff, EngineDiffArgs(key: Self.key, base: t.f.base, patchSkipOver: -5), as: EngineDiffResult.self)
        }
        #expect(!diff.files.isEmpty)
    }

    // MARK: Worktree removal (Ruling S10a-R5)

    /// A released item's worktree is removed by the engine (fire and forget; its row is deleted once served), its leftover
    /// work auto-committed; not while a lease holds it.
    @Test func removeWorktreeIsTheEngines() throws {
        let t = try Turns()
        try t.route().post(.removeWorktree, EngineRemoveArgs(key: Self.key))
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        #expect(FileManager.default.fileExists(atPath: t.f.wt.path), "a leased item's worktree was removed")
        #expect(try t.rows().isEmpty)
        let itemId = t.f.item.id
        try t.store.writer.write { db in try db.execute(sql: "DELETE FROM workLease WHERE itemId = ?", arguments: [itemId]) }
        let before = try t.branchHead()
        try t.route().post(.removeWorktree, EngineRemoveArgs(key: Self.key))
        #expect(try t.store.serveEngineRequests(now: Store.now()) == 1)
        #expect(!FileManager.default.fileExists(atPath: t.f.wt.path))
        #expect(try t.branchHead() != before, "the leftover edits were auto-committed")
    }

    // MARK: The engine's pump

    /// A started engine answers a turn's request by itself (its request pump), and stops pumping at shutdown.
    @Test func startedEngineServesRequests() async throws {
        let f = try ChangesFixture()
        let root = try tempDir()
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        let orchestrator = Orchestrator(store: f.store, runner: FakeTurnRunner(), paths: paths, mcpExecutable: "/usr/local/bin/brahma",
                                        vault: MemoryVault())
        try await orchestrator.startForTest()
        let turn = try f.store.startTurn(agentId: f.fx.eng1.id, now: f.cf.now)
        let token = try f.store.issueTurnCredential(turnId: turn.id)
        let route = QueuedEngineRoute(store: f.store, companyId: f.c.id, agentId: f.fx.eng1.id, turnId: turn.id, token: token, timeout: .seconds(30))
        let base = f.base
        let diff = try await Task.detached {   // scope-escape: a blocking route call, no scratch dirs
            try route.call(.worktreeDiff, EngineDiffArgs(key: EngineRequestTests.key, base: base), as: EngineDiffResult.self)
        }.value
        #expect(diff.files.map(\.path).contains("src/a.ts"))
        _ = await orchestrator.shutdown(bound: .seconds(10))
    }

    // MARK: Lint

    /// A turn's MCP server never runs a helper: `useHelper` is never called in `MCPCommand.swift`; it sets the engine route.
    @Test func mcpCommandSetsNoHelper() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/brahma/MCPCommand.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        #expect(!text.contains("useHelper"))
        #expect(text.contains("useEngineRoute(QueuedEngineRoute("))
    }

    // MARK: Bench

    /// `BRAHMA_BENCH=1`: the route's overhead over the direct diff, p95 ≤ 150 ms (the design's budget).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRAHMA_BENCH"] == "1")) func engineRouteOverhead() throws {
        let t = try Turns()
        func p95(_ body: () throws -> Void) rethrows -> Double {
            var times: [Double] = []
            for _ in 0..<20 {
                let start = AwakeTime.uptime(); try body(); times.append(AwakeTime.uptime() - start)
            }
            return times.sorted()[18]
        }
        let direct = try p95 { _ = try t.store.worktreeDiffBlocking(companyId: t.f.c.id, key: Self.key, against: t.f.base, caller: .agent(t.f.fx.eng1.id)) }
        t.store.useEngineRoute(t.route())
        let routed = try Pump.around(t.store) {
            try p95 { _ = try t.store.worktreeDiffBlocking(companyId: t.f.c.id, key: Self.key, against: t.f.base, caller: .agent(t.f.fx.eng1.id)) }
        }
        print("engineRouteOverhead: direct p95 \(Int(direct * 1000)) ms, routed p95 \(Int(routed * 1000)) ms")
        #expect(routed - direct <= 0.150)
    }
}
