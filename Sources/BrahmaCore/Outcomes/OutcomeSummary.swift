import Foundation
import GRDB

/// Plan O Task O17 (spec §6.8, decision 12): the four Results numbers, read from local tables only (no network).
/// - Shipped: items done in the owner's week (Monday 00:00 in the owner's zone → now, `FactsResolver`'s `thisWeek`), and the
///   releases deployed in it; the five newest items (a tainted title is listed as "(untrusted)").
/// - Live: per hosting project, the newest deployed (or rolled-back) release, with the main check's health for its commit;
///   running preview surfaces by name.
/// - Spend: the week's usage as a share of the company's paced allowance (`Store.pacedPace`), and the week's `$LE`;
///   no calibration reads "No weekly pace yet".
/// - Approvals: what waits for the owner, and how long the oldest has, as the WHY bar counts it (`Store.ownerAskWait`).
public struct OutcomeSummary: Codable, Equatable, Sendable {
    public static let noPace = "No weekly pace yet."
    /// The newest items listed.
    public static let shippedShown = 5

    public struct ItemLine: Codable, Equatable, Sendable {
        public var key: String
        /// `listedTitle`: "(untrusted)" for an item that carries taint.
        public var title: String
    }

    public struct Shipped: Codable, Equatable, Sendable {
        public var weekStart: Date
        public var items: Int
        public var releases: Int
        public var newest: [ItemLine]
    }

    public struct LiveRelease: Codable, Equatable, Sendable {
        public var number: Int
        public var project: String
        public var version: String
        public var deployedAt: Date?
        public var productionURL: String?
        public var smokeStatus: String?
        /// The main check of the release's commit: `passed`, `failed` or `unknown`.
        public var health: String
        public var rolledBack: Bool
    }

    public struct PreviewLine: Codable, Equatable, Sendable {
        public var name: String
        public var status: String
    }

    public struct Spend: Codable, Equatable, Sendable {
        /// This week's usage and the paced allowance, as shares of the week (0…1); nil without a pace.
        public var used: Double?
        public var allowed: Double?
        public var weekLE: Double
        public var hasPace: Bool { used != nil }
    }

    public struct Approvals: Codable, Equatable, Sendable {
        public var waiting: Int
        /// Company-active seconds the oldest has waited for the owner (`Store.ownerAskWait`); nil when nothing waits.
        public var oldestWait: TimeInterval?
    }

    public var shipped: Shipped
    public var live: [LiveRelease]
    public var previews: [PreviewLine]
    public var spend: Spend
    public var approvals: Approvals

    public static func compute(store: Store, companyId: String, now: Date, tz: TimeZone) throws -> OutcomeSummary {
        guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
        let weekStart = DigestBuilder.weekStart(now: now, tz: tz)
        let pace = store.pacedPace(company, preset: store.activePacing(), info: try store.latestRateLimit(), now: now)
        return try store.writer.read { db in
            let done = try WorkItem.fetchAll(db, sql: """
                SELECT * FROM workItem WHERE companyId = ? AND status = 'done' AND doneAt >= ? AND doneAt <= ?
                ORDER BY doneAt DESC, number DESC
                """, arguments: [companyId, weekStart, now])
            let releasesInWeek = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM release WHERE companyId = ? AND status = 'deployed' AND deployedAt >= ? AND deployedAt <= ?
                """, arguments: [companyId, weekStart, now]) ?? 0
            // Per project: the newest release that went live (deployed, or deployed then rolled back). Rows, not `Release`:
            // one release whose plan can't be decoded must not hide the others.
            let candidates = try Row.fetchAll(db, sql: """
                SELECT number, project, version, status, "commit", deployedAt, productionURL, smokeStatus FROM release
                WHERE companyId = ? AND status IN ('deployed', 'rolledBack') AND deployedAt IS NOT NULL
                ORDER BY deployedAt DESC, number DESC
                """, arguments: [companyId])
            var seen = Set<String>()
            var live: [LiveRelease] = []
            for r in candidates {
                let project: String = r["project"]
                guard seen.insert(project).inserted else { continue }
                let smoke = try String.fetchOne(db, sql: """
                    SELECT status FROM mainSmokeRun WHERE companyId = ? AND "commit" = ? AND status IN ('passed', 'failed', 'error')
                    ORDER BY createdAt DESC, rowid DESC LIMIT 1
                    """, arguments: [companyId, r["commit"] as String])
                let health = smoke == "passed" ? "passed" : smoke == nil ? "unknown" : "failed"
                live.append(LiveRelease(number: r["number"], project: project, version: r["version"], deployedAt: r["deployedAt"],
                                        productionURL: r["productionURL"], smokeStatus: r["smokeStatus"], health: health,
                                        rolledBack: (r["status"] as String) == ReleaseStatus.rolledBack.rawValue))
            }
            let previews = try Row.fetchAll(db, sql: """
                SELECT s.name, st.status FROM previewSurface s JOIN previewState st ON st.surfaceId = s.id
                WHERE s.companyId = ? AND st.status = 'running' ORDER BY s.position, s.name
                """, arguments: [companyId]).map { PreviewLine(name: $0["name"], status: $0["status"]) }
            let weekLE = try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(costLE), 0) FROM turn WHERE companyId = ? AND startedAt >= ? AND startedAt <= ?
                """, arguments: [companyId, weekStart, now]) ?? 0
            let waiting = try Store.ownerAskWait(db, companyId: companyId)
            return OutcomeSummary(
                shipped: Shipped(weekStart: weekStart, items: done.count, releases: releasesInWeek,
                                 newest: done.prefix(shippedShown).map { ItemLine(key: $0.key, title: $0.listedTitle) }),
                live: live, previews: previews,
                spend: Spend(used: pace?.used, allowed: pace?.allowed, weekLE: weekLE),
                approvals: Approvals(waiting: waiting.count, oldestWait: waiting.oldest))
        }
    }
}

