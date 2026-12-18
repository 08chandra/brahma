import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 1: the startup sweep removes only this checkout's dead roots (its `.owner` marker), so a second worktree's
/// test run never deletes the first's scratch.
@Suite(.scratch) struct ScratchSweepTests {
    /// Four pids with no process now.
    private func deadPids() throws -> [Int32] {
        let pids = Array((90_000...99_990).reversed().lazy.map { Int32($0) }.filter { Scratch.isDead($0) }.prefix(4))
        try #require(pids.count == 4)
        return pids
    }

    @Test func foreignCheckoutRootsUntouched() throws {
        let base = try tempDir()
        let dead = try deadPids()
        func root(_ name: String, owner: String?) throws -> URL {
            let url = base.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let owner { try Data(owner.utf8).write(to: url.appending(path: Scratch.ownerMarker)) }
            return url
        }
        // Another checkout that still exists (it has a Package.swift).
        let other = base.appending(path: "other-checkout", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data().write(to: other.appending(path: "Package.swift"))
        let mine = try root("brahma-test-\(dead[0])", owner: Scratch.checkout)
        _ = try root("brahma-test-\(dead[1])", owner: other.path)                         // another live checkout's: left
        _ = try root("brahma-test-1", owner: Scratch.checkout)                           // launchd: never dead
        let unmarked = try root("brahma-test-\(dead[2])", owner: nil)                    // no marker, no test process: swept
        let vanished = try root("brahma-test-\(dead[3])", owner: base.appending(path: "removed-worktree").path)
        _ = try root("brahma-test-\(getppid())", owner: nil)                            // no marker, but the pid runs: see below
        let swept = Scratch.deadRoots(in: base, prefix: "brahma-test-").map(\.lastPathComponent).sorted()
        var expected = [mine.lastPathComponent, unmarked.lastPathComponent]
        expected.append(vanished.lastPathComponent)                                     // a dead pid: never a test process
        if !Scratch.isTestProcess(getppid()) { expected.append("brahma-test-\(getppid())") }
        #expect(swept == expected.sorted())
        // This process is a test process; a dead pid is not.
        #expect(Scratch.isTestProcess(getpid()))
        #expect(!Scratch.isTestProcess(dead[0]))
    }

    @Test func rootsCarryTheirCheckout() throws {
        _ = Scratch.root
        let marker = Scratch.root.deletingLastPathComponent().appending(path: Scratch.ownerMarker)
        #expect(try String(contentsOf: marker, encoding: .utf8) == Scratch.checkout)
        #expect(FileManager.default.fileExists(atPath: URL(fileURLWithPath: Scratch.checkout).appending(path: "Package.swift").path))
    }
}
