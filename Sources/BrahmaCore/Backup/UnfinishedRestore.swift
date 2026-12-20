import Foundation
import GRDB

/// A restore that replaced the database and has not done the rest yet: it still runs, or it died (SVC-10). Its stop says so
/// from the moment the restored database is in place, because the stop is written into the staged file before the rename;
/// the restore's very last step turns it into a finished restore's (`RestoreTelling.finish`).
///
/// The stop's note is this record as JSON; every text about it is composed when it is shown.
package struct UnfinishedRestore: Codable, Equatable, Sendable {
    /// `EngineStopRow.by` while the restore has not finished.
    static let by = "unfinished restore"

    /// The snapshot's file name; empty when the note can't be read.
    var snapshot: String
    /// The snapshot itself; nil for a point-in-time rebuild, which leaves no file behind and is named by its time.
    var path: String?
    var time: Date?
    /// The data-home snapshot whose files are not known to be back: this restore's, or the one's before it that a restore
    /// without files does not finish.
    package var files: String?
    /// What was rolled back, item by item.
    var rolledBack: [String] = []
}

extension UnfinishedRestore {
    /// Nil for any other stop. A note that can't be read is a restore that has not finished, with its files.
    init?(_ row: EngineStopRow) {
        guard row.by == Self.by else { return nil }
        do { self = try JSONDecoder().decode(Self.self, from: Data((row.note ?? "").utf8)) } catch {
            self.init(snapshot: "", files: "unknown")
        }
    }

    /// The record of `plan`'s restore over `before`'s. Files that one left half back stay owed until a restore puts files back: with
    /// this snapshot where it has a data-home snapshot, else with the one before.
    init(_ plan: RestorePlan, rebuilt: Bool, withFiles: Bool, over before: UnfinishedRestore?) {
        if !withFiles, let before, before.files != nil, !before.snapshot.isEmpty, plan.homeSnapshot == nil {
            self = before
        } else {
            self.init(snapshot: Self.flat(plan.snapshot.lastPathComponent), path: rebuilt ? nil : plan.snapshot.standardizedFileURL.path,
                      time: plan.snapshotDate, files: withFiles ? plan.homeSnapshot?.name : before?.files)
        }
    }

