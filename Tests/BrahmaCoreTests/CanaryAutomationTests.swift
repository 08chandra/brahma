import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// A lock-guarded value a test changes under a running gate (the fake CLI fingerprint, the macOS build).
final class CanaryBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value { get { lock.withLock { _value } } set { lock.withLock { _value = newValue } } }
}

/// A canary whose verdict the test sets; it verifies exactly the key it was asked about and records each run's key.
final class AutoCanary: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _passes: Bool
    private var _keys: [SandboxCanaryKey] = []
    private var _specs: [SandboxCanary.TurnSpec?] = []
    private var _verifiedShape: String?
    init(passes: Bool) { _passes = passes }
    var passes: Bool { get { lock.withLock { _passes } } set { lock.withLock { _passes = newValue } } }
    /// A shape the run reports verifying instead of the asked key's (a canary turn that compiled differently: S7c fix round 1, M5).
    var verifiedShape: String? { get { lock.withLock { _verifiedShape } } set { lock.withLock { _verifiedShape = newValue } } }
    var keys: [SandboxCanaryKey] { lock.withLock { _keys } }
    var shapes: [String] { keys.map(\.shape) }
    var specs: [SandboxCanary.TurnSpec?] { lock.withLock { _specs } }

    private func verdict(_ key: SandboxCanaryKey, spec: SandboxCanary.TurnSpec?) -> CanaryRun {
        let (ok, shape) = lock.withLock { _keys.append(key); _specs.append(spec); return (_passes, _verifiedShape) }
        var verified = key
        if let shape { verified.shape = shape }
        return CanaryRun(items: [DoctorItem(name: "sandbox-backend", status: .pass, detail: "fake"),
                                 DoctorItem(name: "sandbox-canary", status: ok ? .pass : .fail, detail: ok ? "fake pass" : "fake leak"),
                                 DoctorItem(name: "sandbox-helpers", status: .pass, detail: "fake")],
                         verified: verified)
    }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             settings: ClaudeSettings?) async -> CanaryRun {
        verdict(key, spec: settings.map(SandboxCanary.TurnSpec.init(settings:)))
    }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             spec: SandboxCanary.TurnSpec) async -> CanaryRun {
        verdict(key, spec: spec)
    }
}

/// A world whose gate reads a fake CLI fingerprint and macOS build the test can change.
struct AutoWorld {
    let world: World
    let canary: AutoCanary
    let size: CanaryBox<Int64>
    let build: CanaryBox<String>

    init(passes: Bool, watchSeconds: Double = 60, retryAfter: TimeInterval = 0) throws {
        let canary = AutoCanary(passes: passes)
        let size = CanaryBox<Int64>(1000), build = CanaryBox("25C56")
        let claude = try FakeTools.script("claude", "# CanaryAutomationTests fixture\nexit 0")
        var gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: retryAfter,
                                     fingerprint: { _ in CLIFingerprint(realPath: "/opt/claude/2.1.325", size: size.value, mtime: 7) })
        gate.fingerprintCacheSeconds = 0
        gate.canaryWatchSeconds = watchSeconds
        gate.macOSBuild = { build.value }
        self.canary = canary; self.size = size; self.build = build
        world = try World(sandboxCanary: gate)
    }

    var cliKey: String { CLIFingerprint(realPath: "/opt/claude/2.1.325", size: size.value, mtime: 7).key }
    func rows() throws -> Int { try world.store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary") ?? 0 } }
    func requests(_ a: Agent) -> [TurnRequest] { world.fake.requests.filter { $0.agent.id == a.id } }
    func idle() async throws { try await world.orchestrator.waitUntilIdle(timeout: .seconds(300)) }
    func start() async throws {
        try await world.orchestrator.startForTest()
        try await idle()
    }
    func sandboxCheckAlerts(_ c: Company, open: Bool = false) throws -> [Ask] {
        try world.store.asks(companyId: c.id).filter {
            $0.kind == .engineAlert && $0.subjectId == EngineAlerts.askSubject(reason: EngineAlerts.sandboxCheckReason)
                && (!open || $0.status == .pendingOwner)
        }
    }
    func waitingEvents(_ c: Company) throws -> [String] {
        try world.store.events(afterId: 0, companyId: c.id).map(\.text).filter { $0.hasPrefix("sandbox not verified") }
    }
}

