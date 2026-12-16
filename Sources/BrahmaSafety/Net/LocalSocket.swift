import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why `LocalSocket` refused. Every failure is one of these; nothing is retried or ignored here.
package enum LocalSocketError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The run directory is not given as an absolute path.
    case runDirNotAbsolute(String)
    /// The run directory cannot be opened as a real directory: missing, a symbolic link, not a directory.
    case runDirUnusable(path: String, problem: String)
    /// The run directory is not this user's alone: another owner, or a mode other than 0700.
    case runDirNotPrivate(path: String, owner: UInt32, mode: UInt32)
    /// The run directory carries an access control list (macOS), which can open it to others whatever its mode says.
    case runDirHasACL(path: String)
    /// The run directory was moved or replaced between its opening and the bind (the bind resolves the path again).
    case runDirMoved(path: String)
    /// The socket's name is not one plain directory entry.
    case badName(String)
    /// `<runDir>/<name>` is over `maxPathBytes` UTF-8 bytes (macOS's `sun_path` holds 104 with the NUL).
    case pathTooLong(bytes: Int)
    /// What is at the socket's name is not a socket of this user's (a stale file, a link, another owner, or an entry that
    /// was replaced after the bind).
    case entryNotOurs(path: String, problem: String)
    /// No socket entry there. Like `notAccepting`, this never licenses starting a second engine or removing anything: only
    /// the service lock says whether an engine runs.
    case notListening(path: String)
    /// A socket entry is there but the connect was refused: a socket left by an engine that died, or a live one whose backlog
    /// is full (macOS refuses then too). Never a reason to unlink it or to start another engine (see `notListening`).
    case notAccepting(path: String)
    /// What answered the connect is another user's process.
    case peerNotOurs(uid: UInt32)
    /// What answered the connect is not the process the caller expects (`expected` nil: the caller knows of none).
    case peerNotExpected(pid: Int32, expected: Int32?)
    /// A system call failed.
    case system(operation: String, errno: Int32)

    package var description: String {
        switch self {
        case .runDirNotAbsolute(let path): "the engine's run directory \(path) is not an absolute path"
        case .runDirUnusable(let path, let problem): "the engine's run directory \(path) \(problem)"
        case .runDirNotPrivate(let path, let owner, let mode):
            "the engine's run directory \(path) is not private to you (owner \(owner), mode \(String(mode, radix: 8)); it must be yours with mode 700)"
        case .runDirHasACL(let path):
            "the engine's run directory \(path) carries an access control list; remove it (chmod -N) so only you can reach it"
        case .runDirMoved(let path): "the engine's run directory \(path) was moved or replaced while the socket was being made"
        case .badName(let name): "\(name) is not a valid socket name"
        case .pathTooLong(let bytes):
            "the engine socket's path is \(bytes) bytes, over the \(LocalSocket.maxPathBytes) macOS allows; set BRAHMA_HOME to a shorter directory"
        case .entryNotOurs(let path, let problem): "\(path) \(problem)"
        case .notListening(let path): "nothing is listening at \(path)"
        case .notAccepting(let path): "the socket at \(path) refused the connection (its engine stopped, or it is busy)"
        case .peerNotOurs(let uid): "the engine socket is answered by another user's process (uid \(uid))"
        case .peerNotExpected(let pid, let expected):
            "the engine socket is answered by process \(pid), not \(expected.map { "the engine (\($0))" } ?? "a known engine")"
        case .system(let operation, let err): "\(operation) failed: \(String(cString: strerror(err)))"
        }
    }
}

/// The process at the other end of a connected local socket, as `LocalSocket.peer(of:)` read it once: its user id, and its
/// process id with the pid version from its audit token (a recycled pid has another version; 0 off Darwin).
package struct LocalSocketPeer: Equatable, Sendable {
    package let uid: UInt32
    package let pid: Int32
    package let pidVersion: Int32

    package init(uid: UInt32, pid: Int32, pidVersion: Int32) {
        self.uid = uid
        self.pid = pid
        self.pidVersion = pidVersion
    }
}

