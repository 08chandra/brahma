import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O18 (spec §6.8, E1, E8): the Results strip and the timeline as drawn. Numbers and engine words are engine
/// text; item keys, titles, versions, project names, URLs and preview names are gated lines; every tile opens a screen.
@MainActor @Suite(.scratch) struct ResultsModelTests {
    struct Seeded {
        let w: WorkWorld
        let item: WorkItem
    }

    static func seeded() async throws -> Seeded {
        let w = try await WorkWorld.make()
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Ship the cart"))
        let now = Store.now()
        // A plan the app's snapshot can decode (the Releases list reads every release).
        let plan = String(decoding: try JSONEncoder().encode(try ReleaseFixtures.plan("dist")), as: UTF8.self)
        try await w.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'done', doneAt = ? WHERE id = ?", arguments: [now, item.id])
            try w.store.recordItemEvent(db: db, item: item, actor: "owner", kind: .merged, text: "merged", now: now)
            try db.execute(sql: """
                INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                     proposedById, createdAt, deployedAt, rolledBackAt, productionURL)
                VALUES ('rel-1', ?, 3, 'v1.2.0', 'rolledBack', 'vercel', 'acme-web', 'abc', ?, 'h', ?, 'x', ?, ?, ?, 'https://acme.example')
                """, arguments: [w.company.id, plan, plan, now, now.addingTimeInterval(-3600), now.addingTimeInterval(-60)])
        }
        await w.refresh()
        return Seeded(w: w, item: item)
    }

    @Test func tilesProjected() async throws {
        let s = try await Self.seeded()
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [])))
        #expect(rows.tiles.map(\.id) == [.shipped, .live, .spend, .approvals])
        let shipped = rows.tiles[0], live = rows.tiles[1], spend = rows.tiles[2]
        #expect(shipped.title.text == "SHIPPED THIS WEEK" && shipped.value.text == "1 item · 0 releases")
        #expect(shipped.lines.map(\.text) == ["\(s.item.key) Ship the cart"])
        #expect(live.value.text == "Rolled back" && live.warn)
        #expect(live.lines.map(\.text) == ["acme-web v1.2.0 (R-3)", "https://acme.example"])
        #expect(spend.value.text == "No weekly pace yet." && ResultsModel.noPace.text == OutcomeSummary.noPace)
        // The engine parts stay when a stored value withholds the company text.
        let gated = try #require(model.rows(gate: .unread))
        #expect(gated.tiles[0].value.text == "1 item · 0 releases" && gated.tiles[0].lines.allSatisfy(\.isWithheld))
        #expect(gated.tiles[1].value.text == "Rolled back" && gated.tiles[1].lines.allSatisfy(\.isWithheld))
    }

    /// The Approvals tile's wait is the WHY bar's, in its words.
    @Test func oldestWaitIsTheWhyBars() async throws {
        let w = try await WorkWorld.make()
        try w.ask()
        for (active, text) in [(120.0, "2m"), (7200, "2h"), (3 * 86_400, "3d")] {
            let sofar = w.store.activeNow(companyId: w.company.id)
            try w.store.advanceActive(companyId: w.company.id, by: active - sofar)
            await w.refresh()
            let model = ResultsModel(app: w.model)
            await model.refresh()
            let tile = try #require(model.rows(gate: DisplayGate(knownValues: []))?.tiles.last)
            #expect(tile.value.text == "1 waiting" && tile.lines.map(\.text) == ["oldest \(text)"])
            #expect(w.model.snapshot.work.stall.reasons.contains("1 ask waits for you (oldest \(text))"))
        }
    }

    @Test func annotationsGated() async throws {
        let s = try await Self.seeded()
        try await s.w.store.writer.write { db in
            try Store.recordSettingChange(db: db, companyId: s.w.company.id, kind: .autonomy, from: "important", to: "auto", now: Store.now())
        }
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [])))
        #expect(rows.bars.count == OutcomeTimeline.defaultDays && rows.bars.last?.merges == 1)
        let labels = rows.marks.map(\.label.text)
        #expect(labels.contains("1 merge") && labels.contains("R-3 deployed") && labels.contains("R-3 rolled back"))
        #expect(labels.contains("Autonomy: important → auto"))
        // The setting values are stored text: gated; the words around them are the engine's.
        let unread = try #require(model.rows(gate: .unread))
        #expect(unread.marks.first { $0.kind == .setting }?.label.isWithheld == true)
        #expect(unread.marks.first { $0.kind == .deploy }?.label.text == "R-3 deployed")
    }

    /// A company with nothing in the 28 days gets words in the chart, not an empty grid; one merge or one mark is enough to draw.
    @Test func emptyChartSaysSo() async throws {
        let w = try await WorkWorld.make()
        let model = ResultsModel(app: w.model)
        await model.refresh()
        #expect(try #require(model.rows(gate: DisplayGate(knownValues: []))).isChartEmpty)
        try await w.store.writer.write { db in
            try Store.recordSettingChange(db: db, companyId: w.company.id, kind: .stop, from: nil, to: "stopped", now: Store.now())
        }
        await w.refresh()
        await model.refresh()
        #expect(try !#require(model.rows(gate: DisplayGate(knownValues: []))).isChartEmpty)
    }

    /// Labels of marks close together would be drawn over each other: the newest one's is drawn, with a count of the rest.
    @Test func closeMarksShareALabel() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func mark(_ id: Int, _ day: Double, _ kind: OutcomeTimeline.Kind) -> ResultsRows.Mark {
            ResultsRows.Mark(id: id, at: t0.addingTimeInterval(day * 86_400), kind: kind, label: .engine("x"))
        }
        let rows = ResultsRows(tiles: [], bars: [], marks: [mark(0, 1, .deploy), mark(1, 10, .setting), mark(2, 20, .merge),
                                                            mark(3, 20, .deploy), mark(4, 20.1, .rollback)])
        #expect(rows.labelled == [0: 0, 1: 0, 4: 1])
        #expect(ResultsRows.more(0) == nil && ResultsRows.more(1)?.text == "+1")
    }

    @Test func clickTargets() async throws {
        let s = try await Self.seeded()
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [])))
        #expect(rows.tiles.map(\.target) == [.backlogDone, .releases, .budget, .inbox])
        #expect(rows.tiles.map(\.export) == [.replayExportWeek, nil, nil, nil], "Shipped exports this week (O10)")
        let app = s.w.model
        #expect(SelectTarget("backlog-done") == .backlogDone && SelectTarget("results") == .results)
        app.showDoneItems = false
        app.apply(.backlogDone)
        #expect(app.sidebarSelection == .backlog && app.showDoneItems)
        app.apply(.results)
        #expect(app.sidebarSelection == .missionControl)
    }

    @Test func collapsedOnShortWindow() {
        #expect(ResultsModel.chartCollapsedByDefault(windowHeight: 899))
        #expect(!ResultsModel.chartCollapsedByDefault(windowHeight: 900))
        #expect(ResultsModel.chartCollapsedByDefault(windowHeight: nil), "unknown height: collapsed")
    }

    /// Every statement run on the store's writer connection while `body` runs.
    static func writerStatements(_ store: Store, during body: () async -> Void) async throws -> [String] {
        let seen = Seen()
        try await store.writer.writeWithoutTransaction { db in db.trace { event in seen.add("\(event)") } }
        await body()
        try await store.writer.writeWithoutTransaction { db in db.trace(options: []) }
        return seen.all
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var statements: [String] = []
        func add(_ s: String) { lock.withLock { statements.append(s) } }
        var all: [String] { lock.withLock { statements } }
    }

    /// Polls that find nothing new don't move the strip's refresh key, and neither they nor a refresh (the 5-minute wake) touch
    /// the writer queue, where the engine's own writes wait. The engine's once-a-second active-time write is nothing new.
    @Test func unchangedPollsDoNothing() async throws {
        let s = try await Self.seeded()
        // A usage reading: its pace moves with the clock, so the app's snapshot differs on every poll.
        try s.w.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: "seven_day", isUsingOverage: false,
                                                  fiveHourUtilization: 0.1, sevenDayUtilization: 0.3, observedAt: Store.now(),
                                                  fiveHourResetsAt: nil, sevenDayResetsAt: Store.now().addingTimeInterval(3 * 86_400)))
        await s.w.refresh()
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        let key = ResultsModel.refreshKey(s.w.model)
        for _ in 0..<3 {
            try s.w.store.accrueActiveTime(now: Store.now())
            await s.w.refresh()
            #expect(ResultsModel.refreshKey(s.w.model) == key)
        }
        let idle = try await Self.writerStatements(s.w.store) {
            await s.w.refresh()
            await model.refresh()
        }
        #expect(idle.isEmpty, "\(idle)")
        _ = model.rows(gate: DisplayGate(knownValues: []))
        #expect(ResultsModel.refreshKey(s.w.model) == key && model.computed == 1)
    }

    /// Every input of the Results, changed in place or added, moves the refresh key on the next poll, and the strip's numbers
    /// follow: the key is `OutcomeStamp`'s, so a table the app's snapshot doesn't hold counts too.
    @Test func changedDataRefreshes() async throws {
        let s = try await Self.seeded()
        let (w, store, c) = (s.w, s.w.store, s.w.company.id)
        let model = ResultsModel(app: w.model)
        await model.refresh()
        func sql(_ text: String, _ args: StatementArguments = []) throws { try store.writer.write { db in try db.execute(sql: text, arguments: args) } }
        let now = Store.now()
        let changes: [(String, () throws -> Void)] = [
            ("a done item's title", { try sql("UPDATE workItem SET title = 'Ship the basket' WHERE id = ?", [s.item.id]) }),
            ("a done item's taint", { try sql("UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", [s.item.id]) }),
            ("an item done", { let i = try w.item("More"); try sql("UPDATE workItem SET status = 'done', doneAt = ? WHERE id = ?", [now, i.id]) }),
            ("a release redeployed", { try sql("UPDATE release SET status = 'deployed', rolledBackAt = NULL WHERE id = 'rel-1'") }),
            ("the release's main check", {
                try sql("INSERT INTO mainSmokeRun (id, companyId, \"commit\", status, reason, createdAt) VALUES ('s1', ?, 'abc', 'running', 'merge', ?)", [c, now])
                try sql("UPDATE mainSmokeRun SET status = 'failed' WHERE id = 's1'")
            }),
            ("a preview", {
                try sql("INSERT INTO previewSurface (id, companyId, name, kind, position, setById, createdAt, updatedAt) VALUES ('p1', ?, 'web', 'web', 0, ?, ?, ?)",
                        [c, w.eng.id, now, now])
                try sql("INSERT INTO previewState (surfaceId, companyId, status, updatedAt) VALUES ('p1', ?, 'running', ?)", [c, now])
            }),
            ("a turn's cost", {
                try sql("INSERT INTO turn (id, agentId, companyId, startedAt, outcome) VALUES ('t1', ?, ?, ?, 'succeeded')", [w.eng.id, c, now])
                try sql("UPDATE turn SET costLE = 1.5 WHERE id = 't1'")
            }),
            ("an ask", { try w.ask() }),
            ("the ask's wait", { try store.advanceActive(companyId: c, by: 7200) }),
            ("the usage reading", {
                try store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: "seven_day", isUsingOverage: false,
                                                      fiveHourUtilization: 0.1, sevenDayUtilization: 0.3, observedAt: now,
                                                      fiveHourResetsAt: nil, sevenDayResetsAt: now.addingTimeInterval(-60)))
            }),
            ("the pacing preset", { try store.setPacingPreset(.standard) }),
            ("the weekly share", { try store.setWeeklyShare(0.6) }),
            ("the company's reserve", { try sql("UPDATE company SET ownerReserve = 0.2 WHERE id = ?", [c]) }),
            ("a merge", { try store.writer.write { db in try store.recordItemEvent(db: db, item: s.item, actor: "owner", kind: .merged, text: "merged", now: now) } }),
            ("a setting", { try store.writer.write { db in try Store.recordSettingChange(db: db, companyId: c, kind: .autonomy, from: "important", to: "auto", now: now) } }),
            ("an owner-wide stop", { try store.writer.write { db in try Store.recordSettingChange(db: db, companyId: nil, kind: .stop, from: nil, to: "stopped", now: now) } }),
        ]
        for (what, change) in changes {
            let key = ResultsModel.refreshKey(w.model), summary = model.summary, timeline = model.timeline
            try change()
            await w.refresh()
            #expect(ResultsModel.refreshKey(w.model) != key, "\(what): the strip isn't told")
            await model.refresh()
            #expect(model.summary != summary || model.timeline != timeline, "\(what): the strip is stale")
        }
        // Other work in the company is not the Results' business.
        let key = ResultsModel.refreshKey(w.model)
        try await store.writer.write { db in try store.recordItemEvent(db: db, item: s.item, actor: "owner", kind: .commented, text: "hi", now: now) }
        _ = try w.item("Backlog only")
        await w.refresh()
        #expect(ResultsModel.refreshKey(w.model) == key)
    }

    /// Away from Mission Control the Results aren't looked at; a change made meanwhile is found on the first poll back.
    @Test func changeMadeElsewhereFoundOnReturn() async throws {
        let s = try await Self.seeded()
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        let key = ResultsModel.refreshKey(s.w.model)
        s.w.model.select(.budget)
        try await s.w.store.writer.write { db in try db.execute(sql: "UPDATE workItem SET title = 'Renamed' WHERE id = ?", arguments: [s.item.id]) }
        await s.w.refresh()
        #expect(ResultsModel.refreshKey(s.w.model) == key)
        s.w.model.select(.missionControl)
        await s.w.refresh()
        #expect(ResultsModel.refreshKey(s.w.model) != key)
        await model.refresh()
        #expect(model.summary?.shipped.newest.first?.title == "Renamed")
    }

    @Test func valueStoredLaterWithheld() async throws {
        let s = try await Self.seeded()
        let model = ResultsModel(app: s.w.model)
        await model.refresh()
        // The value is stored after the Results were read: the gate at draw time withholds it everywhere it appears.
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [("LATER", "acme-web")])))
        let all = rows.tiles.flatMap { [$0.title, $0.value] + $0.lines } + rows.marks.map(\.label)
        #expect(!all.contains { !$0.isWithheld && $0.text.contains("acme-web") })
        #expect(rows.tiles[1].lines.first?.isWithheld == true)
    }
}
