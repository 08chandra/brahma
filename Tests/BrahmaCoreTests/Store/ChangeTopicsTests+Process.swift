import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 5 (POL-1; spec §5.5, pinned numbers): the triggers' cost on the two hottest tables. Timing, so process tier.
/// 10,000 inserts into `activityEvent` and into `message`, one transaction each as the engine writes them, into an in-memory
/// copy of the schema with and without the table's `ct_` triggers: the throughput with them must be at least `gate` of the
/// throughput without, or the table is not trigger-mapped. `activityEvent` failed it (0.67 on the first run), so it is
/// `ChangeTopics.cursorPolled` ("cursor-polled (bench)"): its topic is read from its AUTOINCREMENT sequence and the app keeps
/// its cursor for it (Task 7).
@Suite(.scratch, .processTier, .timeLimit(.minutes(5))) struct ChangeTopicsBenchTests {
    static let gate = 0.80
    static let rows = 10_000

    /// An in-memory store with no foreign keys (the rows name no real company or channel) and no change triggers but, with
    /// `triggers`, `table`'s own (`ChangeTopics.triggerSQL`).
    static func store(triggers: Bool, table: String) throws -> Store {
        let store = try Store.inMemory()
        try store.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            for mapped in ChangeTopics.map.keys {
                for name in ChangeTopics.triggerNames(table: mapped) { try db.execute(sql: "DROP TRIGGER \"\(name)\"") }
            }
            if triggers, let topic = ChangeTopics.map[table] ?? ChangeTopics.cursorPolled[table] {
                for sql in ChangeTopics.triggerSQL(table: table, topic: topic) { try db.execute(sql: sql) }
            }
        }
        return store
    }

    /// Seconds for `rows` single-row insert transactions of `sql` (the row number is its only argument).
    static func time(_ store: Store, _ sql: String) throws -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        for i in 0..<rows {
            try store.writer.write { db in try db.execute(sql: sql, arguments: [i]) }
        }
        let elapsed = clock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    static let inserts: [(table: String, sql: String)] = [
        ("activityEvent", "INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES ('c', 'note', 'line ' || ?, '2026-12-18 00:00:00')"),
        ("message", "INSERT INTO message (id, companyId, channelId, senderId, text, createdAt) VALUES ('m' || ?, 'c', 'ch', 'owner', 'a message', '2026-12-18 00:00:00')"),
    ]

    @Test func triggerOverheadWithinGate() throws {
        for insert in Self.inserts {
            // The better of two runs each, interleaved, so a burst of machine load hits both sides alike.
            var with = Double.infinity, without = Double.infinity
            for _ in 0..<2 {
                without = min(without, try Self.time(try Self.store(triggers: false, table: insert.table), insert.sql))
                with = min(with, try Self.time(try Self.store(triggers: true, table: insert.table), insert.sql))
            }
            let ratio = without / with
            print("ChangeTopicsBenchTests: \(insert.table): \(Self.rows) inserts, \(String(format: "%.3f", without)) s without triggers, \(String(format: "%.3f", with)) s with: throughput ratio \(String(format: "%.2f", ratio))")
            // A table under the gate must not be trigger-mapped (cursor-polled or unobserved instead).
            #expect(ratio >= Self.gate || ChangeTopics.map[insert.table] == nil,
                    "\(insert.table): throughput with triggers is \(ratio) of without (gate \(Self.gate)); make it cursor-polled")
        }
    }
}
