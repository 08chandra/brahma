import Foundation
import GRDB

/// Plan O Task O18 (review minor): what the Results (`OutcomeSummary`, `OutcomeTimeline`) read, as one value that differs when
/// any of it changed. The app reads it with every poll and recomputes the Results only when it moved.
///
/// Neither the app's snapshot nor SQLite's `data_version` can say that. The snapshot's pace moves with the clock on every
/// poll, and it holds no turn costs, merge events, setting changes or an older release's main check. `data_version` moves
/// every second while the engine runs (`accrueActiveTime` writes each tick). So this names the inputs themselves, and only
/// those: a table the Results start to read is added here too (`OutcomeStampTests.coversEveryTableRead`).
///
/// Cheap: one read on a reader connection (never the writer queue, where the engine's writes wait), each part through an
/// index or over a handful of rows. It holds company text (titles, versions): compared, never shown or logged.
public struct OutcomeStamp: Equatable, Sendable {
    private var parts: [String]
    /// Merge events counted since the first stamp of a chain (`after`), so a poll reads only the events added since the last.
    private var merges: Int
    private var lastEvent: Int64

    /// `lastEvent` alone moves with every item event: it is where the next read starts, not a change of the Results.
    public static func == (a: OutcomeStamp, b: OutcomeStamp) -> Bool { a.parts == b.parts && a.merges == b.merges }

    /// The stamp now. `previous` is the last one of the same company (nil: the first, which equals no later one by chance:
    /// compare only stamps of one chain).
    public static func read(store: Store, companyId: String, after previous: OutcomeStamp?, now: Date, tz: TimeZone) throws -> OutcomeStamp {
        let week = DigestBuilder.weekStart(now: now, tz: tz)
        return try store.writer.read { db in
            var parts: [String] = []
            func add(_ sql: String, _ arguments: StatementArguments = []) throws {
                parts.append(try Row.fetchAll(db, sql: sql, arguments: arguments).map(\.description).joined(separator: "\n"))
            }
            // Spend: the pace's inputs (the pace itself moves with the clock: `ResultsModel`'s 5-minute slot), the week's $LE.
            try add("SELECT ownerReserve FROM company WHERE id = ?", [companyId])
            try add("SELECT timeZone, weeklyShare, pacingPreset FROM ownerSettings WHERE id = 1")
            try add("SELECT sevenDayUtilization, sevenDayResetsAt FROM usageState WHERE id = 1")
            try add("SELECT COUNT(costLE), SUM(costLE) FROM turn WHERE companyId = ? AND startedAt >= ?", [companyId, week])
            // Shipped: the count, and the newest items as listed.
            try add("SELECT COUNT(*) FROM workItem WHERE companyId = ? AND status = 'done' AND doneAt >= ?", [companyId, week])
            parts.append(try WorkItem.fetchAll(db, sql: """
                SELECT * FROM workItem WHERE companyId = ? AND status = 'done' AND doneAt >= ? ORDER BY doneAt DESC, number DESC LIMIT ?
                """, arguments: [companyId, week, OutcomeSummary.shippedShown]).map { "\($0.key) \($0.listedTitle)" }.joined(separator: "\n"))
            // Live: every release that went live, the finished main checks, the running previews.
            try add("""
                SELECT number, project, version, status, "commit", deployedAt, rolledBackAt, productionURL, smokeStatus FROM release
                WHERE companyId = ? AND (deployedAt IS NOT NULL OR rolledBackAt IS NOT NULL) ORDER BY number
                """, [companyId])
            try add("""
                SELECT status, COUNT(*), MAX(rowid) FROM mainSmokeRun WHERE companyId = ? AND status IN ('passed', 'failed', 'error')
                GROUP BY status ORDER BY status
                """, [companyId])
            try add("""
                SELECT s.name, s.position FROM previewSurface s JOIN previewState st ON st.surfaceId = s.id
                WHERE s.companyId = ? AND st.status = 'running' ORDER BY s.position, s.name
                """, [companyId])
            // Approvals: the wait as it is worded, so active time alone (every engine tick) is no change until the words are.
            let waiting = try Store.ownerAskWait(db, companyId: companyId)
            parts.append("\(waiting.count) \(waiting.oldest.map(StallExplainer.age) ?? "-")")
            // The timeline: setting changes (append-only), and merges.
            try add("SELECT COUNT(*), MAX(id) FROM ownerSettingChange WHERE companyId = ? OR companyId IS NULL", [companyId])
            let last = try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM workItemEvent WHERE companyId = ?", arguments: [companyId]) ?? 0
            let added = try previous.map {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM workItemEvent WHERE companyId = ? AND id > ? AND kind = 'merged'",
                                 arguments: [companyId, $0.lastEvent]) ?? 0
            } ?? 0
            return OutcomeStamp(parts: parts, merges: (previous?.merges ?? 0) + added, lastEvent: last)
        }
    }
}
