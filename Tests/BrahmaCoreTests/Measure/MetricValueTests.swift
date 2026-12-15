import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 1: a number is never shown without its denominator; a rate below 20 events is insufficient; counts never are.
@Suite(.scratch) struct MetricValueTests {
    @Test func neverDividesByZero() {
        let v = MetricValue.rate(.greenMain, "green-main rate", numerator: 0, denominator: 0, basis: "landings")
        #expect(v.status == .insufficient(0))
        #expect(v.display == "insufficient data (n=0)")
        #expect(!v.display.contains("nan") && !v.display.contains("%"))
        let usd = MetricValue.rate(.usagePerLanded, "usage", numerator: 12, denominator: 0, unit: .usd, basis: "landed items")
        #expect(usd.display == "insufficient data (n=0)")
        // Even a hand-built `ok` with a zero denominator never divides.
        let forged = MetricValue(id: .firstPass, label: "x", numerator: 3, denominator: 0, unit: .ratio, basis: "b", status: .ok)
        #expect(forged.display == "insufficient data (n=0)")
    }

    @Test func insufficientBelowTwenty() {
        let nineteen = MetricValue.rate(.firstPass, "first-pass rate", numerator: 19, denominator: 19, basis: "landed items")
        #expect(nineteen.status == .insufficient(19))
        #expect(nineteen.display == "insufficient data (n=19)")
        let twenty = MetricValue.rate(.firstPass, "first-pass rate", numerator: 19, denominator: 20, basis: "landed items")
        #expect(twenty.status == .ok)
        #expect(twenty.display == "95.0% (19/20)")
        #expect(MetricValue.minEvents == 20)
        #expect(MetricValue.seconds(.queueHealth, "median", 4, n: 19, basis: "b").status == .insufficient(19))
    }

    @Test func displayShowsDenominator() {
        for (num, den) in [(38.0, 39.0), (0.0, 20.0), (20.0, 20.0), (7.0, 123.0)] {
            let v = MetricValue.rate(.greenMain, "green-main rate", numerator: num, denominator: den, basis: "landings")
            #expect(v.status == .ok)
            #expect(v.display.contains("(\(Int(num))/\(Int(den)))"), "\(v.display)")
        }
        #expect(MetricValue.rate(.greenMain, "g", numerator: 38, denominator: 39, basis: "b").display == "97.4% (38/39)")
        let usd = MetricValue.rate(.usagePerLanded, "usage", numerator: 24, denominator: 20, unit: .usd, basis: "landed items")
        #expect(usd.display == "$1.20 per landed item (24.00/20)")
        #expect(MetricValue.seconds(.queueHealth, "median", 20.5, n: 40, basis: "b").display == "20.5 s (n=40)")
    }

    @Test func notApplicableHasReason() {
        let v = MetricValue.notApplicable(.nonCode, "non-code acceptance", "no owner-gated item types (pack schema v2, X3)")
        #expect(v.status == .notApplicable("no owner-gated item types (pack schema v2, X3)"))
        #expect(v.display == "not applicable: no owner-gated item types (pack schema v2, X3)")
    }

    @Test func countsAreNeverInsufficient() {
        let zero = MetricValue.count(.safety, "cap overruns", 0, target: 0, basis: "providerCap periods")
        #expect(zero.status == .ok)
        #expect(zero.display == "0 (target 0)")
        #expect(!zero.display.contains("insufficient"))
        #expect(MetricValue.count(.safety, "canary passes", 3, basis: "b").display == "3")
    }

    /// Plan X6a Task 3: a detail line carries text, no number.
    @Test func noteShowsItsText() throws {
        let n = MetricValue.note(.greenMain, "M-3", "main check flaky")
        #expect(n.display == "main check flaky"); #expect(n.status == .ok); #expect(n.unit == .note)
        #expect(MetricId.prFirstPushPassRate.rawValue == "prFirstPushPassRate")
        #expect(Measure.rows == MetricId.spec + [.prFirstPushPassRate])
    }

