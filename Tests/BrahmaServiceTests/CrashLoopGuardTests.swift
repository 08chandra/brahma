import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// The crash-loop guard (spec §6.4.8): five unclean starts within ten minutes keep the next start in `crashLoop`.
@Suite(.scratch, .timeLimit(.minutes(1)))
struct CrashLoopGuardTests {
    func startsFile() throws -> URL { try tempDir().appending(path: "service-starts") }

    /// SVC-5 review fix 7: a file that cannot be read is no proof of health: looping (fail closed); `reset` clears it.
    @Test func unreadableFileCountsAsLooping() throws {
        let file = try startsFile()
        try Data("not json".utf8).write(to: file)
        #expect(CrashLoopGuard.isLooping(at: file, now: Date(timeIntervalSince1970: 1_000_000)))
        if case .unreadable = CrashLoopGuard.loopCheck(at: file, now: Date(timeIntervalSince1970: 1_000_000)) {} else {
            Issue.record("an unreadable file must read as unreadable")
        }
        try CrashLoopGuard.reset(at: file)
        #expect(!CrashLoopGuard.isLooping(at: file, now: Date(timeIntervalSince1970: 1_000_000)))
    }

    /// SVC-5 review fix 4: at most ten "request refused" lines a minute; the rest are counted into the next window's first.
    @Test func refusalLogIsRateLimited() {
        var limiter = RefusalLogLimiter()
        var written = 0, suppressed = 0
        for i in 0..<25 {
            switch limiter.admit(now: .milliseconds(i)) {
            case .write: written += 1
            case .suppress: suppressed += 1
            }
        }
        #expect(written == RefusalLogLimiter.perWindow && suppressed == 15)
        #expect(limiter.admit(now: .seconds(61)) == .write(suppressedBefore: 15), "the count goes with the next window's first line")
        #expect(limiter.admit(now: .seconds(62)) == .write(suppressedBefore: 0))
    }

    @Test func fiveUncleanStartsInTenMinutesLoop() throws {
        let file = try startsFile()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<5 { try CrashLoopGuard.record(start: t0 + Double(i) * 60, at: file) }
        #expect(!CrashLoopGuard.isLooping(at: file, now: t0 + 300), "five starts, this one among them: four crashes before it")
        try CrashLoopGuard.record(start: t0 + 360, at: file)
        #expect(CrashLoopGuard.isLooping(at: file, now: t0 + 360), "the sixth start, after five crashes in ten minutes")
    }

    @Test func cleanExitsDoNotCount() throws {
        let file = try startsFile()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<12 {
            try CrashLoopGuard.record(start: t0 + Double(i), at: file)
            try CrashLoopGuard.markClean(at: file)
        }
        try CrashLoopGuard.record(start: t0 + 20, at: file)
        #expect(!CrashLoopGuard.isLooping(at: file, now: t0 + 20))
        #expect(try CrashLoopGuard.read(file).count == CrashLoopGuard.keep, "only the newest starts are kept")
    }

    @Test func oldStartsExpire() throws {
        let file = try startsFile()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<6 { try CrashLoopGuard.record(start: t0 + Double(i), at: file) }
        #expect(CrashLoopGuard.isLooping(at: file, now: t0 + 10))
        #expect(!CrashLoopGuard.isLooping(at: file, now: t0 + 601), "the window is ten minutes of the injected clock")
    }

}

/// The crash-loop guard in a running service (in-process; process tier like the other service suites, so
/// `scripts/test.sh process` runs them).
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct CrashLoopServiceTests {
    /// An upgrade's exit 75 takes the shutdown path, which marks the start clean like an exit 0.
    @Test func upgradeExit75IsClean() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(try h.starts.last?.clean == false)
        await h.service.shutdown(exitCode: EngineServiceConfig.upgradeExitCode)
        #expect(await h.exitCode == 75)
        #expect(try h.starts.allSatisfy(\.clean))
    }

    /// A service that starts after five crashes stays in `crashLoop` (IPC up, no engine) until an owner-proved `Recheck`,
    /// which forgets the starts and takes the normal path.
    @Test func recheckResetsCrashLoop() async throws {
        let h = try ServiceHarness()
        _ = try ServiceLock.runDirectory(h.paths)
        let now = Date()
        try CrashLoopGuard.write((0..<5).map { CrashLoopGuard.Entry(pid: 99_999, start: now - Double($0) * 30, clean: false) },
                                 to: h.paths.serviceStarts)
        h.start()
        try await h.waitFor { $0 == .crashLoop }
        let client = h.client()
        #expect(try await client.status().state == .crashLoop)
        // Time alone does not clear it, nor does a request without the owner's proof.
        await #expect(throws: WireError.ownerProofRequired) { try await client.send(Recheck()) }
        #expect(await h.service.state == .crashLoop)
        _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        #expect(try h.starts.map(\.pid) == [getpid()], "the old starts are forgotten; this one counts again")
        await client.close()
        #expect(try await h.stop() == 0)
    }
}
