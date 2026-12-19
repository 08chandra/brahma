import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The live helper transport (Plan S Task S8, spec §6.4.5 steps 6–8): `sandbox-exec -p <profile> <helper> <op>`, the profile
/// rendered from the call's `ValidatedPolicy` (re-checked against this run's baseline first, rendered without resolving
/// anything) with a per-run mach marker; an `httpsProbe` call (S9b) with the egress proxy of its one host, no other.
/// - The child leads its own session (so its own process group; it cannot join another), is recorded in `groups` (the
///   emergency stop kills it), gets exactly `HelperEnv.make(callDir:)` and runs in the call dir; it sets its own rlimits
///   before reading its request.
/// - The request goes to stdin; stdout is read up to `HelperLimits.responseBytes` (one byte more: SIGKILL, failed), stderr up
///   to 16 KiB for the log only (sanitized, never shown to an owner or a prompt).
/// - Past the op's wall time (awake time): SIGTERM to the group, `killGrace` later SIGKILL.
/// - Then every process holding the run's sandbox is killed (`SandboxSweep` on the marker); one that could not be killed or
///   classified, or an unreadable process table, fails the call and quarantines the call dir (never read; removed at the
///   next start). Only a clean sweep lets the response, and so the `out/` files, be read.
public struct SeatbeltHelperTransport: HelperTransport {
    public let executable: URL
    let tools: ToolPaths?
    let baseline: @Sendable () -> SandboxBaseline
    let groups: ChildGroups?
    let log: @Sendable (String) -> Void
    /// The straggler sweep (tests inject one that reports survivors).
    var sweep: @Sendable (_ marker: String, _ since: Double) -> SweepResult = { marker, since in
        SandboxSweep.run(probe: SandboxProbe(machMarker: marker), since: since)
    }
    /// S8 fix round 1 (M2): sees the helper's peak resident size in bytes (`ru_maxrss` from its reap; nil when it was not
    /// reaped here), for the budget tests and the bench (spec §9.2).
    var onReap: (@Sendable (_ peakRSSBytes: Int?) -> Void)?
    /// Called on the run's own thread when the run is over, just before the awaiting task is resumed: the transport's
    /// return, apart from the cooperative pool's delay in picking the task up (the timeout tests hold it to the kill bound).
    var onReturn: (@Sendable () -> Void)?

    /// Plan S Task S9b: the egress proxies an `httpsProbe` call connects through (the proxy for its policy's one host; the
    /// profile lets out that proxy's port only). Nil: a policy with domains does not run.
    let proxies: EgressProxyPool?

    /// `executable` must be the URL `HelperBinary.verify` allowed (`HelperClient.live` is the engine's way in).
    package init(executable: URL, tools: ToolPaths?, baseline: @escaping @Sendable () -> SandboxBaseline, groups: ChildGroups?,
                 proxies: EgressProxyPool? = nil, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.executable = executable; self.tools = tools; self.baseline = baseline; self.groups = groups; self.proxies = proxies
        self.log = log
    }

    /// S9b: the port of the egress proxy for `allow` (started when it is not running yet).
    public func egressProxyPort(for allow: [String]) throws(HelperError) -> UInt16 {
        guard let proxies else { throw .unavailable("the helper has no egress proxy") }
        do { return try proxies.proxyNow(for: allow).port } catch { throw .unavailable("the egress proxy could not start: \(error)") }
    }

    var sandboxExec: String { tools?.sandboxExec ?? ToolPaths.fixedSandboxExec }

    public var helperDirectory: URL { executable.deletingLastPathComponent() }

    public func policyBaseline() -> SandboxBaseline { baseline() }

    public var engineGit: String? { tools?.git }

    public func available() -> Decision<Void> {
        SandboxPath.kind(sandboxExec) == .file ? .allow((), because: "Seatbelt is here")
            : .deny("this Mac has no Seatbelt (\(sandboxExec))")
    }

