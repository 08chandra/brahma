import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 1, Review Focus 5: `measure acme` never counts another company's rows. Two companies with the same history,
/// `zeta`'s doubled: every metric of `acme` equals the run over a store that holds `acme` alone. Store-only (git-derived
/// metrics see no repository here; their git leg is `MeasureScopeGitTests`).
@Suite(.scratch) struct MeasureScopeTests {
    /// The same history for `companyId`, `copies` times over.
    static func history(_ f: MeasureFixtures, _ companyId: String, copies: Int) throws {
        for copy in 0..<copies {
            for n in 0..<25 {
                let at = MeasureFixtures.at(daysAgo: Double(n % 20) + 0.5 + Double(copy) * 0.01)
                let a = try f.item(companyId, at: at.addingTimeInterval(-7200))
                let b = try f.item(companyId, at: at.addingTimeInterval(-7200))
                let mainRun: MeasureFixtures.MainRun = n % 5 == 0 ? .passedOnRetry : .passed
                try f.land(companyId, n % 3 == 0 ? [a, b] : [a], at: at, mainRun: mainRun, smoke: n % 7 == 0 ? "failed" : "passed",
                           notLanded: n % 6 == 0 ? [b.id] : [])
                try f.fact(companyId, a, firstPass: n % 4 != 0, at: at)
                try f.event(companyId, a, .changesRequested, at: at.addingTimeInterval(-5000))
                if n % 2 == 0 { try f.event(companyId, a, .submitted, at: at.addingTimeInterval(-4000)) }
                if n % 8 == 0 { try f.audit(companyId, a, verdict: "failed", at: at.addingTimeInterval(60)) }
                try f.verificationRun(companyId, a, status: "passed", flaky: n % 9 == 0, at: at)
            }
        }
    }

    @Test func otherCompanyNeverCounted() throws {
        let shared = try MeasureFixtures()
        let acme = try shared.company("Acme"), zeta = try shared.company("Zeta")
        try Self.history(shared, acme, copies: 1)
        try Self.history(shared, zeta, copies: 2)
        let alone = try MeasureFixtures()
        let acmeAlone = try alone.company("Acme")
        try Self.history(alone, acmeAlone, copies: 1)

        let window = MeasureFixtures.window
        let both = try Measure.report(store: shared.store, git: nil, companyId: acme, window: window, now: MeasureFixtures.now)
        let single = try Measure.report(store: alone.store, git: nil, companyId: acmeAlone, window: window, now: MeasureFixtures.now)
        #expect(both.metrics.map(\.id) == MetricId.spec + both.metrics.map(\.id).filter { !MetricId.spec.contains($0) })
        #expect(both.metrics == single.metrics)
        let zetaReport = try Measure.report(store: shared.store, git: nil, companyId: zeta, window: window, now: MeasureFixtures.now)
        #expect(zetaReport.company == "Zeta")
        #expect(both.company == "Acme")
    }

    @Test func unknownCompanyIsNotFound() throws {
        let f = try MeasureFixtures()
        #expect(throws: MeasureError.notFound("no such company")) {
            try Measure.report(store: f.store, git: nil, companyId: "nope", window: MeasureFixtures.window, now: MeasureFixtures.now)
        }
    }
}
