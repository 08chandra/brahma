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
    private let lockPath: String

    private init(fd: Int32, lockPath: String) {
        self.fd = fd
        self.lockPath = lockPath
        Self.held.withLock { $0[lockPath, default: 0] += 1 }
    }

    /// The lock files this process holds now (a count per path), for `isHeldInProcess`.
    private static let held = HeldLocks()

    /// Plan R Task 16 (ruling 14): whether this process holds the lock for `paths` itself (the service's engine, a restore
    /// in progress). Read without touching the lock: a probe from inside the holder answers at once.
    package static func isHeldInProcess(paths: BrahmaPaths) -> Bool { held.withLock { ($0[path(paths)] ?? 0) > 0 } }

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
        return EngineLock(fd: fd, lockPath: path(paths))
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

    /// The engine that holds the lock now: the pid its file names, only while the lock is held, that pid's start time is
    /// exactly the one recorded, and (Plan R Task 16, DB1-carry) its executable is a Brahma one (`isEngine` over the pid's
    /// executable path, `isEngineExecutable`). A recycled pid, a non-engine holder, another program, or no holder at all is
    /// nil, so `brahma stop` never signals a process that is not an engine. Off Darwin the executable is not checked. Read-only.
    public static func holder(paths: BrahmaPaths) -> Int32? { holder(paths: paths, isEngine: isEngineExecutable) }

    /// `holder` with the executable check replaced: tests only (their runner is no `brahma`). The pid is still the recorded
    /// one, its start time checked and the lock held; only the identification by name is swapped.
    package static func holder(paths: BrahmaPaths, isEngine: (String) -> Bool) -> Int32? {
        guard let pid = holderEntry(paths: paths)?.pid else { return nil }
        #if canImport(Darwin)
        guard let executable = executablePath(of: pid), isEngine(executable) else { return nil }
        #endif
        return pid
    }

    /// The pid the lock file records while the lock is held and that pid's start time matches (no executable check): what
    /// the engine service reports in `waitingForLock(pid:)` and watches for its exit. Never a pid to signal (`holder`).
    package static func recordedHolder(paths: BrahmaPaths) -> Int32? { holderEntry(paths: paths)?.pid }

    /// Whether `executablePath` is a Brahma engine's: `brahma` (the CLI, `brahma run` and `brahma engine serve`). The app runs
    /// no engine since Plan R Task 19 (it holds the lock only inside a suspension, never as an engine), so its executable is
    /// not one: `BrahmaApp` unbundled, and `Brahma` in the bundle's `Contents/MacOS` (the CLI there is `Contents/Helpers/brahma`).
    /// Compared case-insensitively: the disk is.
    package static func isEngineExecutable(_ executablePath: String) -> Bool {
        let url = URL(fileURLWithPath: executablePath)
        return url.lastPathComponent.lowercased() == "brahma" && url.deletingLastPathComponent().lastPathComponent != "MacOS"
    }

    #if canImport(Darwin)
    /// The executable `pid` runs (`proc_pidpath`), or nil when it cannot be read.
    static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    #endif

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
        let lockPath = self.lockPath
        Self.held.withLock { counts in
            let n = (counts[lockPath] ?? 1) - 1
            counts[lockPath] = n > 0 ? n : nil
        }
    }
}

/// The per-path counts behind `EngineLock.isHeldInProcess`.
private final class HeldLocks: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func withLock<T>(_ body: (inout [String: Int]) -> T) -> T { lock.withLock { body(&counts) } }
}

/// Plan R Task 2: the old name, kept so every caller compiles unchanged.
public typealias OrchestratorLock = EngineLock
