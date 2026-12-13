import Foundation
import Observation
import BrahmaCore

/// Plan X6a Task 8: Budget › MEASURE, the selected company's `brahma measure` report. The report is computed off the main
/// actor with the same `Measure.report` the CLI runs, so every value is the CLI's `display` string, denominator included.
/// Controller's call, flagged for a ruling: spec §5 puts measurement under Insights, which does not exist on this tree, so the
/// panel lives on Budget, the nearest read-only numbers screen.
///
/// The plan's "work and usage change topics" do not exist here: while the panel is shown, the app's tick marks it stale when
/// the selected company's new activity includes a work, merge, review, release or turn-usage event (`refreshes(on:)`), and
/// reloads a stale panel at Billing's cadence (every 4 ticks), detached and coalesced (`requestReload`).
@MainActor @Observable
public final class MeasureModel {
    public nonisolated static let title = "MEASURE"
    public nonisolated static let noData = "No report yet."

    /// The window picker: the last 7 or 28 days, or since the company was created.
    public enum Range: String, CaseIterable, Sendable, Identifiable {
        case days7 = "7 DAYS", days28 = "28 DAYS", all = "ALL"
        public var id: String { rawValue }
    }

    public typealias Compute = @Sendable (Store, String, MeasureWindow, Date) throws -> MeasureReport

    public private(set) var companyId: String?
    public private(set) var report: MeasureReport?
    public private(set) var window: MeasureWindow?
    public private(set) var isLoading = false
    /// The CLI's words for a failed report (`MeasureError`'s description), or the store's error.
    public private(set) var errorMessage: String?
    public private(set) var range: Range = .days28
    /// Metrics whose detail rows are expanded.
    public var expanded: Set<MetricId> = []

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let compute: Compute
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var viewers = 0

    public init(store: Store, clock: @escaping @Sendable () -> Date = { .now },
                compute: @escaping Compute = { store, id, window, now in try Measure.report(store: store, companyId: id, window: window, now: now) }) {
        self.store = store
        self.clock = clock
        self.compute = compute
    }

    public var isShown: Bool { viewers > 0 }
    public func appeared() { viewers += 1 }
    public func disappeared() { viewers = max(0, viewers - 1) }

    public func show(companyId: String) async {
        if self.companyId != companyId {
            self.companyId = companyId
            report = nil
            errorMessage = nil
            expanded = []
        }
        await load()
    }

    public func setRange(_ range: Range) async {
        guard range != self.range else { return }
        self.range = range
        await load()
    }

    /// Whether a reload started by `requestReload` is running.
    public private(set) var reloadInFlight = false
    @ObservationIgnored private var reloadPending = false

    /// T5–T8 fix round 1 (MUST 2): the tick's reload. Never awaited by the caller; at most one runs at a time, and requests
    /// made while it runs coalesce into one more run after it.
    public func requestReload() {
        if reloadInFlight { reloadPending = true; return }
        reloadInFlight = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                self.reloadPending = false
                await self.load()
            } while self.reloadPending
            self.reloadInFlight = false
        }
    }

    /// Recomputes the report for the selected company and range. An older computation that finishes late is dropped.
    public func load() async {
        guard let companyId else { return }
        generation += 1
        let mine = generation
        let (store, compute, now, range) = (self.store, self.compute, clock(), self.range)
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let (window, report) = try await Task.detached { () -> (MeasureWindow, MeasureReport) in
                guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
                let window: MeasureWindow
                switch range {
                case .days7: window = MeasureWindow(since: now.addingTimeInterval(-7 * 86_400), until: now)
                case .days28: window = try MeasureWindow.parse(nil, now: now, companyCreated: company.createdAt, tz: .current)
                case .all: window = try MeasureWindow.parse("all", now: now, companyCreated: company.createdAt, tz: .current)
                }
                return (window, try compute(store, companyId, window, now))
            }.value
            guard mine == generation, self.companyId == companyId else { return }
            self.window = window
            self.report = report
            errorMessage = nil
        } catch {
            guard mine == generation, self.companyId == companyId else { return }
            errorMessage = Measure.flat((error as? MeasureError)?.description ?? "Couldn't read the measure report: \(error)", max: 600)
        }
    }

    /// Whether new activity of the selected company changes the report: work, merges, reviews, releases and turn usage.
    public nonisolated static func refreshes(on events: [ActivityEvent], companyId: String?) -> Bool {
        let kinds: Set<ActivityKind> = [.work, .merge, .approval, .release, .usage, .turnFinished]
        return events.contains { $0.companyId == companyId && kinds.contains($0.kind) }
    }

    // MARK: Presentation

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        /// `MetricValue.display`, verbatim: the denominator is always visible.
        public var value: String
        public var basis: String
        /// Insufficient data or not applicable: drawn in `text2`.
        public var muted: Bool
        public var isDetail: Bool
        public var hasDetail: Bool
    }

    /// One row per metric, each followed by its detail rows when expanded.
    public var rows: [Row] {
        guard let report else { return [] }
        var rows: [Row] = []
        for m in report.metrics {
            rows.append(Self.row(m, id: m.id.rawValue, detail: false))
            if expanded.contains(m.id) {
                rows += m.detail.enumerated().map { Self.row($1, id: "\(m.id.rawValue)/\($0)", detail: true) }
            }
        }
        return rows
    }

    public func toggle(_ id: String) {
        let metric = MetricId(id)
        if expanded.contains(metric) { expanded.remove(metric) } else { expanded.insert(metric) }
    }

    private static func row(_ m: MetricValue, id: String, detail: Bool) -> Row {
        let muted: Bool
        switch m.status {
        case .ok: muted = false
        case .insufficient, .notApplicable: muted = true
        }
        return Row(id: id, label: m.label, value: m.display, basis: m.basis, muted: muted, isDetail: detail, hasDetail: !m.detail.isEmpty)
    }

    /// The footer: where the definitions live.
    public nonisolated static let footer = "Definitions: \(MeasureReport.definitionsPath). CLI: brahma measure <company>."
}

extension AppModel {
    /// Budget › MEASURE, made on first use, pointed at the selected company.
    @discardableResult
    public func ensureMeasure() -> MeasureModel? {
        guard let companyId = selectedCompanyId else { return nil }
        let model = measure ?? MeasureModel(store: store, clock: clock)
        measure = model
        Task { await model.show(companyId: companyId) }
        return model
    }
}
