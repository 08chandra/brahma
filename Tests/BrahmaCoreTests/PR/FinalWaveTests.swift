import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 final wave: the landing machine enforces `GitHubRules` under any gate (`GitHubRulesFloor`); a resubmit after a landing
/// ended never leaves its request stuck `handedToPR` (a fresh landing on a fresh branch, Ruling X8-59, or a refusal up front).
@Suite(.scratch, .serialized) struct FinalWaveTests {
    typealias World = PRLandingMachineTests.World
    static let repo = PRLandingMachineTests.repo

    /// A gate that forgot every rule: it lets everything run on its own.
    struct ForgetfulGate: PRActionGate {
        func decide(_ r: PRActionRequest) async -> PRActionDecision { .auto }
    }

    /// A synchronous write (the async overload is picked inside async tests).
    static func exec(_ store: Store, _ sql: String, _ arguments: StatementArguments) throws {
        try store.writer.write { db in try db.execute(sql: sql, arguments: arguments) }
    }

    static func request(_ w: World, _ item: WorkItem) throws -> MergeRequest? {
        try w.store.writer.read { db in
            try MergeRequest.filter(Column("itemId") == item.id).order(Column("number").desc).fetchOne(db)
        }
    }

    /// The push stayed an owner ask for `reason`: nothing pushed, one card.
    static func expectAsked(_ w: World, _ item: WorkItem, _ reason: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let landing = try w.landing(item)
        #expect(landing.state == .pushing && landing.lastError == "waiting for the owner: \(reason)", "\(landing)", sourceLocation: sourceLocation)
        #expect(w.runner.pushes.isEmpty, sourceLocation: sourceLocation)
        #expect(try w.cards().count == 1, sourceLocation: sourceLocation)
    }

    // MARK: C6 — GitHubRules inside the machine