    @Test func reportRoundTripsThroughJSON() throws {
        let report = MeasureReport(
            companyId: "c1", company: "Acme", window: MeasureWindow(since: Date(timeIntervalSince1970: 1_700_000_000.123),
                                                                    until: Date(timeIntervalSince1970: 1_702_000_000.456)),
            metrics: [MetricValue.rate(.greenMain, "green-main rate", numerator: 38, denominator: 39, basis: "landings",
                                       detail: [.notApplicable(.greenMain, "M-3", "main run failed")]),
                      .count(.safety, "cap overruns", 0, target: 0, basis: "b"),
                      .notApplicable(.nonCode, "non-code acceptance", "X3")],
            generatedAt: Date(timeIntervalSince1970: 1_702_000_001.789), brahmaBuild: "dev")
        #expect(try MeasureReport.decode(json: report.json()) == report)
        let md = report.markdown()
        #expect(md.contains("| green-main rate | 97.4% (38/39) | landings |"))
        #expect(md.contains("|   - M-3 | not applicable: main run failed |"))
        #expect(md.contains(MeasureReport.definitionsPath))
    }

    /// Ruling X6a-R5 (fix round 1): a rate may carry a target, shown beside it.
    @Test func rateShowsItsTarget() {
        let v = MetricValue.rate(.prFirstPushPassRate, "PR", numerator: 18, denominator: 20, basis: "b", target: 0.9)
        #expect(v.target == 0.9)
        #expect(v.display == "90.0% (18/20) (target ≥ 90%)")
        #expect(MetricValue.rate(.firstPass, "x", numerator: 1, denominator: 2, basis: "b", target: 0.9).display == "insufficient data (n=2)")
    }

    /// Ruling X6a-R5 (fix round 1): the status is coded explicitly, one `state` and its value, never Swift's synthesized shape.
    @Test func statusHasExplicitJSON() throws {
        func json(_ s: MetricStatus) throws -> String {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
            return String(decoding: try e.encode(s), as: UTF8.self)
        }
        #expect(try json(.ok) == #"{"state":"ok"}"#)
        #expect(try json(.insufficient(7)) == #"{"n":7,"state":"insufficient"}"#)
        #expect(try json(.notApplicable("X3")) == #"{"reason":"X3","state":"notApplicable"}"#)
        for s in [MetricStatus.ok, .insufficient(7), .notApplicable("X3")] {
            #expect(try JSONDecoder().decode(MetricStatus.self, from: Data(try json(s).utf8)) == s)
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MetricStatus.self, from: Data(#"{"state":"bogus"}"#.utf8)) }
    }

    @Test func windowParses() throws {
        let utc = try #require(TimeZone(identifier: "UTC")), tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let now = MeasureFixtures.now, created = MeasureFixtures.at(daysAgo: 400)
        #expect(try MeasureWindow.parse(nil, now: now, companyCreated: created, tz: utc)
                == MeasureWindow(since: now.addingTimeInterval(-28 * 86_400), until: now))
        #expect(try MeasureWindow.parse("all", now: now, companyCreated: created, tz: utc) == MeasureWindow(since: created, until: now))
        let june = try MeasureWindow.parse("2026-06-01", now: now, companyCreated: created, tz: utc)
        #expect(june.since == Date(timeIntervalSince1970: 1_780_272_000))
        let juneTokyo = try MeasureWindow.parse("2026-06-01", now: now, companyCreated: created, tz: tokyo)
        #expect(juneTokyo.since == Date(timeIntervalSince1970: 1_780_272_000 - 9 * 3600))
        for bad in ["yesterday", "2026-13-01", "2026-02-30", "26-06-01", "2099-01-01", ""] {
            #expect(throws: MeasureError.self, "\(bad)") { try MeasureWindow.parse(bad, now: now, companyCreated: created, tz: utc) }
        }
    }
}
