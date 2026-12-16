import Foundation
import BrahmaCore
import BrahmaEngineClient

#if canImport(Darwin)
/// `kevent(2)` with no timeout (the struct of the same name shadows a qualified call).
private func keventCall(_ kq: Int32, _ changes: UnsafePointer<kevent>?, _ nchanges: Int32,
                        _ events: UnsafeMutablePointer<kevent>?, _ nevents: Int32) -> Int32 {
    kevent(kq, changes, nchanges, events, nevents, nil)
}

/// Plan R Task 16: a process's exit, watched with `kqueue` (`EVFILT_PROC`, `NOTE_EXIT`) on a thread of its own. `onExit` runs
/// once, on that thread, when the process exits, or at once when it is already gone (`kevent` refuses the registration with
/// `ESRCH`), or when the pid now names another process than the one `start` recorded (a recycled pid: the holder is gone
/// too). `cancel()` ends the watch without calling `onExit`.
final class ProcessExitWatch: @unchecked Sendable {
    let pid: Int32
    private let kq: Int32
    private let lock = NSLock()
    private var cancelled = false
    private var fired = false
    private let onExit: @Sendable () -> Void

    /// `start`: the process's start time when the watch was asked for (`ProcessTable`), checked after the registration;
    /// nil skips that check.
    init(pid: Int32, start: Double?, onExit: @escaping @Sendable () -> Void) {
        self.pid = pid
        self.onExit = onExit
        kq = kqueue()
        guard kq >= 0 else {
            fire()
            return
        }
        var changes = [
            kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT),
                   data: 0, udata: nil),
            kevent(ident: 1, filter: Int16(EVFILT_USER), flags: UInt16(EV_ADD | EV_CLEAR), fflags: 0, data: 0, udata: nil),
        ]
        var receipts = changes.map { _ in kevent() }
        for i in changes.indices { changes[i].flags |= UInt16(EV_RECEIPT) }
        let n = keventCall(kq, &changes, Int32(changes.count), &receipts, Int32(receipts.count))
        // With EV_RECEIPT each change answers with EV_ERROR and its errno in `data` (0: registered). ESRCH: no such process.
        let procError = n > 0 ? receipts.first { $0.filter == Int16(EVFILT_PROC) }.map { Int32($0.data) } : nil
        guard n > 0, procError == 0 else {
            fire()
            return
        }
        if let start, ProcessTable.entry(pid)?.start != start {
            fire()
            return
        }
        let thread = Thread { [self] in waitLoop() }
        thread.name = "brahma.engine.exit-watch"
        thread.start()
    }

    deinit {
        if kq >= 0 { _ = Darwin.close(kq) }
    }

    /// Ends the watch: `onExit` is not called after this returns (unless it was already running).
    func cancel() {
        let first: Bool = lock.withLock {
            defer { cancelled = true }
            return !cancelled
        }
        guard first, kq >= 0 else { return }
        var trigger = kevent(ident: 1, filter: Int16(EVFILT_USER), flags: 0, fflags: UInt32(NOTE_TRIGGER), data: 0, udata: nil)
        _ = keventCall(kq, &trigger, 1, nil, 0)
    }

    private func waitLoop() {
        var event = kevent()
        while true {
            let n = keventCall(kq, nil, 0, &event, 1)
            if n < 0, errno == EINTR { continue }
            if n > 0, event.filter == Int16(EVFILT_PROC) { fire() }
            return   // the cancel trigger, an exit, or a kqueue that failed: the watch is over
        }
    }

    private func fire() {
        let call: Bool = lock.withLock {
            guard !cancelled, !fired else { return false }
            fired = true
            return true
        }
        if call { onExit() }
    }
}
#else
/// Off Darwin (no `kqueue`): the process table is read once a second; a missing or recycled pid is an exit.
final class ProcessExitWatch: @unchecked Sendable {
    let pid: Int32
    private let lock = NSLock()
    private var cancelled = false

