import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaEngineClient

/// Plan P Task 5 (POL-1 review, blocking item 1): an idle engine pushes nothing. The tick runs every second, so a table it
/// writes on every tick and maps to a topic would push that topic about once a second for as long as the engine runs (the
/// reason `companyActivity` and `measureCounter` are unobserved). This catches the next per-tick writer.
@Suite(.scratch)
struct ChangeTopicsTickTests {
    @Test func idleTicksMoveNoTopic() async throws {
        let w = try World()
        let c = try w.company("Acme")
        _ = try w.hire(c, "ceo")
        // The first ticks settle what a new company sets once (the measure recorder's baseline among them).
        for _ in 0..<3 {
            w.clock.advance(1)
            await w.orchestrator.tick()
        }
        let before = try w.store.changeSeqs()
        for _ in 0..<10 {
            w.clock.advance(1)
            await w.orchestrator.tick()
        }
        let after = try w.store.changeSeqs()
        // The company's clock did run (so the per-tick writers ran), yet no topic moved.
        let active = try await w.store.writer.read { db in try Store.activeNow(db: db, companyId: c.id) }
        #expect(active >= 10)
        let moved = after.moved(since: before).map(\.rawValue).sorted()
        #expect(moved.isEmpty, "idle ticks moved \(moved): a per-tick writer is mapped to a topic")
    }
}
