import Foundation
import Testing
import GRDB
@testable import BrahmaCore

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
    p.waitUntilExit()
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
    /// so do the two `.general` callers that start `claude` (the extension validator and the doctor's plugin-details fixture).
    @Test func everyClaudeSpawnPassesTheHold() throws {
        var files = Set<String>()
        var missing: [String] = []
        let claudeGeneral: Set<String> = ["Sources/BrahmaCore/Extensions/ExtensionValidator.swift", "Sources/BrahmaCore/Engine/Doctor+Extensions.swift"]
        for (path, text) in try EngineGitGuardTests.sources(under: "Sources") {
            let code = EngineGitGuardTests.code(text)
            let chars = Array(code.utf16)
            let regex = try NSRegularExpression(pattern: #"ChildEnvironment\.make\("#)
            for m in regex.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length)) {
                let arguments = SafetyLint.argumentList(from: m.range.location + m.range.length - 1, chars: chars)
                let isClaude = arguments.range(of: #"purpose\s*:\s*\.claude"#, options: .regularExpression) != nil
                guard isClaude || claudeGeneral.contains(path) else { continue }
                files.insert(path)
                if arguments.range(of: #"holdClaudeUpdates\s*:"#, options: .regularExpression) == nil {
                    missing.append("\(path): \(arguments.prefix(120))")
                }
            }
        }
        // The scan found the claude spawns: every turn and control session (`ClaudeProcessRunner.childEnvironment`), the
        // doctor's exec, the extension checks and the plugin-details fixture.
        #expect(files.isSuperset(of: Set(["Sources/BrahmaCore/Turns/TurnRunner.swift", "Sources/BrahmaCore/Engine/Doctor.swift"]).union(claudeGeneral)),
                "\(files.sorted())")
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
        #expect(store.holdClaudeUpdates())
        #expect(SandboxCanary.keyDigest(paths: w.paths, baseline: nil) == before)
        try store.setHoldClaudeUpdates(false)
        #expect(!store.holdClaudeUpdates())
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
        try w.world.store.setHoldClaudeUpdates(true)
        let standard = try SandboxCanary.compiledShape(paths: w.world.paths, environment: SandboxEnvironment(userHome: w.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                                       hookExecutable: "/usr/local/bin/brahma", spec: .standard)
        try w.world.dm(company, dev, "go")
        try await w.world.cycle(); try await w.idle()
        #expect(w.requests(dev).isEmpty, "a Workspace turn never runs on an untested build under the hold")
        #expect(w.canary.keys.first?.shape == standard, "the standard-shape canary is scheduled for the build")
        #expect(try w.world.store.agent(id: dev.id)?.state == .ready)
        w.canary.passes = true
        try await w.world.cycle(); try await w.idle()
        try await w.world.cycle(); try await w.idle()
        #expect(w.world.store.claudeBuildTested(cliKey: w.cliKey))
        #expect(w.requests(dev).count == 1, "after the pass the turn launches")
        #expect(w.requests(dev).last?.holdClaudeUpdates == true)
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