    public func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                   limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        let cancel = GroupRun.CancelFlag()
        // The run blocks (spawn, waits, the sweep): on its own thread, never the cooperative pool.
        let outcome: Result<Data, HelperError> = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<Data, HelperError>, Never>) in
                let thread = Thread { [self] in
                    let result = runBlocking(op, request: request, policy: policy, callDir: callDir, limits: limits, cancel: cancel)
                    onReturn?()
                    continuation.resume(returning: result)
                }
                thread.name = "brahma-helper-call"
                thread.start()
            }
        } onCancel: { cancel.set() }
        return try HelperWire.reply(try outcome.get())
    }

    /// Plan S Task S10: `call` on the current thread (`HelperClient.runBlocking`).
    public func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                           callDir: URL, limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R> {
        try callBlocking(op, args: args, git: git, policy: policy, callDir: callDir, limits: limits, cancel: GroupRun.CancelFlag())
    }

    /// Plan S combine (should-fix 6): the async `HelperClient.run` holds its slot on a thread of its own and calls here.
    public var callsOffPool: Bool { true }

    /// `callBlocking` that a set `cancel` stops (the awaiting task was cancelled). `onReturn` runs on this thread at the end.
    public func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                           callDir: URL, limits: HelperLimits.Op,
                                                                           cancel: GroupRun.CancelFlag) throws(HelperError) -> HelperTransportReply<R> {
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        let outcome = runBlocking(op, request: request, policy: policy, callDir: callDir, limits: limits, cancel: cancel)
        onReturn?()
        return try HelperWire.reply(try outcome.get())
    }

    /// One run, start to end, on the current thread. The response bytes, or why there are none.
    func runBlocking(_ op: HelperOp, request: Data, policy: ValidatedPolicy, callDir: URL, limits: HelperLimits.Op,
                     cancel: GroupRun.CancelFlag) -> Result<Data, HelperError> {
        // S9b: a policy with domains (`httpsProbe`'s one host) connects only through the egress proxy for exactly them.
        var proxyPort: UInt16?
        if let domains = policy.allowedDomains {
            do { proxyPort = try egressProxyPort(for: domains) } catch { return .failure(error) }
        }
        let base = baseline()
        do { try SandboxPolicyCheck.recheck(policy, baseline: base) } catch {
            return .failure(.refused(HelperRefusal(code: HelperRefusal.policy, detail: "\(error)")))
        }
        let marker = SeatbeltRunner.runMarker()
        // Everything the run starts is newer than this: the sweep never kills a recycled pid.
        let since = ProcessTable.startStamp(slack: 1)
        let profile = SeatbeltProfile.render(policy, baseline: base, proxyPort: proxyPort, marker: marker)
        let argv = [sandboxExec, "-p", profile, executable.path, op.rawValue]
        let input: (read: Int32, write: Int32), output: (read: Int32, write: Int32), errors: (read: Int32, write: Int32)
        do {
            input = try Spawn.pipePair()
            do { output = try Spawn.pipePair() } catch { close(input.read); close(input.write); throw error }
            do { errors = try Spawn.pipePair() } catch {
                for fd in [input.read, input.write, output.read, output.write] { close(fd) }
                throw error
            }
        } catch {
            return .failure(.failed("no pipes for the helper: \(error)"))
        }
        let child: ProcessGroupChild
        do {
            child = try ProcessGroupChild.start(executable: sandboxExec, arguments: argv, environment: HelperEnv.make(callDir: callDir.path),
                                                cwd: callDir, cwdDescriptor: nil, stdin: .fd(input.read), stdout: .fd(output.write),
                                                stderr: .fd(errors.write), leadership: .session)
        } catch {
            for fd in [input.read, input.write, output.read, output.write, errors.read, errors.write] { close(fd) }
            return .failure(.failed("the helper could not be started: \(error)"))
        }
        close(input.read); close(output.write); close(errors.write)
        let record = groups?.record(child.pid)
        let feed = input.write
        Thread.detachNewThread {
            // A helper that exits without reading it all: the rest is dropped (EPIPE, never a SIGPIPE to the engine).
            _ = request.withUnsafeBytes { Spawn.writeAll(feed, $0) }
            close(feed)
        }
        let stdout = HelperStreamReader(fd: output.read, cap: HelperLimits.responseBytes, stopPastCap: true)
        let stderr = HelperStreamReader(fd: errors.read, cap: HelperLimits.stderrBytes, stopPastCap: false)

        let deadline = AwakeTime.uptime() + Spawn.seconds(limits.wall)
        var termAt: TimeInterval?, killAt: TimeInterval?, abandoned = false, oversize = false, cancelled = false
        while !child.hasExited() {
            let now = AwakeTime.uptime()
            if !oversize, stdout.exceeded { oversize = true; child.signalGroup(SIGKILL); killAt = killAt ?? now }
            if !cancelled, cancel.isSet { cancelled = true; child.signalGroup(SIGKILL); killAt = killAt ?? now }
            if termAt == nil, killAt == nil, now >= deadline { termAt = now; child.signalGroup(SIGTERM) }
            if let t = termAt, killAt == nil, now - t >= Spawn.seconds(HelperLimits.killGrace) { killAt = now; child.signalGroup(SIGKILL) }
            if let k = killAt, now - k >= Spawn.seconds(HelperLimits.abandonAfter) { abandoned = true; break }
            Thread.sleep(forTimeInterval: 0.002)
        }
        // The leader is gone (unreaped): what is left of its group goes, then it is reaped. One that would not die is left
        // unreaped and never signalled again, and still recorded for the owner's stop.
        let raw = abandoned ? 0 : child.finish()
        if !abandoned { groups?.forget(record, pid: child.pid) }
        onReap?(abandoned ? nil : child.peakRSSBytes)
        // B-I4: everything still holding the run's sandbox, out of the group or not (a setsid straggler), is killed before the
        // output is taken: a straggler holding stdout would otherwise keep it open.
        let swept = sweep(marker, since)
        if !swept.clean {
            log("brahma-helper \(op.rawValue): killed \(swept.killed.count) straggler(s); \(swept.survivors.count) survived; table unreadable: \(swept.tableUnreadable)")
        }
        let quiet = termAt == nil && killAt == nil
        let (response, ended) = stdout.finish(drain: quiet ? 2 : 0.2)
        let (complaint, _) = stderr.finish(drain: 0.2)
        if !complaint.isEmpty {
            log("brahma-helper \(op.rawValue): " + HelperStrict.oneLine(String(decoding: complaint, as: UTF8.self), max: HelperLimits.stderrBytes))
        }
        if swept.inconclusive || abandoned {
            quarantine(callDir)
            return .failure(.failed(abandoned ? "the helper would not die; its call dir is quarantined"
                : "the helper left processes that could not be killed or identified, or the process table could not be read; its call dir is quarantined"))
        }
        if cancelled { return .failure(.failed("the call was cancelled")) }
        if termAt != nil { return .failure(.timedOut) }
        if oversize { return .failure(.failed("the helper's response was over \(HelperLimits.responseBytes) bytes")) }
        if child.lostTrack { return .failure(.failed("lost track of the helper process")) }
        let status = ProcessGroupChild.exitCode(raw)
        guard status == 0 else { return .failure(.failed("the helper exited with status \(status)")) }
        guard ended else { return .failure(.failed("the helper's output did not end with it")) }
        return .success(response)
    }

    /// Moves the call dir aside as `q-<name>` (by descriptor, nothing followed): never read, removed at the next start. A
    /// straggler that survived can no longer write where the profile let it (its paths name the old place).
    func quarantine(_ callDir: URL) {
        let home = callDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        do {
            _ = try EngineFiles.moveNoFollow(callDir, under: home, toDirectory: HelperClient.callDirRelative,
                                             name: HelperClient.quarantinePrefix + callDir.lastPathComponent)
        } catch {
            log("the helper call dir \(callDir.path) could not be quarantined: \(error)")
        }
    }
}

