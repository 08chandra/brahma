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
        let root = repositoryRoot(company.workspacePath)
        return try report(store: store, git: root.map { readOnlyGit(store: store, root: $0, companyId: company.id) },
                          companyId: companyId, window: window, now: now)
    }

    /// The company's workspace for the revert scan, read-only (X6a final review minor): `measure` and the MEASURE panel write
    /// nothing, so a repository git refuses is stated in the revert row's basis and files no owner alert. The engine's own git
    /// calls (claims, merges, checks) raise that alert.
    static func readOnlyGit(store: Store, root: URL, companyId: String) -> GitWorkspace {
        var git = store.gitWorkspace(root: root, companyId: companyId)
        git.onUnsafeRepository = nil
        git.onUnsafeEngineFile = nil
        git.onWorktreeTamper = nil
        return git
    }

    /// The company's workspace repository root, or nil (fix round 2, safety audit): only an absolute path whose `.git` is a
    /// real directory, never a symlink or a `gitdir:` file. A relative or empty path would resolve against the process's working
    /// directory (in tests, a worktree of the Brahma repository itself), and a `.git` file would send git to another repository's
    /// admin directory.
    static func repositoryRoot(_ workspacePath: String) -> URL? {
        // Plan S combine: taken as stored, never standardized (that swaps `/private/var` for the link `/var`, so the
        // `core.hooksPath` the workspace names, `<root>/.git/hooks/brahma`, no longer matched and git refused the repository);
        // a `.` or `..` part is refused instead.
        guard PathBytes.isAbsolute(workspacePath), !PathBytes.hasDotPart(workspacePath) else { return nil }
        let root = URL(fileURLWithPath: workspacePath, isDirectory: true)
        guard !PathBytes.equal(root.path, "/") else { return nil }
        var st = stat()
        guard lstat(root.appending(path: ".git").path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        return root
    }

    /// Every metric of the company over the window. `git` is the company's workspace repository for the git-derived metrics
    /// (nil: none is read, and the revert rate counts linked reverts only). Throws `MeasureError.notFound` for an unknown
    /// company id.
    public static func report(store: Store, git: GitWorkspace?, companyId: String, window: MeasureWindow, now: Date) throws
        -> MeasureReport {
        guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
        // Patch-ids by commit pair, kept for the process (X6a final review should-fix 4): the panel's reloads rescan nothing.
        let detector = git.map { RevertDetector(source: CachedPatchIdSource(source: $0, cache: .shared)) }
        // Everything from the store in one read; git (the revert scan) only after it, never inside the read (fix round 1, MUST 1:
        // a workspace from `store.gitWorkspace` alerts the owner on a refused repository, a write GRDB forbids inside a read;
        // `report(store:companyId:)` now passes `readOnlyGit`, which writes nothing).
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
        case .usagePerLanded: return try UsageMetrics.usagePerLanded(db, companyId: companyId, window: window)
        case .ownerTouches: return try UsageMetrics.ownerTouches(db, companyId: companyId, window: window)
        case .safety: return try UsageMetrics.safety(db, companyId: companyId, window: window)
        case .nonCode: return UsageMetrics.nonCode()
        case .modelRanking: return try UsageMetrics.modelRanking(db, companyId: companyId, window: window)
        case .idleActionable: return try UsageMetrics.idleActionable(db, companyId: companyId, window: window)
        default: return .notApplicable(id, label(id), "not built yet")
        }
    }
}

extension Measure {
    /// One line of at most `max` characters with control, zero-width and bidirectional-format characters removed
    /// (`ReviewDigest.clean`, then `Store.flat`): every agent- or git-derived string a measure surface shows (fix round 1).
    public static func flat(_ text: String, max: Int) -> String { Store.flat(ReviewDigest.clean(text), max: max) }
}
