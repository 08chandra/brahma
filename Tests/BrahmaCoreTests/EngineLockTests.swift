import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan R Task 16 (DB1-carry ride, ruling 14, ruling 17): the engine lock's descriptor is close-on-exec, the in-process
/// registry follows the lock's life, and only a Brahma executable is ever named as the holder.
@Suite(.scratch) struct EngineLockTests {
    /// A pin (ruling 17): the flag is already set at `open`; a child spawned while the lock is held never inherits it.
    @Test func lockDescriptorIsCloseOnExec() throws {
        let paths = ownerPaths(try tempDir())
        let lockPath = paths.home.appending(path: "orchestrator.lock").resolvingSymlinksInPath().path
        let lock = try EngineLock.acquire(paths: paths)
        defer { withExtendedLifetime(lock) {} }
        var found: [Int32] = []
        for fd in 0..<Int32(getdtablesize()) {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &buffer) == 0 else { continue }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if URL(fileURLWithPath: path).resolvingSymlinksInPath().path == lockPath { found.append(fd) }
        }
        #expect(!found.isEmpty, "the lock's descriptor was not found")
        for fd in found { #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0, "descriptor \(fd) is inherited by children") }
    }

    /// Ruling 14: the holder knows it holds the lock without asking anyone, and a released lock reads not held.
    @Test func releasedLockReadsNotHeld() throws {
        let paths = ownerPaths(try tempDir())
        #expect(!EngineLock.isHeldInProcess(paths: paths))
        do {
            let lock = try EngineLock.acquire(paths: paths)
            #expect(EngineLock.isHeldInProcess(paths: paths))
            withExtendedLifetime(lock) {}
        }
        #expect(!EngineLock.isHeldInProcess(paths: paths))
        let other = ownerPaths(try tempDir())
        let lock = try EngineLock.acquire(paths: other)
        #expect(!EngineLock.isHeldInProcess(paths: paths), "another data home's lock is not this one's")
        #expect(EngineLock.isHeldInProcess(paths: other))
        withExtendedLifetime(lock) {}
    }

    /// While the app still embeds the engine (until Task 19) its executable names a holder too, compared case-insensitively;
    /// any other program does not.
    @Test func holderAcceptsAppExecutableWhileEmbedded() throws {
        for path in ["/usr/local/bin/brahma", "/Applications/Brahma.app/Contents/MacOS/Brahma", "/x/.build/debug/BrahmaApp",
                     "/x/BRAHMA"] {
            #expect(EngineLock.isEngineExecutable(path), "\(path)")
        }
        for path in ["/usr/bin/lockf", "/x/brahma-helper", "/x/brahma-pdf", "/bin/sleep", "/x/brahma.sh", ""] {
            #expect(!EngineLock.isEngineExecutable(path), "\(path)")
        }
        // This test runner is no Brahma executable: an engine lock it holds names no holder to signal.
        let paths = ownerPaths(try tempDir())
        let lock = try EngineLock.acquire(paths: paths, engine: true)
        #expect(EngineLock.recordedHolder(paths: paths) == getpid())
        #expect(EngineLock.holder(paths: paths) == nil)
        #expect(EngineLock.holder(paths: paths, isEngine: { _ in true }) == getpid())
        withExtendedLifetime(lock) {}
    }
}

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
