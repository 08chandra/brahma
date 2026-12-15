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

/// Plan P Task 3: the preview stop on a real process group (process tier). The unit sibling is
/// `PreviewStopLogicTests.stopTerminatesThenKills` (the TERM, grace, KILL order on a manual clock).
@Suite(.scratch, .processTier) struct PreviewSupervisionProcessTests {
    /// The live (unreaped, non-zombie) members of group `pgid`, from the process table.
    static func members(of pgid: Int32) -> [Int32]? {
        ProcessTable.snapshot()?.filter { $0.pgid == pgid && !$0.isZombie }.map(\.pid)
    }

    @Test func stopKillsProcessGroup() async throws {
        let dir = try tempDir()
        let sandbox = FakeSandbox()
        let log = dir.appending(path: "logs/web.log")
        let pidsFile = dir.appending(path: "pids")
        let command = "sleep 300 & echo $! >> pids; sleep 300 & echo $! >> pids; wait"
        let process = try sandbox.spawn(command: command, cwd: dir, environment: ["PATH": "/bin:/usr/bin"],
                                        logURL: log, policy: PreviewSupervisionTests.policy)
        let pgid = process.pid
        // The children announce themselves: no `ps`, no fixed sleep.
        func children() -> [Int32] {
            ((try? String(contentsOf: pidsFile, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int32($0) }
        }
        #expect(await PreviewSupervisionTests.waitUntil(.seconds(30)) { children().count == 2 }, "both sleeps started")
        let kids = children()
        let before = try #require(Self.members(of: pgid))
        #expect(Set(kids).isSubset(of: Set(before)), "the sleeps are in the leader's group: \(kids) vs \(before)")
        #expect(before.count >= 3, "the shell and its two sleeps: \(before)")
        #expect(process.isAlive() && process.exitStatus() == nil)
        let started = AwakeTime.now
        await process.terminate(grace: WebAdapter.stopGrace)
        // A hang bound only (the stop's own order is `PreviewStopLogicTests`): the group is gone once `terminate` returned.
        #expect(AwakeTime.now - started < .seconds(60))
        #expect(await PreviewSupervisionTests.waitUntil(.seconds(6)) { Self.members(of: pgid)?.isEmpty == true }, "no process is left in the group")
        for kid in kids { #expect(ProcessTable.lookup(kid) == .absent || ProcessTable.entry(kid)?.isZombie == true, "\(kid) outlived the stop") }
        #expect(!process.isAlive())
        #expect(process.exitStatus() != nil)
        // FakeSandbox recorded the spawn as it was asked.
        let calls = sandbox.calls
        #expect(calls.count == 1 && calls[0].kind == .spawn && calls[0].command == command)
        try #require(calls.count > 0)
        #expect(calls[0].cwd == dir && calls[0].output == log && calls[0].policy == PreviewSupervisionTests.policy)
    }
}
