import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan R Task 16: the lock-holder checks that need a real process (a child holding the lock).
@Suite(.scratch, .processTier) struct EngineLockProcessTests {
    /// Ruling 17: a lock file naming a live pid that is not a Brahma executable (here `lockf`, holding the lock with its pid
    /// and start time written the engine's way) is not the holder, and `brahma stop` without a database signals nothing.
    @Test func stopIgnoresRecycledPid() throws {
        let paths = ownerPaths(try tempDir())
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let lockPath = paths.home.appending(path: "orchestrator.lock").path
        let child = try ProcessGroupChild.spawn(executable: "/usr/bin/lockf", arguments: ["lockf", "-k", lockPath, "/bin/sleep", "300"],
                                                environment: [:], workingDirectory: try tempDir(), output: -1)
        defer { _ = child.signalGroup(SIGKILL); child.finish() }
        var held = false
        for _ in 0..<200 where !held {
            let fd = open(lockPath, O_RDONLY)
            if fd >= 0 { held = flock(fd, LOCK_SH | LOCK_NB) != 0; if !held { flock(fd, LOCK_UN) }; close(fd) }
            if !held { usleep(20_000) }
        }
        try #require(held, "the child never took the lock")
        let start = try #require(ProcessTable.entry(child.pid)).start
        try "\(child.pid) \(start)\n".write(toFile: lockPath, atomically: false, encoding: .utf8)
        #expect(EngineLock.recordedHolder(paths: paths) == child.pid, "pid, start time and the held lock all match")
        #expect(EngineLock.holder(paths: paths) == nil, "but lockf is no Brahma executable")
        var sent: [(Int32, Int32)] = []
        let out = EmergencyStop.signalWithoutDatabase(paths: paths, grace: 0, signalEngine: { sent.append(($0, $1)); return 0 },
                                                      isEngine: EngineLock.isEngineExecutable)
        #expect(out.engine == nil)
        #expect(sent.isEmpty)
    }
}
