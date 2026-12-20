import Foundation
import Testing
@testable import BrahmaSafety

/// `TestReap.wait` lets go of the `Process` it waited for. Kept ones hold their pipes: a full run passed `OPEN_MAX`
/// descriptors, and every later `Process.run()` failed with "Bad file descriptor".
/// (`reapedBefore` is the case that was kept, every time; `running` only when the child ended just before `wait` looked.)
@Suite(.scratch, .processTier) struct TestReapTests {
    /// What `wait` finds: a child still running (or ending just then), or one that was reaped before it was asked.
    enum Child: CaseIterable, Sendable { case running, reapedBefore }

    /// Children started and waited for on one thread that lives on (as the cooperative pool's do): every `Process` and `Pipe`
    /// is gone while that thread still runs.
    @Test(arguments: Child.allCases) func waitLetsGoOfTheProcessAndItsPipes(child: Child) async {
        let runs = 40
        let kept: (processes: Int, pipes: Int, failures: [String]) = await withCheckedContinuation { continuation in
            Thread.detachNewThread {   // scope-escape: starts /usr/bin/true, no scratch dirs
                let processes = NSHashTable<Process>.weakObjects(), pipes = NSHashTable<Pipe>.weakObjects()
                var failures: [String] = []
                for _ in 0..<runs {
                    autoreleasepool {
                        let p = Process(), out = Pipe()
                        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
                        do { try p.run() } catch { failures.append("\(error)"); return }
                        processes.add(p); pipes.add(out)
                        _ = out.fileHandleForReading.readDataToEndOfFile()
                        if child == .reapedBefore {
                            let deadline = DispatchTime.now() + 30
                            while ProcessTable.entry(p.processIdentifier) != nil, DispatchTime.now() < deadline { usleep(1000) }
                        }
                        if !TestReap.wait(p, limit: TestReap.runLimit) { failures.append("a child did not end") }
                    }
                }
                // Foundation may still be delivering the last exit on a thread of its own, so it gets a moment. This thread only
                // sleeps: it never turns its run loop here, so nothing `wait` left on it is let go now.
                func held() -> (Int, Int) { autoreleasepool { (processes.allObjects.count, pipes.allObjects.count) } }
                let deadline = DispatchTime.now() + 10
                while held() != (0, 0), DispatchTime.now() < deadline { usleep(10_000) }
                let left = held()
                continuation.resume(returning: (left.0, left.1, failures))
            }
        }
        #expect(kept.failures == [])
        #expect(kept.processes == 0, "\(kept.processes) of \(runs) ended processes are still held")
        #expect(kept.pipes == 0, "\(kept.pipes) of \(runs) pipes are still open")
    }
}
