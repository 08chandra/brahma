import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 4: `WALShipper.reapStale` on a fake process table (`ProcessInspecting`): what it signals, in what order, after
/// which wait, and what it never touches. The real-process scenario is `BackupTargetProcessTests.stalePidHandled`.
@Suite(.scratch) struct WALReapTests {
    /// One fake process, a manual awake clock that moves only when the reap pauses, and a record of every signal.
    final class FakeProcesses: ProcessInspecting, @unchecked Sendable {
        let lock = NSLock()
        var pid: pid_t = 4242
        var alive = true
        var argv: [String]?
        var uid = getuid()
        var start: Double = 1_700_000_000
        var now: TimeInterval = 50
        var diesOnTerm = false
        /// The argv after TERM (a pid reused by another program between the checks).
        var argvAfterTerm: [String]??
        var log: [String] = []

        func arguments(of pid: pid_t) -> [String]? {
            lock.withLock { pid == self.pid && alive ? argv : nil }
        }
        func isAlive(_ pid: pid_t) -> Bool { lock.withLock { pid == self.pid && alive } }
        func signal(_ pid: pid_t, _ sig: Int32) -> Bool {
            lock.withLock {
                log.append("\(sig == SIGTERM ? "TERM" : sig == SIGKILL ? "KILL" : "\(sig)")@\(now)")
                if sig == SIGKILL || (sig == SIGTERM && diesOnTerm) { alive = false }
                if sig == SIGTERM, let after = argvAfterTerm { argv = after }
                return true
            }
        }
        func lookup(_ pid: pid_t) -> ProcessTable.Lookup {
            lock.withLock {
                guard pid == self.pid, alive else { return .absent }
                return .found(ProcessEntry(pid: pid, ppid: 1, pgid: pid, uid: uid, start: start, isZombie: false))
            }
        }
        func uptime() -> TimeInterval { lock.withLock { now } }
        func pause(_ seconds: TimeInterval) { lock.withLock { now += seconds; log.append("pause") } }
        var signals: [String] { lock.withLock { log.filter { $0 != "pause" } } }
        var pauses: Int { lock.withLock { log.filter { $0 == "pause" }.count } }
    }

    struct Env {
        let paths: BrahmaPaths
        let processes = FakeProcesses()
        init() throws {
            paths = ownerPaths(try tempDir())
            try BrahmaPaths.ensurePrivateDirectory(paths.runDir)
            processes.argv = ["/usr/local/bin/litestream"] + WALShipping.replicateArguments(paths: paths)
        }
        func record(_ text: String) throws { try Data(text.utf8).write(to: WALShipper.pidFile(paths: paths)) }
        func record(start: Double?) throws {
            try record("\(processes.pid)\n\(WALShipping.configURL(paths: paths).path)\n" + (start.map { "\($0)\n" } ?? ""))
        }
        var recordExists: Bool { FileManager.default.fileExists(atPath: WALShipper.pidFile(paths: paths).path) }
        func reap(grace: TimeInterval = 0.5) -> WALShipper.StaleOutcome {
            WALShipper.reapStale(paths: paths, grace: grace, processes: processes)
        }
    }

    @Test func staleLitestreamGetsTermThenKill() throws {
        let e = try Env()
        try e.record(start: e.processes.start)
        let outcome = e.reap(grace: 0.5)
        #expect(outcome == .stopped(e.processes.pid))
        let signals = e.processes.signals
        #expect(signals.count == 2 && signals.first == "TERM@50.0" && signals.last?.hasPrefix("KILL@") == true, "\(signals)")
        // KILL only once the grace is over on the reap's own clock (the pauses are the grace).
        let killedAt = Double(signals.last?.split(separator: "@").last ?? "") ?? 0
        #expect(killedAt >= 50.5 && killedAt < 50.6, "\(signals)")
        #expect(e.processes.pauses >= 50)
        #expect(!e.recordExists)
    }

    @Test func termWithinGraceIsEnough() throws {
        let e = try Env()
        e.processes.diesOnTerm = true
        try e.record(start: e.processes.start)
        #expect(e.reap() == .stopped(e.processes.pid))
        #expect(e.processes.signals == ["TERM@50.0"])
    }

    @Test func unrelatedPidNeverSignalled() throws {
        let e = try Env()
        e.processes.argv = ["/bin/sleep", "600"]
        try e.record(start: e.processes.start)
        #expect(e.reap() == .leftAlone(e.processes.pid))
        #expect(e.processes.signals.isEmpty)
        // Litestream, but for another config: the same.
        let other = try Env()
        other.processes.argv = ["/usr/local/bin/litestream", "replicate", "-config", "/elsewhere/litestream.yml"]
        try other.record(start: other.processes.start)
        #expect(other.reap() == .leftAlone(other.processes.pid))
        #expect(other.processes.signals.isEmpty)
        // Another user's process: left alone.
        let foreign = try Env()
        foreign.processes.uid = getuid() &+ 1
        try foreign.record(start: foreign.processes.start)
        #expect(foreign.reap() == .leftAlone(foreign.processes.pid))
        #expect(foreign.processes.signals.isEmpty)
        // No start time, or another one: unproven, never signalled.
        let unproven = try Env()
        try unproven.record(start: nil)
        #expect(unproven.reap() == .unprovenLive(unproven.processes.pid, .missing))
        let mismatched = try Env()
        try mismatched.record(start: mismatched.processes.start + 1)
        #expect(mismatched.reap() == .unprovenLive(mismatched.processes.pid, .mismatched))
        #expect(unproven.processes.signals.isEmpty && mismatched.processes.signals.isEmpty)
    }

    @Test func unreadablePidFileRemoved() throws {
        let e = try Env()
        try e.record("not a pid\n")
        #expect(e.reap() == .removedUnreadable)
        #expect(!e.recordExists)
        #expect(e.processes.signals.isEmpty)
        // An argv that never reads for a live process: kept record, nothing signalled, after the patience on the fake clock.
        let blind = try Env()
        blind.processes.argv = nil
        try blind.record(start: blind.processes.start)
        #expect(blind.reap() == .argvUnreadable(blind.processes.pid))
        #expect(blind.recordExists)
        #expect(blind.processes.signals.isEmpty)
        #expect(blind.processes.uptime() >= 50 + ProcessArguments.patience)
    }

    @Test func argvChangedBetweenChecksNotKilled() throws {
        let e = try Env()
        e.processes.argvAfterTerm = .some(["/bin/sleep", "600"])
        try e.record(start: e.processes.start)
        #expect(e.reap() == .stopped(e.processes.pid))
        #expect(e.processes.signals == ["TERM@50.0"], "no KILL for a pid whose argv is no longer this litestream")
        #expect(e.processes.isAlive(e.processes.pid))
    }
}