/// Reads one stream of a helper on its own thread (which owns the descriptor and closes it): the first `cap` bytes are
/// kept. Past the cap, `stopPastCap` stops reading and raises `exceeded` (stdout: the run is killed); otherwise the rest is
/// read and dropped (stderr).
final class HelperStreamReader: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = Data()
    private var over = false
    private var ended = false
    private var stopFlag = false
    private let done = DispatchSemaphore(value: 0)

    init(fd: Int32, cap: Int, stopPastCap: Bool) {
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            reading: while !stopped {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 50)
                if ready < 0 { if errno == EINTR { continue }; break }
                if ready == 0 { continue }
                let n = buffer.withUnsafeMutableBytes { Foundation.read(fd, $0.baseAddress, $0.count) }
                if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; break reading }
                if n == 0 { lock.withLock { ended = true }; break reading }
                let stop: Bool = lock.withLock {
                    let room = max(0, cap - kept.count)
                    if room > 0 { kept.append(contentsOf: buffer[0..<min(room, n)]) }
                    if n > room { over = true }
                    return over && stopPastCap
                }
                if stop { break reading }
            }
            close(fd)
            done.signal()
        }
    }

    private var stopped: Bool { lock.withLock { stopFlag } }

    /// More than the cap arrived.
    var exceeded: Bool { lock.withLock { over } }

    /// Waits up to `drain` seconds for the end of the stream, then stops the reader: what was kept, and whether the stream
    /// ended (EOF) within the cap.
    func finish(drain: TimeInterval) -> (Data, Bool) {
        if done.wait(timeout: .now() + drain) == .timedOut {
            lock.withLock { stopFlag = true }
            // The reader sees the flag within one 50 ms poll; a second bounded wait so a stuck read can never hold the
            // run (the reader keeps the fd and closes it when it does end; `kept` is read under the lock).
            _ = done.wait(timeout: .now() + 1)
        }
        return lock.withLock { (kept, ended && !over) }
    }
}