    init(pid: Int32, start: Double?, onExit: @escaping @Sendable () -> Void) {
        self.pid = pid
        let thread = Thread { [self] in
            while !lock.withLock({ cancelled }) {
                let entry = ProcessTable.entry(pid)
                if entry == nil || entry?.isZombie == true || (start != nil && entry?.start != start) {
                    if !lock.withLock({ cancelled }) { onExit() }
                    return
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        thread.start()
    }

    func cancel() { lock.withLock { cancelled = true } }
}
#endif

/// The service's hold reasons (Task 16): each of `Suspend`, `HoldForUpgrade` and `RestartForUpgrade` adds its own; the engine
/// is held (`Orchestrator.setServiceHold`) with their combined text, or not at all when none stands. Releasing one reason
/// never clears another.
struct ServiceHolds: Sendable, Equatable {
    enum Reason: Int, CaseIterable, Sendable {
        case suspended, updateWaiting, upgradePending
    }

    private var texts: [Reason: String] = [:]

    mutating func set(_ reason: Reason, _ text: String) { texts[reason] = text }
    mutating func clear(_ reason: Reason) { texts[reason] = nil }
    func has(_ reason: Reason) -> Bool { texts[reason] != nil }

    /// The combined text, in a fixed order; nil with no reason.
    var text: String? {
        let parts = Reason.allCases.compactMap { texts[$0] }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }
}

/// One process that holds a suspend (keyed by its pid, ruling 13), and the watch on its exit.
struct Suspender: Sendable {
    var reason: String
    var watch: ProcessExitWatch?
}

// MARK: - Requests (Task 16)

extension ServiceCore {
    /// Waits out a suspend or resume in progress.
    func settle() async {
        while let current = transition {
            await current.value
            if transition == current { transition = nil }
        }
    }

    /// `work` after any suspend or resume in progress, and before the next one starts: they never interleave.
    func serialized<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        await settle()
        let task = Task { await work() }
        let marker = Task { _ = await task.value }
        transition = marker
        let value = await task.value
        if transition == marker { transition = nil }
        return value
    }

    /// The engine held with the current reasons (`ServiceHolds`), from its next tick.
    func applyHold() async {
        await orchestrator?.setServiceHold(holds.text)
    }

    /// `Suspend` (ruling 13): from the connecting process only (`holderPid` is the peer read at `Hello`); stacked, one entry per
    /// holder. The first one quits the engine as Quit does, closes the Store and releases `EngineLock`.
    func suspend(_ envelope: Envelope, greeted: ServiceConnection.Greeted) async -> Envelope {
        let request: Suspend
        do { request = try envelope.decodeStrict(Suspend.self) } catch { return IPCServer.refusal(to: envelope, .refused("malformed request")) }
        guard request.holderPid == greeted.peer.pid else {
            return IPCServer.refusal(to: envelope, .refused("a suspend names the process that sends it"))
        }
        let refusal: WireError? = await serialized {
            await self.enterSuspend(pid: request.holderPid, start: greeted.start, reason: request.reason)
        }
        if let refusal { return IPCServer.refusal(to: envelope, refusal) }
        return Self.answer(to: envelope, Ack())
    }

    func enterSuspend(pid: Int32, start: Double, reason: String) async -> WireError? {
        switch machine.state {
        case .starting, .doctoring, .recovering:
            // A start in progress settles first (running, or a state with no engine).
            _ = await awaitState { state in
                switch state {
                case .starting, .doctoring, .recovering: false
                default: true
                }
            }
        default:
            break
        }
        switch machine.state {
        case .suspended:
            addSuspender(pid: pid, start: start, reason: reason)
            return nil
        case .running:
            addSuspender(pid: pid, start: start, reason: reason)
            holds.set(.suspended, Self.suspendText(reason: reason, pid: pid))
            await applyHold()
            await quitEngine()
            guard !stopping else { return .refused("the engine is stopping") }
            move(.suspended(reason: reason))
            log.write("suspended", ["pid": .int(Int64(pid))])
            return nil
        case .failed, .crashLoop, .waitingForLock:
            return nil   // no engine holds the lock here (ruling 12 acknowledges these before this handler)
        case .draining:
            return .refused("the engine is restarting for an update; try again in a moment")
        case .stopping, .stopped:
            return .refused("the engine is stopping")
        case .starting, .doctoring, .recovering:
            return .refused("the engine is starting; try again in a moment")
        }
    }

    static func suspendText(reason: String, pid: Int32) -> String { "suspended for \(reason) (pid \(pid))" }

    /// The suspend entry for `pid`, with the watch on its exit: `kqueue NOTE_EXIT` armed first, then the pid's start time
    /// compared with the `Hello`'s (`ESRCH`, or another start: the holder is gone).
    func addSuspender(pid: Int32, start: Double, reason: String) {
        guard suspenders[pid] == nil else { return }
        let watch = ProcessExitWatch(pid: pid, start: start) { [weak self] in
            guard let self else { return }
            Task { await self.holderExited(pid) }
        }
        suspenders[pid] = Suspender(reason: reason, watch: watch)
        suspendOrder.append(pid)
    }

    /// The engine's bounded quit (today's Quit), then the Store closed and `EngineLock` released.
    func quitEngine() async {
        if let task = engineTask {
            task.cancel()
            let returned = await Self.waitBounded(task, timeout: config.stopTimeout, awake: deps.awake)
            if !returned, let store {
                let killed = EngineShutdown.killEngineProcesses(store: store, paths: paths)
                log.write("stop bound passed", ["groups": .int(Int64(killed.groups.terminated.count))])
            }
        }
        engineTask = nil
        if let store {
            do { try store.close() } catch { log.write("store close failed", ["error": .error(error)]) }
        }
        closeEngine()
    }

    /// `Resume`: only a process that holds a suspend may end it (its own). With no suspend standing and the engine not
    /// suspended, there is nothing to end: acknowledged.
    func resume(_ envelope: Envelope, peer: PeerIdentity) async -> Envelope {
        let refusal: WireError? = await serialized {
            await self.endSuspend(pid: peer.pid, why: "resumed")
        }
        if let refusal { return IPCServer.refusal(to: envelope, refusal) }
        return Self.answer(to: envelope, Ack())
    }

    func endSuspend(pid: Int32, why: StaticString) async -> WireError? {
        guard let entry = suspenders.removeValue(forKey: pid) else {
            if case .suspended = machine.state {
                return .refused("only the process that suspended the engine can resume it")
            }
            return nil
        }
        entry.watch?.cancel()
        suspendOrder.removeAll { $0 == pid }
        log.write(why, ["pid": .int(Int64(pid))])
        if let next = suspendOrder.first, let other = suspenders[next] {
            holds.set(.suspended, Self.suspendText(reason: other.reason, pid: next))
        } else if case .suspended = machine.state {
            beginResume()
        } else {
            holds.clear(.suspended)
            await applyHold()
        }
        return nil
    }

    /// A holder's exit (`ProcessExitWatch`): its suspend ends as a `Resume` would.
    func holderExited(_ pid: Int32) async {
        _ = await serialized { await self.endSuspend(pid: pid, why: "suspender exited") }
    }

    /// After the last suspend: the lock re-taken (or `waitingForLock`, retried on the backoff and on the holder's exit), then
    /// the Store reopened under it (`migrations: .apply`) and crash recovery, as a start does from step 5.
    func beginResume() {
        holds.clear(.suspended)
        guard startTask == nil, !stopping else { return }
        startTask = Task {
            await self.resumeEngine()
            self.startFinished()
        }
    }

    func resumeEngine() async {
        guard let tools else {
            enterFailed("the engine's tools are not known; run Recheck")
            return
        }
        guard await takeEngineLock() else { return }
        await openEngine(tools: tools)
    }

    /// The status lines for the service's holds.
    func holdLines() -> [HoldLine] {
        var lines: [HoldLine] = suspendOrder.compactMap { pid in
            suspenders[pid].map { HoldLine(kind: "suspend", detail: Self.suspendText(reason: $0.reason, pid: pid)) }
        }
        if let left = leaseRemainingSeconds() {
            lines.append(HoldLine(kind: "update", detail: "update waiting (\(left) s of the lease left)"))
        }
        if holds.has(.upgradePending) { lines.append(HoldLine(kind: "upgrade", detail: "upgrade pending")) }
        return lines
    }
}
