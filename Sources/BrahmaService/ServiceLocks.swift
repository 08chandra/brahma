import Foundation
import BrahmaCore
import BrahmaEngineClient

/// `<home>/run/service.lock` (spec §6.4.3, ruling 16): one service process per data home, held for the process's life. The
/// holder writes its pid and process start time into the file (`ServiceLockRecord`), which clients read before they send a
/// proof (`LocalSocket.connect(expectedServerPid:)`) and `engine kill` reads before it signals (Task 17).
///
/// The file is created only when missing (exclusively, never replaced: a lock held on an old file and taken on a new one
/// would be two services), then opened without following a link and checked (this user's plain file, one link), then
/// `flock`ed. Every descriptor is close-on-exec.
final class ServiceLock: @unchecked Sendable {
    enum Acquired {
        case held(ServiceLock)
        /// A live service holds it (exclusively, and its record names a process that started when it says): that pid.
        case busy(pid: Int32)
        /// Held, but not by a live service: only shared holders (a client checking whether a service runs) kept it past the
        /// retries, or an exclusive holder whose record does not check out. Not "already running": the caller exits non-zero
        /// so launchd starts it again (SVC-6 review 3).
        case contended
    }

    /// SVC-6 review 3: a client's brief `LOCK_SH` (`ServiceLockRecord.lockIsHeld`) is waited out: this many more tries,
    /// `retryPause` apart.
    static let retries = 5
    static let retryPause: useconds_t = 100_000

    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func acquire(paths: BrahmaPaths, retries: Int = ServiceLock.retries,
                        pause: () -> Void = { usleep(ServiceLock.retryPause) }) throws -> Acquired {
        let run = try runDirectory(paths)
        let name = paths.serviceLock.lastPathComponent
        if run.status(of: name) == nil {
            _ = try EngineFiles.createNoFollow(Data(), under: paths.runDir, name, mode: 0o600)
        }
        guard let opened = try EngineFiles.openFile(in: run, relative: name, flags: O_RDWR) else {
            throw UnsafeEngineFile(path: paths.serviceLock.path, problem: "vanished while it was opened")
        }
        var attempt = 0
        while flock(opened.fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK else {
                close(opened.fd)
                throw UnsafeEngineFile(path: paths.serviceLock.path, problem: "cannot be locked (\(String(cString: strerror(code))))")
            }
            guard attempt < retries else {
                // A shared lock still to be had: nobody holds it exclusively, so no service does (clients only).
                let sharedOnly = flock(opened.fd, LOCK_SH | LOCK_NB) == 0
                if sharedOnly { flock(opened.fd, LOCK_UN) }
                close(opened.fd)
                if !sharedOnly, let live = ServiceLockRecord.live(paths) { return .busy(pid: live.pid) }
                return .contended
            }
            attempt += 1
            pause()
        }
        let lock = ServiceLock(fd: opened.fd)
        try lock.writeRecord(paths)
        return .held(lock)
    }

    /// The record of this process, written over whatever the file held.
    private func writeRecord(_ paths: BrahmaPaths) throws {
        guard let me = ProcessTable.entry(getpid()) else {
            throw UnsafeEngineFile(path: paths.serviceLock.path, problem: "cannot be written (this process's start time is unreadable)")
        }
        let bytes = try ServiceLockRecord(pid: me.pid, startTime: me.start).encoded()
        guard ftruncate(fd, 0) == 0 else { throw UnsafeEngineFile(path: paths.serviceLock.path, problem: "cannot be truncated") }
        let written = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        guard written == bytes.count else { throw UnsafeEngineFile(path: paths.serviceLock.path, problem: "cannot be written") }
    }

    /// `<home>/run`, opened without following a link from the data home (made 0700 when missing). `LocalSocket` checks the
    /// rest of what it needs (owner, mode, no ACL) when it binds.
    static func runDirectory(_ paths: BrahmaPaths) throws -> EngineFiles.OpenDirectory {
        let home = try EngineFiles.openAnchored(paths.home)
        let name = paths.runDir.lastPathComponent
        switch home.kind(of: name) {
        case .missing: return try home.makeDirectory(name, mode: 0o700)
        case .directory: return try home.child(name)
        case .link, .other: throw UnsafeEngineFile(path: paths.runDir.path, problem: "is not a real directory", kind: .notRegular)
        }
    }

    /// Unlocked before it is closed (as `EngineLock`): a child another thread is spawning holds a copy of the descriptor until
    /// its exec closes it, and the lock would outlive this object by that long.
    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
