import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 1: the startup sweep removes only this checkout's dead roots (its `.owner` marker), so a second worktree's
/// test run never deletes the first's scratch.
@Suite(.scratch) struct ScratchSweepTests {
    /// Three pids with no process now.
    private func deadPids() throws -> [Int32] {
        let pids = Array((90_000...99_990).reversed().lazy.map { Int32($0) }.filter { Scratch.isDead($0) }.prefix(3))
        try #require(pids.count == 3)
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
        let mine = try root("brahma-test-\(dead[0])", owner: Scratch.checkout)
        _ = try root("brahma-test-\(dead[1])", owner: "/Users/someone/other-checkout")
        _ = try root("brahma-test-1", owner: Scratch.checkout)                           // launchd: never dead
        let unmarkedFresh = try root("brahma-test-\(dead[2])", owner: nil)
        let swept = Scratch.deadRoots(in: base, prefix: "brahma-test-")
        #expect(swept.map(\.lastPathComponent) == [mine.lastPathComponent])
        // A root from before the marker goes once it is a day old.
        #expect(Scratch.deadRoots(in: base, prefix: "brahma-test-", now: Date(timeIntervalSinceNow: 2 * 86_400)).map(\.lastPathComponent).sorted()
                == [mine.lastPathComponent, unmarkedFresh.lastPathComponent].sorted())
    }

    @Test func rootsCarryTheirCheckout() throws {
        _ = Scratch.root
        let marker = Scratch.root.deletingLastPathComponent().appending(path: Scratch.ownerMarker)
        #expect(try String(contentsOf: marker, encoding: .utf8) == Scratch.checkout)
        #expect(FileManager.default.fileExists(atPath: URL(fileURLWithPath: Scratch.checkout).appending(path: "Package.swift").path))
    }
}
