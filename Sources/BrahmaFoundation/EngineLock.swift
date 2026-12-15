import Foundation
import BrahmaSafety

public enum OrchestratorLockError: Error, Equatable {
    /// Another orchestrator already holds the lock for this data home.
    case alreadyRunning
    case cannotOpen(errno: Int32)
}

/// The engine's single-instance guard (Plan R: was `OrchestratorLock`, which stays as a typealias): an exclusive `flock` on `<home>/orchestrator.lock`, held until this object is released
/// (or the process exits). Two orchestrators on one database would double-schedule agents and each other's
/// crash recovery would corrupt the other's live turns.
public final class EngineLock: @unchecked Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func path(_ paths: BrahmaPaths) -> String { paths.home.appending(path: "orchestrator.lock").path }

    /// `engine`: the holder is an engine (`brahma run`, the app's engine host), and its pid and start time are written into
    /// the lock file for `holder` (DB1-R16 wave: a `brahma stop` that cannot open the database asks it to quit). Every other
    /// holder (restore, lab and import commands, the scenarios) empties the file, so a stop never signals one of them.
    public static func acquire(paths: BrahmaPaths, engine: Bool = false) throws -> EngineLock {
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let fd = open(path(paths), O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw OrchestratorLockError.cannotOpen(errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? OrchestratorLockError.alreadyRunning : .cannotOpen(errno: code)
        }
        _ = ftruncate(fd, 0)
        if engine, let me = ProcessTable.entry(getpid()) {
            let bytes = Array("\(me.pid) \(me.start)\n".utf8)
            _ = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        }
        return EngineLock(fd: fd)
    }

    /// X1-51: how long an engine's start waits before its one retry of a held lock.
    public static let engineRetryDelay: Duration = .milliseconds(300)

    /// The lock for an engine's start (the app's `EngineHost`, `brahma run`): held, it is asked once more after `delay`, so a
    /// probe of the lock taken in the same instant (the doctor's `engineRunning`, a restore's plan) can't make the start fail.
    /// Still held after the retry: `alreadyRunning`. Both attempts are `engine: true`, so `holder` names the engine either way.
    public static func acquireForEngine(paths: BrahmaPaths, retryAfter delay: Duration = engineRetryDelay) async throws -> EngineLock {
        do {
            return try acquire(paths: paths, engine: true)
        } catch OrchestratorLockError.alreadyRunning {
            try? await Task.sleep(for: delay)
            return try acquire(paths: paths, engine: true)
        }
    }

    /// The engine that holds the lock now: the pid its file names, only while the lock is held and that pid's start time is
    /// exactly the one recorded (a recycled pid, a non-engine holder, or no holder at all is nil). Read-only.
    public static func holder(paths: BrahmaPaths) -> Int32? { holderEntry(paths: paths)?.pid }

    /// When the engine that holds the lock now started (its process start time), nil as for `holder`. Plan X6a: the soak's
    /// settle clock on this tree, which has no engine service to ask.
    public static func holderStart(paths: BrahmaPaths) -> Date? {
        holderEntry(paths: paths).map { Date(timeIntervalSince1970: $0.start) }
    }

    private static func holderEntry(paths: BrahmaPaths) -> (pid: Int32, start: Double)? {
        let fd = open(path(paths), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { flock(fd, LOCK_UN); return nil }
        guard errno == EWOULDBLOCK else { return nil }
        var buf = [UInt8](repeating: 0, count: 64)
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        let parts = String(decoding: buf[0..<n], as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let pid = Int32(parts[0]), pid > 0, let start = Double(parts[1]),
              let entry = ProcessTable.entry(pid), entry.start == start else { return nil }
        return (pid, start)
    }

    /// Unlocked before it is closed. `close` alone frees the lock only once every copy of the descriptor is gone, and a
    /// child that another thread is spawning holds a copy of each one (`O_CLOEXEC` included) until its exec closes them:
    /// the lock would outlive this object by that long, and an orchestrator started right after would be refused.
    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// Plan R Task 2: the old name, kept so every caller compiles unchanged.
public typealias OrchestratorLock = EngineLock