    func note() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }

    /// One line, not cut: a name with a line break in it adds no line to a note or an alert.
    static func flat(_ text: String) -> String { Store.flat(text, max: .max) }

    // MARK: Words

    /// The engine's own words, and what was put into them (a name, a path): only those go through a gate.
    package enum Part: Equatable, Sendable { case words(String), field(String) }

    /// For the owner, one line: what happened, which snapshot it was, and the command that finishes it (last, to be copied). The
    /// command names the snapshot itself, never `--latest`: the newest one is another by then (the copy the restore took first).
    package var parts: [Part] {
        guard !snapshot.isEmpty else {
            return [.words("A restore has not finished. Run it again before you resume (brahma restore --list shows the snapshots).")]
        }
        return [.words("The restore ")] + what + [.words(" has not finished. "
            + (files == nil ? "Search may miss things until it is repeated. "
                            : "Files may be missing, and files you purged may be back, until it is repeated. ")
            + "Automatic backups wait. If no restore is running, run this before you resume: brahma restore ")]
            + [path.map { .field(Self.flat(SecretGate.shellQuoted($0))) } ?? .words("--at \(timeText)")]
            + (files == nil ? [] : [.words(" --with-files")])
    }
    package var sentence: String { Self.text(parts) }

    /// The time a rebuild is named by; nil for a snapshot, which has a path.
    package var rebuiltAt: Date? { path == nil ? time : nil }

    private var what: [Part] { path == nil ? [.words("to \(timeText)")] : [.words("of "), .field(snapshot)] }
    private var timeText: String {
        guard let time else { return "<time>" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: time)
    }
    private static func text(_ parts: [Part]) -> String { parts.map { switch $0 { case .words(let s), .field(let s): s } }.joined() }

    static func summary(_ rolledBack: [String]) -> String {
        rolledBack.isEmpty ? "nothing you had turned off was rolled back"
            : "differs from the snapshot (review before resuming): " + rolledBack.joined(separator: "; ")
    }

    /// The alert in every company until it has finished.
    var alert: String { "\(sentence)\nIt \(Self.summary(rolledBack))." }

    /// The alert once the owner resumed all the same: no command, because following it days later would roll back all work since.
    func resumed(on now: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' HH:mm"
        let name = snapshot.isEmpty ? "A restore" : "The restore " + Self.text(what)
        return "\(name) did not finish, and you resumed all the same on \(f.string(from: now)). "
            + (files == nil ? "Search may miss things." : "Files may be missing, and files you purged may be back.")
            + "\nIt \(Self.summary(rolledBack))."
    }

    static let earlier = "by the restore before this one: "

    /// What this record's restore rolled back and still is, for the one over it, whose own list is `now`. `undone`: what that one puts
    /// back as the owner had it. From another snapshot, the rest is told as this restore's.
    func stillRolledBack(besides now: [String], undone: Set<String>, sameSnapshot: Bool) -> [String] {
        rolledBack.filter { entry in
            let bare = PathBytes.dropping(entry, prefix: Self.earlier) ?? entry
            return !now.contains(bare) && !undone.contains(bare)
        }.map { sameSnapshot || PathBytes.hasPrefix($0, Self.earlier) ? $0 : Self.earlier + $0 }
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
    /// The record in `first`'s note.
    let unfinished: UnfinishedRestore?

    init(snapshot: String, rolledBack: [String], unfinished: UnfinishedRestore?) throws {
        let finished = Self.finished(snapshot: snapshot, summary: UnfinishedRestore.summary(rolledBack))
        var record = unfinished
        record?.rolledBack = rolledBack
        self.unfinished = record
        first = try record.map { Words(by: UnfinishedRestore.by, note: try $0.note(), alert: $0.alert) } ?? finished
        last = record == nil ? nil : finished
    }

    static func finished(snapshot: String, summary: String) -> Words {
        let snapshot = UnfinishedRestore.flat(snapshot)
        return Words(by: "restore",
            note: Store.flat("restored from \(snapshot): check grants, lab marks and main, then resume; " + summary, max: 4000),
            alert: "Brahma was restored from \(snapshot) and is stopped. It \(summary). Grants revoked after the snapshot and every "
                + "lab mark were kept; the machine-wide lab mark is set. Review, then resume (brahma resume).")
    }

    /// The restore's last step. Only its own words are replaced, so a stop the owner made meanwhile and an alert they
    /// answered stay as they are, and a stop they ended does not come back.
    func finish(_ db: Database) throws {
        guard let last else { return }
        try db.execute(sql: #"UPDATE engineStop SET "by" = ?, note = ? WHERE id = 1 AND "by" = ? AND note = ?"#,
                       arguments: [last.by, last.note, first.by, first.note])
        try Self.replace(db, first.alert, with: last.alert)
        if try Store.engineStopped(db)?.unfinishedRestore != nil { throw RestoreError.failed("the stop still says that it has not finished") }
    }

    /// Replaces an alert's text in the activity and in the alerts the owner has not answered.
    static func replace(_ db: Database, _ old: String, with new: String) throws {
        try db.execute(sql: "UPDATE activityEvent SET text = ? WHERE text = ?", arguments: [Store.flat(new, max: 4000), Store.flat(old, max: 4000)])
        _ = try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                           && Column("subjectId") == Store.engineAlertKey(RestoreCarry.restoreAlertReason)
                           && Column("summary") == Store.stripControls(old, keepNewlines: true))
            .updateAll(db, Column("title").set(to: Store.flat(new, max: Store.maxAskTitle)),
                       Column("summary").set(to: Store.stripControls(new, keepNewlines: true)))
    }
}
