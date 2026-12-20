import Testing
import BrahmaTestSupport
import Foundation
import BrahmaModel
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan R Task 16 (spec §6.4.6, ruling 13, ruling 14): the lock-taking owner commands suspend the resident service around
/// their work (`EngineSuspension`); the service quits its engine, closes the Store and releases `EngineLock` for them, and
/// resumes after the last holder's `Resume` or exit.
@Suite(.scratch, .processTier, .timeLimit(.minutes(3)), .serialized)
struct ServiceSuspendTests {
    static func suspender(_ h: ServiceHarness) -> EngineClient { EngineClient(paths: h.paths, role: .suspender, build: nil) }

    /// A child process that lives until it is terminated: a holder other than this process.
    static func child() throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["60"]
        try p.run()
        return p
    }

    static func start(of pid: Int32) throws -> Double { try #require(ProcessTable.entry(pid)?.start) }

    /// The connection a suspend made straight through `enterSuspend` is tied to: none that ever closes (its holder's exit
    /// ends it).
    final class NoConnection {}
    static let noConnection = ObjectIdentifier(NoConnection.self)

    static func isSuspended(_ state: ServiceState) -> Bool { if case .suspended = state { true } else { false } }

    // MARK: The client side

    @Test func noServiceRunsBodyDirectly() throws {
        let h = try ServiceHarness()
        let asked = Counter()
        let value = try EngineSuspension.withEngineSuspended(paths: h.paths, reason: "test", ownerKey: {
            asked.next()
            return Data()
        }) { lock in
            #expect(EngineLock.isHeldInProcess(paths: h.paths))
            withExtendedLifetime(lock) {}
            return 7
        }
        #expect(value == 7)
        #expect(asked.value == 0, "no service: the owner key is never read")
        #expect(!EngineLock.isHeldInProcess(paths: h.paths), "released after the body")
    }

    @Test func bodyReceivesTheLock() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, paths = h.paths
        let service = try #require(h.service)
        let during: (Bool, Bool) = try await EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { key }) { _ in
            let state = await service.state
            let other: Bool
            do {
                _ = try EngineLock.acquire(paths: paths)
                other = true
            } catch {
                other = false
            }
            return (Self.isSuspended(state), other)
        }
        #expect(during.0, "the service is suspended while the body runs")
        #expect(!during.1, "the body holds the lock: nobody else takes it")
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// The service's restore path: the restore suspends the service, restores under the lock, and resumes it; the restored
    /// database comes back with the owner's stop (`RestoreCarry`), so the resumed engine runs nothing until `brahma resume`.
    @Test func restoreSuspendsAndResumes() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let snapshot = try BackupService(paths: h.paths, writer: h.store.writer).snapshot(reason: .manual)
        let paths = h.paths
        let outcome: RestoreOutcome = try await onOwnThread {
            let backups = BackupService(paths: paths)
            let plan = try backups.planRestore(snapshot: snapshot, date: nil) {
                EngineSuspension.probe(paths: $0, timeout: .seconds(2), checkInProcess: false)
            }
            return try backups.restore(plan)
        }
        _ = outcome
        try await h.waitFor { $0 == .running }
        let restored = try Store(path: paths.database.path, migrations: .apply)
        #expect(try restored.engineStopped()?.by == "restore", "the restored database carries the owner's stop")
        let log = try String(contentsOf: paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
        #expect(log.contains("suspended") && log.contains("resumed"), "\(log)")
        #expect(try await h.stop() == 0)
    }

    @Test func probesNeverSuspend() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let paths = h.paths
        let probe: EngineLockProbe = try await onOwnThread { EngineSuspension.probe(paths: paths, timeout: .seconds(5), checkInProcess: false) }
        #expect(probe == .service)
        #expect(await h.service.state == .running)
        #expect(EngineSuspension.engineRunning(paths: paths), "the in-process lock answers at once")
        #expect(await h.service.state == .running, "nothing was suspended")
        #expect(try await h.stop() == 0)
    }

    /// Ruling 14: a probe from the process that holds the lock answers `held` without asking the socket (a wedged listener
    /// there would hold a socket probe for its whole timeout).
    @Test func engineRunningShortCircuitsInProcess() async throws {
        let h = try ServiceHarness()
        let lock = try EngineLock.acquire(paths: h.paths)
        let wedged = try WedgedListener(paths: h.paths)
        defer { wedged.close() }
        let paths = h.paths
        let began = AwakeTime.now
        let probe = try await onOwnThread { EngineSuspension.probe(paths: paths, timeout: .seconds(20)) }
        #expect(probe == .held)
        #expect(AwakeTime.now - began < .seconds(5), "answered without the socket")
        withExtendedLifetime(lock) {}
    }

    /// Every place that takes `EngineLock` is the suspension, the lock itself, an engine (`brahma run`) or the service. The app
    /// runs no engine (Plan R Task 19): it takes the lock only through the suspension (a restore, a migration).
    @Test func everyHoldingSiteWrapped() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let allowed = Set(MovedPaths.current([
            "Sources/BrahmaEngineClient/EngineSuspension.swift", "Sources/BrahmaFoundation/EngineLock.swift",
            "Sources/brahma/RunCommand.swift",   // moved-paths: MovedPaths.current, above
        ]))
        var found: [String] = []
        let sources = root.appending(path: "Sources")
        let e = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in e where url.pathExtension == "swift" {
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if allowed.contains(rel) || rel.hasPrefix("Sources/BrahmaService/") { continue }
            let code = try String(contentsOf: url, encoding: .utf8)
            found += Self.lockSites(in: code).map { "\(rel): \($0)" }
        }
        #expect(found.isEmpty, "take the lock through EngineSuspension.withEngineSuspended: \(found)")
    }

    /// The ways a file can take the engine lock without the suspension (SVC-6 review 9), comments left out (a doc comment may
    /// name the call): the call itself, spaced or split over lines (`EngineLock\n    .acquire(`); a name for the type that
    /// could make the call elsewhere (a typealias, an extension, its metatype); and the lock file itself (`orchestrator.lock`,
    /// which only a raw `flock` would use).
    static let lockSitePatterns: [(name: String, pattern: String)] = [
        ("call", #"\b(?:EngineLock|OrchestratorLock)\s*\.\s*acquire(?:ForEngine)?\s*\("#),
        ("alias", #"\btypealias\s+\w+\s*=\s*(?:\w+\s*\.\s*)*(?:EngineLock|OrchestratorLock)\b"#),
        ("extension", #"\bextension\s+(?:\w+\s*\.\s*)*(?:EngineLock|OrchestratorLock)\b"#),
        ("metatype", #"\b(?:EngineLock|OrchestratorLock)\s*\.\s*(?:self|Type)\b"#),
        ("lock file", #"orchestrator\.lock"#),
    ]

    static func lockSites(in source: String) -> [String] {
        let code = source.replacing(/\/\*[\s\S]*?\*\//, with: "").replacing(/\/\/[^\n]*/, with: "")
        return lockSitePatterns.compactMap { site in
            code.range(of: site.pattern, options: .regularExpression) == nil ? nil : site.name
        }
    }

    @Test func lockSiteGuardCatchesEverySpelling() {
        #expect(Self.lockSites(in: "let l = try EngineLock.acquire(paths: p)") == ["call"])
        #expect(Self.lockSites(in: "let l = try EngineLock\n        .acquire(paths: p)") == ["call"])
        #expect(Self.lockSites(in: "_ = try await OrchestratorLock . acquireForEngine (paths: p)") == ["call"])
        #expect(Self.lockSites(in: "typealias L = BrahmaFoundation.EngineLock") == ["alias"])
        #expect(Self.lockSites(in: "extension EngineLock { static func take() {} }") == ["extension"])
        #expect(Self.lockSites(in: "let t = EngineLock.self") == ["metatype"])
        #expect(Self.lockSites(in: "let path = home + \"/orchestrator.lock\"; flock(fd, LOCK_EX)") == ["lock file"])
        #expect(Self.lockSites(in: "// EngineLock.acquire( in a comment\n/* orchestrator.lock */ let x = 1").isEmpty)
        #expect(Self.lockSites(in: "EngineLock.holder(paths: p); EngineLock.recordedHolder(paths: p)").isEmpty)
    }

    @Test func unresponsiveServiceDoesNotRunBody() async throws {
        let h = try ServiceHarness()
        let wedged = try WedgedListener(paths: h.paths)
        defer { wedged.close() }
        let ran = Counter(), paths = h.paths
        let thrown: (any Error)? = try await onOwnThread {
            do {
                try EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { Data() },
                                                         timeouts: SuspensionTimeouts(hello: .milliseconds(300))) { _ in ran.next() }
                return nil
            } catch {
                return error
            }
        }
        guard case EngineSuspensionError.serviceUnresponsive = try #require(thrown) else {
            Issue.record("expected serviceUnresponsive, got \(String(describing: thrown))")
            return
        }
        #expect(ran.value == 0)
    }

    /// An owner's command gives up while the engine is still starting: its suspend waits for the start, finds nobody there, and
    /// the turn that began meanwhile goes on; the engine never stops and nothing stays held.
    @Test func aSuspendWhoseClientGaveUpDuringAStartStopsNothing() async throws {
        let h = try ServiceHarness(), runner = StubRunner(mode: .hangUntilCancelled)
        let (_, ceo) = try ServiceLifecycleTests.seed(h)
        let (checked, check) = AsyncStream<Void>.makeStream()
        h.start(h.deps(runner: runner, doctor: { _ in
            for await _ in checked {}
            return passingReport
        }))
        try await h.waitFor { $0 == .doctoring }
        let key = h.ownerKey, paths = h.paths, ran = Counter()
        let thrown: (any Error)? = try await onOwnThread {
            do {
                try EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { key },
                                                         timeouts: SuspensionTimeouts(suspend: .milliseconds(300))) { _ in ran.next() }
                return nil
            } catch { return error }
        }
        #expect(thrown.map { "\($0)" }?.contains("the suspend was not acknowledged") == true, "\(String(describing: thrown))")
        try await h.waitForNoConnections()
        check.finish()
        try await eventually { h.logged("suspend dropped") == 1 }
        try await eventually { runner.hangingCount == 1 }
        #expect(try h.store.agent(id: ceo.id)?.state == .running, "its turn was not interrupted")
        #expect(await h.service.state == .running)
        #expect(h.logged("to=suspended") == 0 && ran.value == 0)
        #expect(await h.service.engineHold == nil)
        #expect(await h.service.core.suspenders.isEmpty)
        #expect(try await h.stop() == 0)
    }

    /// A client that closes as the engine is being held for its suspend, the last moment before turns are interrupted.
    @Test func aSuspendWhoseClientGoesAsItIsHeldReleasesTheHold() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let asked = Counter(), core = h.service.core
        let refusal = await core.serialized {
            await core.enterSuspend(pid: getpid(), start: 0, reason: "test", connection: Self.noConnection, gone: { asked.next() > 1 })
        }
        #expect(refusal == ServiceCore.askerGone && asked.value == 2)
        #expect(await h.service.state == .running)
        #expect(await h.service.engineHold == nil)
        #expect(h.logged("to=suspended") == 0)
        #expect(try await h.stop() == 0)
    }

    enum Late: CaseIterable { case hold, restart, secrets, shutdown }

    /// The other owner requests that wait and then act, when their client gave up while the proof check waited: a hold, a restart
    /// and a load of secrets do nothing; a stop stops all the same.
    @Test(arguments: Late.allCases) func aLateRequestOfAClientThatIsGone(_ late: Late) async throws {
        let h = try ServiceHarness(), dialog = DialogLock(), loads = Counter()
        var deps = h.deps()
        deps.ownerKeyStore = DialogKeyStore(inner: h.keys, dialog: dialog)
        deps.loadSecrets = { _, _ in loads.next() }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, client = h.client()
        _ = try await client.status()
        dialog.hold()
        await #expect(throws: (any Error).self) {
            switch late {
            case .hold: _ = try await client.send(HoldForUpgrade(leaseSeconds: 600, holder: "test"), ownerKey: key, timeout: .milliseconds(300))
            case .restart: _ = try await client.send(RestartForUpgrade(), ownerKey: key, timeout: .milliseconds(300))
            case .secrets: _ = try await client.send(LoadSecrets(interactive: true), ownerKey: key, timeout: .milliseconds(300))
            case .shutdown: _ = try await client.send(Shutdown(mode: .now), ownerKey: key, timeout: .milliseconds(300))
            }
        }
        await client.close()
        try await h.waitForNoConnections()
        dialog.letGo()
        guard late != .shutdown else {
            #expect(await h.exitCode == 0, "stopping is the safe direction")
            return
        }
        try await eventually { h.logged("request dropped") == 1 }
        #expect(await h.service.state == .running)
        #expect(await h.service.engineHold == nil)
        #expect(await h.service.core.leases.isEmpty)
        #expect(loads.value == 0)
        #expect(try await h.stop() == 0)
    }

    /// SVC-4 security review TODO: a `Suspend` not acknowledged in time is `serviceUnresponsive` and the body never runs; a
    /// `Resume` not acknowledged in time is `serviceUnresponsive` after the body ran. The service waits behind a key-store
    /// dialog (the proof check), so neither is answered in time.
    @Test func suspendAndResumeTimeoutsEnforced() async throws {
        let h = try ServiceHarness()
        let dialog = DialogLock()
        var deps = h.deps()
        deps.ownerKeyStore = DialogKeyStore(inner: h.keys, dialog: dialog)
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, paths = h.paths
        let timeouts = SuspensionTimeouts(hello: .seconds(2), suspend: .milliseconds(400), resume: .milliseconds(400))
        // 1. The suspend waits behind the dialog: not acknowledged in time, the body never runs.
        dialog.hold()
        let ran = Counter()
        let first: (any Error)? = try await onOwnThread {
            do {
                try EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { key }, timeouts: timeouts) { _ in ran.next() }
                return nil
            } catch {
                return error
            }
        }
        #expect(first.map { "\($0)" }?.contains("the suspend was not acknowledged within 400 ms") == true, "\(String(describing: first))")
        #expect(ran.value == 0)
        // The late suspend lands once the dialog goes, on a connection that is gone: nothing is stopped or held for it.
        try await h.waitForNoConnections()
        dialog.letGo()
        try await eventually { h.logged("suspend dropped") == 1 }
        #expect(await h.service.state == .running)
        #expect(h.logged("to=suspended") == 0, "the engine never stopped")
        #expect(await h.service.core.suspenders.isEmpty)
        // 2. The resume waits behind the dialog: the body ran and its result stands (SVC-6 review 1); the unacknowledged
        // resume is a warning, and the closed connection ends the suspend anyway.
        let warnings = Recorder<String>()
        let second: Result<Int, any Error> = try await onOwnThread {
            Result {
                try EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { key }, timeouts: timeouts,
                                                         warn: { warnings.append($0) }) { _ in
                    ran.next()
                    dialog.hold()
                    return 42
                }
            }
        }
        #expect(ran.value == 1)
        #expect((try? second.get()) == 42, "\(second)")
        #expect(warnings.values.count == 1)
        #expect(warnings.values.first?.contains("the resume was not acknowledged within 400 ms") == true, "\(warnings.values)")
        dialog.letGo()
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// Ruling 11: the async overload does its socket I/O on threads of its own. More suspensions than the cooperative pool
    /// has threads, each blocked in its owner-key read, leave the pool free.
    @Test func asyncOverloadDoesNotBlockCooperativeThreads() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        struct NoKey: Error {}
        let n = ProcessInfo.processInfo.activeProcessorCount + 2
        let gate = DispatchSemaphore(value: 0), arrived = Counter(), paths = h.paths
        let tasks = (0..<n).map { _ in
            Task {
                do {
                    try await EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { @Sendable () throws -> Data in
                        arrived.next()
                        gate.wait()
                        throw NoKey()
                    }) { _ async in () }
                    return false
                } catch is NoKey {
                    return true
                } catch {
                    return false
                }
            }
        }
        try await eventually { arrived.value == n }
        #expect(await Task.detached { 42 }.value == 42, "the cooperative pool still runs work")  // scope-escape: returns a constant, makes no scratch dirs
        for _ in 0..<n { gate.signal() }
        for task in tasks { #expect(await task.value) }
        #expect(await h.service.state == .running, "no suspend was sent")
        #expect(try await h.stop() == 0)
    }

    // MARK: The service side

    /// Ruling 13: `holderPid` must be the sending process (read at `Hello`), and only a holder resumes.
    @Test func suspendKeyedByPeerPid() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h)
        await #expect(throws: WireError.refused("a suspend names the process that sends it")) {
            _ = try await c.send(Suspend(reason: "test", holderPid: getppid()), ownerKey: h.ownerKey)
        }
        #expect(await h.service.state == .running)
        // A suspend held by another process: this one may not resume it.
        let other = try Self.child()
        defer { other.terminate() }
        #expect(await h.service.core.serialized { await h.service.core.enterSuspend(pid: other.processIdentifier,
                                                                                    start: (try? Self.start(of: other.processIdentifier)) ?? 0,
                                                                                    reason: "other", connection: Self.noConnection) } == nil)
        await #expect(throws: WireError.refused("only the process that suspended the engine can resume it")) {
            _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        }
        #expect(Self.isSuspended(await h.service.state))
        await c.close()
        other.terminate()
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// Task 16 (security re-check b): the holder's exit resumes the engine: the exit itself (`NOTE_EXIT`), a pid already
    /// gone at registration (`ESRCH`), and a pid whose start time is not the one recorded at `Hello` (reused).
    @Test func holderDeathResumes() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let core = h.service.core
        // 1. Exits while it holds the suspend.
        let child = try Self.child()
        let pid = child.processIdentifier, start = try Self.start(of: pid)
        #expect(await core.serialized { await core.enterSuspend(pid: pid, start: start, reason: "test", connection: Self.noConnection) } == nil)
        #expect(Self.isSuspended(await h.service.state))
        child.terminate()
        TestReap.wait(child)
        try await h.waitFor { $0 == .running }
        // 2. Already gone when the watch is armed.
        #expect(await core.serialized { await core.enterSuspend(pid: pid, start: start, reason: "test", connection: Self.noConnection) } == nil)
        try await h.waitFor { $0 == .running }
        // 3. Alive, but not the process that said Hello (another start time).
        let reused = try Self.child()
        defer { reused.terminate() }
        #expect(await core.serialized { await core.enterSuspend(pid: reused.processIdentifier, start: 1, reason: "test", connection: Self.noConnection) } == nil)
        try await h.waitFor { $0 == .running }
        let log = try String(contentsOf: h.paths.logsDir.appending(path: ServiceLog.fileName), encoding: .utf8)
        #expect(log.components(separatedBy: "suspender exited").count - 1 == 3, "\(log)")
        #expect(try await h.stop() == 0)
    }

    @Test func stackedSuspendsResumeAfterLast() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let other = try Self.child()
        defer { other.terminate() }
        let core = h.service.core
        let c = Self.suspender(h)
        _ = try await c.send(Suspend(reason: "first", holderPid: getpid()), ownerKey: h.ownerKey)
        #expect(Self.isSuspended(await h.service.state))
        let pid = other.processIdentifier
        #expect(await core.serialized { await core.enterSuspend(pid: pid, start: try! Self.start(of: pid), reason: "second", connection: Self.noConnection) } == nil)
        let holds = try await h.client().status().holds.map(\.detail)
        #expect(holds.count == 2, "\(holds)")
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        #expect(Self.isSuspended(await h.service.state), "another holder still stands")
        other.terminate()
        try await h.waitFor { $0 == .running }
        await c.close()
        #expect(try await h.stop() == 0)
    }

    @Test func restartWhileSuspendedDeferred() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h), app = h.client()
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        let accepted = try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey)
        #expect(accepted == Accepted(deferredUntilResume: true))
        #expect(Self.isSuspended(await h.service.state), "still suspended")
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode, "resumed, drained, exited for the upgrade")
        #expect(try h.starts.allSatisfy(\.clean))
        await c.close()
        await app.close()
    }

    // MARK: SVC-6 review fix-ups

    /// Review 1: the suspender's connection is never closed as idle while its work runs (here longer than a 300 ms idle
    /// timeout); its `Resume` is answered and nothing is warned.
    @Test func suspenderConnectionOutlivesIdleTimeout() async throws {
        let h = try ServiceHarness()
        var config = ServiceHarness.fast
        config.connectionIdleTimeout = .milliseconds(300)
        h.start(config: config)
        try await h.waitFor { $0 == .running }
        let key = h.ownerKey, warnings = Recorder<String>()
        let value = try await EngineSuspension.withEngineSuspended(paths: h.paths, reason: "slow work", ownerKey: { key },
                                                                   warn: { warnings.append($0) }) { _ async throws in
            try await Task.sleep(for: .milliseconds(1_200))
            return 7
        }
        #expect(value == 7)
        #expect(warnings.values.isEmpty, "\(warnings.values)")
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// Review 2: a suspend ends when its connection closes, with no `Resume`.
    @Test func closedConnectionEndsSuspend() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h)
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        #expect(Self.isSuspended(await h.service.state))
        await c.close()
        try await h.waitFor { $0 == .running }
        #expect(await h.service.core.suspenders.isEmpty)
        #expect(try await h.stop() == 0)
    }

    /// Review 6: two suspends from one process (nested commands) count: the inner `Resume` leaves the engine suspended for the
    /// outer one.
    @Test func nestedSuspendsInOneProcessCount() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let outer = Self.suspender(h), inner = Self.suspender(h)
        _ = try await outer.send(Suspend(reason: "outer", holderPid: getpid()), ownerKey: h.ownerKey)
        _ = try await inner.send(Suspend(reason: "inner", holderPid: getpid()), ownerKey: h.ownerKey)
        _ = try await inner.send(Resume(), ownerKey: h.ownerKey)
        await inner.close()
        #expect(Self.isSuspended(await h.service.state), "the outer suspend still stands")
        _ = try await outer.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        await outer.close()
        #expect(try await h.stop() == 0)
    }

    /// Review 7: a `Suspend` that arrives while the last `Resume`'s resume is still under way waits for it, then quits the
    /// engine it brought back: when it is acknowledged, the engine lock is free.
    @Test func suspendDuringResumeQuitsAgain() async throws {
        let h = try ServiceHarness()
        let opens = Counter()
        var deps = h.deps()
        let open = deps.openStore
        deps.openStore = { paths in
            if opens.next() == 2 { Thread.sleep(forTimeInterval: 0.5) }   // the resume's Store open is slow
            return try open(paths)
        }
        h.start(deps)
        try await h.waitFor { $0 == .running }
        let first = Self.suspender(h), second = Self.suspender(h)
        _ = try await first.send(Suspend(reason: "first", holderPid: getpid()), ownerKey: h.ownerKey)
        _ = try await first.send(Resume(), ownerKey: h.ownerKey)
        await first.close()
        _ = try await second.send(Suspend(reason: "second", holderPid: getpid()), ownerKey: h.ownerKey)
        #expect(Self.isSuspended(await h.service.state))
        #expect(opens.value == 2, "the resume finished before the second suspend was answered")
        do { _ = try EngineLock.acquire(paths: h.paths) } catch { Issue.record("the engine lock is still held: \(error)") }
        _ = try await second.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        await second.close()
        #expect(try await h.stop() == 0)
    }

    /// SVC-6 fix-check (nit): a suspension nested inside another in the same process cannot take the lock the outer one
    /// holds, and says so (not "another engine is running"); the outer suspension is unaffected.
    @Test func nestedSuspensionInOneProcessSaysSo() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let (paths, key) = (h.paths, h.ownerKey)
        let inner: (any Error)? = try await EngineSuspension.withEngineSuspended(paths: paths, reason: "outer", ownerKey: { key }) { (_: EngineLock) async -> (any Error)? in
            do {
                try await EngineSuspension.withEngineSuspended(paths: paths, reason: "inner", ownerKey: { key }) { (_: EngineLock) async in }
                return nil
            } catch {
                return error
            }
        }
        #expect(inner as? EngineSuspensionError == .heldByThisProcess, "\(String(describing: inner))")
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// SVC-6 fix-check (M1): a `Suspend` in the resume window whose resume lands in `waitingForLock` (another holder took the
    /// lock first) waits for the state, not for the resume task, which keeps retrying the lock: the suspend is answered,
    /// and so is every request behind it.
    @Test func suspendDuringResumeWaitingForLockDoesNotStall() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let first = Self.suspender(h), second = Self.suspender(h)
        _ = try await first.send(Suspend(reason: "first", holderPid: getpid()), ownerKey: h.ownerKey)
        var held: EngineLock? = try EngineLock.acquire(paths: h.paths)   // another holder, before the resume can re-take it
        _ = try await first.send(Resume(), ownerKey: h.ownerKey)
        await first.close()
        _ = try await second.send(Suspend(reason: "second", holderPid: getpid()), ownerKey: h.ownerKey, timeout: .seconds(10))
        _ = try await second.send(Resume(), ownerKey: h.ownerKey, timeout: .seconds(10))
        await second.close()
        try await h.waitFor { if case .waitingForLock = $0 { true } else { false } }
        withExtendedLifetime(held) {}
        held = nil
        try await h.waitFor { $0 == .running }
        #expect(try await h.stop() == 0)
    }

    /// Review 4: a restart deferred until resume is not lost when the resume cannot take the lock (`waitingForLock`): the
    /// service exits 75 there.
    @Test func deferredRestartExitsWhenResumeWaitsForLock() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h), app = h.client()
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        let held = try EngineLock.acquire(paths: h.paths)
        #expect(try await app.send(RestartForUpgrade(), ownerKey: h.ownerKey) == Accepted(deferredUntilResume: true))
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        #expect(await h.exitCode == EngineServiceConfig.upgradeExitCode)
        withExtendedLifetime(held) {}
        await c.close()
        await app.close()
    }

    @Test func holdWhileSuspendedRefused() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h), app = h.client()
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        await #expect(throws: WireError.refused("engine suspended (pid \(getpid()))")) {
            _ = try await app.send(HoldForUpgrade(leaseSeconds: 600, holder: "app"), ownerKey: h.ownerKey)
        }
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        await c.close()
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// Ruling 12 acknowledges a `Suspend` at once in `failed` (and `crashLoop`, `waitingForLock`): nothing is recorded, and
    /// nothing needs to be. The body holds `EngineLock` throughout, so a `Recheck` during it starts the engine only as far as
    /// `waitingForLock`; the engine runs once the body's lock is released.
    @Test func recheckDuringBodyInFailedWaitsForTheLock() async throws {
        let h = try ServiceHarness()
        let doctors = Counter()
        h.start(h.deps(doctor: { _ in doctors.next() == 1 ? failingReport : passingReport }))
        try await h.waitFor { if case .failed = $0 { true } else { false } }
        let key = h.ownerKey, paths = h.paths
        let app = h.client()
        let service = try #require(h.service)
        let during: (Bool, Bool) = try await EngineSuspension.withEngineSuspended(paths: paths, reason: "test", ownerKey: { key }) { _ in
            _ = try await app.send(Recheck(), ownerKey: key)
            let state = await service.awaitState(where: { state in
                switch state {
                case .waitingForLock, .running: true
                default: false
                }
            })
            let waiting: Bool = if case .waitingForLock = state { true } else { false }
            return (waiting, EngineLock.isHeldInProcess(paths: paths))
        }
        #expect(during.0, "the restarted engine waits for the body's lock")
        #expect(during.1, "the body still held the lock")
        try await h.waitFor { $0 == .running }
        await app.close()
        #expect(try await h.stop() == 0)
    }

    /// After the last `Resume`, the lock held elsewhere: `waitingForLock`, then `running` once it is free.
    @Test func resumeThatCannotReacquireWaitsForLock() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h)
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        var other: EngineLock? = try EngineLock.acquire(paths: h.paths)
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { if case .waitingForLock = $0 { true } else { false } }
        other = nil
        try await h.waitFor { $0 == .running }
        _ = other
        await c.close()
        #expect(try await h.stop() == 0)
    }

    /// SVC-3 review ruling: the service's hold survives Suspend → Resume: the new engine is built held (no tick runs
    /// unheld), and the update hold still stands after the last Resume.
    @Test func serviceHoldSurvivesSuspendResume() async throws {
        let h = try ServiceHarness()
        h.start()
        try await h.waitFor { $0 == .running }
        let c = Self.suspender(h), app = h.client()
        _ = try await app.send(HoldForUpgrade(leaseSeconds: 600, holder: "app"), ownerKey: h.ownerKey)
        #expect(await h.service.engineHold == "update waiting")
        _ = try await c.send(Suspend(reason: "test", holderPid: getpid()), ownerKey: h.ownerKey)
        _ = try await c.send(Resume(), ownerKey: h.ownerKey)
        try await h.waitFor { $0 == .running }
        #expect(await h.service.engineHold == "update waiting", "the resumed engine was built held")
        _ = try await app.send(ReleaseHold(holder: "app"), ownerKey: h.ownerKey)
        #expect(await h.service.engineHold == nil)
        await c.close()
        await app.close()
        #expect(try await h.stop() == 0)
    }
}