/// The Results as text, for the CLI and the owner's MCP client. Company text (item titles, projects, versions, URLs, preview
/// names) goes through `gate.final`: `(withheld)` when it holds a stored value, `(held)` for all of it when the stored values
/// can't be read (`gate` nil, fail closed). Everything else is engine words and numbers.
public enum ResultsText {
    public static func shown(_ raw: String?, max: Int, gate: GlobalSearch.TextGate?) -> String? {
        guard let raw else { return nil }
        guard let gate else { return "(held)" }
        return gate.final(raw, max: max) ?? "(withheld)"
    }

    /// `summary` with every company text replaced by its gated form.
    public static func gated(_ s: OutcomeSummary, gate: GlobalSearch.TextGate?) -> OutcomeSummary {
        var g = s
        g.shipped.newest = s.shipped.newest.map { .init(key: $0.key, title: shown($0.title, max: 120, gate: gate) ?? "") }
        g.live = s.live.map { r in
            var r = r
            r.project = shown(r.project, max: 80, gate: gate) ?? ""
            r.version = shown(r.version, max: 60, gate: gate) ?? ""
            r.productionURL = shown(r.productionURL, max: 200, gate: gate)
            r.smokeStatus = shown(r.smokeStatus, max: 40, gate: gate)
            return r
        }
        g.previews = s.previews.map { .init(name: shown($0.name, max: 80, gate: gate) ?? "", status: $0.status) }
        return g
    }

    /// The JSON the CLI prints: the gated summary and the turning points (engine words only).
    public struct JSON: Codable, Sendable {
        public var summary: OutcomeSummary
        public var turningPoints: [OutcomeTimeline.TurningPoint]
        public init(summary: OutcomeSummary, turningPoints: [OutcomeTimeline.TurningPoint]) {
            self.summary = summary; self.turningPoints = turningPoints
        }
    }

    public static func lines(_ raw: OutcomeSummary, _ timeline: OutcomeTimeline, tz: TimeZone,
                             gate: GlobalSearch.TextGate?) -> [String] {
        let s = gated(raw, gate: gate)
        func format(_ d: Date, _ pattern: String) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = pattern
            return f.string(from: d)
        }
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        var out: [String] = []
        out.append("SHIPPED THIS WEEK  \(plural(s.shipped.items, "item", "items")), \(plural(s.shipped.releases, "release", "releases"))"
                   + " since \(format(s.shipped.weekStart, "EEE yyyy-MM-dd"))")
        for i in s.shipped.newest { out.append("  \(i.key)  \(i.title)") }
        out.append("LIVE")
        if s.live.isEmpty && s.previews.isEmpty { out.append("  nothing live yet") }
        for r in s.live {
            var line = "  \(r.project)  \(r.version)  R-\(r.number)"
            line += r.rolledBack ? "  rolled back" : r.deployedAt.map { "  deployed \(format($0, "yyyy-MM-dd HH:mm"))" } ?? ""
            line += "  main check \(r.health)"
            if let url = r.productionURL { line += "  \(url)" }
            out.append(line)
        }
        for p in s.previews { out.append("  preview \(p.name)  \(p.status)") }
        let le = String(format: "$%.2f LE", s.spend.weekLE)
        if let used = s.spend.used, let allowed = s.spend.allowed {
            out.append("SPEND  \(Int((used * 100).rounded()))% of the week used, \(Int((allowed * 100).rounded()))% allowed by now · \(le)")
        } else {
            out.append("SPEND  \(OutcomeSummary.noPace) · \(le)")
        }
        if s.approvals.waiting == 0 {
            out.append("APPROVALS  nothing waiting")
        } else {
            let oldest = s.approvals.oldestWait.map { " · oldest \(StallExplainer.age($0))" } ?? ""
            out.append("APPROVALS  \(s.approvals.waiting) waiting\(oldest)")
        }
        out.append("TURNING POINTS · LAST 7 DAYS")
        if timeline.turningPoints.isEmpty { out.append("  none") }
        for p in timeline.turningPoints {
            out.append("  \(format(p.at, "yyyy-MM-dd HH:mm"))  \(p.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))  \(p.label)")
        }
        return out
    }
}
