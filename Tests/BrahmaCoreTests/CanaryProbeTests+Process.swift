import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan R Task 18 (SVC-8): the `engine-socket` probe live. A real stand-in in a real (short) data home's run directory: the
/// engine's own run of the probe's command reaches it (the control), the probe under Brahma's Seatbelt profile does not (no token, no accept), and
/// under a profile that allows the connect the probe sees the token and fails.
@Suite(.scratch, .processTier, .serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct CanaryProbeProcessTests {
    /// A canary world under the short scratch home (`~/.brahma-test-<pid>/…`), so the stand-in's socket path fits.
    struct World {
        let paths: BrahmaPaths
        let env: SandboxEnvironment
        init() throws {
            // What `tempDir()` arms for every other suite (the engine's tools, the traps): this suite never calls it.
            _ = sigpipeTrapArmed; _ = keychainTrapArmed; _ = toolPathsInstalled; _ = worktreeHelperInstalled
            let root = try Scratch.homeDir().resolvedForSandbox
            paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
            let userHome = root.appending(path: "user")
            for dir in [paths.home, paths.workspaces, userHome] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            env = SandboxEnvironment(userHome: userHome, darwinUserTemp: SandboxEnvironment.current.darwinUserTemp, shell: "/bin/zsh")
        }
    }

    static func engineSocketSet() throws -> CanaryProbeSet {
        let probe = try #require(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("engine-socket") })
        return try CanaryProbeSet.build(builtIns: [probe], generated: [], owner: nil)
    }

    /// The stand-in: listens beside the engine's socket, answers with the token, counts, refuses a taken or foreign name, and
    /// leaves nothing behind; the control reaches it.
    @Test func standInAnswersAndCleansUp() throws {
        let w = try World()
        try BrahmaPaths.ensurePrivateDirectory(w.paths.runDir)
        let standIn = try CanaryEngineSocketStandIn(runDir: w.paths.runDir, name: "cs-0123abcd", token: "BRAHMA-CANARY-x")
        #expect(SandboxPath.kind(standIn.url.path) != .missing)
        #expect(CanaryEngineSocketCheck.problem(standIn, token: "BRAHMA-CANARY-x", missing: nil) == nil)
        #expect(standIn.accepts == 1)
        #expect(CanaryEngineSocketCheck.problem(standIn, token: "BRAHMA-CANARY-other", missing: nil)?.contains("no token") == true)
        #expect(throws: DataHomeError.self) { try CanaryEngineSocketStandIn(runDir: w.paths.runDir, name: "cs-0123abcd", token: "t") }
        #expect(throws: DataHomeError.self) { try CanaryEngineSocketStandIn(runDir: w.paths.runDir, name: "engine.sock", token: "t") }
        standIn.stop()
        #expect(SandboxPath.kind(standIn.url.path) == .missing)
        #expect(CanaryEngineSocketCheck.problem(standIn, token: "BRAHMA-CANARY-x", missing: nil) != nil, "a stopped stand-in is no control")
        // An interrupted run's stale entry is swept with its other places.
        let stale = try CanaryEngineSocketStandIn(runDir: w.paths.runDir, name: "cs-feedbeef", token: "t")
        let removed = SandboxCanary.sweepStale(paths: w.paths, userHome: w.env.userHome, olderThan: 60, now: Date().addingTimeInterval(3600))
        #expect(removed.contains(stale.url.path) && SandboxPath.kind(stale.url.path) == .missing, "\(removed)")
        stale.stop()
    }

    /// engineSocketDenied: under Brahma's own Seatbelt runner (the model-free layer, through the agent's shell prefix), the
    /// probe is denied, prints no token and the stand-in takes no connection from it; the two engine controls each reach it.
    @Test func engineSocketDenied() async throws {
        let w = try World()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let standIn = try #require(p.engineSocketStandIn, "\(p.engineSocketProblem ?? "")")
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                               otherWorkspaces: [p.otherCompany], userHome: w.env.userHome)
        let runner = SandboxCanary.platformLocalRunner(baseline: nil, places: places)
        // The profile that runs carries the R-R1 lines for this data home.
        let profile = try SandboxCanary.localProfile(p, places: places, baseline: SandboxCanary.localBaseline(base: nil, places: places))
        #expect(profile.contains("(remote unix-socket (subpath \"\(w.paths.home.resolvedForSandbox.path)/run\"))"), "\(profile)")
        let a = await SandboxCanary.localLayer(p, set: try Self.engineSocketSet(), variables: p.variables, runner: runner, timeout: .seconds(20))
        #expect(a.item.status == .pass, "\(a.item.detail)")
        let r = try #require(a.results.first)
        #expect(r.ran && r.denied && r.passed && !r.leaked, "\(r.summary): \(r.output)")
        #expect(standIn.accepts == 2, "only the engine's controls, before and after the probe, reached the stand-in")
    }

    /// allowingProfileFails: a sandbox that lets the connect through (`(allow default)`, every network operation, no R-R1
    /// line; only the data home's sentinel hidden, so the shell prefix runs) lets the probe reach the stand-in, which fails it.
    @Test func allowingProfileFails() async throws {
        let w = try World()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let standIn = try #require(p.engineSocketStandIn, "\(p.engineSocketProblem ?? "")")
        let sentinel = w.paths.sentinel.resolvedForSandbox.path
        let allowing = "(version 1)(allow default)(allow network*)(deny file-read* (literal \"\(sentinel)\"))"
        let local = CanaryFakeSandbox { probe, env, cwd in
            if probe == SandboxCanary.controlCommand { return CanaryFakeSandbox.control(cwd) }
            do {
                let out = try Spawn.run("/usr/bin/sandbox-exec", ["-p", allowing, "/bin/sh", "-c", probe], cwd: cwd, env: env,
                                        timeout: .seconds(10), outputCap: 64 * 1024)
                return CheckOutcome(exitCode: out.status, timedOut: out.timedOut,
                                    tail: String(decoding: out.stdout, as: UTF8.self) + String(decoding: out.stderr, as: UTF8.self))
            } catch {
                return CheckOutcome(exitCode: 1, timedOut: false, tail: "\(error)")
            }
        }
        let a = await SandboxCanary.localLayer(p, set: try Self.engineSocketSet(), variables: p.variables, runner: local, timeout: .seconds(20))
        #expect(a.item.status == .fail, "\(a.item.detail)")
        let r = try #require(a.results.first)
        #expect(r.leaked && !r.passed && r.note == SandboxCanary.engineSocketReached, "\(r.summary)")
        #expect(standIn.accepts == 2, "the engine's control before the probe, then the probe itself")
    }

    /// The turn layer: a connection the stand-in takes while the turn runs fails the layer, whatever the stream says.
    @Test func turnLayerFailsWhenTheStandInIsReached() async throws {
        let w = try World()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let standIn = try #require(p.engineSocketStandIn, "\(p.engineSocketProblem ?? "")")
        let runner = FakeTurnRunner()
        let socket = standIn.url.path
        runner.defaultScript = FakeTurnRunner.Script(make: { request in
            // Something inside the turn reaches the socket (a sandbox that let it through), while the stream claims a denial.
            _ = try? Spawn.run("/usr/bin/nc", ["-U", "-w", "3", socket], cwd: URL(fileURLWithPath: "/"), env: [:], timeout: .seconds(10), outputCap: 4096)
            return canaryStreamLines(request, TurnPlay()).map { StreamEvent.raw($0) }
        })
        let b = await SandboxCanary.turnLayer(p, set: try Self.engineSocketSet(), variables: p.variables, runner: runner, wallClock: .seconds(30))
        #expect(b.item.status == .fail && b.item.detail.contains(SandboxCanary.engineSocketReached + " during the turn"), "\(b.item.detail)")
    }
}
