import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

/// Plan X6a Task 8: Budget › MEASURE — the report the CLI prints, each value its `display` string (denominator included), a
/// window picker, refresh on the company's work and usage activity while shown, and the CLI's words on failure.
@MainActor @Suite(.scratch) struct MeasureModelTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _windows: [MeasureWindow] = []
        var count: Int { lock.withLock { _windows.count } }
        var windows: [MeasureWindow] { lock.withLock { _windows } }
        func add(_ w: MeasureWindow) { lock.withLock { _windows.append(w) } }
    }

    @Test func displaysDenominators() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let model = MeasureModel(store: store)
        await model.show(companyId: acme.id)
        let report = try #require(model.report)
        #expect(model.errorMessage == nil)
        #expect(model.rawRows.map(\.label) == report.metrics.map(\.label))
        #expect(model.rawRows.map(\.value) == report.metrics.map(\.display), "each value is the CLI's display string, verbatim")
        // Plan G: drawn through a gate that holds no value of them, each is drawn as written.
        let clean = DisplayGate(knownValues: [])
        #expect(model.rows(clean).map(\.value.text) == report.metrics.map(\.display))
        // Nothing landed: every rate says how few events there were; never a bare percentage.
        let green = try #require(model.rawRows.first { $0.id == MetricId.greenMain.rawValue })
        #expect(green.value.hasPrefix("insufficient data (n=0)") || green.value.hasPrefix("not applicable"))
        #expect(green.muted)
        // Detail rows expand under their metric.
        let safety = try #require(model.rows(clean).first { $0.metric == .safety })
        #expect(safety.hasDetail && !safety.expanded)
        let before = model.rawRows.count
        model.toggle(safety.metric)
        #expect(model.rows(clean).first { $0.metric == .safety && !$0.isDetail }?.expanded == true)
        let safetyDetail = try #require(report.metric(.safety)).detail
        #expect(model.rawRows.count == before + safetyDetail.count)
        #expect(model.rawRows.filter(\.isDetail).map(\.value) == safetyDetail.map(\.display))
        model.toggle(safety.metric)
        #expect(model.rawRows.count == before)
        #expect(MeasureModel.title.text == "MEASURE")
        #expect(MeasureModel.footer.text == "Definitions: \(MeasureReport.definitionsPath). CLI: brahma measure <company>.")
    }

    @Test func windowPicker() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let calls = Calls()
        let model = MeasureModel(store: store, clock: { now }, compute: { store, id, window, now in
            calls.add(window)
            return try Measure.report(store: store, companyId: id, window: window, now: now)
        })
        await model.show(companyId: acme.id)
        #expect(model.range == .days28)
        #expect(model.window == MeasureWindow(since: now.addingTimeInterval(-28 * 86_400), until: now))
        await model.setRange(.days7)
        #expect(model.window == MeasureWindow(since: now.addingTimeInterval(-7 * 86_400), until: now))
        await model.setRange(.all)
        #expect(model.window?.since == min(acme.createdAt, now))
        await model.setRange(.all)
        #expect(calls.count == 3, "choosing the shown range again recomputes nothing")
        #expect(MeasureModel.Range.allCases.map(\.rawValue) == ["7 DAYS", "28 DAYS", "ALL"])
        #expect(MeasureModel.Range.allCases.map(\.shownTitle.text) == MeasureModel.Range.allCases.map(\.rawValue))
    }

    @Test func refreshesOnTopics() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let app = AppModel(store: store, paths: paths)
        await app.load()
        let measure = try #require(app.ensureMeasure())
        try await eventually { measure.report != nil }
        let first = try #require(measure.report).generatedAt
        func event(_ kind: String) throws {
            try store.writer.write { db in
                try db.execute(sql: "INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES (?, ?, 'x', ?)",
                               arguments: [acme.id, kind, Date()])
            }
        }
        // Not shown: the tick leaves it alone.
        try event("work")
        await app.tick()
        #expect(measure.report?.generatedAt == first)
        measure.appeared()
        // A chat message is not a work or usage change.
        try event("message")
        await app.tick()
        #expect(measure.report?.generatedAt == first)
        try event("merge")
        // Fix round 1 (MUST 2): Billing's cadence. Stale now, reloaded on the 4th shown tick, detached (the tick does not wait).
        await app.tick()
        await app.tick()
        #expect(measure.report?.generatedAt == first, "not before the cadence")
        await app.tick()
        try await eventually { (measure.report?.generatedAt ?? first) > first }
        // Nothing new: the cadence passes without a reload.
        let second = try #require(measure.report).generatedAt
        for _ in 0..<5 { await app.tick() }
        #expect(measure.report?.generatedAt == second)
        measure.disappeared()
        #expect(!measure.isShown)
        #expect(MeasureModel.refreshes(on: [], companyId: acme.id) == false)
    }

    @Test func errorShowsCLIText() async throws {
        let (store, _) = try makeHome()
        let model = MeasureModel(store: store)
        await model.show(companyId: "co-gone")
        #expect(model.report == nil)
        #expect(model.errorMessage == MeasureError.notFound("no such company").description)
        let (store2, paths2) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store2, paths2)
        let model2 = MeasureModel(store: store2, compute: { _, _, _, _ in throw MeasureError.invalid("the store said no") })
        await model2.show(companyId: acme.id)
        #expect(model2.errorMessage == "the store said no")
        #expect(model2.rawRows.isEmpty && model2.isEmpty)
    }

    /// Fix round 1 (MUST 2): at most one reload in flight; requests made meanwhile coalesce into one more.
    @Test func reloadsCoalesce() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let calls = Calls()
        let model = MeasureModel(store: store, compute: { store, id, window, now in
            calls.add(window)
            Thread.sleep(forTimeInterval: 0.3)
            return try Measure.report(store: store, companyId: id, window: window, now: now)
        })
        await model.show(companyId: acme.id)
        #expect(calls.count == 1)
        model.requestReload()
        #expect(model.reloadInFlight)
        try await eventually { calls.count == 2 }      // the first reload is computing
        for _ in 0..<4 { model.requestReload() }
        try await eventually { !model.reloadInFlight }
        #expect(calls.count == 3, "the four requests made while it ran coalesced into one more")
    }
}
