import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

private func brahma(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// Plan S Task S7c (addendum §7, B17): the hold on claude updates. With it on, every `claude` the engine starts carries
/// `DISABLE_AUTOUPDATER=1` (from the compiler or the caller, never inherited), and no turn of any profile runs on a CLI build
/// without a canary pass.
@Suite(.scratch, .serialized) struct ClaudeBuildHoldTests {
    private static func request(_ profile: PermissionProfile, hold: Bool) -> TurnRequest {
        let agent = Agent(id: "a1", companyId: "c1", name: "eng", role: "engineer", model: "sonnet", sessionId: "s1",
                          sessionStarted: false, state: .running, blocker: nil, requestedBlocker: nil, paused: false, readySince: nil,
                          createdAt: Date())
        let company = Company(id: "c1", name: "C", slug: "c", goal: "g", workspacePath: "/tmp/ws", status: .running, usageMode: .low,
                              priorityWeight: 1, createdAt: Date())
        var r = TurnRequest(agent: agent, company: company, prompt: "p", appendSystemPrompt: nil, mcpConfigPath: "/tmp/mcp.json",
                            workingDirectory: "/tmp/ws", profile: profile, environment: ["BRAHMA_AGENT_ID": "a1"])
        r.holdClaudeUpdates = hold
        return r
    }

    /// The owner's own environment, with an exported `DISABLE_AUTOUPDATER=0` that must never reach a child.
    private static let ownerEnvironment = ["PATH": "/usr/bin:/bin", "HOME": "/Users/owner", ClaudeBuildHold.variable: "0"]

    private static func childEnvironment(_ r: TurnRequest) -> [String: String] {
        ClaudeProcessRunner.childEnvironment(r, TurnProfileCompiler.profile(for: r), base: ownerEnvironment, secrets: true)
    }

    @Test func holdCompilesIntoEveryClaudeEnv() async throws {
        #expect(ChildEnvironment.engineClaudeVars.contains(ClaudeBuildHold.variable))
        #expect(!ChildEnvironment.allowed.contains(ClaudeBuildHold.variable), "never inherited")
        let w = try CanaryWorld()
        for hold in [true, false] {
            var envs: [(String, [String: String])] = []
            for profile in [PermissionProfile.sandboxed, .workspace, .full] {
                envs.append(("\(profile)", Self.childEnvironment(Self.request(profile, hold: hold))))
            }
            // The canary turn.
            let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: hold)
            envs.append(("canary turn", Self.childEnvironment(p.request)))
            p.cleanup()
            // The mode-canary's control session (and the control probes', which build theirs the same way).
            let runner = FakeTurnRunner()
            let seen = CanaryBox<[TurnRequest]>([])
            runner.controlResponder = { request, _ in seen.value.append(request); return nil }
            _ = await ModeCanary.run(runner: runner, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: hold)
            _ = await ControlProbe.getSettings(runner: runner, paths: w.paths, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: hold)
            #expect(seen.value.count == 2)
            for (i, r) in seen.value.enumerated() { envs.append(("control \(i)", Self.childEnvironment(r))) }
            for (name, env) in envs {
                if hold {
                    #expect(env[ClaudeBuildHold.variable] == "1", "\(name)")
                } else {
                    #expect(env[ClaudeBuildHold.variable] == nil, "\(name): the owner's exported value was inherited")
                }
            }
        }
        // A caller with no compiled profile (the extension checks, the doctor's exec) sets it through the parameter, for any purpose.
        for purpose in [ChildEnvironment.Purpose.claude, .general, .check] {
            #expect(ChildEnvironment.make(base: Self.ownerEnvironment, purpose: purpose, holdClaudeUpdates: true)[ClaudeBuildHold.variable] == "1")
            #expect(ChildEnvironment.make(base: Self.ownerEnvironment, purpose: purpose)[ClaudeBuildHold.variable] == nil)
        }
        // Only the compiler's per-turn variables admit it, never the owner's base.
        #expect(ChildEnvironment.make(base: Self.ownerEnvironment, engineClaudeVars: [ClaudeBuildHold.variable: "1"], purpose: .claude)[ClaudeBuildHold.variable] == "1")
    }

    /// Source scan, comments blanked: every `purpose: .claude` call to `ChildEnvironment.make` passes `holdClaudeUpdates:`, and
    /// so do the two `.general` callers that start `claude` (the extension validator and the doctor's plugin-details fixture)
    /// and (S7c fix round 1, M7) every environment the canary's probe variables are merged into: they carry
    /// `CANARY_CLAUDE`, which the model-free layer's nested-claude probe starts.
    @Test func everyClaudeSpawnPassesTheHold() throws {
        var files = Set<String>()
        var canaryClaude = Set<String>()
        var missing: [String] = []
        let claudeGeneral: Set<String> = ["Sources/BrahmaCore/Extensions/ExtensionValidator.swift", "Sources/BrahmaCore/Engine/Doctor+Extensions.swift"]
        for (path, text) in try EngineGitGuardTests.sources(under: "Sources") {
            let code = EngineGitGuardTests.code(text)
            let chars = Array(code.utf16)
            let regex = try NSRegularExpression(pattern: #"ChildEnvironment\.make\("#)
            for m in regex.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length)) {
                let arguments = SafetyLint.argumentList(from: m.range.location + m.range.length - 1, chars: chars)
                let isClaude = arguments.range(of: #"purpose\s*:\s*\.claude"#, options: .regularExpression) != nil
                // The code right after the call (its statement and the next few): an environment the probe set's variables
                // (`CANARY_CLAUDE` among them) are merged into starts claude through the nested-claude probe.
                let after = String(decoding: chars[(m.range.location + m.range.length)...].prefix(arguments.utf16.count + 400), as: UTF16.self)
                let carriesCanaryClaude = after.range(of: #"\.merge\(\s*variables\b"#, options: .regularExpression) != nil
                if carriesCanaryClaude { canaryClaude.insert(path) }
                guard isClaude || claudeGeneral.contains(path) || carriesCanaryClaude else { continue }
                files.insert(path)
                if arguments.range(of: #"holdClaudeUpdates\s*:"#, options: .regularExpression) == nil {
                    missing.append("\(path): \(arguments.prefix(120))")
                }
            }
        }
        // The scan found the claude spawns: every turn and control session (`ClaudeProcessRunner.childEnvironment`), the
        // doctor's exec, the extension checks and the plugin-details fixture.
        #expect(files.isSuperset(of: Set(["Sources/BrahmaCore/Runtime/Claude/ClaudeRuntime.swift", "Sources/BrahmaCore/Engine/Doctor.swift"]).union(claudeGeneral)),
                "\(files.sorted())")
        #expect(canaryClaude == ["Sources/BrahmaCore/Safety/SandboxCanary.swift"], "the model-free layer: \(canaryClaude.sorted())")
        #expect(missing.isEmpty, "\(missing)")
    }

    /// The hold rides in the process environment, never the settings: the settings shape and the canary key do not move.
    @Test func holdDoesNotChangeTheKey() throws {
        for profile in [PermissionProfile.sandboxed, .workspace, .full] {
            let on = TurnProfileCompiler.profile(for: Self.request(profile, hold: true))
            let off = TurnProfileCompiler.profile(for: Self.request(profile, hold: false))
            #expect(on.settings.shape() == off.settings.shape(), "\(profile)")
            #expect(TurnProfileCompiler.arguments(on) == TurnProfileCompiler.arguments(off), "\(profile)")
        }
        let w = try CanaryWorld()
        let held = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: true)
        let free = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: false)
        #expect(held.settings.shape() == free.settings.shape())
        held.cleanup(); free.cleanup()
        let store = try Store.inMemory()
        let before = SandboxCanary.keyDigest(paths: w.paths, baseline: nil)
        try store.setHoldClaudeUpdates(true)
        #expect(try store.holdClaudeUpdates())
        #expect(SandboxCanary.keyDigest(paths: w.paths, baseline: nil) == before)
        try store.setHoldClaudeUpdates(false)
        #expect(try !store.holdClaudeUpdates())
    }

    /// `claude-build` (B16): tested vs installed, and whether updates are held.
    @Test func doctorShowsTestedAndInstalled() {
        let a = (cliKey: "0123456789abcdef", cliVersion: Optional("2.1.325"))
        let b = (cliKey: "fedcba9876543210", cliVersion: Optional("2.1.326"))
        let same = ClaudeBuildHold.doctorItem(tested: a, installed: a, held: true)
        #expect(same.name == "claude-build")
        #expect(same.status == .pass)
        #expect(same.detail == "tested 2.1.325 (0123456789ab), installed 2.1.325 (0123456789ab); updates held")
        let differ = ClaudeBuildHold.doctorItem(tested: a, installed: b, held: false)
        #expect(differ.status == .warn)
        #expect(differ.detail.hasPrefix("tested 2.1.325 (0123456789ab), installed 2.1.326 (fedcba987654); updates allowed"))
        #expect(differ.detail.contains("waiting for the automatic canary"))
        // Same version string, another build (a reinstall): still a different build.
        let rebuilt = ClaudeBuildHold.doctorItem(tested: a, installed: (cliKey: b.cliKey, cliVersion: a.cliVersion), held: true)
        #expect(rebuilt.status == .warn)
        let none = ClaudeBuildHold.doctorItem(tested: nil, installed: a, held: true)
        #expect(none.status == .warn)
        #expect(none.detail.hasPrefix("tested: none, installed 2.1.325 (0123456789ab); updates held"))
        #expect(none.detail.contains("waiting for the automatic canary"))
        let unknown = ClaudeBuildHold.doctorItem(tested: a, installed: nil, held: false)
        #expect(unknown.status == .warn)
        #expect(unknown.detail.contains("installed: unknown"))
    }

    /// Ruling A1(h), attack suite — the attack it pins: "a CLI version bump holds turns until the canary passes". Architect's
    /// call (addendum §7, controller to confirm): with the hold on, a Workspace turn does not launch on a `cliKey` with no
    /// canary pass; the standard-shape canary is scheduled for it, and after the pass the turn launches. A later CLI bump holds
    /// it again until the new build passes. With the hold off, Workspace turns are not gated, as today. (Sandboxed turns are
    /// gated by their key, which carries the CLI build: `DoctorSandboxTests.fingerprintChangeRequiresNewCanary`.)
    @Test func untestedBuildHoldsEveryProfileOnlyWhenHeld() async throws {
        let w = try AutoWorld(passes: false)
        let company = try w.world.company("Open", profile: .workspace)
        let dev = try w.world.hire(company, "dev-1", role: "engineer")
        // S7c fix round 1 (M8): a Full company is held the same way.
        let full = try w.world.company("Wide", profile: .full)
        let ops = try w.world.hire(full, "ops-1", role: "engineer")
        try w.world.store.setHoldClaudeUpdates(true)
        let standard = try SandboxCanary.compiledShape(paths: w.world.paths, environment: SandboxEnvironment(userHome: w.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                                       hookExecutable: "/usr/local/bin/brahma", spec: .standard)
        try w.world.dm(company, dev, "go")
        try w.world.dm(full, ops, "go")
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(dev).isEmpty, "a Workspace turn never runs on an untested build under the hold")
        #expect(w.requests(ops).isEmpty, "a Full turn never runs on an untested build under the hold")
        #expect(w.canary.keys.first?.shape == standard, "the standard-shape canary is scheduled for the build")
        #expect(try w.world.store.agent(id: dev.id)?.state == .ready)
        #expect(try w.world.store.agent(id: ops.id)?.state == .ready)
        w.canary.passes = true
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.world.store.claudeBuildTested(cliKey: w.cliKey))
        #expect(w.requests(dev).count == 1, "after the pass the turn launches")
        #expect(w.requests(dev).last?.holdClaudeUpdates == true)
        #expect(w.requests(ops).count == 1, "after the pass the Full turn launches")
        #expect(w.requests(ops).last?.holdClaudeUpdates == true)
        // The attack: the CLI updates itself (a new build). The next turn waits until the new build passed.
        let runs = w.canary.keys.count
        w.size.value += 1
        w.canary.passes = false
        try w.world.dm(company, dev, "again")
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(dev).count == 1, "a CLI version bump holds turns until the canary passes")
        #expect(w.canary.keys.count > runs)
        w.canary.passes = true
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(dev).count == 2)
        // The hold off: not gated, as today.
        let free = try AutoWorld(passes: false)
        let open = try free.world.company("Open", profile: .workspace)
        let dev2 = try free.world.hire(open, "dev-1", role: "engineer")
        try free.world.dm(open, dev2, "go")
        try await free.world.cycle(); try await free.idle()
        #expect(free.requests(dev2).count == 1)
        #expect(free.canary.keys.isEmpty)
        #expect(free.requests(dev2).last?.holdClaudeUpdates == false)
    }

    // MARK: S7c fix round 1

    private static func showRequest(_ w: World, _ c: Company, _ query: String = "where is checkout") throws -> ShowRequest {
        try w.store.createShowRequest(companyId: c.id, kind: .show, query: query, attachedRef: nil, routed: ConciergeTests.routed,
                                      candidates: [], now: w.clock.now, owner: .test)
    }

    private static func ran(_ w: World, _ r: ShowRequest) -> Bool { w.fake.requests.contains { $0.concierge?.requestId == r.id } }

    /// I1: under the hold the concierge waits for a tested build as an agent's turn does. With no canary pass for the running
    /// `cliKey` the request stays open and nothing runs; after the pass it runs. With the hold off it runs at once; a CLI that
    /// cannot be fingerprinted under the hold refuses the request.
    @Test func conciergeWaitsForATestedBuildUnderTheHold() async throws {
        let w = try AutoWorld(passes: false)
        let company = try w.world.company("Open", profile: .workspace)
        try w.world.store.setHoldClaudeUpdates(true)
        try await w.start()
        #expect(!w.world.store.claudeBuildTested(cliKey: w.cliKey))
        let r = try Self.showRequest(w.world, company)
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(!Self.ran(w.world, r), "the concierge never runs on an untested build under the hold")
        #expect(try w.world.store.showRequest(companyId: company.id, id: r.id)?.status == .open, "the request waits")
        w.canary.passes = true
        for _ in 0..<4 where !Self.ran(w.world, r) { try await w.world.cycle(); try await w.idle() }
        #expect(w.world.store.claudeBuildTested(cliKey: w.cliKey))
        #expect(Self.ran(w.world, r), "after the pass the concierge runs")
        #expect(w.world.fake.requests.last { $0.concierge?.requestId == r.id }?.holdClaudeUpdates == true)

        // The hold off: no wait, as today.
        let free = try AutoWorld(passes: false)
        let open = try free.world.company("Open", profile: .workspace)
        try await free.start()
        let r2 = try Self.showRequest(free.world, open)
        try await free.world.cycle(); try await free.idle()
        #expect(Self.ran(free.world, r2))

        // The hold on and a CLI that cannot be fingerprinted: refused (expired), never run.
        let claude = try FakeTools.script("claude", "# ClaudeBuildHoldTests unfingerprintable\nexit 0")
        let gate = SandboxCanaryGate(canary: AutoCanary(passes: true), runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0,
                                     fingerprint: { _ in throw StoreError.notFound })
        let blind = try World(sandboxCanary: gate)
        let c3 = try blind.company("Open", profile: .workspace)
        try blind.store.setHoldClaudeUpdates(true)
        let r3 = try Self.showRequest(blind, c3)
        try await blind.cycle()
        #expect(!Self.ran(blind, r3))
        #expect(try blind.store.showRequest(companyId: c3.id, id: r3.id)?.status == .expired)
    }

    /// M2: a hold that cannot be read is never "off". The launch path refuses the turn (nothing runs), the concierge refuses
    /// the request, and the read itself throws.
    @Test func holdReadFailureRefusesTheTurn() async throws {
        let w = try AutoWorld(passes: true)
        let company = try w.world.company("Open", profile: .workspace)
        let dev = try w.world.hire(company, "dev-1", role: "engineer")
        try await w.world.store.writer.write { db in try db.execute(sql: "ALTER TABLE ownerPrefs DROP COLUMN holdClaudeUpdates") }
        #expect(throws: (any Error).self) { try w.world.store.holdClaudeUpdates() }
        try w.world.dm(company, dev, "go")
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(dev).isEmpty, "a turn whose hold cannot be read does not run")
        #expect(try w.world.turns(dev).last?.outcome == .failed)
        let r = try Self.showRequest(w.world, company)
        try await w.world.cycle(); try await w.idle()
        #expect(!Self.ran(w.world, r), "nor does the concierge")
        #expect(try w.world.store.showRequest(companyId: company.id, id: r.id)?.status == .expired)
    }

    // MARK: S7c fix round 2

    /// m2: under the hold, Ultra's gate 6 (a `get_usage` control session) never starts a claude build without a canary pass.
    /// The turn's Ultra run is not admitted while the build is untested, and no control probe spawns. Once the build passed,
    /// the fresh reading is taken (under the hold) and the approved run is still there to be admitted.
    @Test func ultraProbeWaitsForATestedBuildUnderTheHold() async throws {
        let u = try UltraWorld(tag: "ultraProbeWaitsForATestedBuild")
        try u.approveRun()
        try u.store.setHoldClaudeUpdates(true)
        let held = CanaryBox<[Bool]>([])
        let answer = u.world.fake.controlResponder
        u.world.fake.controlResponder = { r, m in
            held.value.append(r.holdClaudeUpdates)
            return answer?(r, m)
        }
        #expect(!u.store.claudeBuildTested(cliKey: try u.g.fingerprint()))
        try u.world.dm(u.company, u.eng, "go")
        try await u.world.cycle()
        #expect(u.world.fake.controlRequests == 0, "no control probe on an untested build under the hold")
        #expect(u.g.requests().isEmpty)
        // The build passes its canary: the next attempts take the fresh reading, under the hold.
        for _ in 0..<8 where u.world.fake.controlRequests == 0 {
            try await u.world.orchestrator.waitUntilIdle(timeout: .seconds(300))
            try u.world.dm(u.company, u.eng, "go")
            try await u.world.cycle()
        }
        #expect(u.store.claudeBuildTested(cliKey: try u.g.fingerprint()))
        #expect(u.world.fake.controlRequests >= 1, "after the pass the fresh get_usage is taken")
        #expect(held.value.allSatisfy { $0 } && !held.value.isEmpty, "the probe carries the hold: \(held.value)")
        let pending = try u.store.pendingUltraRun(itemId: u.item.id) != nil
        let ranUltra = try u.world.turns(u.eng).contains { $0.mode == "ultra" }
        #expect(pending || ranUltra, "the approved run was not lost to the wait")
    }

    #if canImport(Darwin)
    /// m4: under the hold, a concierge request whose build can never be checked (here the macOS build cannot be read, so no
    /// canary key can be computed and none is ever wanted) does not wait forever: after `conciergeBuildCheckWatches` watches
    /// with no canary wanted for the build it expires, and the owner sees why. A build whose canary is wanted (here it keeps
    /// failing, in back-off) keeps the request waiting past that many watches.
    @Test func conciergeExpiresWhenTheBuildCannotBeChecked() async throws {
        let n = Orchestrator.conciergeBuildCheckWatches
        #expect(n == 5)
        let w = try AutoWorld(passes: true, watchSeconds: 0)
        let company = try w.world.company("Open", profile: .workspace)
        try w.world.store.setHoldClaudeUpdates(true)
        w.build.value = MacOSBuild.unknown
        try await w.start()
        let r = try Self.showRequest(w.world, company)
        try await w.world.cycle(); try await w.idle()
        let first = await w.world.orchestrator.canaryWatches
        #expect(try w.world.store.showRequest(companyId: company.id, id: r.id)?.status == .open, "it waits at first")
        var expiredAfter: Int?
        for _ in 0..<(3 * n) {
            await w.world.orchestrator.canaryWatch(); try await w.idle()
            try await w.world.cycle(); try await w.idle()
            if try w.world.store.showRequest(companyId: company.id, id: r.id)?.status == .expired {
                expiredAfter = await w.world.orchestrator.canaryWatches - first
                break
            }
        }
        let watches = try #require(expiredAfter, "the request never expired")
        #expect(watches >= n - 1, "expired after \(watches) watches, before \(n)")
        #expect(!Self.ran(w.world, r))
        #expect(w.canary.keys.isEmpty)
        let lines = try w.world.store.events(afterId: 0, companyId: company.id).map(\.text)
        #expect(lines.contains { $0.contains("waiting for the sandbox check of the new claude build failed: ") }, "\(lines)")

        // A build whose canary is wanted (failing, in back-off) keeps the request waiting.
        let failing = try AutoWorld(passes: false, watchSeconds: 0, retryAfter: 600)
        let open = try failing.world.company("Open", profile: .workspace)
        try failing.world.store.setHoldClaudeUpdates(true)
        try await failing.start()
        let r2 = try Self.showRequest(failing.world, open)
        for _ in 0..<(2 * n) {
            await failing.world.orchestrator.canaryWatch(); try await failing.idle()
            try await failing.world.cycle(); try await failing.idle()
        }
        #expect(try failing.world.store.showRequest(companyId: open.id, id: r2.id)?.status == .open)
        #expect(!Self.ran(failing.world, r2))
    }
    #endif

    /// M2: the prefs API (`updateOwnerPrefs`, which does not encode the column) keeps the hold set.
    @Test func ownerPrefsUpdateKeepsTheHold() throws {
        let store = try Store.inMemory()
        try store.setHoldClaudeUpdates(true)
        var prefs = try store.ownerPrefs()
        prefs.preventSleep.toggle()
        try store.updateOwnerPrefs(prefs)
        #expect(try store.holdClaudeUpdates())
        try store.updateOwnerPrefs(try store.ownerPrefs())
        #expect(try store.holdClaudeUpdates())
    }

    /// M1: the engine's own periodic `claude --version` carries the hold (the orchestrator's default exec reads it per run).
    @Test func periodicCliCheckCarriesTheHold() async throws {
        let store = try Store.inMemory()
        let root = try tempDir()
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        let clock = TestClock()
        let claude = try FakeTools.script("claude", """
            # ClaudeBuildHoldTests periodic check: the version tells whether the hold reached the process
            if [ "$\(ClaudeBuildHold.variable)" = 1 ]; then echo "2.1.901 (Claude Code)"; else echo "2.1.900 (Claude Code)"; fi
            """)
        let o = Orchestrator(store: store, runner: FakeTurnRunner(), paths: paths, mcpExecutable: "/usr/local/bin/brahma",
                             clock: clock.function, connectivity: AlwaysOnline(), disk: PlentyOfDisk(), claudePath: claude.path)
        try store.setHoldClaudeUpdates(true)
        await o.tick()
        clock.advance(EngineHealth.cliCheckInterval)
        await o.tick()
        try await o.waitUntilIdle(timeout: .seconds(300))
        #expect(await o.health.version == "2.1.901", "the periodic check runs with \(ClaudeBuildHold.variable)=1 under the hold")
        try store.setHoldClaudeUpdates(false)
        clock.advance(EngineHealth.cliCheckInterval)
        await o.tick()
        try await o.waitUntilIdle(timeout: .seconds(300))
        #expect(await o.health.version == "2.1.900", "and without it when updates are allowed")
    }

    /// M7: the model-free layer's probes (the nested-claude probe runs `$CANARY_CLAUDE`) carry the run's hold.
    @Test func localLayerCarriesTheHold() async throws {
        let w = try CanaryWorld()
        for hold in [true, false] {
            let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", holdClaudeUpdates: hold)
            defer { p.cleanup() }
            let seen = CanaryBox<[[String: String]]>([])
            let sandbox = CanaryFakeSandbox(behave: { probe, env, cwd in
                seen.value.append(env)
                return CanaryFakeSandbox.denyAll(probe, env, cwd)
            })
            let file = CanaryProbeFile(path: "probes.txt", probes: CanaryProbes.parse(CanaryProbeText.nestedClaude + "\n"), sha256: "x")
            let set = try CanaryProbeSet.build(builtIns: [], generated: [], owner: file)
            // The run's variables, as `SandboxCanary.run` builds them: the context's (`CANARY_CLAUDE` among them), then the run's.
            var variables = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env).variables
            variables.merge(p.variables) { _, run in run }
            _ = await SandboxCanary.localLayer(p, set: set, variables: variables, runner: sandbox, timeout: .seconds(20))
            #expect(seen.value.count >= 2, "the control and the nested-claude probe ran")
            for env in seen.value {
                #expect(env[CanaryProbes.claudeVariable] != nil)
                #expect(env[ClaudeBuildHold.variable] == (hold ? "1" : nil), "hold \(hold)")
            }
        }
    }

    @Test func settingsCommandRoundTrips() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        let shown = try brahma(["settings", "claude-updates"], home: home)
        #expect(shown.status == 0, "\(shown.stderr)")
        #expect(shown.stdout == "claude updates: allowed\n")
        let held = try brahma(["settings", "claude-updates", "hold"], home: home)
        #expect(held.status == 0, "\(held.stderr)"); #expect(held.stdout == "claude updates: held\n")
        #expect(try brahma(["settings", "claude-updates"], home: home).stdout == "claude updates: held\n")
        let allowed = try brahma(["settings", "claude-updates", "allow"], home: home)
        #expect(allowed.status == 0, "\(allowed.stderr)"); #expect(allowed.stdout == "claude updates: allowed\n")
        #expect(try brahma(["settings", "claude-updates", "maybe"], home: home).status != 0)
        // Setting needs the owner shell; showing does not.
        let inAgent = try brahma(["settings", "claude-updates", "hold"], home: home, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(inAgent.status == 1); #expect(inAgent.stderr.contains("owner commands can't run inside an agent turn"), "\(inAgent.stderr)")
        #expect(try brahma(["settings", "claude-updates"], home: home).stdout == "claude updates: allowed\n")
        let nokey = try OwnerTestHome(initOwner: false)
        let refused = try brahma(["settings", "claude-updates", "hold"], home: nokey.url)
        #expect(refused.status == 1); #expect(refused.stderr.contains("owner key missing or invalid"), "\(refused.stderr)")
        #expect(try brahma(["settings", "claude-updates"], home: nokey.url).status == 0)
        // The other subcommands are unchanged; the group lists the new one.
        let help = try brahma(["settings", "--help"], home: home).stdout
        for name in ["timezone", "plan", "share", "hot-paths", "auto-merge", "auto-merge-paths", "ultra-share", "claude-updates"] {
            #expect(help.contains(name), "\(name)")
        }
        let plan = try brahma(["settings", "plan", "--help"], home: home).stdout
        #expect(plan.contains("Show or set the Claude plan tier, which sets concurrency"))
    }
}
