import Foundation
import GRDB

/// DB-1 Task 5: planner statistics. The engine's tick refreshes them once when it starts and then every 6 hours of wall time.
final class OptimizeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Date?
    private var count = 0

    /// True (and `now` recorded) when a run is due: the first call, then once `optimizeInterval` has passed since the last.
    func claim(_ now: Date) -> Bool {
        lock.withLock {
            if let last, now < last.addingTimeInterval(Store.optimizeInterval) { return false }
            last = now
            return true
        }
    }

    func ran() { lock.withLock { count += 1 } }
    var runs: Int { lock.withLock { count } }
}

extension Store {
    static let optimizeInterval: TimeInterval = 21_600

    /// Tests only: how many times `optimizeIfDue` ran `PRAGMA optimize`.
    var optimizeRuns: Int { optimizeClock.runs }

    /// `PRAGMA analysis_limit = 400; PRAGMA optimize = 0x10002`, on the first call and then when 6 hours have passed since the
    /// last attempt. `optimize` analyzes only tables whose statistics are missing or stale, so it costs milliseconds; it takes the
    /// write lock like any write (waiting out another process's write under the busy timeout, never running beside it). An
    /// attempt that fails is not retried before the next interval: the tick logs it.
    func optimizeIfDue(now: Date) throws {
        guard optimizeClock.claim(now) else { return }
        // A plain `optimize` looks only at the tables this connection has queried (DB1-R15: other processes write the shared
        // database too); every run checks every table (`0x10000`) for statistics that are missing or stale (`0x02`).
        // `analysis_limit = 400` keeps each table's analysis cheap: ANALYZE visits about 400 rows per index (SQLite 3.32+),
        // an approximate `sqlite_stat1`. Verified against sqlite.org/lang_analyze.html §5.1: with a non-zero limit
        // `sqlite_stat4` is not computed (it needs a full scan); it exists only in a build with SQLITE_ENABLE_STAT4, and the
        // planner here relies on stat1 alone. The page does not say what happens to stat4 rows a full ANALYZE left (unverified).
        try writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA analysis_limit = 400")
            try db.execute(sql: "PRAGMA optimize = 0x10002")
        }
        optimizeClock.ran()
    }
}
