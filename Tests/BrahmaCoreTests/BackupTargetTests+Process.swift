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

/// Plan P Task 4: the stale-litestream scenario with real processes (process tier). The unit siblings are `WALReapTests`
/// (the TERM, grace, KILL order and every left-alone case on a fake process table).
@Suite(.scratch, .processTier) struct BackupTargetProcessTests {
    private let base = BackupTargetTests()

    /// What the shipper logged (`note:`), shown when an expectation fails.
    final class NoteLines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    @Test func stalePidHandled() async throws {
        let env = try BackupEnv()
        // Both children must stay alive until the test itself ends them, however slow the suite runs (a child that ended by
        // itself would make "killed" and "never killed" pass or fail by timing).
        // Each fake marks `ready-<its pid>` from inside the script: argv already reads as litestream while macOS's /bin/sh
        // launcher is still exec'ing bash, and KERN_PROCARGS2 fails during that exec; the scenario starts after it.
        let marks = try tempDir()
        let (_, tools) = try base.fakeBin(["litestream": "touch '\(marks.path)/ready-'$$\n" + BackupTargetTests.longLoop])
        let litestream = try #require(tools.litestream)
        func ran(_ child: OutsideChild) -> Bool { FileManager.default.fileExists(atPath: marks.appending(path: "ready-\(child.pid)").path) }
        try BrahmaPaths.ensurePrivateDirectory(env.paths.runDir)
        /// The record this engine writes: pid, config, and the leader's start time (`start` nil: the two-line form of older engines).
        func writePID(_ pid: Int32, start: Double?) throws {
            let third = start.map { "\($0)\n" } ?? ""
            try Data("\(pid)\n\(WALShipping.configURL(paths: env.paths).path)\n\(third)".utf8).write(to: WALShipper.pidFile(paths: env.paths))
        }
        // A litestream for this config left behind by a crashed engine, recorded with its start time: killed before a new one
        // starts. Both children are `OutsideChild`ren, watched by pid: Foundation's `Process.isRunning` reported a long-dead
        // child as running here.
        let stale = try OutsideChild(executable: litestream, arguments: WALShipping.replicateArguments(paths: env.paths))
        defer { stale.end() }
        // The scenario needs a stale process that IS litestream for this config by the time the shipper looks: wait on that
        // event (its argv), not on time.
        let config = WALShipping.configURL(paths: env.paths).path
        try await base.waitUntil { ran(stale) }
        try #require(ProcessArguments.of(stale.pid).map { WALShipper.isLitestream($0, config: config) } == true)
        try writePID(stale.pid, start: try #require(ProcessTable.entry(stale.pid)?.start))
        // An unrelated process whose pid sits in the file is never killed.
        let unrelated = try OutsideChild(executable: "/bin/sleep", arguments: ["600"])
        defer { unrelated.end() }

        let lines = NoteLines()
        let first = WALShipper(executable: litestream, paths: env.paths, tools: tools, grace: 0.5, note: { lines.append($0) })
        first.start()
        try await base.waitUntil { !stale.isRunning }
        try #require(!stale.isRunning, "the stale litestream was left running; the shipper said: \(lines.all)")
        #expect(stale.endedBySignal == true, "the stale litestream was stopped, it did not just end")
        try await base.waitUntil { base.recordedPID(env.paths).map { $0 != stale.pid } ?? false }
        first.stop()

        // Task 9c fix round 2: a two-line record (no start time) is stale. A live litestream for this config behind it is not
        // signalled (nothing proves this engine started it), the record is removed, no second litestream is started, and the
        // owner is told (`onPaused`). The same for a record whose start time is not that process's.
        let unproven = try OutsideChild(executable: litestream, arguments: WALShipping.replicateArguments(paths: env.paths))
        defer { unproven.end() }
        try await base.waitUntil { ran(unproven) }
        for start in [nil, (try #require(ProcessTable.entry(unproven.pid)?.start)) - 7] as [Double?] {
            try writePID(unproven.pid, start: start)
            let paused = Paused()
            let shipper = WALShipper(executable: litestream, paths: env.paths, tools: tools, grace: 0.5, onPaused: { paused.set($0) })
            shipper.start()
            #expect(paused.reason == .foreign(pid: unproven.pid), "the owner is told which process holds WAL shipping (start \(start.map { "\($0)" } ?? "missing"))")
            #expect(!shipper.isSupervising, "no second litestream was started")
            #expect(unproven.isRunning && base.pidAlive(unproven.pid), "the unproven litestream was never signalled")
            #expect(!FileManager.default.fileExists(atPath: WALShipper.pidFile(paths: env.paths).path), "the stale record is gone")
            shipper.stop()
        }
        let notice = WALShipper.pausedNotice(.foreign(pid: unproven.pid))
        #expect(notice.title == "WAL shipping paused" && notice.body.contains("pid \(unproven.pid)") && notice.body.contains("relaunch Brahma"))
        #expect(!notice.body.contains("settings"))
        // The unproven litestream has been checked: it goes now, or it would block the launch below as foreign (the wait on
        // the new record then ran its whole 120 s).
        unproven.end()

        try await base.waitUntil { ProcessArguments.of(unrelated.pid)?.first == "/bin/sleep" }
        try writePID(unrelated.pid, start: nil)
        let second = WALShipper(executable: litestream, paths: env.paths, tools: tools, grace: 0.5)
        second.start()
        try await base.waitUntil { base.recordedPID(env.paths).map { $0 != unrelated.pid } ?? false }
        #expect(unrelated.isRunning && base.pidAlive(unrelated.pid))
        second.stop()
    }

}
