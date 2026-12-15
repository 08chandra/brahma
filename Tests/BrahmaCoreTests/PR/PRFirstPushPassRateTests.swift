import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 Task 11 (spec §10 row 8 (3)): the PR first-push CI pass rate — landings whose first push's checks all passed over
/// landings with a judged first push, with n. The plan's `UsageMetricsTests.prFirstPushPassRate` (X6a's `UsageMetrics` is not
/// on this tree: the row is `Store.prFirstPushPassRate`, Ruling X8-56 requested for the `measure` wiring).
@Suite(.scratch, .serialized) struct PRFirstPushPassRateTests {
    typealias World = PRLandingMachineTests.World
    static let repo = PRLandingMachineTests.repo
    static let t0 = PRStepTests.t0

    @Test func prFirstPushPassRate() async throws {
        let w = try World()
        let step = PRStep(store: w.store, machine: w.machine)
        #expect(try w.store.prFirstPushPassRate(companyId: w.env.company.id) == PRFirstPushPassRate(passed: 0, total: 0))
        var now = Self.t0
        func tick() async { await step.tick(now: now); now = now.addingTimeInterval(PRStep.interval) }

        // Red on its first push: judged failed. Its resubmit (a new commit) goes green and is never counted again.
        let (red, redSHA) = try await PRStepTests.openPR(w, "Red first")
        #expect(try w.landing(red).firstPushSHA == redSHA)
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: redSHA, conclusion: "failure")] }
        await tick()
        #expect(try w.landing(red).state == .checksFailed)
        #expect(try w.store.prFirstPushPassRate(companyId: w.env.company.id) == PRFirstPushPassRate(passed: 0, total: 1))
        let fixed = try w.env.commit(["fixed-\(UUID().uuidString.prefix(6)).txt": "ok\n"])
        try w.handOff(red, fixed)
        try PRStepTests.inReview(w.store, red)
        await w.machine.begin(item: red, verifiedSHA: fixed)
        #expect(try w.landing(red).firstPushSHA == redSHA, "a resubmit keeps the landing's first push")
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: fixed, conclusion: "success")] }
        await tick()
        #expect(try w.landing(red).state == .mergeable)
        #expect(try w.store.prFirstPushPassRate(companyId: w.env.company.id) == PRFirstPushPassRate(passed: 0, total: 1))

        // Still running: not judged. Green: passed, once, however often it is read.
        let (green, greenSHA) = try await PRStepTests.openPR(w, "Green first")
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: greenSHA, conclusion: nil, status: "in_progress")] }
        await tick()
        #expect(try !w.landing(green).firstPushJudged)
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: greenSHA, conclusion: "success")] }
        await tick()
        await tick()
        #expect(try w.landing(green).firstPushJudged && w.landing(green).firstPushPassed == 1)
        let rate = try w.store.prFirstPushPassRate(companyId: w.env.company.id)
        #expect(rate == PRFirstPushPassRate(passed: 1, total: 2) && rate.rate == 0.5)
        #expect(rate.line == "PR first-push CI pass rate: 1/2 (50%), target ≥ 90%")
        #expect(try w.store.prFirstPushPassRate() == rate, "every company's")
        #expect(try w.store.prFirstPushPassRate(companyId: "other").total == 0)
        #expect(PRFirstPushPassRate(passed: 0, total: 0).line == "PR first-push CI pass rate: n/a (n = 0), target ≥ 90%")
        #expect(PRFirstPushPassRate(passed: 0, total: 0).rate == nil && PRFirstPushPassRate.target == 0.9)
        #expect(PRFirstPushPassRate(passed: 9, total: 10).line == "PR first-push CI pass rate: 9/10 (90%), target ≥ 90%")
    }

    /// X8 final wave: GitHub's `clean` before any check registered (no CI started yet) is not a judged first push.
    @Test func cleanBeforeAnyCheckIsNotJudged() async throws {
        let w = try World()
        let step = PRStep(store: w.store, machine: w.machine)
        let (item, _) = try await PRStepTests.openPR(w, "No checks yet", protection: .init())
        await step.tick(now: Self.t0)
        #expect(try w.landing(item).state == .mergeable)
        #expect(try !w.landing(item).firstPushJudged)
        #expect(try w.store.prFirstPushPassRate(companyId: w.env.company.id) == PRFirstPushPassRate(passed: 0, total: 0))
    }

    /// A landing closed upstream and restarted keeps the earlier landing's outcome; the new landing's first push is judged anew.
    @Test func restartAfterCloseKeepsTheEarlierOutcome() async throws {
        let w = try World()
        let step = PRStep(store: w.store, machine: w.machine)
        let (item, sha) = try await PRStepTests.openPR(w, "Closed then again")
        w.github.update(Self.repo) { $0.checkRuns = [.init(name: "ci", headSHA: sha, conclusion: "failure")] }
        await step.tick(now: Self.t0)
        w.github.update(Self.repo) { $0.pulls[0].state = "closed" }
        await step.tick(now: Self.t0.addingTimeInterval(PRStep.interval))
        #expect(try w.landing(item).state == .closedUpstream)
        let again = try w.env.commit(["again-\(UUID().uuidString.prefix(6)).txt": "again\n"])
        try w.handOff(item, again)
        try PRStepTests.inReview(w.store, item)
        await w.machine.begin(item: item, verifiedSHA: again)
        let restarted = try w.landing(item)
        #expect(restarted.firstPushSHA == again && !restarted.firstPushJudged && restarted.firstPushFailed == 1, "\(restarted)")
        w.github.update(Self.repo) { $0.checkRuns.append(.init(name: "ci", headSHA: again, conclusion: "success")) }
        await step.tick(now: Self.t0.addingTimeInterval(3 * PRStep.interval))
        #expect(try w.store.prFirstPushPassRate(companyId: w.env.company.id) == PRFirstPushPassRate(passed: 1, total: 2))
    }
}
