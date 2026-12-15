import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 4: review catch, escape and revert rates (unit tier: store fixtures, git-derived pairs given as values).
@Suite(.scratch) struct ReviewMetricsTests {
    private func value(_ f: MeasureFixtures, _ c: String, _ id: MetricId, window: MeasureWindow = MeasureFixtures.window,
                       detector: RevertDetector? = nil) throws -> MetricValue {
        if id == .revertRate {
            let inputs = try f.store.writer.read { db in try ReviewMetrics.revertInputs(db, companyId: c, window: window) }
            return ReviewMetrics.revertRate(inputs, detector: detector)
        }
        return try f.store.writer.read { db in
            id == .reviewCatch ? try ReviewMetrics.reviewCatch(db, companyId: c, window: window)
                : try ReviewMetrics.escapeRate(db, companyId: c, window: window)
        }
    }

    /// Links from the fixture's past: the record says links began long before the window.
    private func linksSinceLongAgo(_ f: MeasureFixtures) throws {
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
    }

    private func link(_ f: MeasureFixtures, _ c: String, _ item: MeasureFixtures.Item, _ kind: ItemLinkKind, _ target: MeasureFixtures.Item,
                      at: Date) throws {
        try f.exec("INSERT INTO workItemLink (companyId, itemId, kind, targetId, createdBy, createdAt) VALUES (?, ?, ?, ?, 'owner', ?)",
                   [c, item.id, kind.rawValue, target.id, at])
    }

    /// `n` landed items in the window.
    private func landed(_ f: MeasureFixtures, _ c: String, _ n: Int) throws -> [MeasureFixtures.Item] {
        try (0..<n).map { k in
            let item = try f.item(c)
            try f.land(c, [item], at: MeasureFixtures.at(daysAgo: 20 - Double(k) * 0.5))
            return item
        }
    }

