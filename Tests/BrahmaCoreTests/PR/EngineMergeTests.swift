import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// The merge (Plan X8 Task 5; spec §8.5.1 step 6, §8.4.5 rule 4, §9.3.4): by default a human merges on GitHub and the landing
/// waits for GitHub to report `merged`; with `--engine-merge` the engine files a `merge-pr` request that always asks the owner
/// (irreversible), and the owner's approval presses merge exactly once, with the head commit pinned. 409 (the branch moved) and
/// 405 (not mergeable) go back to `open`; an unknown outcome is reconciled by reading the PR, never by merging again. Never a
/// bypass, never a protection or settings change, never a branch deleted. After `merged` the remote `main` is fetched and the
/// item completes through the merge queue's own landing record.
@Suite(.scratch, .serialized) struct EngineMergeTests {
    typealias World = PRLandingMachineTests.World
    static let repo = PRLandingMachineTests.repo
    static let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    /// Every action type granted (`merge-pr` too): merging still asks.
    static let grantedAll = RulesGate(granted: Set(GitHubActionType.all.map(\.name)))
    static let fetchedTip = String(repeating: "c0ffee12", count: 5)

    /// The remote-main fetch Task 6 supplies, faked: records each call; answers the completion proof's questions from knobs —
    /// whether the fetch was `rewound`, whether the fetched tip holds the merge commit (`onMain`), the merge commit's parent
    /// count, and whether a merge commit carries the pushed commit (`carries`).
    final class FakeRemoteMain: RemoteMainFetching, @unchecked Sendable {
        struct Knobs { var rewound = false; var onMain = true; var parents = 2; var carries = true }
        private let lock = NSLock()
        private var seen: [String] = []
        private var failing = false
        private var current = Knobs()
        var calls: [String] { lock.withLock { seen } }
        var knobs: Knobs {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
        func fail(_ value: Bool) { lock.withLock { failing = value } }
        func fetch(companyId: String) async throws -> FetchResult {
            let (fail, k) = lock.withLock { seen.append(companyId); return (failing, current) }
            if fail { throw FakeGitHub.Failure.unavailable }
            return FetchResult(newTip: EngineMergeTests.fetchedTip, commits: [EngineMergeTests.fetchedTip], rewound: k.rewound)
        }
        func isAncestor(_ ancestor: String, of descendant: String, companyId: String) async throws -> Bool {
            descendant == EngineMergeTests.fetchedTip ? knobs.onMain : knobs.carries
        }
        func parents(of sha: String, companyId: String) async throws -> [String] {
            (0..<knobs.parents).map { String(repeating: "\($0)", count: 40) }
        }
    }

    /// A gate that lets everything run on its own (as no policy should for a merge): rule 4 is the machine's too.
    struct AutoGate: PRActionGate {
        func decide(_ r: PRActionRequest) async -> PRActionDecision { .auto }
    }

    /// The engine alerts about merged PRs Brahma does not record as landed.
    static func mergedAlerts(_ store: Store) throws -> [Ask] {
        try store.writer.read { db in
            try Ask.filter(Column("kind") == AskKind.engineAlert && Column("subjectId").like("hold:prmerged:%")).order(Column("number")).fetchAll(db)
        }
    }

    /// Nothing of the item is recorded as landed: not Done, no merged request, no "merged into main" line.
    static func expectNotLanded(_ w: World, _ item: WorkItem, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try w.store.workItem(id: item.id)?.status != .done, sourceLocation: sourceLocation)
        #expect(try Self.mergeRequestRow(w, item)?.status != .merged, sourceLocation: sourceLocation)
        #expect(try Self.mergedLines(w.store, item).isEmpty, sourceLocation: sourceLocation)
    }

    /// Tick times far enough apart that every landing is due (past any back-off).
    final class Ticks: @unchecked Sendable {
        private var n = 0
        func next() -> Date { n += 1; return EngineMergeTests.t0.addingTimeInterval(Double(n) * PRStep.maxBackoff) }
    }

    /// A world whose company is in PR mode, `engineMerge` as given.
    static func world(engineMerge: Bool, gate: any PRActionGate = grantedAll, fetcher: FakeRemoteMain? = FakeRemoteMain()) throws -> World {
        let w = try World(gate: gate, remoteMain: fetcher)
        try w.store.setLanding(.pr, engineMerge: engineMerge, companyId: w.env.company.id, owner: OwnerPrincipal.test)
        return w
    }