@Suite(.scratch, .serialized) struct CanaryAutomationTests {
    /// Addendum §5: the macOS build is part of the key. A pass for build 25C56 does not verify 25D5: the agent is unverified
    /// again and a canary is scheduled for the new key.
    @Test func keyChangesWhenMacOSBuildChanges() async throws {
        let w = try AutoWorld(passes: true)
        let company = try w.world.company("Vault", profile: .sandboxed)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try w.world.dm(company, eng, "go")
        try await w.world.cycle()
        try await w.idle()
        try await w.world.cycle()
        #expect(w.requests(eng).count == 1)
        #expect(w.canary.keys.map(\.macOSBuild) == ["25C56"])
        #expect(try w.rows() == 1)
        w.build.value = "25D5"
        try w.world.dm(company, eng, "again")
        try await w.world.cycle()
        #expect(w.requests(eng).count == 1, "a pass for another macOS build does not verify this one")
        try await w.idle()
        #expect(w.canary.keys.map(\.macOSBuild) == ["25C56", "25D5"])
        try await w.world.cycle()
        #expect(w.requests(eng).count == 2)
        let stored = try await w.world.store.writer.read { db in try String.fetchAll(db, sql: "SELECT macOSBuild FROM sandboxCanary ORDER BY macOSBuild") }
        #expect(stored == ["25C56", "25D5"])
        let a = SandboxCanaryKey(fingerprint: "f", shape: "s", osVersion: "o", macOSBuild: "25C56")
        let b = SandboxCanaryKey(fingerprint: "f", shape: "s", osVersion: "o", macOSBuild: "25D5")
        #expect(a != b); #expect(a.text != b.text); #expect(Set([a, b]).count == 2)
    }

    /// B14: at engine start the canary runs for the running sandboxed company's shape before any agent asks; the owner sees
    /// nothing on a pass, and the agent's first turn launches without waiting.
    @Test func automaticRunAtFirstLaunch() async throws {
        let w = try AutoWorld(passes: true)
        let company = try w.world.company("Vault", profile: .sandboxed)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        #expect(w.canary.keys.count == 1, "exactly one canary for the company's shape, with no agent asking")
        #expect(try w.rows() == 1)
        #expect(try w.waitingEvents(company).isEmpty, "no activity line")
        #expect(try w.sandboxCheckAlerts(company).isEmpty, "no ask")
        #expect(try w.world.store.asks(companyId: company.id, statuses: [.pendingOwner]).isEmpty, "nothing pending")
        #expect(await w.world.orchestrator.canaryWaiting.isEmpty)
        try w.world.dm(company, eng, "go")
        try await w.world.cycle()
        #expect(w.requests(eng).count == 1, "the first turn launches without waiting for a canary")
        #expect(w.canary.keys.count == 1)
        #expect(try w.waitingEvents(company).isEmpty)
    }

    /// Prewarm reuses `brahma canary run`'s shape selection: companies whose turns compile to one shape share a run.
    @Test func oneRunPerDistinctShape() async throws {
        let w = try AutoWorld(passes: true)
        _ = try w.world.company("Alpha", profile: .sandboxed)
        _ = try w.world.company("Beta", profile: .sandboxed)
        let gamma = try w.world.company("Gamma", profile: .sandboxed)
        try w.world.store.updateSandbox(companyId: gamma.id, SandboxPatch(allowLocalBinding: false), userHome: w.world.userHome)
        _ = try w.world.company("Open", profile: .workspace)
        #expect(SandboxCanary.shapes(of: try w.world.store.companies()).count == 2)
        try await w.start()
        // One at a time: the second shape runs at a later tick.
        for _ in 0..<3 { try await w.world.cycle(); try await w.idle() }
        #expect(w.canary.keys.count == 2, "\(w.canary.keys.map(\.shape))")
        #expect(Set(w.canary.shapes).count == 2)
        #expect(try w.rows() == 2)
        for _ in 0..<2 { try await w.world.cycle(); try await w.idle() }
        #expect(w.canary.keys.count == 2, "a verified key is not run again")
    }