    @Test func floorLetsACleanPushRun() async throws {
        let w = try World(gate: ForgetfulGate())
        let (item, sha) = try w.handedOff("Clean change", ["src/a.swift": "let a = 1\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        #expect(try w.landing(item).state == .open)
        #expect(try w.cards().isEmpty)
    }

    @Test func floorFirstPushAsks() async throws {
        let w = try World(firstPushDone: false, gate: ForgetfulGate())
        let (item, sha) = try w.handedOff("First", ["src/a.swift": "let a = 1\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.expectAsked(w, item, "the company's first push to GitHub asks you first")
    }

    @Test func floorTaintedItemAsks() async throws {
        let w = try World(gate: ForgetfulGate())
        let (item, sha) = try w.handedOff("Outside", ["src/a.swift": "let a = 1\n"])
        try EngineMergeTests.markTainted(w.store, itemId: item.id)
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.expectAsked(w, item, "this change comes from tainted input (the item)")
    }

    @Test func floorTaintedSessionAsks() async throws {
        let w = try World(gate: ForgetfulGate())
        let (item, sha) = try w.handedOff("Session", ["src/a.swift": "let a = 1\n"])
        try w.store.markTainted(agentId: w.eng.id, source: "github issue #3 by mallory")
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.expectAsked(w, item, "this change comes from tainted input (the session)")
    }

    @Test func floorPublicRepoPushAsks() async throws {
        let w = try World(gate: ForgetfulGate(), visibility: "public")
        let (item, sha) = try w.handedOff("Public", ["src/a.swift": "let a = 1\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.expectAsked(w, item, "the repository is public, not private")
    }

    @Test func floorGitHubDirectoryAsks() async throws {
        let w = try World(gate: ForgetfulGate())
        let (item, sha) = try w.handedOff("Workflow", [".github/scripts/ci.sh": "echo hi\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.expectAsked(w, item, "the change touches .github/ (.github/workflows/ or what a workflow runs from there), which runs "
                             + "with the repository's secrets")
    }

    @Test func floorNeverLoosensTheInnerGate() async {
        let r = PRActionRequest(type: .pushBranch, companyId: "c", itemId: "i", taintedSession: false, itemTainted: false,
                                externalInput: false, firstUse: false, repoVisibility: "private")
        #expect(await GitHubRulesFloor(inner: NoChannelGate()).decide(r) == .refuse(rule: LandingMode.needsChannelText))
        #expect(await GitHubRulesFloor(inner: PRLandingMachineTests.AskOpenGate()).decide(
            PRActionRequest(type: .openPR, companyId: "c", itemId: "i", taintedSession: false, itemTainted: false, externalInput: false,
                            firstUse: false, repoVisibility: "private")) == .ask(reason: "open-pr asks the owner"))
        #expect(await GitHubRulesFloor(inner: ForgetfulGate()).decide(r) == .auto)
    }

    // MARK: C5 — a resubmit after the landing ended

    @Test func sameCommitAfterCloseStartsAFreshLanding() async throws {
        let w = try World()
        let (item, sha) = try w.handedOff("Closed then again", ["c.txt": "c\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        let first = try w.landing(item)
        w.github.update(Self.repo) { $0.pulls[0].state = "closed" }
        await w.machine.advance(itemId: item.id)
        #expect(try w.landing(item).state == .closedUpstream)
        // The agent resubmits the very same commit: the queue hands it off again.
        try w.handOff(item, sha)
        await w.machine.begin(item: item, verifiedSHA: sha)
        let again = try w.landing(item)
        #expect(again.state == .open && again.prNumber == 2, "\(again)")
        #expect(again.branch == first.branch + "-2", "\(again.branch)")
        #expect(w.github.snapshot(Self.repo)?.branches[first.branch] == sha, "the old branch is left as it was")
        #expect(try Self.request(w, item)?.status == .handedToPR)
    }

    @Test func sameCommitAfterAbandonStartsAFreshLanding() async throws {
        let w = try World()
        let (item, sha) = try w.handedOff("Abandoned then again", ["c.txt": "c\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        try await w.machine.abandon(itemId: item.id, reason: "later", owner: OwnerPrincipal.test)
        #expect(try Self.request(w, item)?.status == .bounced)
        // The hand-off made again for the abandoned landing (no new request) changes nothing.
        await w.machine.begin(item: item, verifiedSHA: sha)
        #expect(try w.landing(item).state == .abandoned)
        try w.handOff(item, sha)
        await w.machine.begin(item: item, verifiedSHA: sha)
        let again = try w.landing(item)
        #expect(again.state == .open && again.branch.hasSuffix("-2") && again.prNumber == 2, "\(again)")
    }

    /// Ruling X8-59: a new commit after a close goes to a fresh branch — the closed PR's branch is never pushed over.
    @Test func newCommitAfterCloseUsesAFreshBranch() async throws {
        let w = try World()
        let (item, sha) = try w.handedOff("New after close", ["c.txt": "c\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        let first = try w.landing(item)
        w.github.update(Self.repo) { $0.pulls[0].state = "closed" }
        await w.machine.advance(itemId: item.id)
        let sha2 = try w.env.commit(["c.txt": "c2\n"])
        try w.handOff(item, sha2)
        await w.machine.begin(item: item, verifiedSHA: sha2)
        let second = try w.landing(item)
        #expect(second.state == .open && second.branch == first.branch + "-2" && second.pushedSHA == sha2, "\(second)")
        #expect(w.runner.pushes.last == "\(sha2):refs/heads/\(first.branch)-2")
        #expect(w.github.snapshot(Self.repo)?.branches[first.branch] == sha)
        // Closed again, then a third commit: `-3`.
        w.github.update(Self.repo) { $0.pulls[1].state = "closed" }
        await w.machine.advance(itemId: item.id)
        let sha3 = try w.env.commit(["c.txt": "c3\n"])
        try w.handOff(item, sha3)
        await w.machine.begin(item: item, verifiedSHA: sha3)
        #expect(try w.landing(item).branch == first.branch + "-3")
    }

    /// The same commit after GitHub merged it: refused up front — the request is bounced with the reason, nothing pushed.
    @Test func sameCommitAfterMergeIsRefusedNotStuck() async throws {
        let w = try World()
        let (item, sha) = try w.handedOff("Merged then again", ["m.txt": "m\n"])
        await w.machine.begin(item: item, verifiedSHA: sha)
        try Self.exec(w.store, "UPDATE prLanding SET state = 'merged', updatedAt = ? WHERE itemId = ?",
                      [Date(timeIntervalSince1970: 1_700_000_000), item.id])
        try Self.exec(w.store, "UPDATE mergeRequest SET status = 'bounced' WHERE itemId = ?", [item.id])
        let pushes = w.runner.pushes.count
        try w.handOff(item, sha)
        await w.machine.begin(item: item, verifiedSHA: sha)
        let request = try #require(try Self.request(w, item))
        #expect(request.status == .bounced, "never a stuck handedToPR")
        #expect(request.detail == Store.alreadyMergedResubmitText(sha: sha, pr: "PR #1"), "\(request.detail ?? "nil")")
        #expect(try w.store.workItem(id: item.id)?.status == .inProgress)
        #expect(w.runner.pushes.count == pushes)
        #expect(try w.landing(item).state == .merged)
    }

    // MARK: D — minors

    /// Human-merge mode: a check that fails after the landing went `mergeable` brings it back (open, then the failure is read).
    @Test func humanMergeLaterFailingCheckComesBack() async throws {
        let w = try EngineMergeTests.world(engineMerge: false)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = EngineMergeTests.Ticks()
        let (item, sha) = try await EngineMergeTests.mergeable(w, step, ticks, "Fails later")
        w.github.update(Self.repo) {
            $0.checkRuns = [.init(name: "ci", headSHA: sha, conclusion: "failure")]
            $0.pulls[0].mergeableOverride = "blocked"
        }
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state != .mergeable)
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .checksFailed, "\(landing)")
        #expect(try w.store.workItem(id: item.id)?.status == .inProgress)
    }

    /// A failed read of GitHub holds with GitHub's (or the transport's) words marked remote: shown "GitHub said:" — in the PR
    /// step's read and in the machine's.
    @Test func gitHubReadErrorIsRemote() async throws {
        let w = try EngineMergeTests.world(engineMerge: false)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = EngineMergeTests.Ticks()
        let (item, _) = try await PRStepTests.openPR(w, "Read fails")
        w.github.setDown(true)
        await step.tick(now: ticks.next())
        let stepped = try w.landing(item)
        #expect(stepped.lastError?.hasPrefix("could not read PR #1 on GitHub: ") == true && stepped.holdOrigin == .remote, "\(stepped)")
        try Self.exec(w.store, "UPDATE prLanding SET lastError = NULL, holdOrigin = NULL WHERE itemId = ?", [item.id])
        await w.machine.advance(itemId: item.id)
        let advanced = try w.landing(item)
        #expect(advanced.lastError?.hasPrefix("could not read PR #1 on GitHub: ") == true && advanced.holdOrigin == .remote, "\(advanced)")
    }

    /// The push token's encoded forms in a child's output are redacted too: percent-encoded (either case), JSON-escaped, and
    /// base64 at every alignment (an `Authorization: Basic` value), standard and URL-safe.
    @Test func tokenRedactionCatchesEncodedForms() throws {
        let value = ["ghp", "Tq5Wn2Ld8/x+y\"z~Q7"].joined(separator: "_")
        let handle = try #require(TokenHandle(value: value))
        let pct = try #require(value.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let json = value.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "/", with: "\\/")
        var texts = ["url https://x:\(pct)@github.com", "lower \(value.utf8.map { String(format: "%%%02x", $0) }.joined())", "json {\"t\":\"\(json)\"}", "raw \(value)",
                     "Authorization: Basic \(Data("x-access-token:\(value)".utf8).base64EncodedString())"]
        for k in 0..<3 {
            let b64 = Data((String(repeating: "a", count: k) + value + "tail").utf8).base64EncodedString()
            texts.append("b64 \(b64)")
            texts.append("b64url \(b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))")
        }
        for text in texts {
            let redacted = handle.redact(text)
            #expect(redacted.contains("[redacted token]"), "\(text) -> \(redacted)")
            #expect(!redacted.contains("Tq5Wn2Ld8"), "\(redacted)")
        }
        #expect(handle.redact("nothing secret here") == "nothing secret here")
    }

    /// Red-team R3: an item with no owner is not clean by default — a tainted session that worked it (its work turn read
    /// outside content, or its agent's session is tainted) makes the push ask.
    @Test func ownerlessItemReadsTheSessionsThatWorkedIt() throws {
        let w = try World()
        let item = try w.store.createWorkItem(companyId: w.env.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "No owner"))
        #expect(try !PushBranchStage.sessionTainted(item, store: w.store), "owner-made, no agent turn: clean")
        var turn = Turn(id: "t-r3", agentId: w.eng.id, companyId: w.env.company.id, startedAt: Date(), endedAt: Date(),
                        outcome: .succeeded, summary: nil, costUSD: nil, infra: false)
        turn.itemId = item.id
        try w.store.writer.write { db in try turn.insert(db) }
        #expect(try !PushBranchStage.sessionTainted(item, store: w.store), "a clean agent's turn")
        try w.store.markTainted(agentId: w.eng.id, source: "github issue #3 by mallory")
        #expect(try PushBranchStage.sessionTainted(item, store: w.store), "the agent that worked it is tainted")
        try w.store.writer.write { db in
            try db.execute(sql: "UPDATE agent SET sessionTainted = 0 WHERE id = ?", arguments: [w.eng.id])
            try db.execute(sql: "UPDATE turn SET taintedAt = ? WHERE id = 't-r3'", arguments: [Date()])
        }
        #expect(try PushBranchStage.sessionTainted(item, store: w.store), "its work turn read outside content")
    }

    @Test func restartNameCounts() {
        #expect(PRBranch.restartName("brahma/A-1-fix", after: "brahma/A-1-fix") == "brahma/A-1-fix-2")
        #expect(PRBranch.restartName("brahma/A-1-fix", after: "brahma/A-1-fix-2") == "brahma/A-1-fix-3")
        #expect(PRBranch.restartName("brahma/A-1-fix-2", after: "brahma/A-1-fix-2") == "brahma/A-1-fix-2-2")
        #expect(PRBranch.restartName("brahma/A-1-new", after: "brahma/A-1-old-4") == "brahma/A-1-new-2")
        let long = "brahma/A-1-" + String(repeating: "x", count: 100 - "refs/heads/brahma/A-1-".utf8.count)
        let restarted = PRBranch.restartName(long, after: long)
        #expect(PRBranch.ref(restarted).utf8.count <= PRBranch.maxRefBytes && restarted.hasSuffix("-2") && PRBranch.isValidBranchName(restarted))
        #expect(PRBranch.restartName(long, after: restarted) == String(restarted.dropLast()) + "3")
    }
}
