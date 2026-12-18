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

    /// Only `brahma` names a holder (compared case-insensitively); the app runs no engine since Task 19, so neither its bundled
    /// executable nor its unbundled one does, nor any other program.
    @Test func holderIsOnlyTheBrahmaExecutable() throws {
        for path in ["/usr/local/bin/brahma", "/Applications/Brahma.app/Contents/Helpers/brahma", "/x/BRAHMA"] {
            #expect(EngineLock.isEngineExecutable(path), "\(path)")
        }
        for path in ["/Applications/Brahma.app/Contents/MacOS/Brahma", "/x/.build/debug/BrahmaApp", "/usr/bin/lockf", "/x/brahma-helper",
                     "/x/brahma-pdf", "/bin/sleep", "/x/brahma.sh", ""] {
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
