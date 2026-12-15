import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 3: green-main, first-pass and queue health (and X8's PR first-push CI pass rate) over the window's landings.
@Suite(.scratch) struct LandingMetricsTests {
    private func metric(_ f: MeasureFixtures, _ companyId: String, _ id: MetricId) throws -> MetricValue {
        let report = try Measure.report(store: f.store, git: nil, companyId: companyId, window: MeasureFixtures.window, now: MeasureFixtures.now)
        return try #require(report.metric(id))
    }

    /// `count` single-item landings spread over the window.
    @discardableResult
    private func landings(_ f: MeasureFixtures, _ c: String, _ count: Int, mainRun: MeasureFixtures.MainRun = .passed,
                          smoke: String? = nil) throws -> [MeasureFixtures.Landing] {
        try (0..<count).map { n in
            let at = MeasureFixtures.at(daysAgo: 1 + Double(n) * 0.5)
            return try f.land(c, [try f.item(c, at: at.addingTimeInterval(-7200))], at: at, mainRun: mainRun, smoke: smoke)
        }
    }

    @Test func greenMainCountsFirstAttemptOnly() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try landings(f, c, 19)
        let retried = try landings(f, c, 1, mainRun: .failedFirstThenNothing)
        // A landing whose main run passed only at attempt 2 (not flagged flaky) is not green.
        let second = try f.land(c, [try f.item(c)], at: MeasureFixtures.at(daysAgo: 0.5), mainRun: .none)
        try f.run(c, batchId: second.batchId, requestId: second.requestIds[0], candidate: second.landCommit, kind: "main",
                  status: "failed", attempt: 1, at: MeasureFixtures.at(daysAgo: 0.5))
        try f.run(c, batchId: second.batchId, requestId: second.requestIds[0], candidate: second.landCommit, kind: "main",
                  status: "passed", attempt: 2, at: MeasureFixtures.at(daysAgo: 0.5))
        // Another batch's runs and another candidate's runs never count for this landing.
        try f.run(c, batchId: "other-batch", requestId: nil, candidate: retried[0].landCommit, kind: "main", status: "passed", at: MeasureFixtures.now)
        let v = try metric(f, c, .greenMain)
        #expect(v.status == .ok)
        #expect(v.display == "90.5% (19/21)")
        #expect(v.detail.map(\.label) == ["M-20", "M-21"])
        #expect(v.detail.map(\.display) == ["main check did not pass", "main check passed only on a retry"])
    }

    @Test func flakyMainIsNotGreen() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try landings(f, c, 20)
        try landings(f, c, 2, mainRun: .passedOnRetry)
        let v = try metric(f, c, .greenMain)
        #expect(v.display == "90.9% (20/22)")
        #expect(v.detail.map(\.display) == ["main check flaky", "main check flaky"])
    }

    @Test func failedMergeSmokeIsNotGreen() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme", smokeCheck: "curl -f localhost")
        try landings(f, c, 18, smoke: "passed")
        try landings(f, c, 1, smoke: "error")      // fix round 1: no result is not green
        try landings(f, c, 1, smoke: nil)          // fix round 1: no smoke run is not green
        try landings(f, c, 1, smoke: "running")    // not finished: not green yet
        try landings(f, c, 2, smoke: "failed")
        let v = try metric(f, c, .greenMain)
        #expect(v.display == "78.3% (18/23)")
        // In landing order: the second failed landing is 1.5 days old, older than the rest of the not-green ones (1 day).
        #expect(v.detail.map(\.display) == ["merge smoke failed", "merge smoke error", "no merge smoke run", "merge smoke not finished",
                                            "merge smoke failed"])
        #expect(!v.basis.contains("no smoke check"))
    }

    /// Fix round 1: in PR mode a landing is dated when the engine handed it off, and the landing-based rows say so.
    @Test func prModeLandingsDatedAtHandOff() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try landings(f, c, 1)
        #expect(!(try metric(f, c, .greenMain)).basis.contains("hand-off"))
        try f.exec("UPDATE company SET landing = 'pr' WHERE id = ?", [c])
        for id in [MetricId.greenMain, .firstPass, .queueHealth] {
            #expect(try metric(f, c, id).basis.contains("PR-mode landings are dated at hand-off"), "\(id)")
        }
    }

    @Test func noSmokeConfiguredUsesMainRunOnly() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme", smokeCheck: nil)
        // A merge smoke that never ran or did not finish is not asked for once the company has none.
        try landings(f, c, 20, smoke: nil)
        try landings(f, c, 1, smoke: "running")
        let v = try metric(f, c, .greenMain)
        #expect(v.display == "100.0% (21/21)")
        #expect(v.basis.contains("no smoke check configured (main run only)"))
    }

    @Test func landingsWithoutMainRunAreExcludedWithBasis() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme", mainCheck: nil)
        try landings(f, c, 3, mainRun: .none)
        let v = try metric(f, c, .greenMain)
        #expect(v.display == "insufficient data (n=0)")
        #expect(v.basis.contains("3 landings without a main check run excluded"))
    }

    @Test func firstPassFromFacts() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let ls = try landings(f, c, 24)
        for (n, l) in ls.enumerated() where n < 22 { try f.fact(c, l.landed[0], firstPass: n % 4 != 0, at: MeasureFixtures.now) }
        // Not landed (a bounced request): its fact never counts.
        let bounced = try f.item(c)
        try f.land(c, [bounced, try f.item(c)], at: MeasureFixtures.at(daysAgo: 2), notLanded: [bounced.id])
        try f.fact(c, bounced, firstPass: false, at: MeasureFixtures.now)
        let v = try metric(f, c, .firstPass)
        #expect(v.display == "72.7% (16/22)")
        #expect(v.basis.contains("3 landed items without outcome facts excluded"))
    }

    @Test func queueMedianAndP95() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        for n in 1...40 {
            let at = MeasureFixtures.at(daysAgo: Double(n) * 0.25)
            try f.land(c, [try f.item(c)], at: at, enqueued: [at.addingTimeInterval(-Double(n))])
        }
        let v = try metric(f, c, .queueHealth)
        #expect(v.status == .ok)
        #expect(v.numerator == 20.5); #expect(v.denominator == 40)
        #expect(v.display == "20.5 s (n=40)")
        #expect(v.detail[0].numerator == 20.5); #expect(v.detail[1].numerator == 38)
        #expect(v.detail[1].display == "38 s (n=40)")
        #expect(v.basis.contains("wall seconds"))
        #expect(LandingMetrics.percentile([1, 2, 3, 4], 0.5) == 2); #expect(LandingMetrics.median([]) == 0)
    }

    @Test func bisectIsolationsCounted() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let at = MeasureFixtures.at(daysAgo: 3)
        let (a, b, d) = (try f.item(c), try f.item(c), try f.item(c))
        let batch = try f.land(c, [a, b, d], at: at, notLanded: [b.id, d.id])
        try f.run(c, batchId: batch.batchId, requestId: batch.requestIds[1], candidate: nil, kind: "item", status: "failed", at: at)
        // d did not land, but no failed run names it: not an isolation.
        // A one-request batch that failed is not a bisect isolation.
        let solo = try f.item(c)
        let single = try f.land(c, [solo, try f.item(c)], at: at, notLanded: [solo.id])
        try f.run(c, batchId: single.batchId, requestId: single.requestIds[0], candidate: nil, kind: "item", status: "failed", at: at)
        let lone = try f.item(c)
        let one = try f.land(c, [lone], at: at, mainRun: .none, notLanded: [lone.id])
        try f.run(c, batchId: one.batchId, requestId: one.requestIds[0], candidate: nil, kind: "item", status: "failed", at: at)
        let v = try metric(f, c, .queueHealth)
        let isolations = try #require(v.detail.first { $0.label == "bisect isolations" })
        #expect(isolations.display == "2")
    }

    @Test func flakeRateAcrossBothRunTables() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let at = MeasureFixtures.at(daysAgo: 2)
        let i = try f.item(c)
        for n in 0..<10 { try f.run(c, batchId: "b", requestId: nil, candidate: nil, kind: "item", status: "passed", flaky: n < 2, at: at) }
        for n in 0..<10 { try f.verificationRun(c, i, status: n == 9 ? "failed" : "passed", flaky: n < 1, at: at) }
        // Unfinished and errored runs are not runs; another company's never count.
        try f.run(c, batchId: "b", requestId: nil, candidate: nil, kind: "item", status: "running", at: at)
        try f.verificationRun(c, i, status: "error", at: at)
        let z = try f.company("Zeta")
        for _ in 0..<5 { try f.verificationRun(z, try f.item(z), status: "passed", flaky: true, at: at) }
        let v = try metric(f, c, .queueHealth)
        let flake = try #require(v.detail.first { $0.label == "flake rate" })
        #expect(flake.display == "15.0% (3/20)")
    }

    /// Ruling X8-56: X8's PR first-push CI pass rate is a `measure` row.
    @Test func prFirstPushPassRateRow() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let local = try metric(f, c, .prFirstPushPassRate)
        #expect(local.status == .notApplicable("the company lands locally, not through pull requests"))
        try f.exec("UPDATE company SET landing = 'pr' WHERE id = ?", [c])
        #expect(try metric(f, c, .prFirstPushPassRate).display == "insufficient data (n=0)")
        for n in 0..<20 {
            let i = try f.item(c)
            try f.exec("""
                INSERT INTO prLanding (itemId, companyId, branch, pushedSHA, state, updatedAt, firstPushSHA, firstPushJudged, firstPushPassed,
                firstPushFailed) VALUES (?, ?, 'b', 'sha', 'merged', ?, 'sha', 1, ?, ?)
                """, [i.id, c, MeasureFixtures.now, n < 18 ? 1 : 0, n < 18 ? 0 : 1])
        }
        let v = try metric(f, c, .prFirstPushPassRate)
        // Ruling X6a-R5 (fix round 1): the target rides on the rate, not in the basis.
        #expect(v.display == "90.0% (18/20) (target ≥ 90%)")
        #expect(v.target == 0.9)
        #expect(!v.basis.contains("target"))
        // Ruling X6a-R8 (fix round 1): the row is not windowed, and its label says so.
        #expect(v.label == "PR first-push CI pass rate (all time)")
        #expect(Measure.label(.prFirstPushPassRate) == "PR first-push CI pass rate (all time)")
        #expect(local.label == "PR first-push CI pass rate (all time)")
        #expect(try f.store.prFirstPushPassRate(companyId: c) == PRFirstPushPassRate(passed: 18, total: 20))
    }

    /// X6a re-review minor 5: landings from before the smoke check was set are left out of green-main (counted in the basis),
    /// never shown as "no merge smoke run"; when the set time was never recorded, the basis says so.
    @Test func landingsBeforeTheSmokeCheckWasSetExcluded() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme", smokeCheck: "curl -f localhost")
        for n in 0..<5 {
            let at = MeasureFixtures.at(daysAgo: 20 + Double(n))
            try f.land(c, [try f.item(c, at: at.addingTimeInterval(-7200))], at: at)
        }
        try landings(f, c, 20, smoke: "passed")
        let unrecorded = try metric(f, c, .greenMain)
        #expect(unrecorded.display == "80.0% (20/25)")
        #expect(unrecorded.basis.contains("the time the smoke check was set is not recorded"), "\(unrecorded.basis)")
        try f.exec("INSERT INTO measureMeta (key, value) VALUES (?, ?)",
                   [Store.smokeCheckSetKey(companyId: c), String(MeasureFixtures.at(daysAgo: 15).timeIntervalSince1970)])
        let v = try metric(f, c, .greenMain)
        // Final fix wave: only the missing smoke is waived; they stay in, judged on their (passing) main run.
        #expect(v.display == "100.0% (25/25)")
        #expect(v.detail.isEmpty)
        #expect(v.basis.contains("5 landings from before the smoke check was set judged on the main run only"), "\(v.basis)")
    }

    /// Final fix wave: a smoke check set before Plan X6a (no recorded set time) that an ops agent then changes records no
    /// set time, and earlier landings' main-run failures stay counted: the set time waives only a missing merge smoke.
    @Test func changingAPreX6aCheckHidesNoMainRunFailure() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let ops = try store.hire(companyId: company.id, name: "ops", role: "devops", model: "sonnet")
        let f = try MeasureFixtures(store: store)
        let c = company.id
        try f.exec("UPDATE company SET smokeCheck = ? WHERE id = ?", [try MeasureFixtures.check("curl -f localhost"), c])
        let early = MeasureFixtures.at(daysAgo: 10), later = MeasureFixtures.at(daysAgo: 9)
        try f.land(c, [try f.item(c, at: early.addingTimeInterval(-7200))], at: early, mainRun: .passedOnRetry, smoke: "passed")
        try f.land(c, [try f.item(c, at: later.addingTimeInterval(-7200))], at: later, mainRun: .failedFirstThenNothing)
        func green() throws -> MetricValue {
            try store.writer.read { db in try LandingMetrics.greenMain(db, companyId: c, window: MeasureFixtures.window) }
        }
        let before = try green().detail.map(\.display)
        try store.setSmokeCheck(companyId: c, by: ops.id, check: CheckSpec(command: "curl -f 127.0.0.1"), now: MeasureFixtures.at(daysAgo: 1))
        #expect(try store.writer.read { try Store.smokeCheckSetAt($0, companyId: c) } == nil)
        let after = try green()
        #expect(after.detail.map(\.display) == before)
        #expect(after.detail.map(\.display).contains { $0.contains("main check flaky") }, "\(after.detail.map(\.display))")
        #expect(after.detail.map(\.display).contains { $0.contains("main check did not pass") }, "\(after.detail.map(\.display))")
        #expect(after.denominator == 2)
        // Even with a set time after both, the main runs are still judged; only the missing smoke is waived.
        try f.exec("INSERT INTO measureMeta (key, value) VALUES (?, ?)",
                   [Store.smokeCheckSetKey(companyId: c), String(MeasureFixtures.at(daysAgo: 1).timeIntervalSince1970)])
        let waived = try green()
        #expect(waived.denominator == 2); #expect(waived.numerator == 0)
        #expect(waived.detail.map(\.display) == ["main check flaky", "main check did not pass"], "\(waived.detail.map(\.display))")
    }

    /// X6a re-review minor 5: setting the smoke check records when; changing it keeps that time; clearing it removes it.
    @Test func smokeCheckSetTimeRecorded() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let ops = try store.hire(companyId: company.id, name: "ops", role: "devops", model: "sonnet")
        let key = Store.smokeCheckSetKey(companyId: company.id)
        func meta() throws -> String? {
            try store.writer.read { try String.fetchOne($0, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [key]) }
        }
        #expect(try meta() == nil)
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        try store.setSmokeCheck(companyId: company.id, by: ops.id, check: CheckSpec(command: "curl -f localhost"), now: t0)
        #expect(try meta() == String(t0.timeIntervalSince1970))
        try store.setSmokeCheck(companyId: company.id, by: ops.id, check: CheckSpec(command: "curl -f 127.0.0.1"), now: t0.addingTimeInterval(60))
        #expect(try meta() == String(t0.timeIntervalSince1970))
        // X6a final review MUST 2: clearing keeps it, and setting again never moves it later.
        try store.setSmokeCheck(companyId: company.id, by: ops.id, check: nil, now: t0.addingTimeInterval(120))
        #expect(try meta() == String(t0.timeIntervalSince1970))
        try store.setSmokeCheck(companyId: company.id, by: ops.id, check: CheckSpec(command: "curl -f localhost"), now: t0.addingTimeInterval(180))
        #expect(try meta() == String(t0.timeIntervalSince1970))
    }

    /// X6a final review MUST 2: a landing whose merge smoke failed or errored is never green and never excluded, whatever the
    /// smoke check is now: set after the landing, or cleared.
    @Test func redMergeSmokeNeverExcluded() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme", smokeCheck: "curl -f localhost")
        // Before the recorded set time: a passed one is left out; a failed and an errored one stay, not green.
        for (n, smoke) in [(0, "passed"), (1, "failed"), (2, "error")] {
            let at = MeasureFixtures.at(daysAgo: 20 + Double(n))
            try f.land(c, [try f.item(c, at: at.addingTimeInterval(-7200))], at: at, smoke: smoke)
        }
        // A red smoke on a landing with no main check run is still measured.
        let bare = MeasureFixtures.at(daysAgo: 2)
        try f.land(c, [try f.item(c, at: bare.addingTimeInterval(-7200))], at: bare, mainRun: .none, smoke: "failed")
        try landings(f, c, 20, smoke: "passed")
        try f.exec("INSERT INTO measureMeta (key, value) VALUES (?, ?)",
                   [Store.smokeCheckSetKey(companyId: c), String(MeasureFixtures.at(daysAgo: 15).timeIntervalSince1970)])
        let v = try metric(f, c, .greenMain)
        #expect(v.display == "87.5% (21/24)", "\(v.detail.map(\.display))")
        #expect(v.detail.map(\.display).sorted() == ["merge smoke error", "merge smoke failed", "no main check run; merge smoke failed"],
                "\(v.detail.map(\.display))")
        #expect(v.basis.contains("1 landing from before the smoke check was set judged on the main run only"), "\(v.basis)")
        // The check cleared: the red landings still count, not green.
        try f.exec("UPDATE company SET smokeCheck = NULL WHERE id = ?", [c])
        let cleared = try metric(f, c, .greenMain)
        #expect(cleared.display == "87.5% (21/24)", "\(cleared.detail.map(\.display))")
        #expect(cleared.detail.count == 3)
    }
}
