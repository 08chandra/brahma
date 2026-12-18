import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Task 10 fix round 1 (X8-54): an issue flooded past the comment read cap (Ruling X8-49 (d)) is read again on a backoff that
/// doubles up to `PRLandingMachine.commentFloodMaxBackoff`, not on every pass; the owner is told once per comment for good
/// (an alert the owner answered is not raised again); and the owner can skip the comment (never sent), with the principal.
@Suite(.scratch, .serialized) struct CommentFloodTests {
    typealias World = SyncBackTests.World
    static let repo = SyncBackTests.repo
    static let t0 = SyncBackTests.t0

    /// The world's GitHub and database, under a machine whose clock the test moves.
    static func clocked(_ s: World, _ clock: TestClock) throws -> PRLandingMachine {
        let stage = s.w.env.stage(github: s.github, gate: NoChannelGate(), push: GitPush(runner: s.w.runner, tempRoot: try tempDir()))
        return PRLandingMachine(store: s.store, github: s.github, gate: s.w.gate, push: stage, repo: { _ in SyncBackTests.repo },
                                clock: clock.function)
    }

    static func flood(_ s: World, issue: Int) {
        s.github.setCommentPageSize(2)
        for n in 0..<(2 * PRLandingMachine.commentPageCap + 1) { s.github.addComment(repo, issue: issue, user: "mallory", body: "flood \(n)") }
    }

    @Test func backoffDoublesUpToTheCap() {
        let base = PRLandingMachine.commentFloodBackoff
        #expect(PRLandingMachine.commentFloodDelay(attempt: 1) == base)
        #expect(PRLandingMachine.commentFloodDelay(attempt: 2) == 2 * base)
        #expect(PRLandingMachine.commentFloodDelay(attempt: 3) == 4 * base)
        #expect(PRLandingMachine.commentFloodDelay(attempt: 40) == PRLandingMachine.commentFloodMaxBackoff)
        #expect(PRLandingMachine.commentFloodDelay(attempt: Int.max) == PRLandingMachine.commentFloodMaxBackoff)
        #expect(PRLandingMachine.commentFloodMaxBackoff == 6 * 3600)
    }

    @Test func floodedCommentBacksOffAndTellsTheOwnerOnceForGood() async throws {
        let s = try World()
        let clock = TestClock(Self.t0)
        let machine = try Self.clocked(s, clock)
        let item = try s.start(try s.imported(7, "Flooded"))
        Self.flood(s, issue: 7)
        func reads() -> Int { s.github.requests.filter { $0.hasPrefix("GET /repos/acme/app/issues/7/comments") }.count }
        func alerts() throws -> Int {
            try s.count("SELECT COUNT(*) FROM ask WHERE kind = 'engineAlert' AND subjectId LIKE '%issue-comment-read-capped%'")
        }
        let cap = PRLandingMachine.commentPageCap
        await machine.syncComments(companyId: s.company.id)
        #expect(try alerts() == 1 && reads() == cap)
        var row = try s.row(item, .pickedUp)
        #expect(row.state == .pending && row.floodCount == 1)
        #expect(row.notBefore == Self.t0.addingTimeInterval(PRLandingMachine.commentFloodDelay(attempt: 1)), "\(String(describing: row.notBefore))")

        // Inside the backoff: not read again, however often the step runs.
        clock.advance(PRLandingMachine.commentFloodBackoff - 1)
        await machine.syncComments(companyId: s.company.id)
        await machine.syncComments(companyId: s.company.id)
        #expect(reads() == cap, "held until the backoff ends")

        // Past it: read once more, still flooded — the next wait is twice as long.
        clock.advance(1)
        await machine.syncComments(companyId: s.company.id)
        #expect(reads() == 2 * cap)
        row = try s.row(item, .pickedUp)
        #expect(row.floodCount == 2 && row.notBefore == clock.now.addingTimeInterval(2 * PRLandingMachine.commentFloodBackoff))

        // The owner answered the alert: still flooded, it is never raised again for this comment.
        try s.sql("UPDATE ask SET status = 'answered' WHERE kind = 'engineAlert' AND subjectId LIKE '%issue-comment-read-capped%'")
        clock.advance(2 * PRLandingMachine.commentFloodBackoff)
        await machine.syncComments(companyId: s.company.id)
        #expect(try alerts() == 1 && reads() == 3 * cap, "told once per comment, for good")
        #expect(s.posts().isEmpty)

        // The flood gone: after the backoff the comment goes out, and the backoff is forgotten.
        s.github.update(Self.repo) { $0.issueComments[7] = [] }
        clock.advance(PRLandingMachine.commentFloodMaxBackoff)
        await machine.syncComments(companyId: s.company.id)
        row = try s.row(item, .pickedUp)
        #expect(row.state == .posted && s.posts().count == 1)
        #expect(row.floodCount == 0 && row.notBefore == nil)
    }

