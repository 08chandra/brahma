import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore

/// The service's lifecycle (Plan R Task 15): an in-process service on a short scratch home, a stub runner, an injected doctor.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)))
struct ServiceLifecycleTests {
    /// Acme with a ready ceo and an owner DM waiting for it.
    static func seed(_ h: ServiceHarness) throws -> (Company, Agent) {
        var acme = try h.store.createCompany(name: "Acme", goal: "Build", workspacesRoot: h.paths.workspaces)
        try h.store.updateSandbox(companyId: acme.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
        acme = try h.store.company(id: acme.id) ?? acme
        let ceo = try h.store.transition(agentId: try h.store.hire(companyId: acme.id, name: "ceo", role: "ceo", model: "sonnet").id, to: .ready)
        _ = try MessageRouter(store: h.store).sendDM(companyId: acme.id, from: .owner, to: "ceo", text: "hello")
        return (acme, ceo)
    }

    @Test func reachesRunningAndTicks() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try Self.seed(h)
        let runner = StubRunner(mode: .succeed)
        h.start(h.deps(runner: runner))
        try await h.waitFor { $0 == .running }
        let client = h.client()
        let status = try await client.status()
        #expect(status.state == .running)
        #expect(status.pid == getpid())
        #expect(status.doctor?.passed == 1)
        // The engine ticks: the ceo's waiting DM is turned into a turn.
        try await eventually { try h.store.lastTurn(agentId: ceo.id) != nil }
        try await eventually { runner.requestCount >= 1 }
        await client.close()
        #expect(try await h.stop() == 0)
        #expect(await h.service.state == .stopped)
    }

    /// No `claude` resolves at start (`ToolEnvironment.serviceTools`): the service stays up in `failed`, answering, with a
    /// message naming claude; never a crash loop.
    @Test func missingClaudeStaysUpFailed() async throws {
        let empty = try tempDir()
        let environment = ["PATH": empty.path, "BRAHMA_CLAUDE": empty.appending(path: "claude").path]
        let h = try ServiceHarness()
        var deps = h.deps()
        deps.tools = { ToolEnvironment.serviceTools(environment: environment, selfExecutable: "/opt/brahma/bin/brahma", forbiddenRoots: []) }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let client = h.client()
        let report = try await client.status()
        guard case .failed(let why) = report.state else {
            Issue.record("expected failed, got \(report.state)")
            return
        }
        #expect(why.contains("claude"), "\(why)")
        #expect(try h.starts.count <= 1, "no restarts")
        await client.close()
        #expect(try await h.stop() == 0)
    }

    @Test func doctorFailureReportsFailedThenRecheckRecovers() async throws {
        let h = try ServiceHarness()
        let calls = Counter()
        h.start(h.deps(doctor: { _ in calls.next() == 1 ? failingReport : passingReport }))
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        #expect(await h.service.state == .failed("Claude Code check failed: no result line. Run brahma doctor in Terminal for details."))
        // Failed is not a crash: the start is marked clean, and the engine lock was never taken.
        #expect(try h.starts.allSatisfy(\.clean))
        _ = try EngineLock.acquire(paths: h.paths)
        let client = h.client()
        #expect(try await client.status().state.isUnhealthy)
        _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        #expect(try h.starts.last?.clean == false, "the engine runs again: this start counts until an orderly exit")
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// The rows of the embedded engine's stop (`EngineHostTests.stopInterruptsTurnAndReturnsAgentReady`): the running turn
    /// is interrupted and recorded, the agent is ready again, and its inbox keeps the message.
    @Test func shutdownNowInterruptsLikeQuit() async throws {
        let h = try ServiceHarness()
        let (_, ceo) = try Self.seed(h)
        h.start(h.deps(runner: StubRunner(mode: .hangUntilCancelled)))
        try await eventually { try h.store.agent(id: ceo.id)?.state == .running }
        #expect(try await h.stop() == 0)
        #expect(await h.service.state == .stopped)
        #expect(try h.store.agent(id: ceo.id)?.state == .ready)
        #expect(try h.store.lastTurn(agentId: ceo.id)?.outcome == .interrupted)
        #expect(try h.store.pendingInbox(agentId: ceo.id).count == 1)
        #expect(try h.starts.allSatisfy(\.clean))
    }

    @Test func sigtermTakesShutdownPath() async throws {
        let h = try ServiceHarness()
        let service = h.start()
        try await h.waitFor { $0 == .running }
        await service.signalReceived(SIGTERM)
        #expect(await h.exitCode == 0)
        #expect(await service.state == .stopped)
        #expect(try h.starts.allSatisfy(\.clean), "SIGTERM is an orderly exit")
        // Both locks are free again: another engine (or service) may start at once.
        _ = try EngineLock.acquire(paths: h.paths)
        guard case .held = try ServiceLock.acquire(paths: h.paths) else { Issue.record("service.lock still held"); return }
    }

    /// The socket is served while the service runs, and its name is gone once it stopped (a client then finds no service).
    @Test func requestPumpStartsAndStops() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        #expect(FileManager.default.fileExists(atPath: h.paths.serviceSocket.path))
        let client = h.client()
        #expect(try await client.status().state == .running)
        try await client.nudge()   // a hint, answered by nothing; the connection stays usable
        #expect(try await client.status().state == .running)
        await client.close()
        #expect(try await h.stop() == 0)
        #expect(!FileManager.default.fileExists(atPath: h.paths.serviceSocket.path))
        let late = h.client()
        await #expect(throws: EngineClientError.notListening(path: h.paths.serviceSocket.path)) { try await late.status() }
        await late.close()
    }

