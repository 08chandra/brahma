import Foundation
import GRDB

/// Plan X6a Task 1: the report frame. One pure function per metric over a `MeasureWindow`, reading the company's rows only
/// (`WHERE companyId = ?`), composed here in spec order. Read-only: a report changes no scheduling, trust, prompt or decision.
public enum Measure {
    /// The labels the report prints, by id.
    static let labels: [MetricId: String] = [
        .greenMain: "green-main rate", .revertRate: "revert rate", .reviewCatch: "review catch rate", .escapeRate: "escape rate",
        .usagePerLanded: "usage per landed item", .ownerTouches: "owner touches per landed item", .firstPass: "first-pass rate",
        .queueHealth: "queue health", .safety: "safety", .nonCode: "non-code acceptance", .modelRanking: "model ranking per role",
        .idleActionable: "idle-while-actionable", .prFirstPushPassRate: "PR first-push CI pass rate (all time)",
    ]

    static func label(_ id: MetricId) -> String { labels[id] ?? id.rawValue }

    /// Every row of the report, in order: spec §8.6.1's metrics, then the rows later plans added (X8's PR first-push CI pass
    /// rate, Ruling X8-56).
    public static let rows: [MetricId] = MetricId.spec + [.prFirstPushPassRate]

    /// This build, as the report names it.
    public static var brahmaBuild: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return "brahma \(version ?? "dev")"
    }

    /// Every metric of the company over the window, reading git (the revert scan) in the company's own workspace repository
    /// only, when it has one.
    public static func report(store: Store, companyId: String, window: MeasureWindow, now: Date) throws -> MeasureReport {
        guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
        let root = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        let hasRepository = FileManager.default.fileExists(atPath: root.appending(path: ".git").path)
        return try report(store: store, git: hasRepository ? store.gitWorkspace(root: root, companyId: company.id) : nil,
                          companyId: companyId, window: window, now: now)
    }

    /// Every metric of the company over the window. `git` is the company's workspace repository for the git-derived metrics
    /// (nil: none is read, and the revert rate counts linked reverts only). Throws `MeasureError.notFound` for an unknown
    /// company id.
    public static func report(store: Store, git: GitWorkspace?, companyId: String, window: MeasureWindow, now: Date) throws
        -> MeasureReport {
        guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
        let detector = git.map { RevertDetector(git: $0) }
        // Everything from the store in one read; git (the revert scan) only after it, since a refused repository makes the store
        // write an owner alert and GRDB forbids a write inside a read (fix round 1, MUST 1).
        let (read, revertInputs) = try store.writer.read { db -> ([MetricValue?], ReviewMetrics.RevertInputs) in
            (try rows.map { id in id == .revertRate ? nil : try metric(id, db, companyId: companyId, window: window) },
             try ReviewMetrics.revertInputs(db, companyId: companyId, window: window))
        }
        let revert = ReviewMetrics.revertRate(revertInputs, detector: detector)
        let metrics = read.map { $0 ?? revert }
        return MeasureReport(companyId: companyId, company: company.name, window: window, metrics: metrics, generatedAt: now,
                             brahmaBuild: brahmaBuild)
    }

    /// One metric. Tasks 3–5 fill these in; until then each is `not applicable: not built yet`.
    /// One metric read from the store (the revert rate is composed in `report`, outside the read).
    static func metric(_ id: MetricId, _ db: Database, companyId: String, window: MeasureWindow) throws -> MetricValue {
        switch id {
        case .reviewCatch: return try ReviewMetrics.reviewCatch(db, companyId: companyId, window: window)
        case .escapeRate: return try ReviewMetrics.escapeRate(db, companyId: companyId, window: window)
        case .revertRate: return ReviewMetrics.revertRate(try ReviewMetrics.revertInputs(db, companyId: companyId, window: window), detector: nil)
        case .greenMain: return try LandingMetrics.greenMain(db, companyId: companyId, window: window)
        case .firstPass: return try LandingMetrics.firstPass(db, companyId: companyId, window: window)
        case .queueHealth: return try LandingMetrics.queueHealth(db, companyId: companyId, window: window)
        case .prFirstPushPassRate: return try LandingMetrics.prFirstPushPassRate(db, companyId: companyId)
        default: return .notApplicable(id, label(id), "not built yet")
        }
    }
}
