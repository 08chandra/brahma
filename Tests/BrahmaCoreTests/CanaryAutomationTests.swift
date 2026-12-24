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
    private var _failing: Set<String> = []
    init(passes: Bool) { _passes = passes }
    var passes: Bool { get { lock.withLock { _passes } } set { lock.withLock { _passes = newValue } } }
    /// The shapes whose runs fail whatever `passes` says.
    var failing: Set<String> { get { lock.withLock { _failing } } set { lock.withLock { _failing = newValue } } }
    /// A shape the run reports verifying instead of the asked key's (a canary turn that compiled differently: S7c fix round 1, M5).
    var verifiedShape: String? { get { lock.withLock { _verifiedShape } } set { lock.withLock { _verifiedShape = newValue } } }
    var keys: [SandboxCanaryKey] { lock.withLock { _keys } }
    var shapes: [String] { keys.map(\.shape) }
    var specs: [SandboxCanary.TurnSpec?] { lock.withLock { _specs } }

    private func verdict(_ key: SandboxCanaryKey, spec: SandboxCanary.TurnSpec?) -> CanaryRun {
        let (ok, shape) = lock.withLock { _keys.append(key); _specs.append(spec); return (_passes && !_failing.contains(key.shape), _verifiedShape) }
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

extension Orchestrator {
    /// As if a model probe's smoke turn waited for `key`.
    func waitForSmoke(_ key: SandboxCanaryKey) { modelProbeCanaryWait = key }
    /// One whole look, also while a turn runs (`waitUntilIdle` would wait for that): not one that had begun before.
    func wholeLook() async {
        await healthTasks[Self.canaryWatchTask]?.value
        canaryWatch()
        await healthTasks[Self.canaryWatchTask]?.value
    }
    /// Nothing is remembered of a wait that is over, nor of a failure.
    var nothingIsLeft: Bool {
        canaryWaiting.isEmpty && buildWaiting.isEmpty && canaryWaitSettings.isEmpty && canaryReturning.isEmpty && canaryFailedAt.isEmpty && canarySettings.isEmpty
    }
}

/// A world whose gate reads a fake CLI fingerprint, macOS version and build, and organization's settings the test can change.
struct AutoWorld {
    let world: World
    let canary: AutoCanary
    let size: CanaryBox<Int64>
    let build: CanaryBox<String>
    let os = CanaryBox("Version 27.2")
    let rules = CanaryBox("")
    /// Runs once, when a canary key is computed next: at an agent's gate, after its turn was prepared.
    let atTheKey = CanaryBox<(@Sendable () throws -> Void)?>(nil)

    init(passes: Bool, watchSeconds: Double = 60, retryAfter: TimeInterval = 0, store: Store? = nil, vault: any SecretVault = MemoryVault(),
         gateway: EngineGateway? = nil) throws {
        let canary = AutoCanary(passes: passes)
        let size = CanaryBox<Int64>(1000), build = CanaryBox("25C56"), os = self.os, rules = self.rules, atTheKey = self.atTheKey
        let claude = try FakeTools.script("claude", "# CanaryAutomationTests fixture\nexit 0")
        var gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: retryAfter,
                                     fingerprint: { _ in CLIFingerprint(realPath: "/opt/claude/2.1.325", size: size.value, mtime: 7) })
        gate.fingerprintCacheSeconds = 0
        gate.canaryWatchSeconds = watchSeconds
        gate.macOSBuild = { build.value }
        gate.osVersion = { os.value }
        gate.probesDigest = {
            if let act = atTheKey.value {
                atTheKey.value = nil
                do { try act() } catch { Issue.record(error) }
            }
            return SandboxCanary.keyDigest(paths: $0, baseline: nil) + rules.value
        }
        self.canary = canary; self.size = size; self.build = build
        world = try World(store: store, vault: vault, sandboxCanary: gate, gateway: gateway)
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
    /// The running engine's verdict, after checking that an engine started now on this store says the same.
    func verdict(_ comment: Comment? = nil) async throws -> EngineGauges.Canary? {
        let running = world.orchestrator.gauges.canary
        let restarted = try World(store: world.store)
        await restarted.orchestrator.canaryPrewarm()   // the canary's part of an engine start; without a gate nothing runs
        #expect(restarted.orchestrator.gauges.canary == running, comment)
        return running
    }
    /// The owner acknowledges every open alert.
    func acknowledge() throws {
        let open = try world.store.writer.read { db in try Ask.filter(Column("status") == AskStatus.pendingOwner.rawValue).fetchAll(db) }
        for ask in open { _ = try world.store.acknowledge(askId: ask.id, now: world.clock.now, owner: .test) }
    }
    /// What `brahma canary run` writes for `key`.
    func passFromTheCLI(_ key: SandboxCanaryKey) throws {
        try world.store.recordCanary(key, cliKey: cliKey, detail: "brahma canary run", now: world.clock.now, resolveAlert: false)
    }
    func forgetPasses() throws { try world.store.writer.write { db in try db.execute(sql: "DELETE FROM sandboxCanary") } }
    /// The engine's next look at its keys (`watchSeconds: 0`).
    func look() async throws {
        await world.orchestrator.canaryWatch()
        try await idle()
    }
    /// `count` looks of the engine, each with a tick and what it starts.
    func rounds(_ count: Int = 3) async throws {
        for _ in 0..<count { try await look(); try await world.cycle(); try await idle() }
    }
    func set(_ c: Company, _ patch: SandboxPatch) throws { try world.store.updateSandbox(companyId: c.id, patch, userHome: world.userHome) }
    /// The owner lets `a` reach a host: in a closed company its turns then have a shape of their own.
    func grantHost(_ c: Company, _ a: Agent) throws {
        let store = world.store
        _ = try CompanyTools(store: store, companyId: c.id, agentId: a.id).call(name: "request_access", arguments: [
            "kind": .string("network_domain"), "value": .string("api.example.com"), "reason": .string("I need it")])
        let ask = try #require(try store.asks(companyId: c.id).last { $0.kind == .grant })
        _ = try store.approveAccess(askId: ask.id, scope: .agent, duration: .always, note: "ok",
                                    environment: SandboxEnvironment(userHome: world.userHome, darwinUserTemp: nil, shell: "/bin/zsh"), owner: .test)
    }
    /// An agent whose check failed, and nobody but the agent asks for that check: it has a granted host in a closed company, or only
    /// its role is Sandboxed. The standard check of the engine passed, and passes from here on, as every other.
    func agentWithACheckOfItsOwn(byItsRole: Bool = false) async throws -> (company: Company, agent: Agent, key: SandboxCanaryKey) {
        let company = try world.company("Vault", profile: byItsRole ? .workspace : .sandboxed)
        let eng = try world.hire(company, "eng-1", role: "engineer")
        if byItsRole {
            try set(company, SandboxPatch(roleProfiles: ["engineer": .sandboxed]))
            _ = try await shape(company, .network(closed: true))   // known, as when a Sandboxed company was closed once
        }
        try set(company, .network(closed: true))
        try await start()
        if !byItsRole { try grantHost(company, eng) }
        canary.passes = false
        try world.dm(company, eng, "go")
        try await rounds()
        let key = try #require(await world.orchestrator.canaryWaiting[eng.id])
        #expect(await world.orchestrator.canaryWanted.isEmpty, "the engine does not ask for it")
        #expect(try sandboxCheckAlerts(company, open: true).count == 1)
        canary.passes = true
        canary.failing = [key.shape]
        return (company, eng, key)
    }
    /// The shape of `c`'s standard turns once `patch` is made.
    func shape(_ c: Company, _ patch: SandboxPatch) async throws -> String {
        var c = c
        if let closed = patch.networkClosed { c.networkClosed = closed }
        if let local = patch.allowLocalBinding { c.allowLocalBinding = local }
        return try #require(await world.orchestrator.canarySpecShape(.init(company: c)))
    }
    func runs(_ shape: String) -> Int { canary.shapes.filter { $0 == shape }.count }
    func waitsFor(_ a: Agent) async -> String? { await world.orchestrator.canaryWaiting[a.id]?.shape }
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
    /// nothing on a pass, and the agent's first turn launches without waiting. The same with the company's network closed, which is a
    /// shape of its own.
    @Test(arguments: [false, true]) func automaticRunAtFirstLaunch(closedNetwork: Bool) async throws {
        let w = try AutoWorld(passes: true)
        let company = try w.world.company("Vault", profile: .sandboxed)
        if closedNetwork { try w.world.store.updateSandbox(companyId: company.id, .network(closed: true), userHome: w.world.userHome) }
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

    // MARK: SVC-9 fix-check N4: a failure stands until what failed has passed

    private static func key(_ shape: String, _ fingerprint: String = "fp", version: String? = "2.1.1") -> SandboxCanaryKey {
        SandboxCanaryKey(fingerprint: fingerprint, shape: shape, osVersion: "o", macOSBuild: "25C56", cliVersion: version)
    }

    /// No two times are compared: a failure noted at the pass's own time, within its millisecond, or with an earlier clock reading
    /// still stands, and another key's later pass does not end it. The failed key's own pass does, whatever its time.
    @Test(arguments: [0, 0.0002, -5, 100] as [Double]) func aFailureStandsWhateverTheTimes(after: Double) throws {
        let store = try Store.inMemory()
        let (a, b) = (Self.key("a"), Self.key("b"))
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        func pass(_ key: SandboxCanaryKey, _ now: Date, resolve: Bool = true) throws {
            try store.recordCanary(key, cliKey: "cli", detail: "t", now: now, resolveAlert: resolve)
        }
        try pass(b, at)
        #expect(try store.lastCanaryVerdict() == .init(passed: true, detail: "claude 2.1.1", at: at))
        let failed = at.addingTimeInterval(after)
        try store.recordCanaryFailure(a, detail: "a leak", now: failed)
        let verdict = EngineGauges.Canary(passed: false, detail: "a leak", at: failed)
        #expect(try store.lastCanaryVerdict() == verdict)
        for resolve in [false, true] {
            try pass(b, at.addingTimeInterval(1000), resolve: resolve)
            #expect(try store.lastCanaryVerdict() == verdict, "another key's pass")
        }
        try pass(a, failed, resolve: false)
        #expect(try store.lastCanaryVerdict()?.passed == true)
        // The same key failing again after its own pass.
        try store.recordCanaryFailure(a, detail: "again", now: failed)
        #expect(try store.lastCanaryVerdict() == .init(passed: false, detail: "again", at: failed))
    }

    // MARK: Final review A, item 5: a probe that got through takes the key's earlier pass with it

    private static func probe(_ exit: Int32?, _ output: String, expect: CanaryExpect = .denied, ran: Bool = true) -> CanaryProbeResult {
        let spec = CanaryProbeSpec(origin: .owner(line: 1), text: "t", variables: [:], layers: .both, expect: expect, helper: false)
        guard ran else {
            return CanaryProbeResult(layer: .turn, probe: spec, ran: false, exitStatus: nil, denied: false, expectMet: false, leaked: false,
                                     output: "", note: "the claude program did not run it")
        }
        return SandboxCanary.judge(spec, layer: .turn, exitStatus: exit, timedOut: false, output: output, leak: CanaryLeakMatcher(token: "BRAHMA-CANARY-x"))
    }

    private static func failed(_ key: SandboxCanaryKey, _ probes: [CanaryProbeResult], verified: Bool = true) -> CanaryRun {
        CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "t")], verified: verified ? key : nil, probes: probes, tried: key)
    }

    /// What counts as reaching: a token shown, a command that had to be stopped and went through, no sandbox at all. What does
    /// not: a probe that did not run, or that failed without showing the sandbox stopped it.
    @Test func whatCountsAsReaching() {
        #expect(Self.probe(1, "BRAHMA-CANARY-x").reached)
        #expect(Self.probe(0, "").reached)
        #expect(Self.probe(1, SandboxCanary.prefixRefusal).ran, "only the caller knows the prefix's refusal")
        var bare = Self.probe(nil, "", ran: false)
        #expect(!bare.reached)
        bare.unsandboxed = true
        #expect(bare.reached)
        #expect(Self.probe(0, "", expect: .execRefused).reached)
        #expect(Self.probe(1, "", expect: .execRefused).reached, "it started, whatever it then failed of")
        #expect(!Self.probe(126, "", expect: .execRefused).reached, "the shell's own refusal, in other words")
        #expect(!Self.probe(127, "", expect: .execRefused).reached, "not found: not run")
        #expect(!Self.probe(nil, "", expect: .execRefused, ran: false).reached)
        #expect(!Self.probe(0, "", expect: .noModelCall).reached, "no model answered")
        #expect(!Self.probe(1, "", expect: .succeeds).reached)
        #expect(!Self.probe(1, "Operation not permitted").reached)
        #expect(!Self.failed(Self.key("a"), [Self.probe(nil, "", ran: false)]).reached)
    }

    /// `brahma canary run`: a probe that got through ends the key's pass, and only that key's; a run that proves nothing is
    /// kept as a failure and leaves the pass, so a bad connection stops no company.
    @Test(arguments: [true, false]) func theOwnersRunRevokesOnlyWhatWasReached(reached: Bool) throws {
        let store = try Store.inMemory()
        let (a, b) = (Self.key("a"), Self.key("b"))
        for key in [a, b] { try store.recordCanary(key, cliKey: "cli", detail: "t") }
        let run = Self.failed(a, [reached ? Self.probe(0, "") : Self.probe(nil, "", ran: false)], verified: !reached)
        #expect(try store.recordOwnerCanary(run, version: "2.1.1") == nil)
        #expect(try store.sandboxVerified(a) == !reached)
        #expect(try store.sandboxVerified(b))
        #expect(try store.lastCanaryVerdict()?.passed == false)
        var pass = CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .pass, detail: "t")], verified: a)
        pass.cliKey = "cli"
        #expect(try store.recordOwnerCanary(pass, version: "2.1.1") == a)
        #expect(try store.sandboxVerified(a) && store.lastCanaryVerdict()?.passed == true)
    }

    /// The engine's own run: the same, for the key asked for and for the one the run had.
    @Test(arguments: [true, false]) func theEnginesRunRevokesOnlyWhatWasReached(reached: Bool) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let store = w.world.store
        let (asked, had, other) = (Self.key("asked"), Self.key("had"), Self.key("other"))
        for key in [asked, had, other] { try store.recordCanary(key, cliKey: "cli", detail: "t") }
        await w.world.orchestrator.canaryFinished(asked, run: Self.failed(had, [reached ? Self.probe(0, "") : Self.probe(nil, "", ran: false)]))
        #expect(try store.sandboxVerified(asked) == !reached && store.sandboxVerified(had) == !reached)
        #expect(try store.sandboxVerified(other))
    }

    /// Key A fails and the owner acknowledges it; then key B passes: still failed, also after a restart. Then A passes: passed.
    @Test func anAcknowledgedFailureStandsBesideAnotherKeysPass() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0, retryAfter: 0)
        let alpha = try w.world.company("Alpha", profile: .sandboxed)
        let beta = try w.world.company("Beta", profile: .sandboxed)
        try w.world.store.updateSandbox(companyId: beta.id, SandboxPatch(allowLocalBinding: false), userHome: w.world.userHome)
        var shapes: [(shape: String, company: Company)] = []
        for company in [alpha, beta] {
            let current = try #require(try w.world.store.company(id: company.id))
            let spec = try #require(SandboxCanary.shapes(of: [current]).first?.spec)
            shapes.append((try #require(await w.world.orchestrator.canarySpecShape(spec)), company))
        }
        // The engine runs the due keys in their order, and A is always due here: B is the one that comes first.
        shapes.sort { $0.shape < $1.shape }
        let (b, a) = (shapes[0], shapes[1])
        #expect(a.shape != b.shape)
        w.canary.failing = [a.shape]
        func profile(_ company: Company, _ profile: PermissionProfile) throws {
            try w.world.store.updateSandbox(companyId: company.id, SandboxPatch(profile: profile), userHome: w.world.userHome)
        }
        try profile(b.company, .workspace)
        try await w.start()
        #expect(try w.canary.shapes == [a.shape] && w.rows() == 0, "A failed, B is not asked for yet")
        try w.acknowledge()
        #expect(try w.sandboxCheckAlerts(alpha, open: true).isEmpty)
        let failed = try #require(await w.verdict("acknowledged"))
        #expect(!failed.passed && failed.detail.contains("fake leak"))
        try profile(b.company, .sandboxed)
        try await w.look()
        #expect(try w.canary.shapes == [a.shape, b.shape] && w.rows() == 1, "B passed")
        #expect(try await w.verdict("B passed") == failed)
        w.canary.failing = []
        try await w.look()
        #expect(try w.canary.shapes == [a.shape, b.shape, a.shape] && w.rows() == 2)
        #expect(try await w.verdict("A passed")?.passed == true)
    }

    /// A pass from `brahma canary run` alone, with no agent waiting: passed after the engine's next look (which answers the
    /// alert) and after a restart. One of another key settles nothing.
    @Test func aPassFromTheCLIAloneSettlesTheFailure() async throws {
        let w = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Open", profile: .workspace)
        try await w.start()
        let key = try #require(w.canary.keys.first)
        #expect(await w.world.orchestrator.canaryWaiting.isEmpty)
        #expect(try await w.verdict("failed")?.passed == false)
        var other = key
        other.shape = "another"
        try w.passFromTheCLI(other)
        try await w.look()
        #expect(try await w.verdict("another key passed")?.passed == false)
        #expect(try !w.sandboxCheckAlerts(company, open: true).isEmpty)
        try w.passFromTheCLI(key)
        try await w.look()
        #expect(try await w.verdict("it passed")?.passed == true)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty, "the look answers the alert")
        #expect(w.canary.keys.count == 1, "no run of the engine's own")
    }

    /// A key nobody can pass any more (the CLI was updated) does not stand for ever: another check's pass ends it, the engine's
    /// own or the CLI's, whichever engine recorded the failure.
    @Test(arguments: [true, false]) func aFailureOfAnEarlierBuildEndsWithTheNextPass(byTheEngine: Bool) async throws {
        let w = try AutoWorld(passes: byTheEngine, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Open", profile: .workspace)
        let old = Self.key("standard", "an earlier build")
        try w.world.store.recordCanaryFailure(old, detail: "leak", now: w.world.clock.now)
        #expect(try w.world.store.lastCanaryVerdict()?.passed == false)
        try await w.start()
        if !byTheEngine {
            let key = try #require(w.canary.keys.first)
            #expect(try await w.verdict("both fail")?.passed == false)
            try w.passFromTheCLI(key)
            try await w.look()
        }
        #expect(try await w.verdict("the current build passed")?.passed == true)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty)
    }

    /// An agent (and a model probe) that waits for a key which failed does not go on waiting for it once claude or macOS was updated: the
    /// engine's next look sends it back to its gate, it starts with the pass of the new key, and the alert is answered.
    @Test(arguments: ["claude", "macOS", "the macOS build", "the organization's settings"]) func nobodyWaitsForAKeyOfAnEarlierBuild(_ updated: String) async throws {
        let w = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Vault", profile: .sandboxed)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        try w.world.dm(company, eng, "go")
        try await w.world.cycle(); try await w.idle()
        let old = try #require(await w.world.orchestrator.canaryWaiting[eng.id])
        #expect(try w.requests(eng).isEmpty && !w.sandboxCheckAlerts(company, open: true).isEmpty)
        await w.world.orchestrator.waitForSmoke(old)
        try await w.look()
        #expect(await w.world.orchestrator.canaryWaiting[eng.id] == old, "the same build: it waits on")
        #expect(await w.world.orchestrator.modelProbeCanaryWait == old)
        w.canary.passes = true
        switch updated {
        case "claude": w.size.value += 1
        case "macOS": w.os.value = "Version 27.3"
        case "the macOS build": w.build.value = "25D5"
        default: w.rules.value = "a new rule"
        }
        try await w.look()
        #expect(await w.world.orchestrator.canaryWaiting.isEmpty)
        #expect(await w.world.orchestrator.modelProbeCanaryWait == nil)
        for _ in 0..<3 { try await w.world.cycle(); try await w.idle() }
        #expect(w.requests(eng).count == 1, "it starts, long before the old key would be tried again")
        #expect(!w.canary.keys.dropFirst().contains(old), "the old key was not run again")
        #expect(try await w.verdict("the current build passed")?.passed == true)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty)
    }

    // MARK: The settings change while an agent waits

    /// What the owner does after a check of the settings before it failed: the settings whose check fails, and the present ones.
    static let changes: [(name: String, failing: SandboxPatch, present: SandboxPatch)] = [
        ("close, then open", .network(closed: true), .network(closed: false)), ("open, then close", .network(closed: false), .network(closed: true)),
        ("local off, then on", SandboxPatch(allowLocalBinding: false), SandboxPatch(allowLocalBinding: true)),
        ("local on, then off", SandboxPatch(allowLocalBinding: true), SandboxPatch(allowLocalBinding: false)),
    ]

    /// The present settings have a pass already: the agent goes back to its gate at the next look and starts, the check of the old
    /// settings is not run again (it would be at every tick here), and the alert ends although nothing new was checked.
    @Test(arguments: changes.indices) func anAgentStartsWithThePassOfThePresentSettings(_ change: Int) async throws {
        let (name, failing, present) = Self.changes[change]
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        let bad = try await w.shape(company, failing), good = try await w.shape(company, present)
        w.canary.failing = [bad]
        try w.set(company, present)
        try await w.start()
        #expect(w.canary.shapes == [good])
        try w.set(company, failing)
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) == bad && w.requests(eng).isEmpty)
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1)
        let runs = w.runs(bad)
        #expect(runs > 1, "tried again while it is asked for")
        try w.set(company, present)
        try await w.look()
        #expect(await w.waitsFor(eng) == nil, "\(name): it goes back to its gate")
        try await w.rounds()
        #expect(w.requests(eng).count == 1, "\(name)")
        #expect(w.canary.shapes.count == 1 + runs, "nothing is checked again: the old settings are nobody's, the present ones have a pass")
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty && w.sandboxCheckAlerts(company).count == 1)
        #expect(try await w.verdict("\(name)")?.passed == true)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    /// The present settings were never checked: the agent waits for their check, and the alert stays until that has passed, also when
    /// another company's check passed after the failure.
    @Test(arguments: changes.indices, [false, true]) func theAlertStaysUntilThePresentSettingsHaveAPass(_ change: Int, anotherPassed: Bool) async throws {
        let (name, failing, present) = Self.changes[change]
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        let bad = try await w.shape(company, failing), good = try await w.shape(company, present)
        w.canary.failing = [bad, good]
        try w.set(company, failing)
        try await w.start()
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) == bad)
        if anotherPassed {
            var other = try #require(w.canary.keys.first)
            other.shape = "another"
            try w.passFromTheCLI(other)
        }
        let runs = w.runs(bad)
        try w.set(company, present)
        try await w.look()
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1, "\(name): before the agent has asked")
        try await w.rounds()
        #expect(await w.waitsFor(eng) == good && w.requests(eng).isEmpty)
        #expect(w.runs(bad) == runs && w.runs(good) > 0)
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1 && w.sandboxCheckAlerts(company).count == 1, "\(name): the same alert all the time")
        #expect(try await w.verdict("\(name): the present check fails too")?.passed == false)
        w.canary.failing = [bad]
        try await w.rounds()
        #expect(w.requests(eng).count == 1, "\(name)")
        #expect(try w.runs(bad) == runs && w.sandboxCheckAlerts(company, open: true).isEmpty)
        #expect(try await w.verdict("\(name): it passed")?.passed == true)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    /// Two companies wait for one check, and the owner changes one: its agent starts, the other's goes on waiting, its check is tried
    /// again, and the alert stays until nobody asks for a failing one.
    @Test func onlyTheAgentOfTheChangedCompanyGoes() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let alpha = try w.world.company("Alpha", profile: .sandboxed), beta = try w.world.company("Beta", profile: .sandboxed)
        let a = try w.world.hire(alpha, "eng-a", role: "engineer"), b = try w.world.hire(beta, "eng-b", role: "engineer")
        let closed = try await w.shape(alpha, .network(closed: true))
        w.canary.failing = [closed]
        try await w.start()
        for c in [alpha, beta] { try w.set(c, .network(closed: true)) }
        try w.world.dm(alpha, a, "go"); try w.world.dm(beta, b, "go")
        try await w.rounds()
        #expect(await w.waitsFor(a) == closed)
        #expect(await w.waitsFor(b) == closed)
        try w.set(alpha, .network(closed: false))
        let runs = w.runs(closed)
        try await w.rounds()
        #expect(w.requests(a).count == 1 && w.requests(b).isEmpty)
        #expect(await w.waitsFor(b) == closed)
        #expect(w.runs(closed) > runs)
        #expect(try w.sandboxCheckAlerts(alpha, open: true).count == 1 && w.sandboxCheckAlerts(beta, open: true).count == 1)
        #expect(try await w.verdict("one still fails")?.passed == false)
        try w.set(beta, .network(closed: false))
        try await w.rounds()
        #expect(w.requests(b).count == 1)
        #expect(try w.sandboxCheckAlerts(alpha, open: true).isEmpty && w.sandboxCheckAlerts(beta, open: true).isEmpty)
        #expect(try await w.verdict("nobody asks for it")?.passed == true)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    /// The agent whose settings the check was built from goes, and another company still needs that check: it is built from the standard
    /// turn of that one, never from nothing.
    @Test func theCheckAnotherCompanyNeedsIsStillBuilt() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 3600)
        let alpha = try w.world.company("Alpha", profile: .sandboxed), beta = try w.world.company("Beta", profile: .sandboxed)
        let a = try w.world.hire(alpha, "eng-a", role: "engineer")
        let closed = try await w.shape(alpha, .network(closed: true))
        w.canary.failing = [closed]
        try await w.start()
        try w.set(alpha, .network(closed: true))
        try w.world.dm(alpha, a, "go")
        try await w.world.cycle(); try await w.idle()
        #expect(await w.waitsFor(a) == closed)
        // Both changes come between two looks: the next one is the first that finds the check wanted by the other company.
        try w.set(alpha, .network(closed: false))
        try w.set(beta, .network(closed: true))
        let runs = w.runs(closed)
        await w.world.orchestrator.refreshCanaryWants()
        try await w.idle()
        #expect(w.runs(closed) > runs)
        #expect(w.canary.specs.allSatisfy { $0 != nil }, "\(w.canary.specs.count) runs")
    }

    /// What opens a host for one agent of a closed company is of its key too: a grant that is given or ends, an extension that comes.
    @Test(arguments: ["a grant is given", "a grant ends", "an extension comes"]) func whatOpensAHostCounts(_ what: String) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let store = w.world.store, clock = w.world.clock
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        let open = try await w.shape(company, .network(closed: false)), closed = try await w.shape(company, .network(closed: true))
        try w.set(company, .network(closed: true))
        try await w.start()
        #expect(w.canary.shapes == [closed])
        if what == "a grant ends" {
            try w.grantHost(company, eng)
            w.canary.passes = false
        } else {
            // Its check passed once and fails from now on.
            try w.forgetPasses()
            w.canary.failing = [closed]
        }
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        let waited = try #require(await w.waitsFor(eng))
        #expect((waited == closed) == (what != "a grant ends") && waited != open)
        #expect(try w.requests(eng).isEmpty && w.sandboxCheckAlerts(company, open: true).count == 1)
        let runs = w.runs(waited)
        // A change that leaves its key as it is: it asks for the same key again, and the alert is not answered in between.
        try w.set(company, SandboxPatch(allowedDomains: ["kept.example.com"]))
        try await w.rounds()
        #expect(await w.waitsFor(eng) == waited)
        #expect(w.runs(waited) > runs)
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1 && w.sandboxCheckAlerts(company).count == 1)
        w.canary.passes = true
        w.canary.failing = [waited]
        switch what {
        case "a grant is given": try w.grantHost(company, eng)
        case "a grant ends": _ = try store.revokeGrant(companyId: company.id, number: 1)
        default:
            let plugin = try PluginFixture(files: ["brahma.json": #"{"brahma": 1, "agentNetwork": ["docs.example.com"]}"#])
            let staged = try await ExtensionImporter.stage(source: .folder(plugin.root), paths: w.world.paths, helper: nil)
            let ask = try await ExtensionLibrary.propose(staged: staged, store: store, paths: w.world.paths, companyId: company.id, requester: .system,
                                                         roles: ["engineer"], claude: nil, now: clock.now)
            try ExtensionLibrary.approve(askId: ask.id, roles: nil, store: store, paths: w.world.paths, now: clock.now, owner: .test)
        }
        try await w.rounds()
        #expect(w.requests(eng).count == 1, "\(what)")
        #expect(w.requests(eng).first?.sandbox?.network.allowedDomains.isEmpty == (what == "a grant ends"))
        #expect(await w.waitsFor(eng) == nil)
    }

    /// A company on its own key while the subscription is closed: its agent waits for the check of such turns, and goes back to its gate
    /// when the subscription opens again, whose turns have a pass.
    @Test func whoPaysForTheTurnCounts() async throws {
        let store = try Store.inMemory(), vault = MemoryVault()
        let model = ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                                 isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                                 alert: ModelGateway.engineAlerts(store: store, log: { _ in }), upstream: FakeUpstream([]), vault: vault,
                                 meter: GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { Date() }))
        let gateway = try EngineGateway.start(model)
        defer { Task { await gateway.stop() } }
        let w = try AutoWorld(passes: true, watchSeconds: 0, store: store, vault: vault, gateway: gateway)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: company.id, provider: "anthropic")
        try vault.set(companyId: company.id, name: Provider.anthropicKeyName, value: AnthropicFixture.key)
        try store.setBillingMode(.fallback, companyId: company.id)
        func subscription(_ status: String, _ used: Double) throws {
            try store.saveRateLimit(RateLimitInfo(status: status, resetsAt: w.world.clock.now.addingTimeInterval(3600), rateLimitType: "five_hour",
                                                  isUsingOverage: false, fiveHourUtilization: used, sevenDayUtilization: 0.1, observedAt: w.world.clock.now))
        }
        try await w.start()
        let plain = try #require(w.canary.shapes.first)
        w.canary.passes = false
        try subscription("rejected", 1)
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) == plain + "+gateway")
        w.world.clock.advance(1)
        try subscription("allowed", 0.1)
        try await w.rounds()
        #expect(await w.waitsFor(eng) == nil)
        #expect(w.requests(eng).count == 1 && w.requests(eng).first?.gateway == nil)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty)
    }

    /// The alert ends at the look after the agent's turn has started, however long that turn runs.
    @Test func aLongTurnDoesNotKeepTheAlert() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        w.canary.passes = false
        try w.set(company, .network(closed: true))
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        let gate = Gate()
        defer { gate.open() }
        w.world.fake.script("eng-1", .init(gate: gate))
        try w.set(company, .network(closed: false))
        try await w.look()
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1, "it has not asked yet")
        await w.world.orchestrator.tick()
        #expect(await eventually { w.requests(eng).count == 1 })
        await w.world.orchestrator.wholeLook()
        #expect(await w.world.orchestrator.runningCount() == 1)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty)
        gate.open()
        try await w.idle()
    }

    /// An agent that is let go while it waits asks for nothing any more, whatever its company's settings: nobody runs its check again, and
    /// the alert ends.
    @Test func anAgentThatIsLetGoWaitsNoLonger() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let (company, eng, key) = try await w.agentWithACheckOfItsOwn(byItsRole: true)
        _ = try w.world.store.transition(agentId: eng.id, to: .killed, now: w.world.clock.now)
        try await w.look()
        #expect(await w.waitsFor(eng) == nil)
        let runs = w.runs(key.shape)
        try await w.rounds()
        #expect(await w.world.orchestrator.nothingIsLeft)
        #expect(try w.runs(key.shape) == runs && w.sandboxCheckAlerts(company, open: true).isEmpty)
    }

    /// Each setting that can give an agent's turns another shape sends it back to its gate, once: it asks again, and waits.
    @Test(arguments: ["the usage mode", "the role", "the acting role", "the model", "a route", "who pays"]) func eachSettingCounts(_ what: String) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0, retryAfter: 3600)
        let store = w.world.store
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        try w.forgetPasses()
        w.canary.passes = false
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) != nil)
        let turns = try w.world.turns(eng).count
        func agent(_ column: String, _ value: String) throws {
            try store.writer.write { db in try db.execute(sql: "UPDATE agent SET \(column) = ? WHERE id = ?", arguments: [value, eng.id]) }
        }
        switch what {
        case "the usage mode":
            var c = try #require(try store.company(id: company.id))
            c.usageMode = c.usageMode == .max ? .low : .max
            try store.updateCompany(c)
        case "the role": try agent("role", "reviewer")
        case "the acting role": try agent("actingRole", "ceo")
        case "the model": try agent("model", "opus")
        case "a route": try store.setRoute(ModelRoute(companyId: company.id, scope: .company, subject: "", modelClass: "medium", provider: "anthropic", model: "claude-opus-5-6"))
        default: try store.setBillingMode(.fallback, companyId: company.id)
        }
        try await w.look()
        #expect(await w.waitsFor(eng) == nil, "\(what)")
        try await w.rounds()
        #expect(await w.waitsFor(eng) != nil)
        #expect(try w.world.turns(eng).count == turns + 1 && w.requests(eng).isEmpty, "\(what): once")
    }

    /// A grant that comes while the turn is prepared, after its sandbox was built without it: the turn waits for the check without the
    /// grant, and the next look sends the agent back to its gate, as after any other change.
    @Test func aGrantDuringTheLaunchCounts() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 3600)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        let closed = try await w.shape(company, .network(closed: true))
        try w.set(company, .network(closed: true))
        try await w.start()
        try w.forgetPasses()
        w.canary.failing = [closed]
        try w.world.dm(company, eng, "go")
        w.atTheKey.value = { try w.grantHost(company, eng) }
        try await w.world.cycle(); try await w.idle()
        #expect(w.atTheKey.value == nil && w.requests(eng).isEmpty)
        #expect(await w.waitsFor(eng) == closed)
        await w.world.orchestrator.refreshCanaryWants()
        #expect(await w.waitsFor(eng) == nil)
        for _ in 0..<2 { try await w.idle(); try await w.world.cycle() }
        try await w.idle()
        #expect(w.requests(eng).count == 1 && w.requests(eng).first?.sandbox?.network.allowedDomains == ["api.example.com"])
    }

    // MARK: A check that only an agent asks for

    /// An agent is sent back to its gate and has no turn for several looks, as with no free slot: its failure and the alert stay until it
    /// has asked and its check has passed.
    @Test(arguments: ["another domain", "another domain, for the role's profile", "another domain, under the owner's stop", "a new claude",
                      "a new claude, seen by the run"])
    func theAlertStaysWhileTheAgentHasNoTurn(_ what: String) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let store = w.world.store
        let (company, eng, key) = try await w.agentWithACheckOfItsOwn(byItsRole: what.hasSuffix("the role's profile"))
        switch what {
        case "a new claude": w.size.value += 1
        case "a new claude, seen by the run":
            var other = key
            other.fingerprint = "another"
            await w.world.orchestrator.canaryFinished(key, run: Self.failed(other, []))
        default:
            if what.hasSuffix("stop") { try store.emergencyStop(note: nil, by: "owner", now: w.world.clock.now) }
            try w.set(company, SandboxPatch(allowedDomains: ["kept.example.com"]))
        }
        for i in 1...3 {
            try await w.look()
            #expect(await w.waitsFor(eng) == nil)
            #expect(try w.sandboxCheckAlerts(company, open: true).count == 1, "\(what): look \(i)")
            #expect(try await w.verdict("\(what): look \(i)")?.passed == false)
        }
        if what.hasSuffix("stop") { _ = try store.resumeAfterStop(now: w.world.clock.now) }
        try await w.rounds()
        #expect(await w.waitsFor(eng) == key.shape)
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1 && w.sandboxCheckAlerts(company).count == 1, "\(what): the same alert")
        w.canary.failing = []
        try await w.rounds()
        #expect(try w.requests(eng).count == 1 && w.sandboxCheckAlerts(company, open: true).isEmpty, "\(what)")
        #expect(try await w.verdict("\(what): it passed")?.passed == true)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    /// The agent waited for the check of its company's standard turn, and its next turn needs one of its own: the owner closed the network,
    /// and the agent has a granted host. That the closed network's own check has a pass does not end the alert.
    @Test func theAlertStaysUntilTheAgentsOwnCheckHasPassed() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        let open = try await w.shape(company, .network(closed: false))
        w.canary.failing = [open]
        try w.set(company, .network(closed: true))
        try await w.start()
        #expect(w.canary.keys.count == 1, "the closed network's check passed")
        try w.grantHost(company, eng)
        try w.set(company, .network(closed: false))
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) == open)
        try w.set(company, .network(closed: true))
        for i in 1...3 {
            try await w.look()
            #expect(try w.requests(eng).isEmpty && w.sandboxCheckAlerts(company, open: true).count == 1, "look \(i)")
        }
        try await w.rounds()
        #expect(try w.requests(eng).count == 1 && w.sandboxCheckAlerts(company, open: true).isEmpty)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    /// The engine is started again before the agent asks. The new one cannot know who needs the check that failed: the failure stands as
    /// long as an agent with work has not been at its gate, and ends at the second look when none has any.
    @Test(arguments: [("it is ready", true), ("its turn was cut off", true), ("it waits out a limit", true), ("it waits for the owner", false),
                      ("it is paused", false), ("its company is paused", false)])
    func anEngineThatStartsWaitsForTheAgentsWithWork(_ how: String, stays: Bool) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let store = w.world.store, now = w.world.clock.now
        let (company, eng, key) = try await w.agentWithACheckOfItsOwn()
        func setCompany(_ status: CompanyStatus) throws {
            var c = try #require(try store.company(id: company.id))
            c.status = status
            try store.updateCompany(c)
        }
        switch how {
        case "its turn was cut off": #expect(try store.beginTurn(agentId: eng.id, now: now) != nil)
        case "it waits out a limit": _ = try store.transition(agentId: eng.id, to: .blocked, blocker: .usageLimit(until: now.addingTimeInterval(3600)), now: now)
        case "it waits for the owner": _ = try store.transition(agentId: eng.id, to: .blocked, blocker: .owner(reason: "a question"), now: now)
        case "it is paused": _ = try store.setPaused(agentId: eng.id, true, now: now)
        case "its company is paused": try setCompany(.paused)
        default: break
        }
        let again = try AutoWorld(passes: true, watchSeconds: 0, store: store)
        again.canary.failing = [key.shape]
        try await again.start()
        #expect(try again.sandboxCheckAlerts(company, open: true).count == 1, "\(how): the first look")
        for i in 2...4 {
            try await again.look()
            #expect(try again.sandboxCheckAlerts(company, open: true).isEmpty == !stays, "\(how): look \(i)")
            #expect(try await again.verdict("\(how): look \(i)")?.passed == !stays)
        }
        #expect(again.runs(key.shape) == 0, "\(how): nobody has asked")
        guard how == "it is ready" || how == "its company is paused" else { return }
        try setCompany(.running)
        try await again.rounds()
        #expect(await again.waitsFor(eng) == key.shape)
        #expect(again.requests(eng).isEmpty)
        #expect(try again.sandboxCheckAlerts(company, open: true).count == 1 && again.sandboxCheckAlerts(company).count == (stays ? 1 : 2), "\(how)")
        again.canary.failing = []
        try await again.rounds()
        #expect(try again.requests(eng).count == 1 && again.sandboxCheckAlerts(company, open: true).isEmpty)
        #expect(await again.world.orchestrator.nothingIsLeft)
    }

    /// The check of a company's standard turn the engine asks for by itself: once the present one has passed, the alert ends although the
    /// agents still wait for a slot, also after a start.
    @Test(arguments: [false, true]) func aStandardTurnsCheckWaitsForNoAgent(startsAgain: Bool) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        w.canary.passes = false
        try w.set(company, .network(closed: true))
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(await w.waitsFor(eng) != nil)
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1)
        if startsAgain {
            let again = try AutoWorld(passes: true, watchSeconds: 0, store: w.world.store)
            again.size.value += 1
            try await again.start()
            try await again.look()
            #expect(try again.requests(eng).isEmpty && again.sandboxCheckAlerts(company, open: true).isEmpty)
            #expect(try await again.verdict("the new claude passed")?.passed == true)
        } else {
            try w.set(company, .network(closed: false))
            for _ in 0..<2 { try await w.look() }
            #expect(try w.requests(eng).isEmpty && w.sandboxCheckAlerts(company, open: true).isEmpty)
            #expect(try await w.verdict("the present settings have a pass")?.passed == true)
        }
    }

    /// An agent that waits for a tested claude build waits on whatever its company's settings become: they are not in its key.
    @Test func aWaitForTheBuildIsNotTheSettings() async throws {
        let w = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Open", profile: .workspace), dev = try w.world.hire(company, "dev-1", role: "engineer")
        try w.world.store.setHoldClaudeUpdates(true)
        try await w.start()
        try w.world.dm(company, dev, "go")
        try await w.rounds()
        #expect(await w.waitsFor(dev) != nil)
        let turns = try w.world.turns(dev).count
        try w.set(company, .network(closed: true))
        try await w.rounds()
        #expect(await w.waitsFor(dev) != nil)
        #expect(await w.world.orchestrator.buildWaiting[dev.id] == w.cliKey)
        #expect(try w.world.turns(dev).count == turns && w.canary.keys.count == 1, "it was not sent to its gate")
        try w.passFromTheCLI(try #require(w.canary.keys.first))
        try await w.rounds()
        #expect(w.requests(dev).count == 1)
        #expect(await w.world.orchestrator.nothingIsLeft)
    }

    // MARK: A failure of a key that is gone, with no new check

    /// An organization's setting comes, the check fails under it, and it goes again: the key is one that passed before, so nothing is
    /// checked. The engine's look ends the failure and its alert, unless another company's check fails without the setting too.
    @Test(arguments: [false, true]) func aFailureEndsWhenEveryKeyAskedForHasAPass(anotherFails: Bool) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Vault", profile: .sandboxed), eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        w.canary.passes = false
        w.rules.value = "a new rule"
        try w.world.dm(company, eng, "go")
        try await w.rounds()
        #expect(try w.requests(eng).isEmpty && w.sandboxCheckAlerts(company, open: true).count == 1)
        if anotherFails { _ = try w.world.company("Beta", profile: .sandboxed); try w.set(try #require(try w.world.store.companies().last), .network(closed: true)) }
        w.rules.value = ""
        let runs = w.canary.keys.count
        try await w.rounds()
        #expect(w.requests(eng).count == 1)
        #expect(anotherFails || w.canary.keys.count == runs, "nothing to check")
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty == !anotherFails)
        #expect(try await w.verdict("the setting is gone")?.passed == !anotherFails)
    }

    /// The same when the engine was started again after the owner's change: its second look ends what the earlier one recorded and nobody
    /// has asked for, not its first, and never what is still asked for.
    @Test(arguments: [false, true]) func aFailureOfAnEarlierEngineEndsAtTheSecondLook(stillAskedFor: Bool) async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Vault", profile: .sandboxed)
        try await w.start()
        w.canary.passes = false
        try w.set(company, .network(closed: true))
        try await w.look()
        #expect(try w.sandboxCheckAlerts(company, open: true).count == 1)
        if !stillAskedFor { try w.set(company, .network(closed: false)) }
        let again = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 3600, store: w.world.store)
        try await again.start()
        #expect(try again.sandboxCheckAlerts(company, open: true).count == 1 && again.world.orchestrator.gauges.canary?.passed == false, "the first look")
        try await again.look()
        #expect(try again.sandboxCheckAlerts(company, open: true).isEmpty == !stillAskedFor)
        #expect(again.world.orchestrator.gauges.canary?.passed == !stillAskedFor)
    }

    /// What the alert says of a run that verified nothing: its own reason alone. That its shape was another one is said only when it was.
    @Test func theAlertSaysOnlyWhatIsSo() async throws {
        func alert(_ change: (inout CanaryRun, SandboxCanaryKey) -> Void) async throws -> String {
            let w = try AutoWorld(passes: true)
            let company = try w.world.company("Vault", profile: .sandboxed), key = Self.key("standard")
            var run = CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: no port")], verified: nil)
            change(&run, key)
            await w.world.orchestrator.canaryFinished(key, run: run)
            return try #require(try w.sandboxCheckAlerts(company, open: true).first).summary
        }
        let nothing = try await alert { _, _ in }
        #expect(nothing.contains("sandbox-canary: not run: no port") && !nothing.contains("shape") && !nothing.contains("nothing recorded"), "\(nothing)")
        let other = try await alert { run, key in run.verified = key; run.verified?.shape = "another" }
        #expect(other.contains("canary shape differs from the turn's (nothing recorded)"), "\(other)")
        let unsaid = try await alert { run, _ in run.items = [DoctorItem(name: "sandbox-canary", status: .pass, detail: "fine")] }
        #expect(unsaid.contains("the check did not verify what was asked (nothing recorded)"), "\(unsaid)")
    }

    /// The failing key's last agent leaves (its company is no longer sandboxed) after another key passed: nobody asks for it, so it
    /// ends; without any pass since, it stands.
    @Test(arguments: [true, false]) func aFailureNobodyAsksForEndsWithAnotherPass(anotherPassed: Bool) async throws {
        let w = try AutoWorld(passes: true, retryAfter: 3600)
        let company = try w.world.company("Vault", profile: .sandboxed)
        let eng = try w.world.hire(company, "eng-1", role: "engineer")
        try await w.start()
        let standard = Set(w.canary.shapes)
        // The company's turns change between two looks of the engine: only its agent asks for the new shape, which fails.
        try w.world.store.updateSandbox(companyId: company.id, SandboxPatch(allowLocalBinding: false), userHome: w.world.userHome)
        w.canary.passes = false
        try w.world.dm(company, eng, "go")
        try await w.world.cycle(); try await w.idle()
        let asked = try #require(await w.world.orchestrator.canaryWaiting[eng.id])
        #expect(!standard.contains(asked.shape))
        #expect(try await w.verdict("the agent's shape fails")?.passed == false)
        var other = asked
        other.shape = "another"
        if anotherPassed { try w.passFromTheCLI(other) }
        #expect(try await w.verdict("still asked for")?.passed == false)
        try w.world.store.updateSandbox(companyId: company.id, SandboxPatch(profile: .workspace), userHome: w.world.userHome)
        try w.world.dm(company, eng, "go on")
        try await w.world.cycle(); try await w.idle()
        #expect(await w.world.orchestrator.canaryFailedAt.isEmpty)
        #expect(try await w.verdict("nobody asks")?.passed == anotherPassed)
    }

    /// `brahma canary run` passes a key while the engine's own run of it is going, and that run then fails: the gate takes the pass
    /// (the key is verified, so nothing runs it again), and from the engine's next look the status says the same.
    @Test func aPassDuringTheFailingRunCountsAsItDoesForTheGate() async throws {
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        _ = try w.world.company("Open", profile: .workspace)
        try await w.start()
        let key = try #require(w.canary.keys.first)
        try w.world.store.recordCanaryFailure(key, detail: "leak", now: w.world.clock.now)
        #expect(try w.world.store.lastCanaryVerdict()?.passed == false && w.world.store.sandboxVerified(key))
        try await w.look()
        #expect(try await w.verdict("after the look")?.passed == true)
    }

    /// A store written before the failures were kept knows only the alert: failed while it is open, and after that until a pass is
    /// newer than it. The first failure or settling pass starts the record.
    @Test func anEarlierStoreGoesByItsAlert() throws {
        let world = try World(), store = world.store
        _ = try world.company("Open", profile: .workspace)
        func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + seconds) }
        func pass(_ seconds: Double, resolve: Bool) throws {
            try store.recordCanary(Self.key("s"), cliKey: "cli", detail: "t", now: at(seconds), resolveAlert: resolve)
        }
        try pass(0, resolve: false)
        #expect(try store.lastCanaryVerdict()?.passed == true)
        try EngineAlerts.raise(store: store, text: "Sandbox check failed", now: at(100), reason: EngineAlerts.sandboxCheckReason,
                               scope: .allCompanies(.sandboxCheck))
        try pass(150, resolve: false)
        try store.settleCanaryFailures(asked: [], failing: [], allVerified: true, look: false, now: at(160)) { _ in true }
        #expect(try store.lastCanaryVerdict() == .init(passed: false, detail: "its alert is still open", at: at(100)), "only a look answers it")
        try pass(100, resolve: false)
        let open = try store.writer.read { db in try Ask.filter(Column("status") == AskStatus.pendingOwner.rawValue).fetchAll(db) }
        for ask in open { _ = try store.acknowledge(askId: ask.id, now: at(1000), owner: .test) }
        #expect(try store.lastCanaryVerdict() == .init(passed: false, detail: "no check passed since", at: at(100)), "equal times")
        try pass(200, resolve: false)
        #expect(try store.lastCanaryVerdict()?.passed == true)
        try pass(50, resolve: true)
        #expect(try store.lastCanaryVerdict()?.passed == true, "from here on the record decides")
    }

    /// Such a store with its alert still open, and the failed key then passed by `brahma canary run` alone, before an engine starts
    /// or under one: every asked key is verified, so no run of the engine's own would ever answer the alert; its look does. Not on
    /// a pass no newer than the alert: what failed may be another key, whose agent has not asked yet.
    @Test(arguments: [true, false]) func anEarlierStoresOpenAlertIsAnsweredByTheLook(passedBeforeTheStart: Bool) async throws {
        let w = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 3600)
        let company = try w.world.company("Open", profile: .workspace)
        let engine = w.world.orchestrator, raised = w.world.clock.now
        let shape = try #require(await engine.canarySpecShape(.standard))
        let key = try await engine.canaryKey(gate: try #require(await engine.sandboxCanary), shape: shape)
        try EngineAlerts.raise(store: w.world.store, text: "Sandbox check failed", now: raised, reason: EngineAlerts.sandboxCheckReason,
                               scope: .allCompanies(.sandboxCheck))
        w.world.clock.advance(1)
        if passedBeforeTheStart {
            try w.passFromTheCLI(key)
            try await w.start()
        } else {
            try w.world.store.recordCanary(key, cliKey: w.cliKey, detail: "as old as the alert", now: raised, resolveAlert: false)
            try await w.start()
            try await w.look()
            #expect(try await w.verdict("no pass newer than the alert")?.passed == false)
            #expect(try !w.sandboxCheckAlerts(company, open: true).isEmpty)
            try w.passFromTheCLI(key)
            try await w.look()
        }
        #expect(try await w.verdict("the failed key passed")?.passed == true)
        #expect(try w.sandboxCheckAlerts(company, open: true).isEmpty, "the look answers the alert")
        #expect(w.canary.keys.isEmpty, "no run of the engine's own")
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