    /// Addendum §6: the watch re-computes the keys every `canaryWatchSeconds`; a new CLI build or an owner-file edit schedules a
    /// run with no agent waiting.
    @Test func keyChangeTriggersARun() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        _ = try w.world.company("Vault", profile: .sandboxed)
        try await w.start()
        #expect(w.canary.keys.count == 1)
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        #expect(w.canary.keys.count == 1, "an unchanged key is not run again")
        w.size.value += 1
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        #expect(w.canary.keys.count == 2, "a new CLI build is verified before any agent asks")
        #expect(await w.world.orchestrator.canaryWaiting.isEmpty)
        let probes = CanaryProbes.url(paths: w.world.paths)
        try BrahmaPaths.ensurePrivateDirectory(probes.deletingLastPathComponent())
        try Data("/bin/cat \"$CANARY_HOME_FILE\"\n".utf8).write(to: probes)
        #expect(chmod(probes.path, 0o600) == 0)
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        #expect(w.canary.keys.count == 3, "an owner-file edit is verified before any agent asks")
        #expect(try w.rows() == 3)
        // The watch's period: with the default 60 awake seconds, a change right after a watch waits for the next one.
        let slow = try AutoWorld(passes: true)
        _ = try slow.world.company("Vault", profile: .sandboxed)
        try await slow.start()
        slow.size.value += 1
        await slow.world.orchestrator.canaryWatch()
        try await slow.idle()
        #expect(slow.canary.keys.count == 1, "the watch runs at most every canaryWatchSeconds")
    }

    /// A failure raises the pinned sandbox-check alert once (`.allCompanies(.sandboxCheck)`), agents wait as today, and the
    /// next pass answers the alert and starts them.
    @Test func failureRaisesSandboxCheckAndAgentsWait() async throws {
        let w = try AutoWorld(passes: false)
        let company = try w.world.company("Vault", profile: .sandboxed)
        let open = try w.world.company("Open", profile: .workspace)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        #expect(w.canary.keys.count == 1)
        #expect(try w.sandboxCheckAlerts(company).count == 1)
        #expect(try w.sandboxCheckAlerts(open).count == 1, "an all-companies alert")
        try w.world.dm(company, eng, "go")
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(eng).isEmpty, "the agent waits while the canary fails")
        #expect(try w.sandboxCheckAlerts(company).count == 1, "raised once while open")
        w.canary.passes = true
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(try w.rows() == 1)
        #expect(w.requests(eng).count == 1)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty, "the pass answers the alert")
        #expect(try w.waitingEvents(company).isEmpty)
    }

    /// Nothing starts under the owner's stop: neither prewarm nor the watch runs a canary; after the resume they do.
    @Test func nothingStartsUnderTheStop() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        _ = try w.world.company("Vault", profile: .sandboxed)
        try w.world.store.emergencyStop(note: nil, by: "owner", now: w.world.clock.now)
        try await w.start()
        #expect(w.canary.keys.isEmpty, "prewarm ran a canary under the stop")
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.canary.keys.isEmpty, "the watch ran a canary under the stop")
        _ = try w.world.store.resumeAfterStop(now: w.world.clock.now)
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.canary.keys.count == 1, "after the resume the canary runs")
        #expect(try w.rows() == 1)
    }

    /// The engine computes the key of its automatic run before running it (`SandboxCanary.compiledShape`): that shape must be
    /// the one the run then verifies, or the run at start would never be the one agents need. The compile plants nothing in
    /// the owner's home and leaves nothing behind. The run's key carries this Mac's build and the CLI build alone.
    @Test func prewarmShapeIsTheRunsShape() async throws {
        let w = try CanaryWorld()
        let before = try FileManager.default.contentsOfDirectory(atPath: w.userHome.path)
        let shape = try SandboxCanary.compiledShape(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", spec: .standard)
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.userHome.path) == before, "nothing planted in the owner's home")
        #expect(w.leftovers().isEmpty)
        let run = await w.run(w.canary())
        let verified = try #require(run.verified, "\(run.items)")
        #expect(verified.shape == shape)
        #expect(verified.macOSBuild == MacOSBuild.current())
        #expect(run.cliKey == (try CLIFingerprint.of(claudePath: w.claude.path).key))
        let local = SandboxCanary.TurnSpec(allowedDomains: [], webDomains: [], allowLocalBinding: false)
        #expect(try SandboxCanary.compiledShape(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", spec: local) != shape)
    }

    /// B15: the upgrade drops every pass (the probe part of every key changed) and adds the new columns and the hold setting.
    @Test func upgradeDropsOldPasses() throws {
        let root = try tempDir()
        let path = root.appending(path: "old.sqlite").path
        let pool = try DatabasePool(path: path)
        try Migrations.migrator().migrate(pool, upTo: "vC-changes-quote")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO sandboxCanary (cliFingerprint, settingsShape, osVersion, cliVersion, passedAt, detail)
                VALUES ('fp', 'shape', 'Version 26.2 (Build 25C56)', '2.1.325', '2026-11-01 00:00:00.000', 'old pass')
                """)
        }
        try pool.close()
        let store = try Store(path: path, migrations: .apply)
        let columns = try store.writer.read { db in try db.columns(in: "sandboxCanary").map(\.name) }
        #expect(Set(columns).isSuperset(of: ["cliFingerprint", "settingsShape", "osVersion", "macOSBuild", "cliKey", "cliVersion", "passedAt", "detail"]))
        #expect(try store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary") } == 0)
        let primary = try store.writer.read { db in try db.primaryKey("sandboxCanary").columns }
        #expect(primary == ["cliFingerprint", "settingsShape", "osVersion", "macOSBuild"])
        #expect(try store.holdClaudeUpdates() == false)
        #expect(store.testedClaude() == nil)
        // A pass now records the build and the CLI key; the newest row is the tested build.
        let key = SandboxCanaryKey(fingerprint: "fp2", shape: "s", osVersion: "o", macOSBuild: "25C56", cliVersion: "2.1.325")
        try store.recordCanary(key, cliKey: "cli-a", detail: "t", now: Date(timeIntervalSince1970: 100), resolveAlert: false)
        let newer = SandboxCanaryKey(fingerprint: "fp3", shape: "s", osVersion: "o", macOSBuild: "25C56", cliVersion: "2.1.326")
        try store.recordCanary(newer, cliKey: "cli-b", detail: "t", now: Date(timeIntervalSince1970: 200), resolveAlert: false)
        #expect(try store.sandboxVerified(key)); #expect(try store.sandboxVerified(newer))
        #expect(store.testedClaude()?.cliKey == "cli-b"); #expect(store.testedClaude()?.cliVersion == "2.1.326")
        #expect(store.claudeBuildTested(cliKey: "cli-a")); #expect(!store.claudeBuildTested(cliKey: "cli-c"))
        // The export (and so the restore of one) still empties the recreated table: passes are this machine's.
        let copy = root.appending(path: "export.sqlite")
        try store.writer.writeWithoutTransaction { db in try db.execute(sql: "VACUUM INTO ?", arguments: [copy.path]) }
        try CompanyExporter.subset(copy, companyId: "no-such-company")
        let exported = try DatabaseQueue(path: copy.path)
        #expect(try exported.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary") } == 0)
        try exported.close()
    }

    /// SVC-9 ruling C: the last verdict is kept for the service's status: a run's own, and at a start what the Store remembers
    /// (the newest pass, or a failure whose alert is still open).
    @Test func lastVerdictIsKeptForTheStatus() async throws {
        let w = try AutoWorld(passes: true)
        _ = try w.world.company("Open", profile: .workspace)
        #expect(w.world.orchestrator.gauges.canary == nil)
        #expect(w.world.orchestrator.gauges.lastTickAt == nil)
        try await w.start()
        #expect(w.world.orchestrator.gauges.canary?.passed == true)
        #expect(try w.world.store.lastCanaryVerdict()?.passed == true)
        await w.world.orchestrator.tick()
        #expect(w.world.orchestrator.gauges.lastTickAt != nil)
        try await w.idle()

        let failing = try AutoWorld(passes: false)
        _ = try failing.world.company("Open", profile: .workspace)
        #expect(try failing.world.store.lastCanaryVerdict() == nil)
        try await failing.start()
        let verdict = try #require(failing.world.orchestrator.gauges.canary)
        #expect(!verdict.passed && !verdict.detail.isEmpty)
        #expect(try failing.world.store.lastCanaryVerdict()?.passed == false)
        #expect(verdict.at != nil)
    }

    /// SVC-9 fix-check N4: acknowledging a failed check's alert does not bring the older pass back: the newest run decides, and
    /// the verdict says when it was.
    @Test func anAcknowledgedFailureIsStillTheVerdict() throws {
        let world = try World(), store = world.store
        _ = try world.company("Open", profile: .workspace)
        func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + seconds) }
        func pass(_ build: String, _ seconds: Double, resolve: Bool = true) throws {
            try store.recordCanary(SandboxCanaryKey(fingerprint: build, shape: "s", osVersion: "o", macOSBuild: "25C56", cliVersion: build),
                                   cliKey: build, detail: "t", now: at(seconds), resolveAlert: resolve)
        }
        func fail(_ seconds: Double) throws {
            try MeasureRecorder.recordCanary(store: store, passed: false, now: at(seconds))
            try EngineAlerts.raise(store: store, text: "Sandbox check failed", now: at(seconds), reason: EngineAlerts.sandboxCheckReason,
                                   scope: .allCompanies(.sandboxCheck))
        }
        func acknowledge() throws {
            let open = try store.writer.read { db in try Ask.filter(Column("status") == AskStatus.pendingOwner.rawValue).fetchAll(db) }
            for ask in open { _ = try store.acknowledge(askId: ask.id, now: at(1000), owner: .test) }
        }
        try pass("2.1.1", 0)
        #expect(try store.lastCanaryVerdict() == .init(passed: true, detail: "claude 2.1.1", at: at(0)))
        try fail(100)
        #expect(try store.lastCanaryVerdict() == .init(passed: false, detail: "its alert is still open", at: at(100)))
        try acknowledge()
        #expect(try store.lastCanaryVerdict() == .init(passed: false, detail: "no check passed since", at: at(100)))
        try pass("2.1.2", 200)
        #expect(try store.lastCanaryVerdict() == .init(passed: true, detail: "claude 2.1.2", at: at(200)))
        // Another key's pass while the alert is open, then the failing one again: its alert files no second ask.
        try fail(300)
        try pass("2.1.3", 400, resolve: false)
        try fail(500)
        try acknowledge()
        #expect(try store.lastCanaryVerdict()?.at == at(500) && store.lastCanaryVerdict()?.passed == false)
    }

    // MARK: S7c fix round 1

    /// M5: a spec run that verified another shape than its key's (the cached compiled shape went stale) forgets that spec's
    /// cached shape and drops the key from the engine's wants, so the next watch compiles the shape again.
    @Test func staleSpecShapeIsForgotten() async throws {
        let w = try AutoWorld(passes: true)
        _ = try w.world.company("Open", profile: .workspace)
        w.canary.verifiedShape = "another-shape"
        try await w.start()
        #expect(w.canary.keys.count == 1)
        let key = try #require(w.canary.keys.first)
        #expect(try w.rows() == 0, "a run that verified another shape records nothing")
        #expect(await w.world.orchestrator.canarySpecShapes["standard"] == nil, "the stale compiled shape is forgotten")
        #expect(await w.world.orchestrator.canaryWanted[key.text] == nil, "and its key is no longer wanted")
        // The next refresh compiles the shape again and asks again.
        w.canary.verifiedShape = nil
        await w.world.orchestrator.canaryPrewarm()
        try await w.idle()
        #expect(await w.world.orchestrator.canarySpecShapes["standard"] != nil)
        #expect(w.canary.keys.count == 2)
        #expect(try w.rows() == 1)
    }

    // MARK: S7c fix round 2

    /// I-new: a canary turn that keeps verifying another shape than its key's (the run's compile and the engine's cached
    /// compile disagree every time) keeps its back-off. The recompiled shape is the same, so the key text is the same, and
    /// neither the watch nor an agent waiting on the build under the hold runs it again before its retry delay. A genuinely
    /// new key (a new CLI build) still runs at once.
    @Test func recurringShapeMismatchKeepsItsBackOff() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0, retryAfter: 600)
        let company = try w.world.company("Open", profile: .workspace)
        let dev = try w.world.hire(company, "dev-1", role: "engineer")
        try w.world.store.setHoldClaudeUpdates(true)
        w.canary.verifiedShape = "another-shape"
        try await w.start()
        #expect(w.canary.keys.count == 1)
        let key = try #require(w.canary.keys.first)
        try w.world.dm(company, dev, "go")
        for _ in 0..<6 {
            await w.world.orchestrator.canaryWatch()
            try await w.idle()
            try await w.world.cycle(); try await w.idle()
        }
        #expect(w.canary.keys.count == 1, "the same key ran again inside its back-off: \(w.canary.keys.count) runs")
        #expect(w.requests(dev).isEmpty, "the agent still waits on the untested build")
        #expect(await w.world.orchestrator.canaryFailures[key.text] == 1, "the failure is still counted (the delay keeps doubling)")
        // A new CLI build is a new key: it runs at once.
        w.size.value += 1
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        #expect(w.canary.keys.count == 2)
        #expect(w.canary.keys.last?.text != key.text)
    }

    /// M6: the watch does nothing until the engine's start ran the prewarm: a test (or engine) that ticks past
    /// `canaryWatchSeconds` without `start()` never sees a canary it did not ask for.
    @Test func watchWaitsForThePrewarm() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        _ = try w.world.company("Vault", profile: .sandboxed)
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.canary.keys.isEmpty, "no watch before the prewarm")
        try await w.start()
        #expect(w.canary.keys.count == 1)
        w.size.value += 1
        await w.world.orchestrator.canaryWatch()
        try await w.idle()
        #expect(w.canary.keys.count == 2, "after the prewarm the watch runs")
    }
}