    /// The owner skips a held comment: it is never sent nor read again, and stays skipped (the request is not made again). Only
    /// a pending or sending comment can be skipped; an agent process is refused before any lookup.
    @Test func ownerSkipsAHeldComment() async throws {
        let s = try World()
        let clock = TestClock(Self.t0)
        let machine = try Self.clocked(s, clock)
        let item = try s.start(try s.imported(7, "Flooded"))
        Self.flood(s, issue: 7)
        await machine.syncComments(companyId: s.company.id)
        let held = try s.row(item, .pickedUp)
        #expect(held.state == .pending)
        #expect(try s.store.heldIssueComments(companyId: s.company.id).map(\.requestId) == [held.requestId])

        let owner = try OwnerPrincipal.mint()
        try OwnerPrincipal.simulatingAgentProcess {
            #expect(throws: WorkError.forbidden(OwnerPrincipal.refusal)) {
                try s.store.skipIssueComment(companyId: s.company.id, requestId: held.requestId, owner: owner)
            }
        }
        #expect(try s.row(item, .pickedUp).state == .pending)
        #expect(throws: WorkError.self) { try s.store.skipIssueComment(companyId: "other", requestId: held.requestId, owner: owner) }
        try s.store.skipIssueComment(companyId: s.company.id, requestId: held.requestId, owner: owner)
        let skipped = try s.row(item, .pickedUp)
        #expect(skipped.state == .skipped && skipped.notBefore == nil)
        #expect(skipped.lastError == IssueComment.skippedText)
        #expect(try s.store.heldIssueComments(companyId: s.company.id).isEmpty)
        // Skipped for good: a second skip is refused, and later passes neither read nor post it.
        #expect(throws: WorkError.self) { try s.store.skipIssueComment(companyId: s.company.id, requestId: held.requestId, owner: owner) }
        let before = s.github.requests.count
        s.github.update(Self.repo) { $0.issueComments[7] = [] }
        clock.advance(PRLandingMachine.commentFloodMaxBackoff)
        await machine.syncComments(companyId: s.company.id)
        #expect(s.github.requests.count == before && s.posts().isEmpty)
        #expect(try s.store.issueComments(itemId: item.id).map(\.state) == [.skipped])
    }

    /// Task 10 fix round 2 (3): a skip voids the comment's owner card for its slot — a waiting one superseded, an approval not
    /// yet used forgotten — and resolves the comment's flood alert.
    @Test func skipVoidsTheCardAndResolvesTheFloodAlert() async throws {
        let s = try World()
        let owner = try OwnerPrincipal.mint()
        // A waiting card (an untrusted issue's comment asks).
        let asked = try s.start(try s.imported(8, "Untrusted", trusted: false))
        await s.sync()
        let card = try #require(try s.w.cards().first { $0.itemId == asked.id })
        #expect(card.status == .pendingOwner)
        try s.store.skipIssueComment(companyId: s.company.id, requestId: try s.row(asked, .pickedUp).requestId, owner: owner)
        #expect(try s.w.cards().first { $0.id == card.id }?.status == .superseded)
        #expect(try s.w.approvals().filter { $0.itemId == asked.id }.isEmpty)

        // An approved card not yet used is forgotten too.
        let approved = try s.start(try s.imported(9, "Approved", trusted: false))
        await s.sync()
        let second = try #require(try s.w.cards().first { $0.itemId == approved.id })
        try s.store.ownerDecide(askId: second.id, approve: true, owner: .test)
        try s.store.skipIssueComment(companyId: s.company.id, requestId: try s.row(approved, .pickedUp).requestId, owner: owner)
        #expect(try s.w.approvals().filter { $0.itemId == approved.id }.isEmpty)
        await s.sync()
        #expect(s.comments(9).isEmpty)

        // The flood alert of a skipped comment resolves.
        let clock = TestClock(Self.t0)
        let machine = try Self.clocked(s, clock)
        let flooded = try s.start(try s.imported(7, "Flooded"))
        Self.flood(s, issue: 7)
        await machine.syncComments(companyId: s.company.id)
        func pendingAlerts() throws -> Int {
            try s.count("SELECT COUNT(*) FROM ask WHERE kind = 'engineAlert' AND status = 'pendingOwner' AND subjectId LIKE '%issue-comment-read-capped%'")
        }
        #expect(try pendingAlerts() == 1)
        try s.store.skipIssueComment(companyId: s.company.id, requestId: try s.row(flooded, .pickedUp).requestId, owner: owner)
        #expect(try pendingAlerts() == 0)
    }

    /// Task 10 fix round 2 (4): a skipped `sending` record — its outcome unknown — never says "never sent".
    @Test func skippingASendingCommentSaysItMayBeOnGitHub() async throws {
        let s = try World()
        let item = try s.start(try s.imported(7, "Lost answer"))
        s.github.failNextComment(.lostResponse)
        await s.sync()
        let sending = try s.row(item, .pickedUp)
        #expect(sending.state == .sending)
        let skipped = try s.store.skipIssueComment(companyId: s.company.id, requestId: sending.requestId, owner: try OwnerPrincipal.mint())
        #expect(skipped.state == .skipped && skipped.lastError == IssueComment.skippedUnknownText)
        #expect(IssueComment.skippedUnknownText == "skipped by the owner: outcome unknown — it may already be on GitHub")
        #expect(try s.row(item, .pickedUp).lastError == IssueComment.skippedUnknownText)
        #expect(try s.count("SELECT COUNT(*) FROM activityEvent WHERE text LIKE '%outcome unknown — it may already be on GitHub%'") == 1)
    }

    /// Task 10 fix round 2 (6): a hold for any reason but a flood ends the flood backoff; a later flood starts from the first delay.
    @Test func nonFloodHoldResetsTheBackoff() async throws {
        let s = try World()
        let clock = TestClock(Self.t0)
        let machine = try Self.clocked(s, clock)
        let item = try s.start(try s.imported(7, "Flooded"))
        Self.flood(s, issue: 7)
        await machine.syncComments(companyId: s.company.id)
        #expect(try s.row(item, .pickedUp).floodCount == 1)
        clock.advance(PRLandingMachine.commentFloodBackoff)
        s.w.gate.inner = RulesGate(killSwitch: true)
        await machine.syncComments(companyId: s.company.id)
        let held = try s.row(item, .pickedUp)
        #expect(held.lastError == "kill switch" && held.floodCount == 0 && held.notBefore == nil, "\(held)")
    }

    /// `brahma issues <co> list` shows the held comments with why; `skip-comment <requestId>` skips one as the owner (additive:
    /// the other actions are unchanged); from an agent's shell it is refused and nothing changes.
    @Test(.tags(.process)) func cliListsAndSkipsAHeldComment() throws {
        let (owner, store, company) = try IssuesTrustCommandTests.home()
        let item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Flooded"))
        let now = Store.now()
        let requestId = "\(item.id)-picked-up"
        try store.writer.write { db in
            try IssueComment(requestId: requestId, companyId: company.id, itemId: item.id, kind: .pickedUp, prNumber: nil, repo: "acme/app",
                             issueNumber: 7, body: "b", state: .pending, lastError: "issue #7 has more than 10 pages of comments",
                             createdAt: now, updatedAt: now, floodCount: 1, notBefore: now.addingTimeInterval(600)).insert(db)
        }
        let listed = try floodCLI(["issues", "Acme", "list"], home: owner.url)
        #expect(listed.status == 0 && listed.stdout.contains("held issue comments:")
                && listed.stdout.contains("  \(requestId)  acme/app#7: issue #7 has more than 10 pages"), "\(listed.stdout)")
        let agent = try floodCLI(["issues", "Acme", "skip-comment", requestId], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(agent.status != 0, "\(agent.stdout)")
        #expect(try store.issueComments(itemId: item.id).first?.state == .pending)
        let unknown = try floodCLI(["issues", "Acme", "skip-comment", "nope-picked-up"], home: owner.url)
        #expect(unknown.status == 1 && unknown.stderr.contains("no comment nope-picked-up waiting to be sent"), "\(unknown.stderr)")
        let skipped = try floodCLI(["issues", "Acme", "skip-comment", requestId], home: owner.url)
        #expect(skipped.status == 0 && skipped.stdout.contains("skipped issue comment \(requestId)"), "\(skipped.stderr)")
        #expect(try store.issueComments(itemId: item.id).first?.state == .skipped)
        #expect(!(try floodCLI(["issues", "Acme", "list"], home: owner.url).stdout.contains("held issue comments:")))
        #expect(try floodCLI(["issues", "Acme", "skip-comment"], home: owner.url).status != 0, "one request id")
    }
}

/// `brahma` as the owner runs it, with the test home's file stores (never the Keychain).
private func floodCLI(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}
