import Foundation
import Observation
import BrahmaCore

/// Plan O Task O18 (spec §6.8, E1, E8): the Results strip and the timeline on Mission Control. A view draws only
/// `rows(gate:)`. The strip refreshes when a poll found a change in what the Results read (`refreshKey`), and on a 5-minute wake
/// for the numbers that move with the clock alone. A refresh with the same change count, week and 5-minute slot reads nothing
/// at all: never a query per frame.
@MainActor @Observable
public final class ResultsModel {
    public nonisolated static let chartTitle: Shown = .engine("LAST 28 DAYS")
    public nonisolated static let chartEmpty: Shown = .engine("No merges, releases or setting changes in these 28 days")
    /// The core's `OutcomeSummary.noPace`, letter for letter (pinned by a test).
    public nonisolated static let noPace: Shown = .engine("No weekly pace yet.")
    public nonisolated static let showChart: Shown = .engine("Show the timeline")
    public nonisolated static let hideChart: Shown = .engine("Hide the timeline")
    /// The chart starts collapsed on a window under this height (spec §6.8).
    public nonisolated static let chartMinWindowHeight: Double = 900

    @ObservationIgnored private let app: AppModel
    private(set) var companyId: String?
    private(set) var summary: OutcomeSummary?
    private(set) var timeline: OutcomeTimeline?
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var generation = 0
    /// Real Results computations (tests).
    @ObservationIgnored public private(set) var computed = 0

    public init(app: AppModel) { self.app = app }

    public struct RefreshKey: Equatable, Sendable {
        let company: String?
        let outcomes: Int
    }

    /// What a view watches: the selected company and the changes the app's polls found (`AppModel.outcomeGeneration`).
    public static func refreshKey(_ app: AppModel) -> RefreshKey {
        RefreshKey(company: app.selectedCompanyId, outcomes: app.outcomeGeneration)
    }

    public nonisolated static func chartCollapsedByDefault(windowHeight: Double?) -> Bool {
        guard let windowHeight else { return true }
        return windowHeight < chartMinWindowHeight
    }

    public func refresh() async {
        let companyId = app.selectedCompanyId
        if self.companyId != companyId { summary = nil; timeline = nil; key = nil }
        self.companyId = companyId
        guard let companyId else { return }
        let now = Store.now(), tz = app.ownerTimeZone
        let week = DigestBuilder.weekStart(now: now, tz: tz).timeIntervalSince1970
        let key = "\(companyId)#\(app.outcomeGeneration)#\(week)#\(Int(now.timeIntervalSince1970 / 300))"
        guard key != self.key else { return }
        generation += 1
        let mine = generation
        let store = app.store
        let read: (OutcomeSummary, OutcomeTimeline)? = await Task.detached {
            guard let s = try? OutcomeSummary.compute(store: store, companyId: companyId, now: now, tz: tz),
                  let t = try? OutcomeTimeline.compute(store: store, companyId: companyId, now: now, tz: tz) else { return nil }
            return (s, t)
        }.value
        guard mine == generation, self.companyId == companyId else { return }
        // Unreadable: the strip is not shown, and the next refresh reads again.
        guard let read else { summary = nil; timeline = nil; self.key = nil; return }
        (summary, timeline) = read
        self.key = key
        computed += 1
    }

    /// The strip and the chart as drawn through `gate`; nil before the first read (or when it can't be read).
    public func rows(gate: DisplayGate) -> ResultsRows? {
        guard let summary, let timeline else { return nil }
        return Self.rows(summary, timeline, gate: gate)
    }

