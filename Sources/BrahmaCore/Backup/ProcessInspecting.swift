import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// What WAL shipping's stale-litestream reap reads about, and does to, another process (Plan P Task 4): its argv, whether it
/// lives, its process-table row, a signal, and the awake clock and pause the reap waits on. `SystemProcesses` is the real
/// machine; tests give a fake, so the TERM, grace, KILL order is checked without a real process or a real wait.
public protocol ProcessInspecting: Sendable {
    /// One raw argv read (`ProcessArguments.once`): nil for a gone process, another user's, or a failed read.
    func arguments(of pid: pid_t) -> [String]?
    /// Whether `pid` names a process now (`kill(pid, 0)` succeeds, or is refused for another user's).
    func isAlive(_ pid: pid_t) -> Bool
    /// Sends `sig` to `pid`; false when it could not be sent.
    @discardableResult func signal(_ pid: pid_t, _ sig: Int32) -> Bool
    /// The process-table row of `pid` (`ProcessTable.lookup`).
    func lookup(_ pid: pid_t) -> ProcessTable.Lookup
    /// Awake seconds (`AwakeTime.uptime`).
    func uptime() -> TimeInterval
    /// Waits `seconds` (a poll step).
    func pause(_ seconds: TimeInterval)
}

extension ProcessInspecting {
    func entry(_ pid: pid_t) -> ProcessEntry? {
        if case .found(let e) = lookup(pid) { return e }
        return nil
    }
}

/// The real machine: today's `ProcessArguments.once`, `kill(pid, 0)`, `kill`, `ProcessTable.lookup`, `AwakeTime.uptime` and a
/// thread sleep. `arguments` replaces only the argv read (`WALShipper.init(argvProbe:)`).
public struct SystemProcesses: ProcessInspecting {
    let argv: @Sendable (Int32) -> [String]?

    public init(arguments: (@Sendable (Int32) -> [String]?)? = nil) {
        argv = arguments ?? { ProcessArguments.once($0) }
    }

    public func arguments(of pid: pid_t) -> [String]? { argv(pid) }
    public func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
    @discardableResult public func signal(_ pid: pid_t, _ sig: Int32) -> Bool { kill(pid, sig) == 0 }
    public func lookup(_ pid: pid_t) -> ProcessTable.Lookup { ProcessTable.lookup(pid) }
    public func uptime() -> TimeInterval { AwakeTime.uptime() }
    public func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
}