    @Test func caughtNeedsResubmission() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try linksSinceLongAgo(f)
        let (a, b, d) = (try f.item(c), try f.item(c), try f.item(c))
        let t = MeasureFixtures.at(daysAgo: 5)
        try f.event(c, a, .changesRequested, at: t); try f.event(c, a, .submitted, at: t.addingTimeInterval(60))   // caught
        try f.event(c, b, .changesRequested, at: t)                                                              // never resubmitted
        try f.event(c, d, .submitted, at: t.addingTimeInterval(-60)); try f.event(c, d, .changesRequested, at: t) // submit came before
        let other = try f.company("Zeta")
        let z = try f.item(other)
        try f.event(other, z, .changesRequested, at: t); try f.event(other, z, .submitted, at: t.addingTimeInterval(60))
        #expect(try f.store.writer.read { try ReviewMetrics.caught($0, companyId: c, window: MeasureFixtures.window) } == 1)
    }

    @Test func escapedFromLinksAndAudits() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try linksSinceLongAgo(f)
        let items = try landed(f, c, 3)
        let bug = try f.item(c)
        try link(f, c, bug, .regressionOf, items[0], at: MeasureFixtures.at(daysAgo: 2))
        try f.audit(c, items[1], verdict: "failed", at: MeasureFixtures.at(daysAgo: 3))
        try f.audit(c, items[2], verdict: "ok", at: MeasureFixtures.at(daysAgo: 3))
        // Outside the window: not an escape of this window.
        try link(f, c, try f.item(c), .regressionOf, items[2], at: MeasureFixtures.at(daysAgo: 40))
        let escapes = try f.store.writer.read { try ReviewMetrics.escapes($0, companyId: c, window: MeasureFixtures.window) }
        #expect(escapes.map(\.targetKey) == [items[0].key, items[1].key])
        #expect(escapes.map(\.sources) == [["\(bug.key) regressionOf \(items[0].key) (owner)"], ["audit of \(items[1].key) failed"]])
        let rate = try value(f, c, .escapeRate)
        #expect(rate.status == .insufficient(3))
        #expect(rate.detail.map(\.display) == ["\(bug.key) regressionOf \(items[0].key) (owner)", "audit of \(items[1].key) failed"])
    }

    @Test func catchRateFormula() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try linksSinceLongAgo(f)
        let t = MeasureFixtures.at(daysAgo: 5)
        func caught(_ n: Int) throws {
            for _ in 0..<n {
                let i = try f.item(c)
                try f.event(c, i, .changesRequested, at: t); try f.event(c, i, .submitted, at: t.addingTimeInterval(1))
            }
        }
        let targets = try landed(f, c, 6)
        try caught(8)
        for target in targets.prefix(2) { try link(f, c, try f.item(c), .regressionOf, target, at: t) }
        // 8 caught, 2 escaped: n = 10 < 20, insufficient.
        let small = try value(f, c, .reviewCatch)
        #expect(small.status == .insufficient(10)); #expect(small.numerator == 8); #expect(small.denominator == 10)
        // 16 caught, 4 escaped: 80% (16/20).
        try caught(8)
        for target in targets.dropFirst(2).prefix(2) { try link(f, c, try f.item(c), .regressionOf, target, at: t) }
        #expect(try value(f, c, .reviewCatch).display == "80.0% (16/20)")
    }

    @Test func preLinkHistoryStated() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        // Links began "today" (the migration ran now), long after the fixture window started.
        let early = MeasureWindow(since: MeasureFixtures.at(daysAgo: 28), until: Date().addingTimeInterval(3600))
        for id in [MetricId.reviewCatch, .escapeRate, .revertRate] {
            let v = try value(f, c, id, window: early)
            #expect(v.basis.contains("links since "), "\(id): \(v.basis)")
            #expect(v.basis.contains("(vX6a-measure)"))
        }
        // A window that starts after links began says nothing about it.
        let late = MeasureWindow(since: Date().addingTimeInterval(3600), until: Date().addingTimeInterval(7200))
        #expect(!(try value(f, c, .reviewCatch, window: late)).basis.contains("links since"))
        // An exported home lost the record: said so, never a silent zero.
        try f.exec("DELETE FROM measureMeta WHERE key = 'linksSince'")
        #expect(try value(f, c, .escapeRate, window: late).basis.contains("links since an unknown date"))
    }

    private struct Values: PatchIdSource {
        let ids: [String: String]
        func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? { ids["\(from)>\(to)"] }
    }

    @Test func revertLinkedAndDetectedNotDoubleCounted() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try linksSinceLongAgo(f)
        let a = try f.item(c), b = try f.item(c), r = try f.item(c), other = try f.item(c)
        let la = try f.land(c, [a], at: MeasureFixtures.at(daysAgo: 10))
        let lb = try f.land(c, [b], at: MeasureFixtures.at(daysAgo: 9))
        let lr = try f.land(c, [r], at: MeasureFixtures.at(daysAgo: 8))
        try f.land(c, [other], at: MeasureFixtures.at(daysAgo: 7))
        // r is the exact inverse of a, and also linked as its revert: one revert of a. b is reverted by a link only.
        let ids = ["\(la.base)>\(la.landCommit)": "pa", "\(la.landCommit)>\(la.base)": "undoA",
                   "\(lr.base)>\(lr.landCommit)": "undoA", "\(lr.landCommit)>\(lr.base)": "pa",
                   "\(lb.base)>\(lb.landCommit)": "pb", "\(lb.landCommit)>\(lb.base)": "undoB"]
        try link(f, c, r, .revertOf, a, at: MeasureFixtures.at(daysAgo: 8))
        try link(f, c, try f.item(c), .revertOf, b, at: MeasureFixtures.at(daysAgo: 6))
        let v = try value(f, c, .revertRate, detector: RevertDetector(source: Values(ids: ids)))
        #expect(v.numerator == 2); #expect(v.denominator == 4)
        #expect(v.detail.map(\.display) == ["\(r.key) reverts \(a.key) (linked, owner)", "ACME-5 reverts \(b.key) (linked, owner)"])
        // Without the links, the detector finds a's revert alone.
        try f.exec("DELETE FROM workItemLink")
        let detected = try value(f, c, .revertRate, detector: RevertDetector(source: Values(ids: ids)))
        #expect(detected.numerator == 1)
        #expect(detected.detail.map(\.display) == ["\(r.key) reverts \(a.key) (exact inverse)"])
        // No repository: linked reverts only, and the basis says so.
        #expect(try value(f, c, .revertRate).basis.contains("exact-inverse detection not run"))
    }

    @Test func auditAndLinkCountOnce() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try linksSinceLongAgo(f)
        let items = try landed(f, c, 20)
        let followUp = try f.item(c)
        try f.audit(c, items[4], verdict: "failed", at: MeasureFixtures.at(daysAgo: 2), followUp: followUp)
        try link(f, c, followUp, .regressionOf, items[4], at: MeasureFixtures.at(daysAgo: 2))
        let rate = try value(f, c, .escapeRate)
        #expect(rate.display == "5.0% (1/20)")
        #expect(rate.detail.map(\.display) == ["\(followUp.key) regressionOf \(items[4].key) (owner); audit of \(items[4].key) failed"])
    }
}
