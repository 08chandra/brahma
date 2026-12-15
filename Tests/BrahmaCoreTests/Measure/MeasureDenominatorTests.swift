import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// X6a fix round 1, should-fix 4: the escape and revert rates divide by items landed in the window after links began, and
/// count only escapes and reverts of those items, so neither can pass 100%.
@Suite(.scratch) struct MeasureDenominatorTests {
    private func rates(_ f: MeasureFixtures, _ c: String) throws -> (escape: MetricValue, revert: MetricValue) {
        let (escape, inputs) = try f.store.writer.read { db in
            (try ReviewMetrics.escapeRate(db, companyId: c, window: MeasureFixtures.window),
             try ReviewMetrics.revertInputs(db, companyId: c, window: MeasureFixtures.window))
        }
        return (escape, ReviewMetrics.revertRate(inputs, detector: nil))
    }

    @Test func escapesOfOlderLandingsDoNotCount() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let old = try (0..<3).map { k -> MeasureFixtures.Item in
            let item = try f.item(c)
            try f.land(c, [item], at: MeasureFixtures.at(daysAgo: 40 + Double(k)))
            return item
        }
        let recent = try f.item(c)
        try f.land(c, [recent], at: MeasureFixtures.at(daysAgo: 10))
        for target in old {
            try f.link(c, try f.item(c), .regressionOf, target, at: MeasureFixtures.at(daysAgo: 5))
            try f.link(c, try f.item(c), .revertOf, target, at: MeasureFixtures.at(daysAgo: 5))
        }
        let (escape, revert) = try rates(f, c)
        #expect(escape.numerator == 0); #expect(escape.denominator == 1)
        #expect(revert.numerator == 0); #expect(revert.denominator == 1)
        #expect(escape.numerator <= escape.denominator && revert.numerator <= revert.denominator)
    }

    @Test func preLinkLandingsLeaveTheDenominator() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 15))
        let before = try f.item(c), after = try f.item(c)
        try f.land(c, [before], at: MeasureFixtures.at(daysAgo: 20))
        try f.land(c, [after], at: MeasureFixtures.at(daysAgo: 10))
        try f.link(c, try f.item(c), .regressionOf, before, at: MeasureFixtures.at(daysAgo: 5))
        try f.link(c, try f.item(c), .regressionOf, after, at: MeasureFixtures.at(daysAgo: 5))
        let (escape, revert) = try rates(f, c)
        #expect(escape.numerator == 1); #expect(escape.denominator == 1)
        #expect(escape.detail.count == 1)
        #expect(escape.basis.contains("1 item landed before links began excluded"), "\(escape.basis)")
        #expect(revert.denominator == 1)
        #expect(revert.basis.contains("1 item landed before links began excluded"))
    }
}