    @Test func longHomeRefusedClearly() async throws {
        // A home whose `run/engine.sock` is 104 bytes.
        let base = try Scratch.homeDir().path   // short enough to fill up to exactly 104 bytes
        let filler = 104 - (base.utf8.count + "/".utf8.count + "/run/engine.sock".utf8.count)
        try #require(filler > 0 && filler < 255)
        let home = URL(fileURLWithPath: base + "/" + String(repeating: "h", count: filler), isDirectory: true)
        let paths = BrahmaPaths(home: home, workspaces: try tempDir())
        #expect(paths.serviceSocket.path.utf8.count == 104)
        let h = try ServiceHarness()
        let service = EngineService(paths: paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == 0)
        let refusal = try #require(await service.refusal)
        #expect(refusal.contains("BRAHMA_HOME") && refusal.contains("104 bytes"))
        // Nothing was made: no home, no starts entry, so no crash loop either.
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }

    @Test func sourceTreeHomeRefusedNoRespawn() async throws {
        let home = try tempDir()
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: home.appending(path: "Package.swift"))
        let paths = BrahmaPaths(home: home, workspaces: try tempDir())
        let h = try ServiceHarness()
        let service = EngineService(paths: paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == 0)
        #expect(try #require(await service.refusal).contains("Package.swift"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["Package.swift"], "nothing created under it")
    }

    @Test func migrationRefusalStaysUpFailed() async throws {
        let h = try ServiceHarness()
        var deps = h.deps()
        deps.openStore = { _ in throw StoreError.newerSchema(unknown: ["v999"]) }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        #expect(await h.service.state == .failed("database is newer than this engine (build dev)"))
        let client = h.client()
        #expect(try await client.status().state == .failed("database is newer than this engine (build dev)"))
        #expect(try h.starts.allSatisfy(\.clean), "a refusal is not a crash")
        _ = try EngineLock.acquire(paths: h.paths)   // released with the refusal
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// With `EngineLock` held elsewhere the Store is never opened, so a pending migration is not applied (ruling 8).
    @Test func serviceTakesEngineLockBeforeMigrating() async throws {
        let h = try ServiceHarness()
        let held = try EngineLock.acquire(paths: h.paths, engine: true)
        let opened = Counter()
        var deps = h.deps()
        deps.openStore = { paths in
            opened.next()
            return try Store(path: paths.database.path, migrations: .apply)
        }
        h.start(deps)
        try await h.waitFor { if case .waitingForLock = $0 { true } else { false } }
        #expect(await h.service.state == .waitingForLock(pid: getpid()))
        #expect(opened.value == 0)
        withExtendedLifetime(held) {}
        #expect(try await h.stop() == 0)
        #expect(opened.value == 0)
    }

    @Test func lockHeldElsewhereWaitsNotCrashLoop() async throws {
        let h = try ServiceHarness()
        var held: EngineLock? = try EngineLock.acquire(paths: h.paths, engine: true)
        h.start()
        try await h.waitFor { if case .waitingForLock = $0 { true } else { false } }
        #expect(try h.starts.allSatisfy(\.clean), "waiting for the lock is not a crash")
        #expect(!CrashLoopGuard.isLooping(at: h.paths.serviceStarts, now: Date()))
        held = nil
        _ = held
        try await h.waitFor { $0 == .running }   // the backoff retry takes it
        #expect(try h.starts.last?.clean == false)
        #expect(try await h.stop() == 0)
    }

    /// Ruling 14: `LoadSecrets` runs off the actor, so `status` answers while a Keychain dialog (here, a load that blocks
    /// until released) is up.
    @Test func statusAnswersWhileKeychainDialogUp() async throws {
        let h = try ServiceHarness()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var deps = h.deps()
        deps.loadSecrets = { _, interactive in
            #expect(interactive)
            entered.signal()
            release.wait()
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let loader = h.client(), asker = h.client()
        let key = h.ownerKey
        let load = Task { try await loader.send(LoadSecrets(interactive: true), ownerKey: key, timeout: .seconds(60)) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Thread { entered.wait(); done.resume() }.start()   // a plain thread waits, never a cooperative one
        }
        #expect(try await asker.status(timeout: .seconds(5)).state == .running)
        release.signal()
        _ = try await load.value
        await loader.close()
        await asker.close()
        #expect(try await h.stop() == 0)
    }
}

/// Polls `condition` (up to `timeout`): a database condition the service raises no event for (process tier only).
private func eventually(_ timeout: Duration = .seconds(30), _ condition: () throws -> Bool) async throws {
    let deadline = AwakeTime.deadline(after: timeout)
    while AwakeTime.now < deadline {
        if try condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    struct Timeout: Error {}
    if try !condition() { throw Timeout() }
}
