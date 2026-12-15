import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 3: the unit sibling of `PreviewSupervisionProcessTests.stopKillsProcessGroup`. `GroupStop` (the logic of every
/// group child's stop) on a manual clock: SIGTERM, the grace, then SIGKILL; nothing more than needed.
@Suite(.scratch) struct PreviewStopLogicTests {
    /// A child that never exits by itself (or exits at `exitsAt`), a clock that moves only when the stop pauses.
    final class FakeChild: @unchecked Sendable {
        var now: TimeInterval = 100
        var exitsAt: TimeInterval?
        var exitedOnTerm = false
        var signals: [(sig: Int32, at: TimeInterval)] = []
        var pauses = 0
        func hasExited() -> Bool { exitedOnTerm || exitsAt.map { now >= $0 } ?? false }
        func stop(grace: TimeInterval) {
            GroupStop.stop(grace: grace, hasExited: hasExited, signal: { self.signals.append(($0, self.now)) },
                           uptime: { self.now }, pause: { self.pauses += 1; self.now += 0.02 })
        }
    }

    static var grace: TimeInterval { Double(WebAdapter.stopGrace.components.seconds) }

    @Test func stopTerminatesThenKills() {
        #expect(WebAdapter.stopGrace == .seconds(5))
        let child = FakeChild()
        child.stop(grace: Self.grace)
        #expect(child.signals.map(\.sig) == [SIGTERM, SIGKILL])
        #expect(child.signals.first?.at == 100)
        let killedAt = child.signals.last?.at ?? 0
        #expect(killedAt >= 105 && killedAt < 105.05, "KILL once the 5 s grace is over, not before: \(killedAt)")
        #expect(child.pauses > 0)
    }

    @Test func exitWithinGraceIsNotKilled() {
        let child = FakeChild()
        child.exitsAt = 101
        child.stop(grace: Self.grace)
        #expect(child.signals.map(\.sig) == [SIGTERM])
        #expect(child.now < 101.05)
    }

    @Test func exitedChildGetsNoSignal() {
        let child = FakeChild()
        child.exitsAt = 0
        child.stop(grace: Self.grace)
        #expect(child.signals.isEmpty && child.pauses == 0)
    }
}
