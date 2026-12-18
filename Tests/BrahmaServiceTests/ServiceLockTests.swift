import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// `service.lock` (spec §6.4.3, ruling 16): one service per data home; the socket is replaced only by its holder.
@Suite(.scratch, .processTier, .timeLimit(.minutes(2)))
struct ServiceLockTests {
    @Test func secondServeExitsZero() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let second = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await second.run() == 0)
        #expect(await second.state == .starting, "the second never started anything")
        let client = h.client()
        #expect(try await client.status().pid == getpid())
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// SVC-6 review 3: a client's shared lock (its "does a service run?" check) is not a service: a starting service waits it
    /// out, and if it stays, exits non-zero (launchd starts it again) instead of 0 "already running".
    @Test func sharedHolderIsNotAService() async throws {
        let h = try ServiceHarness()
        let fd = try Self.sharedLock(h.paths)
        defer { close(fd) }
        let service = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == ServiceCore.lockContendedExitCode)
        #expect(await service.state == .starting, "nothing was started")
    }

    @Test func briefSharedHolderIsWaitedOut() async throws {
        let h = try ServiceHarness()
        let fd = try Self.sharedLock(h.paths)
        let release = Thread {
            Thread.sleep(forTimeInterval: 0.15)
            close(fd)
        }
        release.start()
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// `service.lock` made as the service makes it, held shared as a client's check holds it.
    static func sharedLock(_ paths: BrahmaPaths) throws -> Int32 {
        _ = try ServiceLock.runDirectory(paths)
        let fd = open(paths.serviceLock.path, O_RDWR | O_CREAT, 0o600)
        try #require(fd >= 0)
        try #require(flock(fd, LOCK_SH | LOCK_NB) == 0)
        return fd
    }

    @Test func staleSocketReplacedOnlyUnderLock() async throws {
        let h = try ServiceHarness()
        // A stale socket left by a dead service: bound, then nobody listens.
        _ = try ServiceLock.runDirectory(h.paths)
        let socket = h.paths.serviceSocket
        close(try LocalSocket.listen(runDir: socket.deletingLastPathComponent().path, name: socket.lastPathComponent))
        let stale = try inode(socket)
        h.start()
        try await h.waitFor { $0 == .running }
        let live = try inode(socket)
        #expect(live != stale, "the holder of service.lock replaced the stale socket")
        // A second service, refused by the lock, leaves the live socket alone.
        let second = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await second.run() == 0)
        #expect(try inode(socket) == live)
        let client = h.client()
        #expect(try await client.status().state == .running)
        await client.close()
        #expect(try await h.stop() == 0)
    }

    @Test func lockRecordsPidAndStart() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let record = try #require(ServiceLockRecord.read(h.paths))
        let me = try #require(ProcessTable.entry(getpid()))
        #expect(record == ServiceLockRecord(pid: getpid(), startTime: me.start))
        let mode = try #require(FileManager.default.attributesOfItem(atPath: h.paths.serviceLock.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        #expect(try await h.stop() == 0)
    }

    /// SVC-4 fix-check (Task 15 constraint): the record is written in place through the locked descriptor (`ftruncate` +
    /// `pwrite`), never by a replace or rename: a new inode is one nobody locks, and every client would refuse it
    /// (`ServiceLockRecord.live`). A stale record left by a dead service is overwritten on the same inode, and the live check
    /// passes while the service holds it.
    @Test func lockRecordWrittenInPlace() async throws {
        let h = try ServiceHarness()
        _ = try ServiceLock.runDirectory(h.paths)
        try ServiceLockRecord(pid: 99_999, startTime: 12_345).encoded().write(to: h.paths.serviceLock)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: h.paths.serviceLock.path)
        let before = try inode(h.paths.serviceLock)
        #expect(ServiceLockRecord.live(h.paths) == nil, "a stale record is not live")
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(try inode(h.paths.serviceLock) == before, "the same inode, the one the service locks")
        let me = try #require(ProcessTable.entry(getpid()))
        #expect(ServiceLockRecord.live(h.paths) == ServiceLockRecord(pid: getpid(), startTime: me.start))
        #expect(try await h.stop() == 0)
        // By construction: the lock's writer has no replace or rename.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/BrahmaService/ServiceLocks.swift"), encoding: .utf8)
        #expect(!source.contains("replaceFile(") && !source.contains("renameFile(") && !source.contains("rename("))
        #expect(source.contains("ftruncate(fd, 0)") && source.contains("pwrite(fd,"))
    }

    private func inode(_ url: URL) throws -> UInt64 {
        try #require((FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.uint64Value)
    }
}
