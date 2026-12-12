import Foundation

public enum OrchestratorLockError: Error, Equatable {
    /// Another orchestrator already holds the lock for this data home.
    case alreadyRunning
    case cannotOpen(errno: Int32)
}

/// Single-instance guard: an exclusive `flock` on `<home>/orchestrator.lock`, held until this object is released
/// (or the process exits). Two orchestrators on one database would double-schedule agents and each other's
/// crash recovery would corrupt the other's live turns.
public final class OrchestratorLock: @unchecked Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    public static func acquire(paths: BrahmaPaths) throws -> OrchestratorLock {
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let path = paths.home.appending(path: "orchestrator.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw OrchestratorLockError.cannotOpen(errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? OrchestratorLockError.alreadyRunning : .cannotOpen(errno: code)
        }
        return OrchestratorLock(fd: fd)
    }

    /// X1-51: how long an engine's start waits before its one retry of a held lock.
    public static let engineRetryDelay: Duration = .milliseconds(300)

    /// The lock for an engine's start (the app's `EngineHost`, `brahma run`): held, it is asked once more after `delay`, so a
    /// probe of the lock taken in the same instant (the doctor's `engineRunning`, a restore's plan) can't make the start fail.
    /// Still held after the retry: `alreadyRunning`.
    public static func acquireForEngine(paths: BrahmaPaths, retryAfter delay: Duration = engineRetryDelay) async throws -> OrchestratorLock {
        do {
            return try acquire(paths: paths)
        } catch OrchestratorLockError.alreadyRunning {
            try? await Task.sleep(for: delay)
            return try acquire(paths: paths)
        }
    }

    /// Unlocked before it is closed. `close` alone frees the lock only once every copy of the descriptor is gone, and a
    /// child that another thread is spawning holds a copy of each one (`O_CLOEXEC` included) until its exec closes them:
    /// the lock would outlive this object by that long, and an orchestrator started right after would be refused.
    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
