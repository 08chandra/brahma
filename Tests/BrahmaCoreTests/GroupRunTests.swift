import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan P Task 3: `GroupRun`'s timeout is enforced on its injected clock, not the wall (the enforcement
/// `CLIAdapterTests.demoTimeout` no longer waits for). A real child, so the process tier.
@Suite(.scratch, .processTier) struct GroupRunTests {
    /// A clock that stands still until the child has recorded its pid, then jumps 10 s per read: the 1 s timeout is over at
    /// the next read once the child runs, whatever the machine's load (and never before the child is there to be killed).
    final class SteppingClock: @unchecked Sendable {
        private let lock = NSLock()
        private var t: TimeInterval = 1_000
        let started: () -> Bool
        init(started: @escaping () -> Bool) { self.started = started }
        func read() -> TimeInterval {
            let step = started()
            return lock.withLock { if step { t += 10 }; return t }
        }
    }

    @Test func timeoutKillsOnSteppingClock() throws {
        let dir = try tempDir()
        let out = dir.appending(path: "out.log")
        let pidFile = dir.appending(path: "pid")
        let clock = SteppingClock(started: { FileManager.default.fileExists(atPath: pidFile.path + ".done") })
        let outcome = GroupRun.run(executable: "/bin/sh", arguments: ["/bin/sh", "-c", "echo started; echo $$ > pid; mv pid pid.done; exec sleep 600"],
                                   workingDirectory: dir, timeout: 1, outputURL: out, environment: ["PATH": "/bin:/usr/bin"],
                                   termGrace: 1, clock: { clock.read() }, cancel: GroupRun.CancelFlag())
        #expect(outcome.timedOut)
        #expect(outcome.exitCode == nil)
        let recorded = (try? String(contentsOf: URL(fileURLWithPath: pidFile.path + ".done"), encoding: .utf8)) ?? ""
        let pid = try #require(Int32(recorded.trimmingCharacters(in: .whitespacesAndNewlines)), "the child never recorded its pid")
        #expect(ProcessTable.entry(pid).map { $0.isZombie } ?? true, "the timed-out child is gone")
        #expect(try String(contentsOf: out, encoding: .utf8).contains("started"))
    }
}
