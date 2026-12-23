import Foundation
import BrahmaSafety

/// `<home>/run/taint-calls/<agentId>.<uuid>`: one empty file per tool call the post-tool hook is working on. The hook makes it
/// before it reads anything and takes it away once the call's result is recorded, so a hook that was killed, crashed or ran out
/// of time leaves its call behind: one that could not be checked, which counts as outside content (`TaintPolicy.uncheckedSource`).
/// Sub-agents' calls carry the agent's id too. Owner-only, beside the taint flags, where no turn can write.
///
/// The hook holds an exclusive lock on its file until it ends, however it ends, so a file nobody locks is one whose hook is gone.
/// A locked one decides nothing yet: Claude Code gives a call's result to the model only after its hook has ended, so nothing the
/// session does meanwhile can have read it.
///
/// Not covered: a hook that never starts, is killed before it has made its file (in about its first 25 to 45 ms), or refuses
/// because `--agent` is not this turn's agent leaves nothing. The engine classifies the calls its stream shows with their input,
/// so this is open only for those it does not (a sub-agent's or workflow agent's).
package enum HookCalls {
    package static func directory(home: URL) -> URL { home.appending(path: "run/taint-calls", directoryHint: .isDirectory) }

    /// The file made ready as a turn starts. A full APFS volume refuses to make a file and to rename one, but still changes a
    /// mode: when a call's own file cannot be made, this one stands for it with mode 000 (any but 0600 counts).
    static func spare(home: URL, agentId: String) -> URL { directory(home: home).appending(path: "\(sparePrefix)\(agentId)", directoryHint: .notDirectory) }

    static func newCall(home: URL, agentId: String) -> URL {
        directory(home: home).appending(path: "\(agentId).\(UUID().uuidString)", directoryHint: .notDirectory)
    }

    /// A call being worked on. `fd` holds the lock.
    package struct Call: Sendable {
        let path: String
        let fd: Int32
    }

    /// Makes a file, locked, where nothing stands: the descriptor, or -1 with `errno`.
    package static func create(_ path: String) -> Int32 { open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC, 0o600) }

    private static func makeDirectory(_ home: URL) {
        // A failure shows when the file is made.
        do { try FileManager.default.createDirectory(at: directory(home: home), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return }
    }

    /// Before a turn starts: the directory and the spare file. False when they could not be made (a full disk), or the spare
    /// still stands for a call.
    package static func prepare(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        makeDirectory(home)
        let fd = open(spare(home: home, agentId: agentId).path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// The file of one call, or nil when it could not be made (`create` is the test's seam).
    package static func begin(home: URL, agentId: String, create: (String) -> Int32 = HookCalls.create) -> Call? {
        guard TaintFlag.isSafeId(agentId) else { return nil }
        let path = newCall(home: home, agentId: agentId).path
        var fd = create(path)
        if fd < 0, errno == ENOENT { makeDirectory(home); fd = create(path) }
        return fd < 0 ? nil : Call(path: path, fd: fd)
    }

    /// The call's result is recorded (or it read nothing): its file goes, then the lock.
    package static func end(_ call: Call) {
        remove(call.path)
        close(call.fd)
    }

    /// Leaves a call behind with no room for a file of its own: the spare loses its mode. True when one stands.
    static func leaveSpare(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        return chmod(spare(home: home, agentId: agentId).path, 0) == 0 || left(home: home, agentId: agentId)
    }

    private static let sparePrefix = ".spare."

    /// The agent whose spare file `name` is, if it is one.
    private static func spareAgent(_ name: String) -> String? { PathBytes.dropping(name, prefix: sparePrefix) }

    /// The names in the directory (none when there is none); nil when it cannot be read.
    private static func names(_ directory: URL) -> [String]? {
        do { return try FileManager.default.contentsOfDirectory(atPath: directory.path) } catch { return TaintFlag.exists(directory) ? nil : [] }
    }

    /// Whether the spare file at `path` is ready, and stands for no call.
    private static func isReady(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & 0o7777 == 0o600
    }

    /// The files of the agent's calls (of every agent's: nil), a spare that stands for one too; nil when the directory cannot be read.
    static func calls(home: URL, agentId: String?) -> [(agentId: String, path: String)]? {
        let directory = directory(home: home)
        return names(directory)?.compactMap { name in
            let path = directory.appending(path: name, directoryHint: .notDirectory).path, spareOf = spareAgent(name)
            let id = spareOf ?? String(name.prefix { $0 != "." })
            guard TaintFlag.isSafeId(id), agentId == nil || agentId == id, spareOf == nil || !isReady(path) else { return nil }
            return (id, path)
        }
    }

    /// `new`: nobody locks it, but it was made a moment ago, so its hook may be about to.
    private enum Holder { case running, gone, new, ended }

    private static func holder(_ path: String) -> Holder {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .ended : .gone }
        defer { close(fd) }
        // Shared, so that two readers never take each other for the hook.
        if flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK { return .running }
        var st = stat()
        guard fstat(fd, &st) == 0, TaintFlag.exists(URL(fileURLWithPath: path)) else { return .ended }
        return time(nil) - st.st_birthtimespec.tv_sec <= 1 ? .new : .gone
    }

    /// The agent's files by what became of their hooks; nil when the directory cannot be read. Only a file made a moment ago is
    /// looked at twice: between making its file and locking it a hook holds nothing.
    private static func look(home: URL, agentId: String) -> (gone: [String], running: [String])? {
        guard let calls = calls(home: home, agentId: agentId) else { return nil }
        var gone: [String] = [], running: [String] = [], new: [String] = []
        for (_, path) in calls {
            switch holder(path) {
            case .running: running.append(path)
            case .gone: gone.append(path)
            case .new: new.append(path)
            case .ended: break
            }
        }
        if !new.isEmpty { usleep(20_000) }
        for path in new {
            switch holder(path) {
            case .running: running.append(path)
            case .gone, .new: gone.append(path)
            case .ended: break
            }
        }
        return (gone, running)
    }

    /// Whether a call of the agent was left behind by a hook that is gone. A directory that cannot be read counts as one.
    package static func left(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        guard let found = look(home: home, agentId: agentId) else { return true }
        return !found.gone.isEmpty
    }

    /// Once the agent's turn is over: waits up to `seconds` for hooks still at work, then returns the files left behind and those
    /// still locked (nothing is left to wait for their result). Nil when the directory cannot be read.
    static func settled(home: URL, agentId: String, within seconds: Double) -> [String]? {
        let end = DispatchTime.now() + seconds
        while true {
            guard let found = look(home: home, agentId: agentId) else { return nil }
            guard !found.running.isEmpty, DispatchTime.now() < end else { return found.gone + found.running }
            usleep(50_000)
        }
    }

    /// The taint of the call at `path` is recorded: its file goes; a spare that stood for it is ready again.
    static func recorded(_ path: String) {
        if spareAgent(URL(fileURLWithPath: path).lastPathComponent) != nil { chmod(path, 0o600) } else { remove(path) }
    }

    /// The agents that have a spare file which stands for no call.
    static func readySpares(home: URL) -> [String] {
        (names(directory(home: home)) ?? []).compactMap(spareAgent).filter { TaintFlag.isSafeId($0) && isReady(spare(home: home, agentId: $0).path) }
    }

    static func remove(_ path: String) { unlink(path) }

    /// Removes the agent's files, the spare too: its session is over for good (an extension's trial).
    package static func removeAll(home: URL, agentId: String) {
        guard TaintFlag.isSafeId(agentId) else { return }
        for call in calls(home: home, agentId: agentId) ?? [] { remove(call.path) }
        remove(spare(home: home, agentId: agentId).path)
    }
}

extension PostToolHook {
    /// How long the hook may take, in awake seconds. Classifying a command takes about a second at worst; the rest is for a busy
    /// database and a loaded machine. Past it the call counts as one that could not be checked.
    package static let deadline: Double = 10
    /// When Claude Code cuts the hook off, in seconds: later than the hook's own deadline and its backstop, so that it ends itself.
    package static let cutOff = 30

    /// `brahma hook post-tool`: `handle` under a deadline, with the call's file standing from before its input is read until its
    /// result is recorded. At the deadline (`HookDeadline`) the hook-error flag takes its place; a hook the kernel ends leaves it.
    package static func run(database: String, agentId: String, environment: [String: String], closed: Bool = false,
                           deadline: Double = PostToolHook.deadline, input: () -> Data) -> Outcome {
        guard TaintFlag.isSafeId(agentId) else { return .refused("--agent is not an agent id") }
        if let turnAgent = environment["BRAHMA_AGENT_ID"], turnAgent != agentId { return .refused("--agent does not match this turn's agent") }
        let home = URL(fileURLWithPath: database).deletingLastPathComponent()
        let state = HeldCall()
        return HookDeadline.run(deadline, expired: {
            let flagged = TaintFlag.write(home: home, agentId: agentId, source: TaintPolicy.hookErrorSource)
            if flagged, let call = state.call { HookCalls.end(call) }
            let recorded = flagged || state.call != nil || HookCalls.leaveSpare(home: home, agentId: agentId)
            FileHandle.standardError.write(Data(("brahma hook post-tool: the call could not be checked in \(Int(deadline)) s; "
                + (recorded ? "the session is marked tainted\n" : "the taint was NOT recorded\n")).utf8))
            return recorded ? 0 : 1
        }) {
            attended(database: database, agentId: agentId, home: home, input: input, began: { state.call = $0 }) {
                handle(stdin: $0, database: database, agentId: agentId, environment: environment, closed: closed)
            }
        }
    }

    /// `handle` with the call's file around it.
    static func attended(database: String, agentId: String, home: URL, input: () -> Data, began: (HookCalls.Call) -> Void = { _ in },
                         create: (String) -> Int32 = HookCalls.create,
                         open: (String) throws -> Store = { try Store(path: $0, migrations: .refuseIfPending) },
                         handle: (Data) -> Outcome) -> Outcome {
        guard let call = HookCalls.begin(home: home, agentId: agentId, create: create) else {
            // A full disk, or no place to write: never read as clean. The spare file stands for the call; then the flag and the mark.
            let left = HookCalls.leaveSpare(home: home, agentId: agentId)
            let failed = failClosed("the call's file could not be made", database: database, agentId: agentId, home: home, open: open)
            if left, case .unrecorded(let why) = failed { return .failedClosed(why) }
            return failed
        }
        began(call)
        let outcome = handle(input())
        // Not recorded anywhere else: the file stays, and is the record.
        if case .unrecorded(let why) = outcome { close(call.fd); return .failedClosed(why) }
        HookCalls.end(call)
        return outcome
    }
}

/// A hook's own deadline, whatever its main thread is stuck in: past it a thread of its own does `expired` and ends the process
/// with the status that returns. Should that thread be stuck as well, the kernel ends the process five seconds later (`alarm`).
enum HookDeadline {
    static func run<T>(_ seconds: Double, expired: @escaping @Sendable () -> Int32, _ work: () -> T) -> T {
        let ending = Ending()
        var alarmed = sigset_t()
        sigemptyset(&alarmed); sigaddset(&alarmed, SIGALRM)
        pthread_sigmask(SIG_UNBLOCK, &alarmed, nil)
        signal(SIGALRM, SIG_DFL)
        alarm(UInt32(seconds) + 5)
        Thread.detachNewThread {
            PostToolHook.awakePause(seconds)
            if ending.first() { _exit(expired()) }
        }
        let result = work()
        // The deadline passed meanwhile: its thread ends the process.
        while !ending.first() { sleep(1) }
        return result
    }

    /// Which of the two threads ends the process.
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var over = false
        /// True for the first of them to ask.
        func first() -> Bool { lock.withLock { defer { over = true }; return !over } }
    }
}

/// The hook's call, for the thread that ends it at its deadline.
private final class HeldCall: @unchecked Sendable {
    private let lock = NSLock()
    private var held: HookCalls.Call?
    var call: HookCalls.Call? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
}
