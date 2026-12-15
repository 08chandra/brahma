import Foundation
import GRDB

/// Plan O Task O17 (spec §6.8, decision 11): the Results timeline. Daily merge counts and `$LE` over the last `days` days
/// (owner-calendar days, so a DST change keeps one bucket per day), and the turning points: merges (thinned to the five
/// busiest days), deploys, rollbacks, owner setting changes and stop/resume (`ownerSettingChange`). Local tables only.
public struct OutcomeTimeline: Codable, Equatable, Sendable {
    public static let defaultDays = 28
    /// Merge marks kept per window: the busiest days.
    public static let mergeDaysKept = 5

    public struct Day: Codable, Equatable, Sendable {
        /// 00:00 of the day in the owner's zone.
        public var start: Date
        public var merges: Int
        public var le: Double
    }

    public enum Kind: String, Codable, Sendable { case merge, deploy, rollback, setting, stop }

    public struct TurningPoint: Codable, Equatable, Sendable {
        public var at: Date
        public var kind: Kind
        /// Engine words only (counts, refs, enum values): never company text.
        public var label: String
        /// A ref the point names (`R-<n>`), or nil.
        public var ref: String?
        /// The same point, structured (the app builds its engine text from these): a merge day's count, a release's number,
        /// a setting change's kind and values (engine words: enum raw values, numbers).
        public var count: Int?
        public var release: Int?
        public var setting: OwnerSettingChange.SettingKind?
        public var fromValue: String?
        public var toValue: String?
    }

    public var days: [Day]
    public var turningPoints: [TurningPoint]

    public static func compute(store: Store, companyId: String, days: Int = defaultDays, now: Date, tz: TimeZone) throws -> OutcomeTimeline {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.startOfDay(for: now)
        let starts: [Date] = (0..<max(1, days)).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
        guard let first = starts.first else { return OutcomeTimeline(days: [], turningPoints: []) }
        func bucket(_ d: Date) -> Int? {
            guard d >= first, d <= now else { return nil }
            return starts.lastIndex { $0 <= d }
        }
        let (merges, turns, releases, changes) = try store.writer.read { db in
            (try Date.fetchAll(db, sql: """
                SELECT createdAt FROM workItemEvent WHERE companyId = ? AND kind = 'merged' AND createdAt >= ? AND createdAt <= ?
                """, arguments: [companyId, first, now]),
             try Row.fetchAll(db, sql: """
                SELECT startedAt, costLE FROM turn WHERE companyId = ? AND startedAt >= ? AND startedAt <= ? AND costLE IS NOT NULL
                """, arguments: [companyId, first, now]),
             try Row.fetchAll(db, sql: """
                SELECT number, deployedAt, rolledBackAt FROM release WHERE companyId = :c
                AND ((deployedAt >= :first AND deployedAt <= :now) OR (rolledBackAt >= :first AND rolledBackAt <= :now))
                """, arguments: ["c": companyId, "first": first, "now": now]),
             try OwnerSettingChange.filter(Column("createdAt") >= first && Column("createdAt") <= now
                                           && (Column("companyId") == companyId || Column("companyId") == nil))
                .order(Column("createdAt"), Column("id")).fetchAll(db))
        }
        var out = starts.map { Day(start: $0, merges: 0, le: 0) }
        for m in merges { if let i = bucket(m) { out[i].merges += 1 } }
        for t in turns { if let i = bucket(t["startedAt"]) { out[i].le += t["costLE"] as Double? ?? 0 } }

        var points: [TurningPoint] = []
        // Merges: one mark per busiest day (ties: the later day), so the chart stays readable.
        let busiest = out.enumerated().filter { $0.element.merges > 0 }
            .sorted { ($0.element.merges, $0.offset) > ($1.element.merges, $1.offset) }.prefix(mergeDaysKept)
        for (_, d) in busiest {
            points.append(TurningPoint(at: d.start, kind: .merge, label: d.merges == 1 ? "1 merge" : "\(d.merges) merges", ref: nil,
                                       count: d.merges))
        }
        for r in releases {
            let n: Int = r["number"]
            if let at: Date = r["deployedAt"], at >= first, at <= now {
                points.append(TurningPoint(at: at, kind: .deploy, label: "R-\(n) deployed", ref: "R-\(n)", release: n))
            }
            if let at: Date = r["rolledBackAt"], at >= first, at <= now {
                points.append(TurningPoint(at: at, kind: .rollback, label: "R-\(n) rolled back", ref: "R-\(n)", release: n))
            }
        }
        for c in changes {
            switch c.kind {
            case .stop: points.append(TurningPoint(at: c.createdAt, kind: .stop, label: "Stopped everything", ref: nil, setting: .stop))
            case .resume: points.append(TurningPoint(at: c.createdAt, kind: .stop, label: "Resumed", ref: nil, setting: .resume))
            default:
                points.append(TurningPoint(at: c.createdAt, kind: .setting,
                                           label: "\(c.kind.rawValue): \(c.fromValue ?? "-") → \(c.toValue ?? "-")", ref: nil,
                                           setting: c.kind, fromValue: c.fromValue, toValue: c.toValue))
            }
        }
        points.sort { ($0.at, $0.kind.rawValue) < ($1.at, $1.kind.rawValue) }
        return OutcomeTimeline(days: out, turningPoints: points)
    }
}
