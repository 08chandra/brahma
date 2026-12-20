import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
import BrahmaSafety

/// A turn that keeps the database open the way a real one does (its `brahma mcp` holds a connection): each run starts a
/// child of this process (the service's, in these tests) with the database open, and ends it when the engine stops the turn.
final class OpenerRunner: TurnRunning, @unchecked Sendable {
    private let database: URL
    private let lock = NSLock()
    private var children: [Process] = []
    /// How long a child keeps the database open after its turn was stopped (0: it ends with the turn).
    private let linger: TimeInterval
    init(database: URL, linger: TimeInterval = 0) {
        self.database = database
        self.linger = linger
    }

    var pids: [Int32] { lock.withLock { children.filter(\.isRunning).map(\.processIdentifier) } }

    func waitForTurnProcesses(agentId: String, records: URL) async throws -> TurnLeftovers { TurnLeftovers() }
    func waitForChildren() async {}

    func run(_ request: TurnRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let database = self.database
        return AsyncThrowingStream { continuation in
            // `sleep` with the database on descriptor 3: listed by lsof as an opener, a child of the service's process.
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", "exec 3<\"$1\"; exec /bin/sleep 600", "sh", database.path]
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            do { try child.run() } catch {
                continuation.finish(throwing: error)
                return
            }
            self.lock.withLock { self.children.append(child) }
            continuation.yield(.initialized(sessionId: request.agent.sessionId, model: "stub"))
            let linger = self.linger
            continuation.onTermination = { _ in
                guard linger > 0 else {
                    child.terminate()
                    child.waitUntilExit()
                    return
                }
                // The turn is over for the engine; its process takes a moment more to go (a `brahma mcp` closing).
                DispatchQueue.global().asyncAfter(deadline: .now() + linger) { child.terminate() }  // scope-escape: ends the child later; makes no scratch dirs
            }
        }
    }

    func endAll() {
        for child in lock.withLock({ children }) where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
    }
}

/// Final review F2: a restore while the engine service runs a turn. The turn's own process has the database open (as
/// `brahma mcp` does); on main the app stopped its engine before it planned, so this never refused.
@Suite(.scratch, .processTier, .serialized, .timeLimit(.minutes(4)))
struct RestoreUnderServiceTests {
    static func probe(_ paths: BrahmaPaths) -> EngineLockProbe {
        EngineSuspension.probe(paths: paths, timeout: .seconds(2), checkInProcess: false)
    }

    /// The plan leaves the engine's own openers to the suspension (and says so in words, never as a pid); the restore then
    /// stops the turn and goes through; the engine comes back on the restored database.
    @Test func restoreGoesThroughWhileATurnRuns() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        let runner = OpenerRunner(database: h.paths.database)
        defer { runner.endAll() }
        let snapshot = try BackupService(paths: h.paths, writer: h.store.writer).snapshot(reason: .manual)
        var deps = h.deps()
        let home = h.paths
        deps.makeOrchestrator = { store, tools, hold in
            Orchestrator(store: store, runner: runner, paths: home, mcpExecutable: tools.mcpExecutable, claudePath: tools.claudePath,
                         vault: MemoryVault(), ownerPresence: .present, initialServiceHold: hold)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        try await eventually { try h.store.lastTurn(agentId: ceo.id) != nil && !runner.pids.isEmpty }
        let turn = try #require(runner.pids.first)
        try await eventually { try DBOpeners.pids(of: h.paths.database).contains(turn) }

        let paths = h.paths
        let (plan, outcome): (RestorePlan, RestoreOutcome) = try await onOwnThread {
            let backups = BackupService(paths: paths)
            let plan = try backups.planRestore(snapshot: snapshot, date: nil, probe: Self.probe)
            return (plan, try backups.restore(plan))
        }
        #expect(plan.underService)
        #expect(plan.engineOpeners.contains(turn), "the turn's process is the engine's own: \(plan.engineOpeners)")
        let notice = try #require(plan.engineNotice)
        #expect(notice.contains("running turns will be stopped") && !notice.contains("pid"))
        #expect(outcome.previousCopy != nil)
        let stillOpen = try DBOpeners.pids(of: paths.database).contains(turn)
        #expect(!stillOpen, "the suspension stopped the turn")
        try await h.waitFor { $0 == .running }
        let restored = try Store(path: paths.database.path, migrations: .apply)
        #expect(try restored.engineStopped()?.by == "restore")
        try restored.close()
        #expect(try await h.stop() == 0)
    }