    nonisolated static func rows(_ s: OutcomeSummary, _ t: OutcomeTimeline, gate: DisplayGate) -> ResultsRows {
        let (i, r) = (s.shipped.items, s.shipped.releases)
        let shippedValue: Shown = switch (i == 1, r == 1) {
        case (true, true): .engine("1 item · 1 release")
        case (true, false): .engine("1 item · \(r) releases")
        case (false, true): .engine("\(i) items · 1 release")
        case (false, false): .engine("\(i) items · \(r) releases")
        }
        let shipped = ResultsRows.Tile(
            id: .shipped, title: .engine("SHIPPED THIS WEEK"), value: shippedValue,
            lines: s.shipped.newest.map { gate.line("\($0.key) \($0.title)", max: 120) }, warn: false, target: .backlogDone,
            export: .replayExportWeek)

        var liveLines: [Shown] = []
        for r in s.live {
            liveLines.append(gate.line("\(r.project) \(r.version) (R-\(r.number))", max: 120))
            if let url = r.productionURL { liveLines.append(gate.line(url, max: 200)) }
        }
        for p in s.previews { liveLines.append(gate.line("preview \(p.name) \(p.status)", max: 120)) }
        let liveValue: Shown
        var liveWarn = false
        if let first = s.live.first {
            if first.rolledBack { liveValue = .engine("Rolled back"); liveWarn = true }
            else if first.health == "failed" { liveValue = .engine("Main check failed"); liveWarn = true }
            else if first.health == "passed" { liveValue = .engine("Live, main check passed") }
            else { liveValue = .engine("Live") }
        } else if !s.previews.isEmpty {
            liveValue = .engine("Preview running")
        } else {
            liveValue = .engine("Nothing live yet")
        }
        let live = ResultsRows.Tile(id: .live, title: .engine("LIVE"), value: liveValue, lines: liveLines, warn: liveWarn, target: .releases)

        let le: Shown = .engine("\(s.spend.weekLE, format: .number.precision(.fractionLength(2))) $LE this week")
        let spendValue: Shown
        if let used = s.spend.used, let allowed = s.spend.allowed {
            spendValue = .engine("\(Int((used * 100).rounded()))% used · \(Int((allowed * 100).rounded()))% allowed by now")
        } else {
            spendValue = noPace
        }
        let spend = ResultsRows.Tile(id: .spend, title: .engine("SPEND"), value: spendValue, lines: [le],
                                     warn: (s.spend.used ?? 0) > (s.spend.allowed ?? 1), target: .budget)

        var approvalLines: [Shown] = []
        // `StallExplainer.age`'s units, as engine text: the WHY bar's own words for the same wait (pinned by a test).
        if let secs = s.approvals.oldestWait {
            approvalLines.append(secs >= 86_400 ? .engine("oldest \(Int(secs / 86_400))d")
                                 : secs >= 3600 ? .engine("oldest \(Int(secs / 3600))h") : .engine("oldest \(max(1, Int(secs / 60)))m"))
        }
        let approvals = ResultsRows.Tile(
            id: .approvals, title: .engine("APPROVALS"),
            value: s.approvals.waiting == 0 ? .engine("Nothing waiting") : .engine("\(s.approvals.waiting) waiting"),
            lines: approvalLines, warn: false, target: .inbox)

        let marks = t.turningPoints.enumerated().map { i, p in
            ResultsRows.Mark(id: i, at: p.at, kind: p.kind, label: label(p, gate: gate))
        }
        return ResultsRows(tiles: [shipped, live, spend, approvals],
                           bars: t.days.map { ResultsRows.Bar(day: $0.start, merges: $0.merges) }, marks: marks)
    }

    /// A turning point's label: engine text, but for a setting change's stored values (gated with the words around them).
    nonisolated static func label(_ p: OutcomeTimeline.TurningPoint, gate: DisplayGate) -> Shown {
        switch p.kind {
        case .merge: return (p.count ?? 0) == 1 ? .engine("1 merge") : .engine("\(p.count ?? 0) merges")
        case .deploy: return .engine("\(.ref(prefix: .R, number: p.release ?? 0)) deployed")
        case .rollback: return .engine("\(.ref(prefix: .R, number: p.release ?? 0)) rolled back")
        case .stop: return p.setting == .resume ? .engine("Resumed") : .engine("Stopped everything")
        case .setting:
            return gate.line("\(settingName(p.setting)): \(p.fromValue ?? "-") → \(p.toValue ?? "-")", max: 120)
        }
    }

    nonisolated static func settingName(_ kind: OwnerSettingChange.SettingKind?) -> String {
        switch kind {
        case .autonomy: "Autonomy"
        case .usageMode: "Usage mode"
        case .autoMerge: "Auto-merge"
        case .autoMergeSmall: "Auto-merge small"
        case .ultraShare: "Ultra share"
        case .stop: "Stop"
        case .resume: "Resume"
        case nil: "Setting"
        }
    }
}
