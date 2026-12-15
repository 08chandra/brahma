import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// The pure pairing and bounds (unit tier: patch-ids given as values, no git).
@Suite(.scratch) struct PatchIdPairingTests {
    private func range(_ key: String, day: Double) -> LandedRange {
        LandedRange(itemId: key, key: key, base: "b-\(key)", merged: "m-\(key)", landedAt: Date(timeIntervalSince1970: 1_780_000_000 + day * 86_400))
    }

    @Test func pairsByInverseWithinWindow() {
        let ranges = [range("L", day: 0), range("X", day: 1), range("M", day: 2), range("N", day: 3), range("Late", day: 20), range("P", day: 5)]
        let forward = ["L": "pL", "X": "pX", "M": "undoL", "N": "undoL", "Late": "undoP", "P": "pP"]
        let inverse = ["L": "undoL", "X": "undoX", "M": "pL", "N": "pL", "Late": "pP", "P": "undoP"]
        let pairs = RevertDetector.pair(ranges, forward: forward, inverse: inverse)
        // L reverted by the first later match (M), once; P's inverse lands 15 days later: ignored. M's own inverse (pL) is
        // L's forward, but L landed earlier: a revert is always later.
        #expect(pairs.map { "\($0.reverted)<-\($0.by)" } == ["L<-M"])
        // No patch-id (an empty diff) pairs with nothing.
        #expect(RevertDetector.pair([range("A", day: 0), range("B", day: 1)], forward: ["A": "x"], inverse: [:]).isEmpty)
    }

    private struct Values: PatchIdSource {
        let ids: [String: String]
        var stopAfter: Int? = nil
        let calls = Counter()
        final class Counter: @unchecked Sendable { var n = 0 }
        func patchId(from: String, to: String, limits: RevertDetector.Limits, timeout: TimeInterval) throws -> String? {
            calls.n += 1
            if let stopAfter, calls.n > stopAfter { throw RevertScanStop(bound: "a git call over 10 s") }
            return ids["\(from)>\(to)"]
        }
    }

    @Test func boundsStopWithBasis() throws {
        let ranges = (0..<5).map { range("I\($0)", day: Double($0)) }
        var ids: [String: String] = [:]
        for r in ranges { ids["\(r.base)>\(r.merged)"] = "f\(r.key)"; ids["\(r.merged)>\(r.base)"] = "i\(r.key)" }
        ids["b-I4>m-I4"] = "iI3"   // I4 reverts I3
        let capped = RevertDetector(source: Values(ids: ids), limits: .init(maxItems: 2, gitTimeout: 10, maxOutput: 1 << 20))
        let (pairs, stopped) = try capped.inversePairs(ranges)
        #expect(stopped == "2 landed items")
        #expect(pairs.map(\.reverted) == ["I3"], "the newest items are the ones scanned")
        let slow = RevertDetector(source: Values(ids: ids, stopAfter: 3))
        let (none, why) = try slow.inversePairs(ranges)
        #expect(why == "a git call over 10 s")
        #expect(none.isEmpty)
    }
}
