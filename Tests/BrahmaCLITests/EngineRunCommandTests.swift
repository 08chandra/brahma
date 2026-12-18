import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
import BrahmaCore

/// Plan R Task 17: `brahma engine run` (and its alias `brahma run`), the foreground engine, never runs beside this home's
/// engine service.
@Suite(.scratch, .processTier, .serialized) struct EngineRunCommandTests {
    /// A live `service.lock` (this test process holds its `flock`, and the record names it with its true start time) is a
    /// running service: both spellings refuse before anything opens the database, with the same output.
    @Test func refusesWhileServiceRuns() throws {
        let owner = try OwnerTestHome(short: true)
        let paths = ownerPaths(owner.url)
        let env = cliEnvironment(home: owner.url)
        let me = getpid()
        let start = try #require(ProcessTable.entry(me)?.start)
        try FileManager.default.createDirectory(at: paths.runDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the service's run dir is 0700
        try ServiceLockRecord(pid: me, startTime: start).encoded().write(to: paths.serviceLock)
        let fd = open(paths.serviceLock.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        try #require(ServiceLockRecord.live(paths)?.pid == me)
        let hadDatabase = FileManager.default.fileExists(atPath: paths.database.path)

        let engineRun = try runBrahma(["engine", "run", "--skip-doctor"], env: env)
        #expect(engineRun.status == 1)
        #expect(engineRun.stderr.contains("the engine service (pid \(me)) is running for this data home; stop it first with 'brahma engine stop'"),
                "\(engineRun.stderr)")
        #expect(engineRun.stdout.isEmpty, "\(engineRun.stdout)")
        let alias = try runBrahma(["run", "--skip-doctor"], env: env)
        #expect(alias.status == engineRun.status && alias.stdout == engineRun.stdout && alias.stderr == engineRun.stderr,
                "`brahma run` is `brahma engine run`")
        #expect(FileManager.default.fileExists(atPath: paths.database.path) == hadDatabase, "nothing opened the database")
        #expect(EngineLock.recordedHolder(paths: paths) == nil, "nothing took the engine lock")
    }
}
