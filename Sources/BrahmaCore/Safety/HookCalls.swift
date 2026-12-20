import Foundation

/// `<home>/run/taint-calls/<agentId>.<uuid>`: one empty file per tool call the post-tool hook is working on. The hook makes it
/// before it reads anything and takes it away once the call's result is recorded, so a hook that was killed, crashed or ran out
/// of time leaves its call behind: one that could not be checked, which counts as outside content (`TaintPolicy.uncheckedSource`).
/// Sub-agents' calls carry the agent's id too. Owner-only, beside the taint flags, where no turn can write.
///
/// The hook holds an exclusive lock on its file until it ends, however it ends, so a file nobody locks is one whose hook is gone.
/// A locked one decides nothing yet: Claude Code gives a call's result to the model only after its hook has ended, so nothing the
/// session does meanwhile can have read it.
public enum HookCalls {
    public static func directory(home: URL) -> URL { home.appending(path: "run/taint-calls", directoryHint: .isDirectory) }

    /// The file made ready as a turn starts. A rename needs no room on the disk: when a call's own file cannot be made, this one
    /// becomes it.
    static func spare(home: URL, agentId: String) -> URL { directory(home: home).appending(path: ".spare.\(agentId)", directoryHint: .notDirectory) }

    static func newCall(home: URL, agentId: String) -> URL {
        directory(home: home).appending(path: "\(agentId).\(UUID().uuidString)", directoryHint: .notDirectory)
    }

    /// A call being worked on. `fd` holds the lock.
    public struct Call: Sendable {
        let path: String
        let fd: Int32
    }

    /// Makes a file, locked, where nothing stands: the descriptor, or -1 with `errno`.
    public static func create(_ path: String) -> Int32 { open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC, 0o600) }

    private static func makeDirectory(_ home: URL) {
        // A failure shows when the file is made.
        do { try FileManager.default.createDirectory(at: directory(home: home), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return }
    }

    /// Before a turn starts: the directory and the spare file. False when they could not be made (a full disk).
    public static func prepare(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        makeDirectory(home)
        let fd = open(spare(home: home, agentId: agentId).path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// The file of one call, or nil when it could not be made (`create` is the test's seam).
    public static func begin(home: URL, agentId: String, create: (String) -> Int32 = HookCalls.create) -> Call? {
        guard TaintFlag.isSafeId(agentId) else { return nil }
        let path = newCall(home: home, agentId: agentId).path
        var fd = create(path)
        if fd < 0, errno == ENOENT { makeDirectory(home); fd = create(path) }
        return fd < 0 ? nil : Call(path: path, fd: fd)
    }

    /// The call's result is recorded (or it read nothing): its file goes, then the lock.
    public static func end(_ call: Call) {
        remove(call.path)
        close(call.fd)
    }

    /// Leaves a call behind with no room for a new file: the spare becomes it. True when one stands.
    static func leaveSpare(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        return rename(spare(home: home, agentId: agentId).path, newCall(home: home, agentId: agentId).path) == 0 || left(home: home, agentId: agentId)
    }

    /// The files of the agent's calls (of every agent's: nil), or nil when the directory cannot be read.
    static func calls(home: URL, agentId: String?) -> [(agentId: String, path: String)]? {
        let directory = directory(home: home)
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) } catch { return TaintFlag.exists(directory) ? nil : [] }
        return names.compactMap { name in
            guard let dot = name.firstIndex(of: "."), TaintFlag.isSafeId(String(name[..<dot])) else { return nil }
            let id = String(name[..<dot])
            guard agentId == nil || agentId == id else { return nil }
            return (id, directory.appending(path: name, directoryHint: .notDirectory).path)
        }
    }

    private enum Holder { case running, gone, ended }

    private static func holder(_ path: String) -> Holder {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .ended : .gone }
        defer { close(fd) }
        // Shared, so that two readers never take each other for the hook.
        if flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK { return .running }
        return TaintFlag.exists(URL(fileURLWithPath: path)) ? .gone : .ended
    }

    /// Whether a call of the agent was left behind by a hook that is gone. A directory that cannot be read counts as one. (Looked
    /// at twice: between making its file and locking it a hook holds nothing.)
    public static func left(home: URL, agentId: String) -> Bool {
        guard TaintFlag.isSafeId(agentId) else { return false }
        guard let calls = calls(home: home, agentId: agentId) else { return true }
        let gone = calls.filter { holder($0.path) == .gone }
        guard !gone.isEmpty else { return false }
        usleep(20_000)
        return gone.contains { holder($0.path) == .gone }
    }

    /// Once the agent's turn is over: waits up to `seconds` for hooks still at work, then returns every file that stands, locked or
    /// not (nothing is left to wait for its result). Nil when the directory cannot be read.
    static func settled(home: URL, agentId: String, within seconds: Double) -> [String]? {
        let end = DispatchTime.now() + seconds
        while true {
            guard let calls = calls(home: home, agentId: agentId) else { return nil }
            guard calls.contains(where: { holder($0.path) == .running }), DispatchTime.now() < end else { return calls.map(\.path) }
            usleep(50_000)
        }
    }

    static func remove(_ path: String) { unlink(path) }

    /// Removes the agent's files, the spare too: its session is over for good (an extension's trial).
    public static func removeAll(home: URL, agentId: String) {
        guard TaintFlag.isSafeId(agentId) else { return }
        for call in calls(home: home, agentId: agentId) ?? [] { remove(call.path) }
        remove(spare(home: home, agentId: agentId).path)
    }
}