    /// A turn's process that takes a moment to go after the engine stopped the turn (review: the grace loop's mutation
    /// survived): the check inside the suspension waits for it within `openersGrace`, and the restore goes through.
    @Test func aTurnProcessThatGoesAMomentLaterIsWaitedFor() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        let runner = OpenerRunner(database: h.paths.database, linger: 1.5)
        defer { runner.endAll() }
        let snapshot = try BackupService(paths: h.paths, writer: h.store.writer).snapshot(reason: .manual)
        var deps = h.deps()
        let home = h.paths
        deps.makeOrchestrator = { store, tools, hold in
            Orchestrator(store: store, runner: runner, paths: home, mcpExecutable: tools.mcpExecutable, claudePath: tools.claudePath,
                         vault: MemoryVault(), ownerPresence: .present, initialServiceHold: hold)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        try await eventually { try h.store.lastTurn(agentId: ceo.id) != nil && !runner.pids.isEmpty }
        let turn = try #require(runner.pids.first)
        try await eventually { try DBOpeners.pids(of: h.paths.database).contains(turn) }
        let paths = h.paths
        let begun = AwakeTime.uptime()
        let outcome: RestoreOutcome = try await onOwnThread {
            var backups = BackupService(paths: paths)
            backups.openersGrace = 30
            return try backups.restore(try backups.planRestore(snapshot: snapshot, date: nil, probe: Self.probe))
        }
        #expect(outcome.previousCopy != nil)
        #expect(AwakeTime.uptime() - begun >= 1.0, "the restore waited for the turn's process to go")
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// A process that is not the engine's (not the service, not one of its descendants) with the database open is still
    /// refused when the plan is made, named, before the engine is suspended or anything is changed.
    @Test func aForeignOpenerIsStillRefusedByNameBeforeAnythingChanges() async throws {
        let h = try ServiceHarness()
        let snapshot = try BackupService(paths: h.paths, writer: h.store.writer).snapshot(reason: .manual)
        h.start()
        try await h.waitFor { $0 == .running }
        // Not a descendant: started by a shell that exits at once, so its parent is launchd.
        let launcher = Process(), out = Pipe()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", "(exec 3<\"$1\"; exec /bin/sleep 600) >/dev/null 2>&1 & echo $!", "sh", h.paths.database.path]
        launcher.standardOutput = out
        try launcher.run()
        launcher.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let foreign = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), "\(text)")
        defer { kill(foreign, SIGKILL) }
        try await eventually { try DBOpeners.pids(of: h.paths.database).contains(foreign) && ProcessTable.entry(foreign)?.ppid == 1 }
        #expect(DBOpeners.engineOwn([foreign], service: getpid()).isEmpty)

        let paths = h.paths
        let before = try Data(contentsOf: paths.database)
        let refusal: RestoreError? = try await onOwnThread {
            do {
                _ = try BackupService(paths: paths).planRestore(snapshot: snapshot, date: nil, probe: Self.probe)
                return nil
            } catch { return error as? RestoreError }
        }
        #expect(refusal == .dbOpenElsewhere([foreign]))
        let said = refusal.map { "\($0)" } ?? ""
        #expect(said.contains("pid \(foreign) (sleep)"), "named: \(said)")
        #expect(await h.service.state == .running, "nothing was suspended")
        #expect(try Data(contentsOf: paths.database) == before)

        // And one that opens it after the plan is refused by the check inside the suspension; the engine resumes.
        kill(foreign, SIGKILL)
        try await eventually { try !DBOpeners.pids(of: paths.database).contains(foreign) }
        let late: RestoreError? = try await onOwnThread {
            do {
                var backups = BackupService(paths: paths)
                backups.openersGrace = 1
                let plan = try backups.planRestore(snapshot: snapshot, date: nil, probe: Self.probe)
                let second = Process()
                second.executableURL = URL(fileURLWithPath: "/bin/sh")
                second.arguments = ["-c", "exec 3<\"$1\"; exec /bin/sleep 600", "sh", paths.database.path]
                try second.run()
                defer { second.terminate(); second.waitUntilExit() }
                while !(try DBOpeners.pids(of: paths.database).contains(second.processIdentifier)) { Thread.sleep(forTimeInterval: 0.05) }
                _ = try backups.restore(plan)
                return nil
            } catch { return error as? RestoreError }
        }
        guard case .dbOpenElsewhere? = late else { Issue.record("\(String(describing: late))"); return }
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }
}