    /// An open PR (#1) whose required check passed and a maintainer approved: the next tick makes it `mergeable`.
    static func mergeable(_ w: World, _ step: PRStep, _ ticks: Ticks, _ title: String) async throws -> (WorkItem, String) {
        let (item, sha) = try await PRStepTests.openPR(w, title)
        w.github.update(repo) {
            $0.checkRuns.append(.init(name: "ci", headSHA: sha, conclusion: "success"))
            $0.pulls[0].reviews = [.init(user: "Maintainer-1", state: "APPROVED", commitId: sha, association: "MEMBER")]
        }
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .mergeable)
        return (item, sha)
    }

    static func puts(_ w: World) -> [String] { w.github.requests.filter { $0.hasPrefix("PUT ") } }

    /// The body the engine sends for the item's merge as it is now (Ruling X8-47: a squash under the engine's own text).
    static func engineBody(_ w: World, _ item: WorkItem, _ sha: String, number: Int = 1) throws -> String {
        let now = try #require(try w.store.workItem(id: item.id))
        let text = MergePullRequest.engineText(key: now.key, title: now.title, number: number, tainted: now.carriesTaint)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(MergePullRequest(sha: sha, mergeMethod: .squash, commitTitle: text.title,
                                                                    commitMessage: text.message)), as: UTF8.self)
    }

    static func mergeCards(_ w: World) throws -> [Ask] { try w.cards().filter { $0.subjectId?.hasPrefix("pr:merge-pr@") == true } }

    static func mergeRequestRow(_ w: World, _ item: WorkItem) throws -> MergeRequest? { try PRStepTests.request(w.store, item) }

    static func activity(_ store: Store, like pattern: String) throws -> [String] {
        try store.writer.read { db in try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE text LIKE ?", arguments: [pattern]) }
    }

    /// The merge queue's "merged into main" activity lines of the item.
    static func mergedLines(_ store: Store, _ item: WorkItem) throws -> [String] {
        try store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE text LIKE ?", arguments: ["\(item.key) merged into main (%"])
        }
    }

    /// The whole request log of a flow: no protection call of any method, no settings change, no delete, and no body that
    /// names a bypass.
    static func expectNoBypassOrProtection(_ w: World, sourceLocation: SourceLocation = #_sourceLocation) {
        let log = w.github.requests
        #expect(!log.contains { $0.contains("/protection") }, "\(log)", sourceLocation: sourceLocation)
        #expect(!log.contains { $0.hasPrefix("PATCH ") || $0.hasPrefix("DELETE ") }, "\(log)", sourceLocation: sourceLocation)
        #expect(log.filter { $0.hasPrefix("PUT ") }.allSatisfy { $0.hasSuffix("/merge") }, "\(log)", sourceLocation: sourceLocation)
        #expect(!w.github.mergeBodies.contains { $0.lowercased().contains("bypass") }, sourceLocation: sourceLocation)
        for args in w.runner.pushArguments {
            #expect(!args.contains { $0 == "--force" || $0 == "-f" || $0 == "--delete" || $0 == "-d" || $0.hasPrefix("+") || $0.hasPrefix(":") },
                    "\(args)", sourceLocation: sourceLocation)
        }
        let opened = w.github.openRequests.map { request -> String in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do { return String(decoding: try encoder.encode(request), as: UTF8.self) } catch { return "unencodable" }
        }
        #expect(!opened.contains { $0.contains("\"bypass") }, sourceLocation: sourceLocation)
    }

    // MARK: Brief

    /// Without `--engine-merge` the engine never presses merge and files no merge card: a mergeable landing waits; the owner
    /// merges on GitHub; GitHub's `merged` makes the landing `merged` and the item Done.
    @Test func defaultWaitsForHumanMerge() async throws {
        let w = try Self.world(engineMerge: false)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "Human merges")
        for _ in 0..<3 { await step.tick(now: ticks.next()) }
        let waiting = try w.landing(item)
        #expect(waiting.state == .mergeable && waiting.lastError == nil, "\(waiting)")
        #expect(Self.puts(w).isEmpty && w.github.mergeBodies.isEmpty)
        #expect(try Self.mergeCards(w).isEmpty, "no card without --engine-merge")
        #expect(try w.store.workItem(id: item.id)?.status == .inReview)
        // The owner merges on GitHub.
        w.github.humanMerge(Self.repo, number: 1)
        await step.tick(now: ticks.next())
        let merged = try w.landing(item)
        let pr = try #require(w.github.snapshot(Self.repo)?.pulls.first)
        #expect(merged.state == .merged && merged.mergedSHA == pr.mergeCommitSHA && merged.lastError == nil, "\(merged)")
        #expect(try w.store.workItem(id: item.id)?.status == .done)
        #expect(Self.puts(w).isEmpty)
        let how = try Self.activity(w.store, like: "\(item.key): PR #1 merged on GitHub as %")
        #expect(how == ["\(item.key): PR #1 merged on GitHub as a merge commit (\(pr.mergeCommitSHA?.prefix(7) ?? "-")), proven on the fetched main"], "\(how)")
        Self.expectNoBypassOrProtection(w)
    }

    /// `merge-pr` is irreversible: X4's rules ask even when every action type, `merge-pr` included, is granted and nothing else
    /// would ask. The machine files one owner card showing the PR, its head, GitHub's mergeability, the checks and approvals.
    /// The production gate refuses: no card, no merge.
    @Test func engineMergeAlwaysAsks() async throws {
        let request = PRActionRequest(type: .mergePR, companyId: "c", itemId: "i", taintedSession: false, itemTainted: false,
                                      externalInput: false, firstUse: false, repoVisibility: "private")
        #expect(await Self.grantedAll.decide(request) == .ask(reason: "merging a pull request cannot be undone"))
        #expect(await Self.grantedAll.decide(PRActionRequest(type: .openPR, companyId: "c", itemId: "i", taintedSession: false, itemTainted: false,
                                                              externalInput: false, firstUse: false, repoVisibility: "private")) == .auto)
        #expect(await NoChannelGate().decide(request) == .refuse(rule: LandingMode.needsChannelText))

        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Engine merges")
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .mergeable && landing.lastError == "waiting for the owner: merging a pull request cannot be undone", "\(landing)")
        let cards = try Self.mergeCards(w)
        #expect(cards.count == 1 && cards.first?.status == .pendingOwner && cards.first?.kind == .prAction)
        let card = try #require(cards.first)
        #expect(card.requestId == "pr-merge-pr-\(item.id)-\(sha)" && card.payload?.reversible == .oneWay)
        let details = try #require(card.payload?.details)
        for fact in ["Action: merge-pr (modify; irreversible)", "Item: \(item.key)", "Pull request: #1", "Head: \(landing.branch) at \(sha)",
                     "Base: main", "Merge method: squash · commit title: \(item.key): Engine merges (PR 1)", "mergeable_state (GitHub): clean", "Title (on GitHub: agent-influenced, untrusted): ",
                     "    | ci: completed, success", "    | @Maintainer-1 APPROVED at \(sha.prefix(7)) (MEMBER)"] {
            #expect(details.contains(fact), "\(fact): \(details)")
        }
        #expect(Self.puts(w).isEmpty)
        // Re-ticks: no second card, no merge.
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        #expect(try Self.mergeCards(w).count == 1 && Self.puts(w).isEmpty)
        // The owner merges on GitHub instead: the card can decide nothing any more.
        w.github.humanMerge(Self.repo, number: 1)
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .merged && Self.mergeCards(w).map(\.status) == [.superseded])
        #expect(Self.puts(w).isEmpty)

        // The production gate: refused, nothing asked, nothing merged.
        let refused = try Self.world(engineMerge: true)
        let refusedStep = PRStep(store: refused.store, machine: refused.machine)
        let (other, _) = try await Self.mergeable(refused, refusedStep, Ticks(), "Refused merge")
        refused.gate.inner = NoChannelGate()
        await refusedStep.tick(now: ticks.next())
        #expect(try refused.landing(other).lastError == LandingMode.needsChannelText)
        #expect(try Self.mergeCards(refused).isEmpty && Self.puts(refused).isEmpty)
    }

    /// The approved merge sends exactly `{ commit_message, commit_title, merge_method, sha }`: the pushed commit, a squash
    /// (Ruling X8-47: the engine's only method) and the engine's own text.
    @Test func mergePinsSHA() async throws {
        #expect(MergeMethod.forEngine(RepoInfo(visibility: "private", defaultBranch: "main")) == .squash)
        #expect(MergeMethod.forEngine(RepoInfo(visibility: "private", defaultBranch: "main", allowMergeCommit: false)) == .squash)
        #expect(MergeMethod.forEngine(RepoInfo(visibility: "private", defaultBranch: "main", allowSquashMerge: false)) == nil)

        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        w.github.update(Self.repo) { $0.allowMergeCommit = false }
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Pinned")
        await step.tick(now: ticks.next())
        let card = try #require(try Self.mergeCards(w).first)
        #expect(card.payload?.details?.contains("Merge method: squash") == true)
        _ = try w.store.ownerDecide(askId: card.id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        #expect(Self.puts(w) == ["PUT /repos/acme/app/pulls/1/merge"])
        #expect(w.github.mergeBodies == [try Self.engineBody(w, item, sha)], "\(w.github.mergeBodies)")
        #expect(w.github.mergeBodies.first?.contains("\"commit_title\":\"\(item.key): Pinned (PR 1)\"") == true, "\(w.github.mergeBodies)")
        #expect(try w.landing(item).state == .merged)
        Self.expectNoBypassOrProtection(w)
    }

    /// The branch moved after the card (409: `sha` is not the head): nothing merged, the landing goes back to `open` (not a
    /// hold for good), the approval is spent; the open step then holds on the moved head.
    @Test func movedBranchReturnsToOpen() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Moved branch")
        await step.tick(now: ticks.next())
        _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
        // Someone pushes to the branch right after the engine read the PR, before its merge reaches GitHub.
        let moved = "beef" + String(sha.dropFirst(4))
        let github = w.github
        github.onRequest { line in
            guard line == "GET /repos/acme/app/pulls/1" else { return }
            github.onRequest(nil)
            github.update(EngineMergeTests.repo) { $0.pulls[0].headSHA = moved }
        }
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).count == 1 && w.github.mergeBodies.first?.contains(sha) == true)
        var landing = try w.landing(item)
        #expect(landing.state == .open && landing.lastError?.contains("409") == true, "\(landing)")
        #expect(w.github.snapshot(Self.repo)?.pulls.first?.merged == false)
        #expect(try w.approvals().filter { $0.action == "merge-pr" }.allSatisfy { $0.consumedAt != nil })
        #expect(try PRStepTests.alerts(w.store).isEmpty, "a 409 is not a hold for good")
        await step.tick(now: ticks.next())
        landing = try w.landing(item)
        #expect(landing.state == .open && landing.lastError?.hasSuffix(PRStep.headMovedSuffix) == true, "\(landing)")
        #expect(Self.puts(w).count == 1)
        Self.expectNoBypassOrProtection(w)
    }

    /// GitHub says the PR is not mergeable (405): back to `open`, nothing retried; a later `clean` needs a fresh card.
    @Test func notMergeableReturnsToOpen() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Not mergeable")
        await step.tick(now: ticks.next())
        _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
        w.github.failNextMerge(.rejected(405, "Pull Request is not mergeable"))
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .open && landing.lastError?.contains("405") == true, "\(landing)")
        #expect(try PRStepTests.alerts(w.store).isEmpty, "a 405 is not a hold for good")
        #expect(try w.store.workItem(id: item.id)?.status == .inReview)
        // Read again: clean → mergeable → a fresh card; nothing merges without it.
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        let cards = try Self.mergeCards(w)
        #expect(cards.count == 2 && cards[1].status == .pendingOwner && cards[1].requestId == "pr-merge-pr-\(item.id)-\(sha)-2",
                "\(cards.map { "\($0.requestId ?? "-") \($0.status)" })")
        #expect(Self.puts(w).count == 1)
        // GitHub stops calling it clean while the card waits: back to open before any merge.
        w.github.update(Self.repo) { $0.pulls[0].mergeableOverride = "blocked" }
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .open)
        Self.expectNoBypassOrProtection(w)
    }

    /// Over whole flows — a merge, a 409, a 405, an unknown outcome — the engine sends no protection call, no settings change,
    /// no delete (the `brahma/` branch is left for GitHub's auto-delete or the owner) and no bypass field.
    @Test func neverSendsBypassOrProtectionCalls() async throws {
        // The request type has nothing but the pinned sha and the method.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try JSONSerialization.jsonObject(with: try encoder.encode(MergePullRequest(sha: String(repeating: "a", count: 40), mergeMethod: .rebase)))
        #expect((body as? [String: String]).map { Set($0.keys) } == ["sha", "merge_method"])

        for failure in [nil, FakeGitHub.MergeFailure.rejected(409, "Head branch was modified."), .rejected(405, "Pull Request is not mergeable"),
                        .lostResponse, .lostRequest] {
            let w = try Self.world(engineMerge: true)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Flow")
            await step.tick(now: ticks.next())
            _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
            w.github.failNextMerge(failure)
            for _ in 0..<4 { await step.tick(now: ticks.next()) }
            #expect(Self.puts(w).count == 1, "\(String(describing: failure))")
            let branch = try w.landing(item).branch
            #expect(w.github.snapshot(Self.repo)?.branches[branch] != nil, "the brahma/ branch is never deleted")
            Self.expectNoBypassOrProtection(w)
        }
    }

    /// A merge whose outcome is unknown is reconciled by reading the PR: merged → `merged` (and Done); not merged → `open`, the
    /// approval spent; GitHub unreadable → still `merging`, read again later. Never a second merge without a fresh card.
    @Test func unknownMergeReconcilesNeverRetries() async throws {
        // Lost before GitHub saw it: not merged.
        do {
            let w = try Self.world(engineMerge: true)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Lost request")
            await step.tick(now: ticks.next())
            _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
            w.github.failNextMerge(.lostRequest)
            await step.tick(now: ticks.next())
            let landing = try w.landing(item)
            #expect(landing.state == .open && landing.lastError?.contains("may not have run") == true, "\(landing)")
            let afterPut = try #require(w.github.requests.lastIndex(of: "PUT /repos/acme/app/pulls/1/merge"))
            #expect(w.github.requests[(afterPut + 1)...].contains("GET /repos/acme/app/pulls/1"), "read back")
            for _ in 0..<3 { await step.tick(now: ticks.next()) }
            #expect(Self.puts(w).count == 1)
            #expect(try Self.mergeCards(w).count == 2 && Self.mergeCards(w)[1].status == .pendingOwner)
        }
        // Merged, but the answer was lost: the read-back finds it merged.
        do {
            let w = try Self.world(engineMerge: true)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Lost response")
            await step.tick(now: ticks.next())
            _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
            w.github.failNextMerge(.lostResponse)
            await step.tick(now: ticks.next())
            let landing = try w.landing(item)
            #expect(landing.state == .merged && landing.mergedSHA == w.github.snapshot(Self.repo)?.pulls.first?.mergeCommitSHA, "\(landing)")
            #expect(try w.store.workItem(id: item.id)?.status == .done)
            await step.tick(now: ticks.next())
            #expect(Self.puts(w).count == 1)
        }
        // GitHub unreadable after the merge was sent: `merging` stays, read again later, never merged again.
        do {
            let w = try Self.world(engineMerge: true)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Down after merge")
            await step.tick(now: ticks.next())
            _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
            let github = w.github
            github.onRequest { line in
                guard line.hasPrefix("PUT ") else { return }
                github.onRequest(nil)
                github.setDown(true)
            }
            w.github.failNextMerge(.lostResponse)
            await step.tick(now: ticks.next())
            var landing = try w.landing(item)
            #expect(landing.state == .merging && landing.lastError?.contains("never merged again blind") == true, "\(landing)")
            await step.tick(now: ticks.next())
            #expect(try w.landing(item).state == .merging)
            w.github.setDown(false)
            await step.tick(now: ticks.next())
            landing = try w.landing(item)
            #expect(landing.state == .merged, "\(landing)")
            #expect(Self.puts(w).count == 1)
        }
    }

    /// After `merged`: the remote `main` is fetched and the item completes through the merge queue's landing record (its
    /// handed-to-PR request `merged`, one "merged into main" line, Done). `main` and `company.mainCommit` are the fetch's to
    /// move (Task 6), never this step's; GitHub's branch is left alone.
    @Test func mergedMakesItemDone() async throws {
        let fetcher = FakeRemoteMain()
        let w = try Self.world(engineMerge: true, fetcher: fetcher)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let mainBefore = try w.store.company(id: w.env.company.id)?.mainCommit
        let (item, _) = try await Self.mergeable(w, step, ticks, "Lands")
        await step.tick(now: ticks.next())
        _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        let pr = try #require(w.github.snapshot(Self.repo)?.pulls.first)
        #expect(pr.merged && landing.state == .merged && landing.mergedSHA == pr.mergeCommitSHA && landing.lastError == nil, "\(landing)")
        #expect(fetcher.calls == [w.env.company.id])
        let done = try #require(try w.store.workItem(id: item.id))
        #expect(done.status == .done && done.mergedCommit == pr.mergeCommitSHA, "\(done)")
        let request = try #require(try Self.mergeRequestRow(w, item))
        #expect(request.status == .merged && request.mergedCommit == pr.mergeCommitSHA)
        let lines = try Self.mergedLines(w.store, item)
        #expect(lines.count == 1 && lines.first?.hasPrefix("\(item.key) merged into main (") == true, "\(lines)")
        #expect(try w.store.company(id: w.env.company.id)?.mainCommit == mainBefore)
        // Done is done: later ticks fetch and record nothing more.
        await step.tick(now: ticks.next())
        #expect(fetcher.calls.count == 1)
        #expect(w.github.snapshot(Self.repo)?.branches[landing.branch] != nil)
        Self.expectNoBypassOrProtection(w)
    }

    // MARK: Controller

    /// Approve → exactly one merge; later ticks send nothing.
    @Test func approvedMergeCardRunsOnce() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "Once")
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).isEmpty)
        let card = try #require(try Self.mergeCards(w).first)
        _ = try w.store.ownerDecide(askId: card.id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).count == 1)
        #expect(try w.approvals().filter { $0.action == "merge-pr" }.map { $0.consumedAt != nil } == [true])
        for _ in 0..<3 { await step.tick(now: ticks.next()) }
        await w.machine.advance(itemId: item.id)
        #expect(Self.puts(w).count == 1 && w.github.mergeBodies.count == 1)
        #expect(try w.landing(item).state == .merged && Self.mergeCards(w).count == 1)
    }

    /// The approval answers exactly the merge it showed: the head moving (or the commit text changing) after the approval runs
    /// nothing; the head moved outside Brahma holds; a resubmitted commit needs its own card, and only that one merges it.
    @Test func headMovedAfterApprovalNeedsNewCard() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Moves after approval")
        await step.tick(now: ticks.next())
        let first = try #require(try Self.mergeCards(w).first)
        _ = try w.store.ownerDecide(askId: first.id, approve: true, owner: .test)
        // The commit text changes after the approval (the owner renames the item): what would run is not what the owner saw.
        _ = try w.store.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(title: "Renamed after approval"))
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).isEmpty)
        var cards = try Self.mergeCards(w)
        #expect(cards.count == 2 && cards[1].payload?.details?.contains("commit title: \(item.key): Renamed after approval (PR 1)") == true
                && cards[1].status == .pendingOwner, "\(cards.map { $0.payload?.details ?? "" })")
        _ = try w.store.ownerDecide(askId: cards[1].id, approve: true, owner: .test)
        // The head moves on GitHub after that approval: nothing merges; the landing goes back to open and holds.
        w.github.update(Self.repo) { $0.pulls[0].headSHA = "f00d" + String(sha.dropFirst(4)) }
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).isEmpty)
        #expect(try w.landing(item).state == .open && w.landing(item).lastError?.hasSuffix(PRStep.headMovedSuffix) == true)
        // The item is resubmitted (a new verified commit): pushed to the same branch, the PR follows; the approval for `sha`
        // answers nothing; a fresh card for the new commit is what merges it.
        let sha2 = try w.env.commit(["moved.txt": "2\n"])
        try w.handOff(item, sha2)
        try PRStepTests.inReview(w.store, item)
        await w.machine.begin(item: item, verifiedSHA: sha2)
        w.github.update(Self.repo) { $0.checkRuns.append(.init(name: "ci", headSHA: sha2, conclusion: "success")) }
        #expect(try w.landing(item).state == .open && w.landing(item).pushedSHA == sha2)
        await step.tick(now: ticks.next())   // clean → mergeable
        await step.tick(now: ticks.next())   // a card for sha2
        #expect(Self.puts(w).isEmpty)
        cards = try Self.mergeCards(w)
        let fresh = try #require(cards.last)
        #expect(fresh.requestId == "pr-merge-pr-\(item.id)-\(sha2)" && fresh.status == .pendingOwner, "\(cards.map { $0.requestId ?? "-" })")
        _ = try w.store.ownerDecide(askId: fresh.id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        #expect(w.github.mergeBodies == [try Self.engineBody(w, item, sha2)], "\(w.github.mergeBodies)")
        #expect(try w.landing(item).state == .merged)
    }

    /// No fetch wired: the landing records `merged`, says it waits for the remote main fetch, and the item is not Done; once a
    /// fetch is wired, the next pass completes it.
    @Test func noFetcherHoldsMergedNotDone() async throws {
        let w = try Self.world(engineMerge: false, fetcher: nil)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "No fetch yet")
        w.github.humanMerge(Self.repo, number: 1)
        await step.tick(now: ticks.next())
        var landing = try w.landing(item)
        #expect(landing.state == .merged && landing.lastError == "PR merged; waiting for the remote main fetch", "\(landing)")
        #expect(try w.store.workItem(id: item.id)?.status == .inReview)
        #expect(try Self.mergeRequestRow(w, item)?.status == .handedToPR)
        let reasons = try w.store.stallReport(companyId: w.env.company.id).reasons
        #expect(reasons.contains("@eng-1 waits: PR #1 merged on GitHub; waiting to fetch main"), "\(reasons)")
        await step.tick(now: ticks.next())
        #expect(try w.store.workItem(id: item.id)?.status == .inReview)
        // A failing fetch keeps it waiting, with why.
        let fetcher = FakeRemoteMain()
        fetcher.fail(true)
        let stage = w.env.stage(github: w.github, gate: NoChannelGate(), push: GitPush(runner: w.runner, tempRoot: try tempDir()))
        let wired = PRLandingMachine(store: w.store, github: w.github, gate: w.gate, push: stage, repo: { _ in EngineMergeTests.repo },
                                     remoteMain: fetcher)
        let wiredStep = PRStep(store: w.store, machine: wired)
        await wiredStep.tick(now: ticks.next())
        landing = try w.landing(item)
        #expect(landing.state == .merged && landing.lastError?.hasPrefix("PR merged; the remote main fetch failed") == true, "\(landing)")
        #expect(try w.store.workItem(id: item.id)?.status == .inReview)
        fetcher.fail(false)
        await wiredStep.tick(now: ticks.next())
        landing = try w.landing(item)
        #expect(landing.lastError == nil, "\(landing)")
        #expect(try w.store.workItem(id: item.id)?.status == .done)
        #expect(try Self.mergeRequestRow(w, item)?.status == .merged)
    }

    /// A repository that allows no squash merge (Ruling X8-47: the engine's only method) is a merge refused for good: held in
    /// `mergeable`, the owner told once.
    @Test func noMergeMethodHoldsAndAlertsOnce() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "No method")
        w.github.update(Self.repo) { $0.allowMergeCommit = false; $0.allowSquashMerge = false; $0.allowRebaseMerge = false }
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .mergeable && landing.lastError?.contains(PRLandingMachine.noSquashText) == true, "\(landing)")
        #expect(try Self.mergeCards(w).isEmpty && Self.puts(w).isEmpty)
        let alerts = try PRStepTests.alerts(w.store)
        // Brahma's own words, not GitHub's: not marked as GitHub's.
        #expect(alerts.count == 1 && alerts.first?.summary.contains("is held: PR #1 cannot be merged by Brahma") == true
                && alerts.first?.summary.contains("GitHub said") == false, "\(alerts.map(\.summary))")
    }

    // MARK: Fix round 1

    /// X8-34: a third party pushed a commit to the PR's branch and it was merged: Brahma's verified commit is not what merged.
    /// Held, the owner told once; nothing recorded as landed; the fetch is not even asked.
    @Test func thirdPartyCommitMergedIsNotLanded() async throws {
        let fetcher = FakeRemoteMain()
        let w = try Self.world(engineMerge: false, fetcher: fetcher)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Someone added a commit")
        w.github.update(Self.repo) { $0.pulls[0].headSHA = "abad" + String(sha.dropFirst(4)) }
        w.github.humanMerge(Self.repo, number: 1)
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .merged && landing.lastError?.hasPrefix("merged with changes Brahma did not push") == true, "\(landing)")
        try Self.expectNotLanded(w, item)
        #expect(try w.store.workItem(id: item.id)?.status == .inProgress, "back to its holder")
        #expect(try Self.mergeRequestRow(w, item)?.status == .bounced)
        #expect(fetcher.calls.isEmpty)
        var alerts = try Self.mergedAlerts(w.store)
        #expect(alerts.count == 1 && alerts.first?.summary.contains("does not record it as landed: merged with changes Brahma did not push") == true,
                "\(alerts.map(\.summary))")
        for _ in 0..<2 { await step.tick(now: ticks.next()) }
        alerts = try Self.mergedAlerts(w.store)
        #expect(alerts.count == 1)
        try Self.expectNotLanded(w, item)
    }

    /// Ruling 35: every other unproven merge is held the same way — a base retargeted, no merge commit named, a rewritten remote
    /// main, a main without the merge commit, a merge commit without the pushed commit. A squash or rebase (one parent) is proven
    /// by the head and the commit on main.
    @Test func unprovenMergeIsHeldNeverLanded() async throws {
        typealias Knobs = FakeRemoteMain.Knobs
        let cases: [(name: String, github: @Sendable (inout FakeGitHub.Repo) -> Void, knobs: Knobs, held: String?)] = [
            ("base retargeted", { $0.pulls[0].base = "release" }, Knobs(), "PR #1 was merged into release, not the default branch main"),
            ("no merge commit", { $0.pulls[0].mergeCommitSHA = nil }, Knobs(), "GitHub reports PR #1 merged but names no merge commit"),
            ("rewound", { _ in }, Knobs(rewound: true), "the remote main was rewritten"),
            ("not on main", { _ in }, Knobs(onMain: false), "does not contain PR #1's merge commit"),
            ("merge commit without the pushed commit", { _ in }, Knobs(parents: 2, carries: false), "does not carry the pushed commit"),
            // Task 6 (X8-32c carry-over): a merge commit with no parent proves nothing, even when it is on the fetched main.
            ("merge commit with no parent", { _ in }, Knobs(parents: 0, carries: true), "has no parent on the fetched main"),
            ("squash", { _ in }, Knobs(parents: 1, carries: false), nil),
        ]
        for c in cases {
            let fetcher = FakeRemoteMain()
            fetcher.knobs = c.knobs
            let w = try Self.world(engineMerge: false, fetcher: fetcher)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Case \(c.name)")
            w.github.humanMerge(Self.repo, number: 1)
            w.github.update(Self.repo, c.github)
            await step.tick(now: ticks.next())
            await step.tick(now: ticks.next())
            let landing = try w.landing(item)
            if let held = c.held {
                #expect(landing.state == .merged && landing.lastError?.contains(held) == true, "\(c.name): \(landing)")
                try Self.expectNotLanded(w, item)
                #expect(try Self.mergedAlerts(w.store).count == 1, "\(c.name)")
            } else {
                #expect(landing.state == .merged && landing.lastError == nil, "\(c.name): \(landing)")
                #expect(try w.store.workItem(id: item.id)?.status == .done, "\(c.name)")
                #expect(try Self.activity(w.store, like: "%merged on GitHub as squash or rebase%").count == 1)
                #expect(try Self.mergedAlerts(w.store).isEmpty)
            }
        }
    }

    /// Review I1: rule 4 is the machine's own — a gate that answers `auto` for merge-pr still gets no merge without the owner's
    /// card; the approval of that card merges once.
    @Test func gateAutoStillNeedsTheOwnersCard() async throws {
        let w = try Self.world(engineMerge: true, gate: AutoGate())
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Auto gate")
        await step.tick(now: ticks.next())
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).isEmpty)
        let cards = try Self.mergeCards(w)
        #expect(cards.count == 1 && cards.first?.status == .pendingOwner && cards.first?.summary.contains(GitHubRules.irreversibleMergeText) == true)
        #expect(try w.landing(item).lastError == "waiting for the owner: \(GitHubRules.irreversibleMergeText)")
        _ = try w.store.ownerDecide(askId: try #require(cards.first).id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        #expect(w.github.mergeBodies == [try Self.engineBody(w, item, sha)])
        #expect(try w.landing(item).state == .merged)
        // No approval at all (a card that never was): never a merge.
        #expect(try !w.store.startPRMerge(itemId: item.id, sha: sha, approvalAskId: "no-such-ask", now: Self.t0))
    }

    /// X8-32c(b): turning `--engine-merge` off voids the merge cards — a pending one says so, approving it does nothing and
    /// says why; an approval not yet used is gone (turning it on again asks anew).
    @Test func engineMergeOffVoidsCards() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "Turned off")
        await step.tick(now: ticks.next())
        let card = try #require(try Self.mergeCards(w).first)
        try w.store.setLanding(.pr, engineMerge: false, companyId: w.env.company.id, owner: OwnerPrincipal.test)
        let voided = try #require(try w.store.ask(id: card.id))
        #expect(voided.status == .superseded && voided.internalNote == "voided: engine merge turned off")
        do {
            _ = try w.store.ownerDecide(askId: card.id, approve: true, owner: .test)
            Issue.record("a voided card was approved")
        } catch let error as WorkError {
            #expect(error.message.contains("voided: engine merge turned off"), "\(error.message)")
        }
        for _ in 0..<2 { await step.tick(now: ticks.next()) }
        #expect(try Self.puts(w).isEmpty && w.landing(item).state == .mergeable)
        // On again: a fresh card; approved; off again before it ran: the approval is gone, nothing merges.
        try w.store.setLanding(.pr, engineMerge: true, companyId: w.env.company.id, owner: OwnerPrincipal.test)
        await step.tick(now: ticks.next())
        let fresh = try #require(try Self.mergeCards(w).last)
        #expect(fresh.id != card.id && fresh.status == .pendingOwner)
        _ = try w.store.ownerDecide(askId: fresh.id, approve: true, owner: .test)
        try w.store.setLanding(.pr, engineMerge: false, companyId: w.env.company.id, owner: OwnerPrincipal.test)
        #expect(try w.approvals().filter { $0.action == "merge-pr" }.isEmpty)
        try w.store.setLanding(.pr, engineMerge: true, companyId: w.env.company.id, owner: OwnerPrincipal.test)
        await step.tick(now: ticks.next())
        #expect(Self.puts(w).isEmpty)
        #expect(try Self.mergeCards(w).last?.status == .pendingOwner && Self.mergeCards(w).count == 3)
    }

    /// X8-32c(c): a PR merged on GitHub after its item was brought back with GitHub's feedback is "merged outside Brahma": the
    /// owner is told once, nothing moves silently, nothing is recorded as landed.
    @Test func mergedAfterBroughtBackIsMergedOutsideBrahma() async throws {
        let w = try Self.world(engineMerge: false)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await PRStepTests.openPR(w, "Brought back")
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: sha, conclusion: "failure")] }
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .checksFailed && w.store.workItem(id: item.id)?.status == .inProgress)
        w.github.humanMerge(Self.repo, number: 1)
        await step.tick(now: ticks.next())
        let landing = try w.landing(item)
        #expect(landing.state == .merged && landing.lastError?.hasPrefix("merged outside Brahma") == true, "\(landing)")
        #expect(try w.store.workItem(id: item.id)?.status == .inProgress)
        try Self.expectNotLanded(w, item)
        let alerts = try Self.mergedAlerts(w.store)
        #expect(alerts.count == 1 && alerts.first?.summary.contains("merged outside Brahma") == true, "\(alerts.map(\.summary))")
    }

    /// A merge GitHub refused for good (403) is not put in front of the owner again every back-off: only a change in the
    /// request (here the commit text: the owner renames the item) files a fresh card.
    @Test func refusedForGoodAsksAgainOnlyOnChange() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, _) = try await Self.mergeable(w, step, ticks, "Forbidden")
        await step.tick(now: ticks.next())
        _ = try w.store.ownerDecide(askId: try #require(try Self.mergeCards(w).first).id, approve: true, owner: .test)
        w.github.failNextMerge(.rejected(403, "Resource not accessible by personal access token"))
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .mergeable && w.landing(item).lastError?.contains("GitHub refused the merge (403)") == true)
        let alerts = try PRStepTests.alerts(w.store)
        #expect(alerts.count == 1 && alerts.first?.summary.contains("GitHub said: ") == true, "\(alerts.map(\.summary))")
        for _ in 0..<3 { await step.tick(now: ticks.next()) }
        #expect(try Self.mergeCards(w).count == 1 && Self.puts(w).count == 1)
        _ = try w.store.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(title: "Forbidden, renamed"))
        await step.tick(now: ticks.next())
        let cards = try Self.mergeCards(w)
        #expect(cards.count == 2 && cards[1].status == .pendingOwner
                && cards[1].payload?.details?.contains("commit title: \(item.key): Forbidden, renamed (PR 1)") == true)
        #expect(Self.puts(w).count == 1)
    }

    /// A synchronous write (the async overload is picked inside async tests).
    static func markTainted(_ store: Store, itemId: String) throws {
        try store.writer.write { db in try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", arguments: [itemId]) }
    }

    /// Ruling 47: an item that carries taint merges with `commit_title`/`commit_message` `<KEY>: (untrusted)`, so GitHub's
    /// default message (the PR title, the branch) never carries its title onto main; the card shows it, the approval digest
    /// binds it (a clean item's digest differs), and the body still has no bypass field. A clean item sends neither field.
    @Test func taintedItemMergesUnderItsKeyOnly() async throws {
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Secret plan to push main")
        // The item's trust drops after the PR opened (an X8-43 downgrade, an S18 mark — either way `carriesTaint`).
        try Self.markTainted(w.store, itemId: item.id)
        await step.tick(now: ticks.next())
        let card = try #require(try Self.mergeCards(w).first)
        #expect(card.payload?.details?.contains("commit title and message: \(item.key): (untrusted)") == true, "\(card.payload?.details ?? "")")
        _ = try w.store.ownerDecide(askId: card.id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        let expected = "{\"commit_message\":\"\(item.key): (untrusted)\",\"commit_title\":\"\(item.key): (untrusted)\",\"merge_method\":\"squash\",\"sha\":\"\(sha)\"}"
        #expect(w.github.mergeBodies == [expected], "\(w.github.mergeBodies)")
        #expect(!w.github.mergeBodies.contains { $0.contains("Secret") })
        #expect(try w.landing(item).state == .merged)
        Self.expectNoBypassOrProtection(w)
        // The digest binds the fields: the same request with and without them differs.
        let request = PRActionRequest(type: .mergePR, companyId: "c", itemId: "i", taintedSession: false, itemTainted: true,
                                      externalInput: false, firstUse: false, repoVisibility: "private")
        let plain = PRActionDigest.Merge(number: 1, head: sha, method: .merge, base: "main")
        let keyed = PRActionDigest.Merge(number: 1, head: sha, method: .merge, base: "main", commitTitle: "K-1: (untrusted)", commitMessage: "K-1: (untrusted)")
        #expect(PRActionDigest.of(request, reason: "r", sha: sha, repoURL: "u", open: nil, merge: plain)
                != PRActionDigest.of(request, reason: "r", sha: sha, repoURL: "u", open: nil, merge: keyed))
        // The request type: only these four fields, the two text ones absent when nil.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try JSONSerialization.jsonObject(with: try encoder.encode(MergePullRequest(sha: sha, mergeMethod: .squash, commitTitle: "t", commitMessage: "m")))
        #expect((body as? [String: String]).map { Set($0.keys) } == ["sha", "merge_method", "commit_title", "commit_message"])
    }

    /// Ruling X8-45′: tainted work lands squashed or not at all — a merge commit keeps the item's own commits (and their
    /// agent-written messages) in main's history, a rebase lands them directly. A repository without squash merges holds the
    /// merge for good (merge-only or rebase-only alike): one owner alert, no card, no PUT. With squash allowed: squash, under
    /// `<KEY>: (untrusted)`. Ruling X8-47: a clean item is squashed too (under the engine's own text), or held the same way.
    @Test func taintedItemLandsSquashedOrNotAtAll() async throws {
        func info(merge: Bool, squash: Bool, rebase: Bool) -> RepoInfo {
            RepoInfo(visibility: "private", defaultBranch: "main", allowMergeCommit: merge, allowSquashMerge: squash, allowRebaseMerge: rebase)
        }
        #expect(MergeMethod.forEngine(info(merge: true, squash: true, rebase: true)) == .squash)
        #expect(MergeMethod.forEngine(info(merge: true, squash: false, rebase: true)) == nil)
        #expect(MergeMethod.forEngine(info(merge: true, squash: false, rebase: false)) == nil)
        #expect(MergeMethod.forEngine(info(merge: false, squash: false, rebase: true)) == nil)

        // Tainted, no squash (merge only, then rebase only): held, told once, nothing sent.
        for (name, merge, rebase) in [("merge only", true, false), ("rebase only", false, true)] {
            let w = try Self.world(engineMerge: true)
            let step = PRStep(store: w.store, machine: w.machine)
            let ticks = Ticks()
            let (item, _) = try await Self.mergeable(w, step, ticks, "Tainted \(name)")
            try Self.markTainted(w.store, itemId: item.id)
            w.github.update(Self.repo) { $0.allowMergeCommit = merge; $0.allowSquashMerge = false; $0.allowRebaseMerge = rebase }
            await step.tick(now: ticks.next())
            await step.tick(now: ticks.next())
            let landing = try w.landing(item)
            #expect(landing.state == .mergeable && landing.lastError?.contains(PRLandingMachine.noSquashTaintedText) == true, "\(name): \(landing)")
            #expect(try Self.mergeCards(w).isEmpty && Self.puts(w).isEmpty, "\(name)")
            let alerts = try PRStepTests.alerts(w.store)
            #expect(alerts.count == 1 && alerts.first?.summary.contains("doesn't allow squash merges") == true, "\(name): \(alerts.map(\.summary))")
        }

        // Tainted, squash allowed (with merge and rebase too): squash, with the key-only text.
        let m = try Self.world(engineMerge: true)
        let mStep = PRStep(store: m.store, machine: m.machine)
        let mTicks = Ticks()
        let (mItem, mSha) = try await Self.mergeable(m, mStep, mTicks, "Squashed")
        try Self.markTainted(m.store, itemId: mItem.id)
        await mStep.tick(now: mTicks.next())
        let card = try #require(try Self.mergeCards(m).first)
        #expect(card.payload?.details?.contains("Merge method: squash") == true)
        _ = try m.store.ownerDecide(askId: card.id, approve: true, owner: .test)
        await mStep.tick(now: mTicks.next())
        let keyed = "\(mItem.key): (untrusted)"
        #expect(m.github.mergeBodies == ["{\"commit_message\":\"\(keyed)\",\"commit_title\":\"\(keyed)\",\"merge_method\":\"squash\",\"sha\":\"\(mSha)\"}"],
                "\(m.github.mergeBodies)")

        // Clean, rebase only (Ruling X8-47): held too — a rebase would land the branch's own commit messages.
        let c = try Self.world(engineMerge: true)
        let cStep = PRStep(store: c.store, machine: c.machine)
        let cTicks = Ticks()
        c.github.update(Self.repo) { $0.allowMergeCommit = false; $0.allowSquashMerge = false; $0.allowRebaseMerge = true }
        let (cItem, _) = try await Self.mergeable(c, cStep, cTicks, "Clean rebase")
        await cStep.tick(now: cTicks.next())
        await cStep.tick(now: cTicks.next())
        #expect(try c.landing(cItem).lastError?.contains(PRLandingMachine.noSquashText) == true)
        #expect(try Self.mergeCards(c).isEmpty && Self.puts(c).isEmpty && c.github.mergeBodies.isEmpty)
    }

    /// Controller Ruling X8-47: an agent's commit message `Fixes #3` (or an item title that says it) never reaches the default
    /// branch in a form GitHub acts on — the engine's merges are squashes under the engine's own title and message, whatever
    /// the repository also allows; only the PR's own `Fixes #n` closes an issue.
    @Test func agentClosingKeywordNeverReachesTheDefaultBranch() async throws {
        for text in ["Fixes #3", "fixes: #3", "CLOSED acme/app#3", "Resolves https://github.com/acme/app/issues/3", "fix GH-3", "x\ncloses #3",
                     "Prefix #3 handling"] {
            #expect(GitHubClosing.mayClose(text), "\(text)")
        }
        // Ruling X8-49 (b): no word boundaries, so `Prefix #3 handling` now counts (it only costs the title).
        for text in ["Fix the login bug", "Add #hashtag support", "Fixtures and closets"] {
            #expect(!GitHubClosing.mayClose(text), "\(text)")
        }
        #expect(MergePullRequest.engineText(key: "APP-1", title: "Fix the login bug", number: 7, tainted: false).title == "APP-1: Fix the login bug (PR 7)")
        for (key, title) in [("APP-1", "Fixes #3"), ("FIX-1", "Crash"), ("FIX-1", "Fixes #3"), ("APP-1", "Resolve acme/app#3 crash"), ("APP-1", "")] {
            for tainted in [false, true] {
                let text = MergePullRequest.engineText(key: key, title: title, number: 4, tainted: tainted)
                #expect(!GitHubClosing.mayClose(text.title) && !GitHubClosing.mayClose(text.message), "\(key) \(title) \(tainted): \(text)")
                #expect(FakeGitHub.closingReferences(text.title + "\n\n" + text.message).isEmpty)
            }
        }

        // End to end: a repository allowing every method (the old preference was a merge commit), issue #3 open, the branch's
        // commits saying `Fixes #3`, and the item's title too.
        let w = try Self.world(engineMerge: true)
        let step = PRStep(store: w.store, machine: w.machine)
        let ticks = Ticks()
        w.github.update(Self.repo) { $0.issues.append(.init(number: 3, title: "Crash", body: "", user: "alice", labels: [])) }
        let (item, sha) = try await Self.mergeable(w, step, ticks, "Fixes #3 crash")
        w.github.update(Self.repo) { $0.pulls[0].commitMessages = ["Fixes #3", "tidy up\n\nCloses #3"] }
        await step.tick(now: ticks.next())
        let number = try #require(try w.landing(item).prNumber)
        let card = try #require(try Self.mergeCards(w).first)
        #expect(card.payload?.details?.contains("Merge method: squash · commit title: \(item.key) (PR \(number))") == true, "\(card.payload?.details ?? "")")
        _ = try w.store.ownerDecide(askId: card.id, approve: true, owner: .test)
        await step.tick(now: ticks.next())
        #expect(try w.landing(item).state == .merged)
        #expect(w.github.mergeBodies == [try Self.engineBody(w, item, sha, number: number)], "\(w.github.mergeBodies)")
        #expect(w.github.mergeBodies.first?.contains("\"merge_method\":\"squash\"") == true)
        let landed = w.github.landedCommitMessages
        #expect(!landed.isEmpty && landed.flatMap(FakeGitHub.closingReferences).isEmpty, "\(landed)")
        #expect(w.github.issueState(Self.repo, 3) == "open")
    }
}