extension PostToolHook {
    /// How long the hook may take, in awake seconds. Classifying a command takes about a second at worst; the rest is for a busy
    /// database and a loaded machine. Past it the call counts as one that could not be checked.
    public static let deadline: Double = 10
    /// When Claude Code cuts the hook off, in seconds: later than the hook's own deadline and its `alarm`, so that it ends itself.
    public static let cutOff = 30

    /// `brahma hook post-tool`: `handle` under a deadline, with the call's file standing from before its input is read until its
    /// result is recorded. The deadline is the process's: a thread of its own writes the hook-error flag and ends the process,
    /// whatever the main thread is stuck in. Should that thread be stuck as well, the kernel ends the process (`alarm`) and the
    /// file stays.
    public static func run(database: String, agentId: String, environment: [String: String], deadline: Double = PostToolHook.deadline,
                           input: () -> Data) -> Outcome {
        guard TaintFlag.isSafeId(agentId) else { return .refused("--agent is not an agent id") }
        if let turnAgent = environment["BRAHMA_AGENT_ID"], turnAgent != agentId { return .refused("--agent does not match this turn's agent") }
        let home = URL(fileURLWithPath: database).deletingLastPathComponent()
        let state = DeadlineState()
        signal(SIGALRM, SIG_DFL)
        alarm(UInt32(deadline) + 5)
        Thread.detachNewThread {
            awakePause(deadline)
            guard state.first() else { return }
            let flagged = TaintFlag.write(home: home, agentId: agentId, source: TaintPolicy.hookErrorSource)
            if flagged, let call = state.call { HookCalls.end(call) }
            let recorded = flagged || state.call != nil || HookCalls.leaveSpare(home: home, agentId: agentId)
            FileHandle.standardError.write(Data(("brahma hook post-tool: the call could not be checked in \(Int(deadline)) s; "
                + (recorded ? "the session is marked tainted\n" : "the taint was NOT recorded\n")).utf8))
            _exit(recorded ? 0 : 1)
        }
        let outcome = attended(database: database, agentId: agentId, home: home, input: input, began: { state.call = $0 }) {
            handle(stdin: $0, database: database, agentId: agentId, environment: environment)
        }
        // The deadline passed meanwhile: its thread ends the process.
        while !state.first() { sleep(1) }
        return outcome
    }

    /// `handle` with the call's file around it.
    static func attended(database: String, agentId: String, home: URL, input: () -> Data, began: (HookCalls.Call) -> Void = { _ in },
                         create: (String) -> Int32 = HookCalls.create,
                         open: (String) throws -> Store = { try Store(path: $0, migrations: .refuseIfPending) },
                         handle: (Data) -> Outcome) -> Outcome {
        guard let call = HookCalls.begin(home: home, agentId: agentId, create: create) else {
            // A full disk, or no place to write: never read as clean. The spare file needs no room; then the flag and the mark.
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

/// What the hook's two threads share: the call's file, and which of them ends the process.
private final class DeadlineState: @unchecked Sendable {
    private let lock = NSLock()
    private var over = false
    private var held: HookCalls.Call?
    var call: HookCalls.Call? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
    /// True for the first of them to ask.
    func first() -> Bool { lock.withLock { defer { over = true }; return !over } }
}