/// Plan R Task 14 (kernel): the engine's Unix-domain socket in its private run directory (`<home>/run/engine.sock`).
///
/// - The run directory is opened once (`EngineFiles.openAnchored`: `O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC`) and must be this
///   user's with mode 0700, judged on that descriptor; the socket's entry is only ever inspected, unlinked and chmodded
///   relative to it, never through a link.
/// - `bind` and `connect` take an absolute path (macOS has no `bindat`/`connectat`, and `fchdir` is process-wide), so the
///   path is limited to `maxPathBytes` UTF-8 bytes, counted, never compared; over it is `pathTooLong`, whose text names
///   `BRAHMA_HOME` as the fix.
/// - After the bind the entry is checked again on the directory descriptor (a socket owned by this user, else the socket
///   is closed and the call refused), then set to 0600 with `fchmodat(AT_SYMLINK_NOFOLLOW)` on the entry (an `fchmod` of
///   the socket descriptor does not set the bound path's mode on macOS).
/// - Off Darwin the bind runs under umask 077 (the chmod may not be available there); on macOS it does not (a process-wide
///   umask would briefly tighten other threads' files), and the 0700 run directory keeps others out until the chmod. After
///   the bind the directory must still be in place (`isInPlace`) and the path, opened again, must name the very entry checked on the
///   descriptor (device and inode), so a run directory swapped by rename is refused.
/// - Every descriptor is close-on-exec from the moment it exists. macOS sets `SO_NOSIGPIPE` on each; elsewhere there is no
///   such option, so a caller writes with `send(…, MSG_NOSIGNAL)` (or ignores SIGPIPE).
/// - `connect` names the process it expects to answer (`expectedServerPid`, from `service.lock`): the pid is checked at
///   connect, the only moment it means anything (see `peer(of:)`), so no caller can forget it.
package enum LocalSocket {
    /// The longest socket path, in UTF-8 bytes (`sun_path` is 104 bytes on macOS, the NUL included).
    package static let maxPathBytes = 103
    /// The backlog of a listening socket.
    package static let backlog: Int32 = 16

    /// A listening socket at `<runDir>/<name>`. A stale entry there is removed first only if it is a socket owned by this
    /// user (the caller holds the service lock, so no live engine listens on it); anything else there is refused. The caller
    /// owns the returned descriptor.
    package static func listen(runDir: String, name: String) throws(LocalSocketError) -> Int32 {
        try listen(runDir: runDir, name: name, afterBind: nil)
    }

    /// `listen`, with a test hook run between the bind and the re-check (`swappedEntryAfterBindRefused`).
    static func listen(runDir: String, name: String, afterBind: (() -> Void)?) throws(LocalSocketError) -> Int32 {
        let (dir, path) = try privateDirectory(runDir, name)
        if let st = dir.status(of: name) {
            guard isOurSocket(st) else { throw .entryNotOurs(path: path, problem: notOurs(st)) }
            guard unlinkat(dir.fd, name, 0) == 0 || errno == ENOENT else { throw .system(operation: "unlink of the stale socket", errno: errno) }
        }
        let fd = try newSocket()
        do throws(LocalSocketError) {
            try withAddress(path) { address, length throws(LocalSocketError) in
                let bindNow = { () -> (Int32, Int32) in
                    let result = bind(fd, address, length)
                    return (result, errno)
                }
                #if canImport(Darwin)
                // macOS: the 0700 directory and the `fchmodat` below cover the window; a process-wide umask would briefly
                // tighten the files and children of every other thread (SVC-4 security review).
                let (result, err) = bindNow()
                #else
                // Off Darwin the chmod may be unavailable (an older glibc cannot change a mode without following links), so
                // the bind itself makes the entry private.
                let (result, err) = umaskLock.withLock {
                    let saved = umask(0o077)
                    defer { umask(saved) }
                    return bindNow()
                }
                #endif
                guard result == 0 else { throw .system(operation: "bind", errno: err) }
            }
            afterBind?()
            let bound = try boundEntry(dir: dir, runDir: runDir, name: name, path: path)
            #if canImport(Darwin)
            _ = bound   // read off Darwin only (the chmod fallback)
            #endif
            if fchmodat(dir.fd, name, 0o600, AT_SYMLINK_NOFOLLOW) != 0 {
                let err = errno
                #if canImport(Darwin)
                throw .system(operation: "chmod of the socket", errno: err)
                #else
                // An older glibc cannot change a mode without following links. Never follow one: the socket was made under
                // umask 077, so a mode with no group or other bits is kept as it is; anything else is refused.
                guard err == EOPNOTSUPP || err == ENOTSUP, bound.st_mode & 0o077 == 0 else {
                    throw .system(operation: "chmod of the socket", errno: err)
                }
                #endif
            }
            #if canImport(Darwin)
            guard Darwin.listen(fd, backlog) == 0 else { throw .system(operation: "listen", errno: errno) }
            #else
            guard Glibc.listen(fd, backlog) == 0 else { throw .system(operation: "listen", errno: errno) }
            #endif
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// A socket connected to `<runDir>/<name>`, after the same checks of the run directory and of the entry (a socket owned
    /// by this user with one name), answered by a process of this user (`peerNotOurs` else) whose pid is
    /// `expectedServerPid` (`peerNotExpected` else; nil refuses every peer). The caller passes the pid `service.lock` records
    /// and owns the returned descriptor. No entry is `notListening`; an entry that refuses is `notAccepting`.
    package static func connect(runDir: String, name: String, expectedServerPid: Int32?) throws(LocalSocketError) -> Int32 {
        let (dir, path) = try privateDirectory(runDir, name)
        guard let st = dir.status(of: name) else { throw .notListening(path: path) }
        guard isOurSocket(st) else { throw .entryNotOurs(path: path, problem: notOurs(st)) }
        let fd = try newSocket()
        do throws(LocalSocketError) {
            try withAddress(path) { address, length throws(LocalSocketError) in
                #if canImport(Darwin)
                let result = Darwin.connect(fd, address, length)
                #else
                let result = Glibc.connect(fd, address, length)
                #endif
                guard result == 0 else {
                    let err = errno
                    if err == ENOENT { throw .notListening(path: path) }
                    if err == ECONNREFUSED || err == EAGAIN { throw .notAccepting(path: path) }
                    throw .system(operation: "connect", errno: err)
                }
            }
            // The connect resolves the absolute path again: whoever answered must be this user, and the process the caller
            // expects, read now, before this end has done any I/O (`peer(of:)`).
            let answered = try peer(of: fd)
            guard answered.uid == UInt32(getuid()) else { throw .peerNotOurs(uid: answered.uid) }
            guard let expectedServerPid, answered.pid == expectedServerPid else {
                throw .peerNotExpected(pid: answered.pid, expected: expectedServerPid)
            }
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// The next connection on `listener`, close-on-exec (and, on macOS, never raising SIGPIPE) before it is returned. The
    /// caller owns the descriptor and judges the peer (`peer(of:)`).
    package static func accept(_ listener: Int32) throws(LocalSocketError) -> Int32 {
        #if canImport(Darwin)
        let fd = Darwin.accept(listener, nil, nil)
        #else
        let fd = accept4(listener, nil, nil, Int32(SOCK_CLOEXEC.rawValue))
        #endif
        guard fd >= 0 else { throw .system(operation: "accept", errno: errno) }
        try harden(fd)
        return fd
    }

    /// Who is at the other end of the connected socket `fd`: the user id (`getpeereid`; `SO_PEERCRED` off Darwin), and the
    /// process id with its version from the peer's audit token (`LOCAL_PEERTOKEN`; off Darwin `SO_PEERCRED`'s pid, version
    /// 0). Only the uid is fixed at connect. On macOS the token (and `LOCAL_PEERPID`) follow the last process that did I/O
    /// on the peer's socket: a forked child that writes changes them, a dead pid stays, and the token is EINVAL once the
    /// peer exited. So the pid means "who is there now": `connect` checks it once, before any I/O; the service reads it once,
    /// at `Hello`, and keys what it keeps for that client (a suspend, the turn-leader check) by that reading (Task 15).
    /// Nothing may trust a later re-read.
    package static func peer(of fd: Int32) throws(LocalSocketError) -> LocalSocketPeer {
        #if canImport(Darwin)
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0 else { throw .system(operation: "getpeereid", errno: errno) }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else {
            throw .system(operation: "LOCAL_PEERTOKEN", errno: errno)
        }
        guard length == socklen_t(MemoryLayout<audit_token_t>.size) else {
            throw .system(operation: "the peer's audit token (short)", errno: EINVAL)
        }
        // The audit token's fields (`audit_token_to_pid`, `audit_token_to_pidversion` in libbsm): [5] the pid, [7] its version.
        return LocalSocketPeer(uid: UInt32(uid), pid: Int32(bitPattern: token.val.5), pidVersion: Int32(bitPattern: token.val.7))
        #else
        // `struct ucred` (pid, uid, gid) is declared only under _GNU_SOURCE; read it as three 32-bit fields.
        var credentials: (Int32, UInt32, UInt32) = (0, 0, 0)
        var length = socklen_t(MemoryLayout<(Int32, UInt32, UInt32)>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &length) == 0 else {
            throw .system(operation: "SO_PEERCRED", errno: errno)
        }
        return LocalSocketPeer(uid: credentials.1, pid: credentials.0, pidVersion: 0)
        #endif
    }

    /// The entry the bind made, checked: our socket with one name, in a run directory still in place, and the very entry
    /// the absolute path names when opened again (the bind resolved that path, not the descriptor).
    private static func boundEntry(dir: EngineFiles.OpenDirectory, runDir: String, name: String, path: String) throws(LocalSocketError) -> stat {
        guard let st = dir.status(of: name), isOurSocket(st) else {
            throw .entryNotOurs(path: path, problem: "was replaced after the bind")
        }
        guard dir.isInPlace else { throw .runDirMoved(path: runDir) }
        let again = try openRunDirectory(runDir)
        guard let named = again.status(of: name), named.st_dev == st.st_dev, named.st_ino == st.st_ino else {
            throw .runDirMoved(path: runDir)
        }
        return st
    }

    #if !canImport(Darwin)
    private static let umaskLock = NSLock()
    #endif

    /// The run directory, opened and judged, and the socket's absolute path.
    private static func privateDirectory(_ runDir: String, _ name: String) throws(LocalSocketError) -> (EngineFiles.OpenDirectory, String) {
        // Absolute and canonical (no NUL, empty, `.` or `..` part and no trailing separator), so the descriptor and the
        // absolute path the bind or connect resolves name the same directory.
        let parts = PathBytes.byteComponents(runDir)
        guard runDir.utf8.first == UInt8(ascii: "/"), !runDir.utf8.contains(0), parts.allSatisfy(PathBytes.isValidName),
              Array(runDir.utf8) == parts.flatMap({ [UInt8(ascii: "/")] + $0 }) else { throw .runDirNotAbsolute(runDir) }
        guard PathBytes.isValidName(name) else { throw .badName(name) }
        let path = runDir + "/" + name
        let bytes = path.utf8.count
        guard bytes <= maxPathBytes else { throw .pathTooLong(bytes: bytes) }
        let dir = try openRunDirectory(runDir)
        var st = stat()
        guard fstat(dir.fd, &st) == 0 else { throw .system(operation: "stat of the run directory", errno: errno) }
        guard st.st_mode & S_IFMT == S_IFDIR else { throw .runDirUnusable(path: runDir, problem: "is not a directory") }
        guard st.st_uid == getuid(), st.st_mode & 0o7777 == 0o700 else {
            throw .runDirNotPrivate(path: runDir, owner: UInt32(st.st_uid), mode: UInt32(st.st_mode & 0o7777))
        }
        #if canImport(Darwin)
        // An extended ACL can grant others search, list or add while the mode reads 0700; any ACL at all is refused, and so
        // is an ACL that cannot be read (only ENOENT says there is none).
        if let acl = acl_get_fd_np(dir.fd, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            throw .runDirHasACL(path: runDir)
        }
        let aclErrno = errno
        guard aclErrno == ENOENT else { throw .system(operation: "reading the run directory's access control list", errno: aclErrno) }
        #endif
        return (dir, path)
    }

    /// `runDir` opened anchored (`O_DIRECTORY | O_NOFOLLOW`). The URL it is opened through must spell it byte for byte as
    /// given (no normalization), so the descriptor and the path the bind or connect resolves are one spelling.
    private static func openRunDirectory(_ runDir: String) throws(LocalSocketError) -> EngineFiles.OpenDirectory {
        let url = URL(fileURLWithPath: runDir, isDirectory: true)
        guard Array(url.path.utf8) == Array(runDir.utf8) else {
            throw .runDirUnusable(path: runDir, problem: "is not spelled as the system opens it; use its canonical spelling")
        }
        do {
            return try EngineFiles.openAnchored(url)
        } catch let refusal as UnsafeEngineFile {
            throw .runDirUnusable(path: runDir, problem: refusal.problem)
        } catch {
            throw .runDirUnusable(path: runDir, problem: "cannot be opened (\(error))")
        }
    }

    /// A socket of this user's with no other name (a hard link elsewhere could outlive or redirect it).
    private static func isOurSocket(_ st: stat) -> Bool {
        st.st_mode & S_IFMT == S_IFSOCK && st.st_uid == getuid() && st.st_nlink == 1
    }

    private static func notOurs(_ st: stat) -> String {
        switch st.st_mode & S_IFMT {
        case S_IFSOCK where st.st_uid != getuid(): "is a socket of another user"
        case S_IFSOCK: "is a socket with another name too (a hard link); remove both to let the engine start"
        case S_IFLNK: "is a symbolic link, not a socket; remove it to let the engine start"
        default: "is not a socket; remove it to let the engine start"
        }
    }

    /// A stream socket, close-on-exec before anything else happens to it (and, on macOS, never raising SIGPIPE on a write to
    /// a closed peer).
    private static func newSocket() throws(LocalSocketError) -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        #endif
        guard fd >= 0 else { throw .system(operation: "socket", errno: errno) }
        try harden(fd)
        return fd
    }

    /// Close-on-exec (macOS has no `SOCK_CLOEXEC`) and, on macOS, `SO_NOSIGPIPE`; on failure `fd` is closed.
    private static func harden(_ fd: Int32) throws(LocalSocketError) {
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            let err = errno
            close(fd)
            throw .system(operation: "close-on-exec", errno: err)
        }
        #if canImport(Darwin)
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            let err = errno
            close(fd)
            throw .system(operation: "SO_NOSIGPIPE", errno: err)
        }
        #endif
    }

    /// `path` (at most `maxPathBytes` bytes, checked by the caller) as a `sockaddr_un`.
    private static func withAddress(
        _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws(LocalSocketError) -> Void
    ) throws(LocalSocketError) {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity, !bytes.contains(0) else { throw .pathTooLong(bytes: bytes.count) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        var failure: LocalSocketError?
        withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                do throws(LocalSocketError) { try body(address, length) } catch { failure = error }
            }
        }
        if let failure { throw failure }
    }
}
