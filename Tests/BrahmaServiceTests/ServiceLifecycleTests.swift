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

    /// SVC-7: crash recovery that fails leaves no model gateway serving: the engine the service built (and never ran) is
    /// shut down, its gateway with it, before the service settles in `failed` (each failed start, and each Recheck retry,
    /// used to leave one listening in the process).
    @Test func crashRecoveryFailureStopsTheGateway() async throws {
        let h = try ServiceHarness()
        let started = Recorder<EngineGateway>()
        var deps = h.deps()
        let paths = h.paths
        deps.makeOrchestrator = { store, tools, hold in
            let gateway = try! EngineGateway.start(try! EngineGateway.makeGateway(store: store, vault: MemoryVault(), log: { _ in }))
            started.append(gateway)
            try? store.close()   // crash recovery then fails on the closed database
            return Orchestrator(store: store, runner: StubRunner(mode: .succeed), paths: paths, mcpExecutable: tools.mcpExecutable,
                                claudePath: tools.claudePath, vault: MemoryVault(), gateway: gateway, ownerPresence: .present,
                                initialServiceHold: hold)
        }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let gateway = try #require(started.values.first)
        let restarted: UInt16?
        do { restarted = try gateway.gateway.start() } catch { restarted = nil }
        if restarted != nil { await gateway.stop() }
        #expect(restarted == nil, "the gateway was stopped (a stopped gateway never serves again)")
        guard case .failed(let why) = await h.service.state else { Issue.record("not failed"); return }
        #expect(why.contains("Crash recovery failed"), "\(why)")
        #expect(try await h.stop() == 0)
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

    /// SVC-5 fix-check (the reviewer's probe): a stop whose bound passes while the start is still opening the Store does not
    /// leave an engine behind. The abandoned start, once its open returns, builds no Orchestrator, closes the Store and drops
    /// the lock; nothing takes the lock again.
    @Test func stopDuringSlowStoreOpenBuildsNoEngine() async throws {
        let h = try ServiceHarness()
        let built = Counter(), opened = Counter()
        var deps = h.deps()
        let make = deps.makeOrchestrator
        deps.makeOrchestrator = { store, tools, hold in
            built.next()
            return make(store, tools, hold)
        }
        deps.openStore = { paths in
            Thread.sleep(forTimeInterval: 2)
            defer { opened.next() }
            return try Store(path: paths.database.path, migrations: .apply)
        }
        var config = ServiceHarness.fast
        config.stopTimeout = .milliseconds(300)
        let service = h.start(deps, config: config)
        try await h.waitFor { $0 == .recovering }
        await service.signalReceived(SIGTERM)
        #expect(await h.exitCode == 0)
        #expect(opened.value == 0, "the stop returned while the Store was still opening")
        try await eventually { opened.value == 1 }
        // The abandoned start drops the lock once its open returns; it never builds an engine or takes the lock again.
        try await eventually { Self.lockIsFree(h.paths) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(built.value == 0, "no Orchestrator was built after the stop")
        #expect(Self.lockIsFree(h.paths))
        #expect(EngineLock.recordedHolder(paths: h.paths) == nil)
    }

    static func lockIsFree(_ paths: BrahmaPaths) -> Bool {
        do {
            _ = try EngineLock.acquire(paths: paths)
            return true
        } catch {
            return false
        }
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
    /// until released) is up. SVC-5 review fix 3: the owner key store waits on that same dialog (as the Keychain's lock
    /// does), and a proved request that reads it meanwhile waits off the actor too: `status` still answers.
    @Test func statusAnswersWhileKeychainDialogUp() async throws {
        let h = try ServiceHarness()
        let dialog = DialogLock()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var deps = h.deps()
        deps.ownerKeyStore = DialogKeyStore(inner: h.keys, dialog: dialog)
        deps.loadSecrets = { _, interactive in
            #expect(interactive)
            dialog.hold()
            entered.signal()
            release.wait()
            dialog.letGo()
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let loader = h.client(), rechecker = h.client(), asker = h.client()
        let key = h.ownerKey
        let load = Task { try await loader.send(LoadSecrets(interactive: true), ownerKey: key, timeout: .seconds(60)) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Thread { entered.wait(); done.resume() }.start()   // a plain thread waits, never a cooperative one
        }
        // A proved request now waits for the key store behind the dialog, off the actor.
        let recheck = Task { try await rechecker.send(Recheck(), ownerKey: key, timeout: .seconds(60)) }
        await dialog.waitForWaiter()
        #expect(try await asker.status(timeout: .seconds(5)).state == .running)
        release.signal()
        _ = try await load.value
        _ = try await recheck.value
        await loader.close()
        await rechecker.close()
        await asker.close()
        #expect(try await h.stop() == 0)
    }

    /// SVC-5 review fix 1: inside an agent turn the service takes nothing: refused before `service.lock` (exit 0: it is not
    /// launchd's, so nothing respawns it), and the real service can still start.
    @Test func ownerShellRefusalTakesNoLock() async throws {
        let h = try ServiceHarness()
        var deps = h.deps()
        deps.ownerShellRefusal = { _ in "inside an agent turn" }
        let service = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: deps, build: h.build)
        #expect(await service.run() == 0)
        #expect(await service.refusal == "inside an agent turn")
        guard case .held(let lock) = try ServiceLock.acquire(paths: h.paths) else {
            Issue.record("the refused process kept service.lock")
            return
        }
        withExtendedLifetime(lock) {}
        #expect(!FileManager.default.fileExists(atPath: h.paths.serviceSocket.path), "no socket was opened")
    }

    /// Belt and braces: the owner-shell check runs again at each start, and a refusal there is terminal: a proved `Recheck`
    /// is refused and the engine never runs.
    @Test func ownerShellRefusalAtStartIsTerminal() async throws {
        let h = try ServiceHarness()
        let calls = Counter()
        var deps = h.deps()
        deps.ownerShellRefusal = { _ in calls.next() == 1 ? nil : "inside an agent turn" }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let client = h.client()
        await #expect(throws: WireError.self) { _ = try await client.send(Recheck(), ownerKey: h.ownerKey) }
        #expect(await h.service.state == .failed("inside an agent turn"))
        #expect(calls.value == 2, "no start after the refusal")
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// Final review A item 1d: a stored hash that can't be read now (an earlier build's record, a locked Keychain) says nothing
    /// about the key. The service stays up with no engine, says what to do, and starts the engine once the hash reads.
    @Test func unreadableOwnerKeyKeepsTheServiceUpUntilItReads() async throws {
        let h = try ServiceHarness()
        let readable = Recorder<Void>()
        var deps = h.deps()
        let keys = h.keys
        deps.ownerKeyCheck = { !readable.values.isEmpty ? OwnerKey.check(paths: $0, store: keys) : .unreadable("the Keychain is locked") }
        h.start(deps)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let client = h.client()
        let report = try await client.status()
        guard case .failed(let why) = report.state else { Issue.record("\(report.state)"); return }
        #expect(why.contains("the Keychain is locked") && why.contains("brahma owner init") && why.contains("choose Allow"), "\(why)")
        #expect(EngineLock.recordedHolder(paths: h.paths) == nil, "no engine, no engine lock")
        #expect(try h.starts.allSatisfy(\.clean), "waiting is not a crash")
        readable.append(())
        try await h.waitFor { $0 == .running }
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// After the app has stored the hash again, a client's next question gets it read at once, not at the end of a long backoff;
    /// however many ask, the reads are some seconds apart.
    @Test func aClientsQuestionReadsTheOwnerKeyAgain() async throws {
        let h = try ServiceHarness()
        let readable = Recorder<Void>(), reads = Recorder<Void>()
        var deps = h.deps(), config = ServiceHarness.fast
        let keys = h.keys
        deps.ownerKeyCheck = {
            reads.append(())
            return !readable.values.isEmpty ? OwnerKey.check(paths: $0, store: keys) : .unreadable("an old record")
        }
        config.lockRetryFirst = .seconds(600); config.lockRetryMax = .seconds(600)
        h.start(deps, config: config)
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let client = h.client(), asking = AwakeTime.now
        // Who only watches hears of `failed` once, however often it is read again because someone asks.
        let watcher = h.client(), heard = Recorder<ServiceState>(), events = await watcher.events([.state])
        let watching = Task { for await event in events { if case .state(let state) = event { heard.append(state) } } }
        defer { watching.cancel() }
        for _ in 0..<20 { _ = try await client.status() }
        let most = 2 + Int((AwakeTime.now - asking) / ServiceCore.ownerKeyReadGap)
        #expect(reads.values.count <= most, "\(reads.values.count) reads")
        let before = reads.values.count
        for _ in 0..<600 where reads.values.count < before + 2 {
            _ = try await client.status()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(reads.values.count >= before + 2)
        #expect(heard.values.count <= 1, "\(heard.values)")
        readable.append(())
        var state = try await client.status().state
        for _ in 0..<300 where state != .running {
            try await Task.sleep(for: .milliseconds(100))
            state = try await client.status().state
        }
        #expect(state == .running, "\(state)")
        try await eventually { heard.values.contains(.running) }
        await watcher.close()
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// The status names the phone-alert credentials the engine can't read, with nothing held, until a Load secrets.
    @Test func statusNamesUnreadAlertCredentials() async throws {
        let h = try ServiceHarness()
        _ = try Self.seed(h)
        let vault = LockedAlerts()
        try PushSettings.setNtfy(store: h.store, vault: vault, topic: "alerts", server: nil, token: "tk_abcdef123")
        var deps = h.deps()
        deps.vault = vault
        deps.loadSecrets = { store, _ in
            vault.locked = false
            _ = try store.ownerLoadSecrets(vault: vault)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let client = h.client()
        func named(_ want: [String]) async throws -> EngineStatusReport {
            var report = try await client.status()
            for _ in 0..<300 where report.alertCredentialsUnread != want {
                try await Task.sleep(for: .milliseconds(50))
                report = try await client.status()
            }
            #expect(report.alertCredentialsUnread == want)
            return report
        }
        #expect(try await named([OwnerCredential.ntfyToken]).secretsHeldNames.isEmpty)
        let reads = vault.reads
        for _ in 0..<20 { _ = try await client.status() }
        #expect(vault.reads <= reads + 1, "not at every status")
        _ = try await client.send(LoadSecrets(interactive: true), ownerKey: h.ownerKey)
        _ = try await named([])
        await client.close()
        #expect(try await h.stop() == 0)
    }

    /// A vault whose items another build stored.
    final class LockedAlerts: SecretVault, @unchecked Sendable {
        private let inner = MemoryVault(), lock = NSLock()
        private var _locked = true, _reads = 0
        var locked: Bool { get { lock.withLock { _locked } } set { lock.withLock { _locked = newValue } } }
        var reads: Int { lock.withLock { _reads } }
        func set(companyId: String, name: String, value: String) throws { try inner.set(companyId: companyId, name: name, value: value) }
        func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
        func value(companyId: String, name: String) throws -> String? {
            let refused = lock.withLock { _reads += 1; return _locked }
            if refused { throw SecretError.needsPermission }
            return try inner.value(companyId: companyId, name: name)
        }
    }

    /// A hash that reads and does not match is a refusal, as before: the service ends, exit 0.
    @Test func mismatchedOwnerKeyEndsTheService() async throws {
        let h = try ServiceHarness()
        try h.keys.setHash(String(repeating: "0", count: 64), for: h.paths)
        h.start()
        #expect(await h.exitCode == 0)
        #expect(EngineLock.recordedHolder(paths: h.paths) == nil)
    }

    /// SVC-5 review fix 2: a socket that cannot be opened (here a plain file at its name) is a refusal, exit 0, not a crash
    /// launchd would respawn forever; `service.lock` is released and no start is counted.
    @Test func socketEntryRefusedExitsZero() async throws {
        let h = try ServiceHarness()
        try FileManager.default.createDirectory(at: h.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's private mode, as the service makes it
        try Data("not a socket".utf8).write(to: h.paths.serviceSocket)
        let service = EngineService(paths: h.paths, config: ServiceHarness.fast, deps: h.deps(), build: h.build)
        #expect(await service.run() == 0)
        #expect(try #require(await service.refusal).contains("engine socket"))
        #expect(try h.starts.isEmpty, "not counted as a start")
        guard case .held(let lock) = try ServiceLock.acquire(paths: h.paths) else {
            Issue.record("service.lock kept after the refusal")
            return
        }
        withExtendedLifetime(lock) {}
    }

    /// SVC-5 review fix 5: a second signal kills the engine's groups and ends the process at once (marked clean).
    @Test func secondSignalExitsAfterKillingGroups() async throws {
        let h = try ServiceHarness()
        let exits = Recorder<Int32>()
        var deps = h.deps(runner: StubRunner(mode: .hangUntilCancelled))
        deps.exitNow = { exits.append($0) }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        await h.service.signalReceived(SIGTERM)
        await h.service.signalReceived(SIGTERM)
        #expect(exits.values == [0])
        #expect(await h.exitCode == 0)
    }

    /// SVC-5 review fix 7: a starts file that cannot be read fails closed into `crashLoop`; the owner's `Recheck` resets it.
    @Test func unreadableStartsFailClosedUntilRecheck() async throws {
        let h = try ServiceHarness()
        try FileManager.default.createDirectory(at: h.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: the run directory's private mode, as the service makes it
        try Data("not json".utf8).write(to: h.paths.serviceStarts)
        h.start()
        try await h.waitFor { $0 == .crashLoop }
        let client = h.client()
        _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        await client.close()
        #expect(try await h.stop() == 0)
    }
}

// The process tier's polling waits, shared by the service suites (they live here: this file is process tier only).

/// Polls `condition` (up to `timeout`): a database condition the service raises no event for (process tier only).
func eventually(_ timeout: Duration = .seconds(30), _ condition: () throws -> Bool) async throws {
    let deadline = AwakeTime.deadline(after: timeout)
    while AwakeTime.now < deadline {
        if try condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    struct Timeout: Error {}
    if try !condition() { throw Timeout() }
}

/// `eventually` for an async condition (the service's actor state).
func eventuallyAsync(_ timeout: Duration = .seconds(30), _ condition: () async throws -> Bool) async throws {
    let deadline = AwakeTime.deadline(after: timeout)
    while AwakeTime.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    struct Timeout: Error {}
    if try await !condition() { throw Timeout() }
}

/// Final review F3: the start's doctor report reaches the database, as the app's in-process engine saved it.
extension ServiceLifecycleTests {
    /// A report the start made and nothing saved yet (no database it could read before the lock) is saved once the Store is
    /// open; one the start's doctor already saved is not written again; Recheck's fresh report replaces it.
    @Test func startReportIsSavedOnce() async throws {
        let h = try ServiceHarness()
        #expect(try h.store.latestProbe() == nil)
        let rechecked = DoctorReport(cliVersion: "2.1.307", items: [DoctorItem(name: "probe", status: .pass, detail: "again")],
                                     checkedAt: Date(timeIntervalSince1970: 2_000_000))
        var deps = h.deps()
        deps.freshDoctor = { _, _ in rechecked }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        #expect(try h.store.latestProbe() == passingReport, "the engine reads its agents, plan and claude version from it")
        #expect(await h.service.core.unsavedStartReport == nil)
        let client = h.client()
        _ = try await client.send(Recheck(), ownerKey: h.ownerKey)
        try await eventually { try h.store.latestProbe() == rechecked }
        await client.close()
        #expect(try await h.stop() == 0)

        // Review M5: a report the start read from the database is compared with the open Store's. A restore that replaced
        // the database in between left another one there: the start's report is written.
        let second = try ServiceHarness()
        let stored = DoctorReport(cliVersion: "2.1.306", items: [DoctorItem(name: "probe", status: .pass, detail: "stored")],
                                  checkedAt: Date(timeIntervalSince1970: 1_000_000))
        try second.store.saveProbe(stored)
        var reuse = second.deps()
        reuse.startDoctor = { _, _ in StartDoctor(report: passingReport, saved: true) }
        second.start(reuse)
        try await second.waitFor { $0 == .running }
        #expect(try second.store.latestProbe() == passingReport)
        #expect(await second.service.core.unsavedStartReport == nil)
        #expect(try await second.stop() == 0)

        // Review P2: a newer report is there (`brahma doctor`, or a run, saved it while this start waited for its lock):
        // the start's older one never replaces it.
        let third = try ServiceHarness()
        let newer = DoctorReport(cliVersion: "2.1.330", items: [DoctorItem(name: "probe", status: .pass, detail: "newer")],
                                 checkedAt: Date())
        let early = DoctorReport(cliVersion: "2.1.306", items: passingReport.items, checkedAt: newer.checkedAt.addingTimeInterval(-3600))
        try third.store.saveProbe(newer)
        var waited = third.deps()
        waited.startDoctor = { _, _ in StartDoctor(report: early, saved: false) }
        third.start(waited)
        try await third.waitFor { $0 == .running }
        #expect(try third.store.latestProbe() == newer)
        #expect(await third.service.core.unsavedStartReport == nil)
        #expect(try await third.stop() == 0)
    }

    /// The stored report's time lies in the future (the clock was corrected since): it counts as the older one, or no start's
    /// report would take its place until the clock had passed it.
    @Test func aStoredReportFromTheFutureIsReplaced() async throws {
        let h = try ServiceHarness()
        try h.store.saveProbe(DoctorReport(cliVersion: "2.1.330", items: [DoctorItem(name: "probe", status: .pass, detail: "future")],
                                           checkedAt: Date().addingTimeInterval(86400)))
        h.start(h.deps())
        try await h.waitFor { $0 == .running }
        #expect(try h.store.latestProbe() == passingReport)
        #expect(await h.service.core.unsavedStartReport == nil)
        #expect(try await h.stop() == 0)
    }
}
