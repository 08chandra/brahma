import Foundation
import GRDB

/// A restore that replaced the database and has not done the rest yet: it still runs, or it died (SVC-10). Its stop says so
/// from the moment the restored database is in place, because the stop is written into the staged file before the rename;
/// the restore's very last step turns it into a finished restore's (`RestoreTelling.finish`).
package struct UnfinishedRestore: Equatable, Sendable {
    /// `EngineStopRow.by` while the restore has not finished.
    static let by = "unfinished restore"
    static let differs = "differs from the snapshot (review before resuming): "

    /// For the owner, one line: what happened, which snapshot it was, and the command that finishes it (last, to be copied).
    package let sentence: String
    /// What the restore rolled back, as its stop says it.
    let rolledBack: [String]

    init?(_ row: EngineStopRow) {
        guard row.by == Self.by else { return nil }
        let parts = (row.note ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
        sentence = parts.first ?? "A restore has not finished. Run it again before you resume."
        rolledBack = parts.dropFirst().first.flatMap { PathBytes.dropping($0, prefix: Self.differs) }?.components(separatedBy: "; ") ?? []
    }

    /// The command names the snapshot itself, never `--latest`: the newest one is another by then (the copy the restore took
    /// first). A point-in-time rebuild leaves no file behind, so it is named by its time.
    static func sentence(_ plan: RestorePlan, rebuilt: Bool, withFiles: Bool) -> String {
        let time = plan.snapshotDate.map { date in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: date)
        }
        let what = rebuilt ? "to \(time ?? "an earlier time")" : "of \(plan.snapshot.lastPathComponent)"
        let which = rebuilt ? "--at \(time ?? "<time>")" : SecretGate.shellQuoted(plan.snapshot.standardizedFileURL.path)
        return Store.flat("The restore \(what) has not finished. "
            + (withFiles ? "Files may be missing, and files you purged may be back, until it is repeated. " : "Search may miss things until it is repeated. ")
            + "Automatic backups wait. If no restore is running, run this before you resume: brahma restore \(which)"
            + (withFiles ? " --with-files" : ""), max: 3000)
    }
}

extension EngineStopRow {
    /// The restore that has not finished, when this stop is its own.
    package var unfinishedRestore: UnfinishedRestore? { UnfinishedRestore(self) }
}

/// What a restore tells the owner in the restored database: its stop's note and the alert in every company.
struct RestoreTelling {
    struct Words: Equatable { var by: String, note: String, alert: String }
    /// Written into the staged database.
    let first: Words
    /// What replaces it when everything is done; nil when it is said at once.
    let last: Words?

    init(snapshot: String, summary: String, unfinished: String?) {
        let finished = Words(by: "restore",
            note: Store.flat("restored from \(snapshot): check grants, lab marks and main, then resume; " + summary, max: 4000),
            alert: "Brahma was restored from \(snapshot) and is stopped. It \(summary). Grants revoked after the snapshot and every "
                + "lab mark were kept; the machine-wide lab mark is set. Review, then resume (brahma resume).")
        first = unfinished.map {
            Words(by: UnfinishedRestore.by, note: $0 + "\n" + Store.flat(summary, max: 4000), alert: "\($0)\nIt \(summary).")
        } ?? finished
        last = unfinished == nil ? nil : finished
    }

    /// The restore's last step. Only its own words are replaced, so a stop the owner made meanwhile and an alert they
    /// answered stay as they are, and a stop they ended does not come back.
    func finish(_ db: Database) throws {
        guard let last else { return }
        try db.execute(sql: #"UPDATE engineStop SET "by" = ?, note = ? WHERE id = 1 AND "by" = ? AND note = ?"#,
                       arguments: [last.by, last.note, first.by, first.note])
        try db.execute(sql: "UPDATE activityEvent SET text = ? WHERE text = ?",
                       arguments: [Store.flat(last.alert, max: 4000), Store.flat(first.alert, max: 4000)])
        _ = try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                           && Column("subjectId") == Store.engineAlertKey(RestoreCarry.restoreAlertReason)
                           && Column("summary") == Store.stripControls(first.alert, keepNewlines: true))
            .updateAll(db, Column("title").set(to: Store.flat(last.alert, max: Store.maxAskTitle)),
                       Column("summary").set(to: Store.stripControls(last.alert, keepNewlines: true)))
    }
}
