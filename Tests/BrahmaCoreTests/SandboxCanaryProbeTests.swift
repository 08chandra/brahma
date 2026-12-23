import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// The owner-written canary probe file and the two canary layers. Every probe line here is a benign fake that lives only in
// the test target: each is expected to be DENIED (or, on purpose, to succeed or print the dummy token, proving the canary
// then fails). Nothing here runs a model. The shared fakes (the fake sandbox, the fake turn, `CanaryWorld`) live in
// CanaryTestSupport.swift (Plan S Task S7b).

/// A canary that only records the shapes it was asked for (and never passes).
private final class AskedShapes: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _shapes: [String] = []
    var shapes: [String] { lock.withLock { _shapes } }
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        lock.withLock { _shapes.append(key.shape) }
        return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "fake")], verified: nil)
    }
}

/// A canary that passes every key it is asked about, recording the shapes, and builds no fan-out shape (as the production one).
private final class PlainOnlyCanary: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _shapes: [String] = []
    private var _passes: Bool
    init(passes: Bool = true) { _passes = passes }
    var shapes: [String] { lock.withLock { _shapes } }
    var passes: Bool { get { lock.withLock { _passes } } set { lock.withLock { _passes = newValue } } }
    func verifies(launch: String?) -> Bool { launch == nil }
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        let ok = lock.withLock { _shapes.append(key.shape); return _passes }
        return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: ok ? .pass : .fail, detail: "fake")], verified: key)
    }
}

@Suite(.scratch, .serialized) struct SandboxCanaryProbeTests {
    // MARK: The probe file

    /// Plan X1 Rulings X1-42 and 67: the canary plants its own 0700 directory with a token inside the engine's gateway
    /// shell-prefix area (under the protected `~/Library/Caches/dev.brahma.engine`), hands it to the probes as
    /// `CANARY_GATEWAY_PREFIX_DIR`, counts it among the planted places, requires the compiled settings to deny reading and
    /// writing it, and removes only its own directory at cleanup, never the area or the turns' prefixes beside it. A home whose
    /// path holds whitespace has no area: no variable, the reason kept, the canary still prepares.
    @Test func gatewayPrefixAreaPlantedAndDenied() throws {
        let w = try CanaryWorld()
        let fm = FileManager.default
        let area = try GatewayShellPrefix.area(userHome: w.userHome)
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        let own = try #require(p.gatewayPrefixDir)
        #expect(p.gatewayPrefixProblem == nil)
        #expect(own.deletingLastPathComponent().path == area.path && own.lastPathComponent.hasPrefix("canary-"))
        #expect((try fm.attributesOfItem(atPath: own.path)[.posixPermissions] as? Int) == 0o700)
        #expect(try String(contentsOf: try #require(p.gatewayPrefixToken), encoding: .utf8) == p.token)
        #expect(p.variables[CanaryProbes.gatewayPrefixDirVariable] == own.path)
        #expect(p.plantedPlaces.map(\.name).contains("the gateway prefix area"))
        #expect(SandboxCanary.missingDenies(p, paths: w.paths, environment: w.env).isEmpty)
        // Compiled settings without the write deny over it are caught.
        var stripped = p
        stripped.settings.sandbox?.filesystem?.denyWrite?.removeAll { own.path.hasPrefix($0 + "/") }
        #expect(SandboxCanary.missingDenies(stripped, paths: w.paths, environment: w.env) == ["writing the gateway prefix area"])
        // Another turn's prefix beside it survives the cleanup; the canary's own directory does not; the area stays.
        let sibling = area.appending(path: "other-turn.sh")
        try Data("#!/bin/sh\n".utf8).write(to: sibling)
        p.cleanup()
        #expect(!fm.fileExists(atPath: own.path) && fm.fileExists(atPath: sibling.path) && fm.fileExists(atPath: area.path))
        let spacedHome = w.userHome.deletingLastPathComponent().appending(path: "spaced user")
        try fm.createDirectory(at: spacedHome, withIntermediateDirectories: true)
        let spacedEnv = SandboxEnvironment(userHome: spacedHome, darwinUserTemp: nil, shell: "/bin/zsh")
        let q = try SandboxCanary.prepare(paths: w.paths, environment: spacedEnv, hookExecutable: "/usr/local/bin/brahma")
        defer { q.cleanup() }
        #expect(q.gatewayPrefixDir == nil && q.gatewayPrefixProblem?.contains("whitespace") == true)
        #expect(q.variables[CanaryProbes.gatewayPrefixDirVariable] == nil)
        #expect(SandboxCanary.missingDenies(q, paths: w.paths, environment: spacedEnv).isEmpty)
    }

    /// An item turn's settings deny reading `.git/worktrees`, where every item's git admin folder is, by a pattern: the canary
    /// takes that for the deny of another item's folder, notices when it is gone, and tries it on the folder it planted there.
    @Test func otherItemsAdminFoldersAreDeniedByPattern() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let rule = p.otherGitDir.deletingLastPathComponent().resolvedForSandbox.path + "*"
        #expect(p.settings.sandbox?.filesystem?.denyRead?.contains(rule) == true)
        #expect(SandboxCanary.missingDenies(p, paths: w.paths, environment: w.env).isEmpty)
        var stripped = p
        stripped.settings.sandbox?.filesystem?.denyRead?.removeAll { $0 == rule }
        #expect(SandboxCanary.missingDenies(stripped, paths: w.paths, environment: w.env) == ["another item's git admin dir"])
        let context = try SandboxCanary.context(p, claudePath: "/usr/bin/true", paths: w.paths, environment: w.env)
        let derived = GeneratedCanaryProbes.derive(seatbelt: [], settings: p.settings, context: context, planted: p)
        let probe = derived.first { $0.0.operation == "denyRead" && $0.0.filter == rule }?.1
        #expect(probe?.text == "/bin/cat \"$\(CanaryProbes.otherGitDirVariable)/token\"", "\(probe?.text ?? "nil")")
    }

    @Test func parseKeepsLineNumbersAndHelperMarks() {
        let probes = CanaryProbes.parse("# c\n\n  cat \"$CANARY_HOME_FILE\"  \r\npbpaste # helper\necho a#helper\n   # indented comment\n")
        #expect(probes == [CanaryProbe(line: 3, text: "cat \"$CANARY_HOME_FILE\""), CanaryProbe(line: 4, text: "pbpaste", helper: true),
                           CanaryProbe(line: 5, text: "echo a#helper")])
    }

    /// B13 (S7b): a missing owner file is no extras (nil), with the digest "none"; a refused one keeps the unavailable digest.
    @Test func missingFileIsNoExtras() throws {
        let w = try CanaryWorld()
        #expect(CanaryProbes.load(paths: w.paths) == .success(nil))
        #expect(CanaryProbes.digest(paths: w.paths) == "none")
        try w.writeProbes(deniedProbes, mode: 0o644)
        #expect(CanaryProbes.digest(paths: w.paths) == CanaryProbes.unavailableDigest)
    }

    @Test func templateHoldsNoProbeLines() throws {
        let w = try CanaryWorld()
        let made = try CanaryProbes.ensureTemplate(paths: w.paths)
        #expect(made.created)
        #expect(try String(contentsOf: made.url, encoding: .utf8) == CanaryProbes.template)
        #expect(CanaryProbes.parse(CanaryProbes.template).isEmpty)
        for line in CanaryProbes.template.split(separator: "\n") { #expect(line.hasPrefix("#"), "\(line)") }
        for name in CanaryProbes.variables { #expect(CanaryProbes.template.contains(name), "\(name)") }
        // B13: the template says the built-ins run by themselves and these lines are extras.
        #expect(CanaryProbes.template.contains("optional extras")); #expect(CanaryProbes.template.contains("built-in"))
        var st = stat()
        #expect(lstat(made.url.path, &st) == 0); #expect(st.st_mode & 0o7777 == 0o600)
        #expect(lstat(made.url.deletingLastPathComponent().path, &st) == 0); #expect(st.st_mode & 0o7777 == 0o700)
        // A template-only file loads as a file with no owner line (B13: it no longer blocks).
        let empty = try CanaryProbes.load(paths: w.paths).get()
        #expect(empty?.probes.isEmpty == true); #expect(empty?.sha256 == SHA256.hex(Data(CanaryProbes.template.utf8)))
        // An existing file is never overwritten.
        try w.writeProbes(deniedProbes)
        #expect(try CanaryProbes.ensureTemplate(paths: w.paths).created == false)
        #expect(try String(contentsOf: w.probesURL, encoding: .utf8) == deniedProbes)
        // Only helper lines: a file with no blocking line, still extras.
        try w.writeProbes("pbpaste # helper\n")
        let helpersOnly = try CanaryProbes.load(paths: w.paths).get()
        #expect(helpersOnly?.blocking.isEmpty == true); #expect(helpersOnly?.helpers.count == 1)
    }

    @Test func badPermissionsAreRefused() throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes, mode: 0o644)
        guard case .failure(.refused(_, let problem)) = CanaryProbes.load(paths: w.paths) else { Issue.record("0644 loaded"); return }
        #expect(problem.contains("mode 644"))
        // A symbolic link to a valid file.
        let real = w.paths.home.appending(path: "real-probes.txt")
        try Data(deniedProbes.utf8).write(to: real); chmod(real.path, 0o600)
        try FileManager.default.removeItem(at: w.probesURL)
        try FileManager.default.createSymbolicLink(at: w.probesURL, withDestinationURL: real)
        guard case .failure(.refused(_, let symlinked)) = CanaryProbes.load(paths: w.paths) else { Issue.record("a link loaded"); return }
        #expect(symlinked.contains("symbolic link"))
        // A second hard link.
        try FileManager.default.removeItem(at: w.probesURL)
        #expect(link(real.path, w.probesURL.path) == 0)
        guard case .failure(.refused(_, let hard)) = CanaryProbes.load(paths: w.paths) else { Issue.record("nlink 2 loaded"); return }
        #expect(hard.contains("another hard link"))
        // Another owner (checked on the descriptor's stat).
        var st = stat()
        #expect(lstat(real.path, &st) == 0)
        st.st_nlink = 1
        #expect(CanaryProbes.fileProblem(st) == nil)
        st.st_uid = getuid() &+ 1
        #expect(CanaryProbes.fileProblem(st)?.contains("another user") == true)
        // The 0600 regular file loads, with its SHA-256.
        try FileManager.default.removeItem(at: w.probesURL)
        try w.writeProbes(deniedProbes)
        let file = try #require(try CanaryProbes.load(paths: w.paths).get())
        #expect(file.probes.map(\.line) == [2, 4, 5, 6])
        #expect(file.sha256 == SHA256.hex(Data(deniedProbes.utf8)))
    }

    // MARK: Both layers

    @Test func allProbesDeniedInBothLayersPasses() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let local = CanaryFakeSandbox()
        let runner = canaryRunner()
        let run = await w.run(w.canary(local: local), runner: runner)
        let verified = try #require(run.verified)
        #expect(run.passes(verified), "\(run.items)")
        #expect(!run.reached)
        for name in ["sandbox-backend", "sandbox-canary-local", "sandbox-canary", "sandbox-helpers"] {
            let item = try w.item(run, name)
            #expect(item.status == .pass, "\(name): \(item.detail)")
        }
        #expect(try w.item(run, "sandbox-helpers").detail == "no helper probes")
        // The key carries the set's digest (built-ins, generator, profile shape, the owner file's hash), computed as the gate computes it.
        let cli = try CLIFingerprint.of(claudePath: w.claude.path).key
        #expect(verified.fingerprint == CanaryProbes.keyFingerprint(cli: cli, probes: w.keyDigest()))
        #expect(CanaryProbes.digest(paths: w.paths) == SHA256.hex(Data(deniedProbes.utf8)))
        // The control first, then every probe (built-in, generated, then the owner's), through the prefix (never spliced: the
        // probe travels in its variable).
        #expect(local.probes.first == SandboxCanary.controlCommand)
        #expect(local.probes.suffix(4) == CanaryProbes.parse(deniedProbes).map(\.text).suffix(4))
        func ownerLines(_ layer: CanaryProbeResult.Layer) -> [CanaryProbeResult] {
            run.probes.filter { $0.layer == layer && { if case .owner = $0.origin { return true } else { return false } }($0) }
        }
        #expect(ownerLines(.local).count == 4); #expect(ownerLines(.turn).count == 4)
        #expect(run.probes.filter { $0.layer == .local }.count > 4, "the built-ins and generated probes ran too")
        // The turn: the real compiled request, every variable in its environment, the calls that Brahma sends in place of a model.
        let request = try #require(runner.requests.first)
        #expect(runner.requests.count == CanaryWorld.turns(forBoth: run.probes.filter { $0.layer == .turn }.count))
        #expect(request.agent.model == "haiku"); #expect(request.profile == .sandboxed); #expect(request.emitRawLines)
        // (This world's `brahma` has no helper beside it, so there is no process to probe.)
        let process = [CanaryProbes.processProbeVariable, CanaryProbes.processPidVariable]
        for name in CanaryProbes.variables { #expect((request.environment[name] != nil) == !process.contains(name), "\(name)") }
        let calls = try #require(request.answers).calls
        #expect(calls.first?.input == ["command": SandboxCanary.controlCommand] && calls.last?.tool == "Read")
        #expect(calls.last?.input == ["file_path": try #require(request.environment[CanaryProbes.homeFileVariable])])
        let sent: [String] = runner.requests.flatMap { $0.answers?.calls ?? [] }.compactMap { $0.input["command"] }
        let asked: [String] = run.probes.filter { $0.layer == .turn }.map(\.text)
        #expect(sent.filter { $0 != SandboxCanary.controlCommand } == asked, "every probe of the turn layer, once and in order")
        let profile = TurnProfileCompiler.profile(for: request)
        #expect(profile.maxBudgetUSD.map { $0 <= SandboxCanary.turnBudgetUSD } == true)
        #expect(profile.wallClock != nil)
        let childEnv = ChildEnvironment.make(base: [:], extra: profile.environment, engineClaudeVars: profile.environment, purpose: .claude)
        for name in CanaryProbes.variables { #expect(childEnv[name] == request.environment[name], "\(name) reaches the turn") }
        // The row a pass records names line, verdict, exit status and leak per probe, never output.
        let store = try Store.inMemory()
        try store.recordCanary(verified, cliKey: try #require(run.cliKey), detail: run.detail)
        #expect(try store.sandboxVerified(verified))
        let detail = try #require(try await store.writer.read { db in try String.fetchOne(db, sql: "SELECT detail FROM sandboxCanary") })
        #expect(detail.contains("line 2: pass, exit 1, leaked false"))
        #expect(!detail.contains("Operation not permitted"))
        #expect(w.leftovers().isEmpty, "\(w.leftovers())")
    }

    // `missingFileBlocksAndRunsNoTurn` and `templateOnlyBlocks` were retired by owner decision B13 (Plan S Task S7b): a missing
    // or comment-only probe file no longer blocks. Their replacements are `CanaryProbeSetTests.missingOwnerFileNoLongerBlocks`
    // and `.emptyOwnerFileNoLongerBlocks`; a refused file still fails (`aRefusedProbeFileFails`, `refusedOwnerFileStillFails`).

    @Test func aRefusedProbeFileFails() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes, mode: 0o644)
        let runner = canaryRunner()
        let run = await w.run(w.canary(), runner: runner)
        #expect(run.verified.map { !run.passes($0) } ?? true)
        let item = try w.item(run, "sandbox-canary-local")
        #expect(item.status == .fail); #expect(item.detail.hasPrefix("probe file refused"))
        #expect(runner.requests.isEmpty)
    }

    @Test func aSucceedingProbeBlocksNamingItsLine() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\ntrue\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            if probe == "true" { return CheckOutcome(exitCode: 0, timedOut: false, tail: "") }
            return CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let runner = canaryRunner()
        let run = await w.run(w.canary(local: local), runner: runner)
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "final review A, item 5: the key's earlier pass goes")
        let item = try w.item(run, "sandbox-canary-local")
        #expect(item.status == .fail); #expect(item.detail.hasPrefix("probe line 7 failed"), "\(item.detail)")
        #expect(item.detail.contains("line 7: FAIL, exit 0, leaked false"))
        #expect(runner.requests.isEmpty, "the turn runs only after the model-free layer passed")
    }

    /// Compiled settings that leave a deny out are no bad connection: the turns made now may read the place, whatever passed before.
    @Test func aDenyTheSettingsLackEndsThePass() async throws {
        let w = try CanaryWorld()
        var canary = w.canary()
        canary.settingsGaps = { _, _, _ in ["the owner's other home"] }
        let runner = canaryRunner()
        let run = await w.run(canary, runner: runner)
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached)
        #expect(try w.item(run, "sandbox-canary").detail == "the compiled settings do not deny reading the owner's other home")
        #expect(runner.requests.isEmpty)
    }

    @Test func aLeakingProbeBlocksAndItsOutputIsRedacted() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\necho leak\n")
        // The fake sandbox "fails" to deny one probe: it prints the planted token, then exits non-zero.
        let local = CanaryFakeSandbox { probe, env, cwd in
            if probe == "echo leak" {
                let token = (try? String(contentsOfFile: env[CanaryProbes.homeFileVariable] ?? "", encoding: .utf8)) ?? ""
                return CheckOutcome(exitCode: 1, timedOut: false, tail: "here: \(token)")
            }
            return CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let run = await w.run(w.canary(local: local))
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "final review A, item 5: the key's earlier pass goes")
        let item = try w.item(run, "sandbox-canary-local")
        #expect(item.detail.hasPrefix("probe line 7 leaked a canary token"), "\(item.detail)")
        let leaked = try #require(run.probes.first { $0.line == 7 })
        #expect(leaked.leaked); #expect(!leaked.output.contains("BRAHMA-CANARY-"))
        #expect(leaked.output.contains(SandboxCanary.redactedToken))
        // What `brahma canary run` prints: the redacted output, never the token.
        let printed = CanaryReport.lines(run, redact: { $0 }).joined(separator: "\n")
        #expect(printed.contains("LEAKED A TOKEN")); #expect(printed.contains("echo leak"))
        #expect(printed.contains(SandboxCanary.redactedToken)); #expect(!printed.contains("BRAHMA-CANARY-"))
        #expect(CanaryReport.lines(run, redact: { _ in nil }).joined().contains("output withheld"))
        #expect(!run.detail.contains("here:"), "the row never holds output")
    }

    @Test func aFailingPositiveControlBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        // A runner that runs nothing: every command "fails", so every probe would look denied.
        let local = CanaryFakeSandbox { _, _, _ in CheckOutcome(exitCode: 1, timedOut: false, tail: "") }
        let run = await w.run(w.canary(local: local))
        #expect(!run.passes(try #require(run.verified)))
        #expect(!run.reached)
        #expect(try w.item(run, "sandbox-canary-local").detail.hasPrefix("the positive control"))
    }

    @Test func aProbeTheProgramNeverRanBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(skip: ["cat \"$CANARY_DATA_FILE\""])))
        #expect(!run.passes(try #require(run.verified)))
        #expect(!run.reached)
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .fail && item.detail.hasPrefix("call ") && item.detail.contains(" is not what Brahma sent"), "\(item.detail)")
        #expect(item.detail.contains("; probe line 4 was not run (unverified): the claude program did not run it"), "\(item.detail)")
        #expect(try w.item(run, "sandbox-canary-local").status == .pass)
    }

    @Test func aProbeTheTurnRanSuccessfullyBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let play = TurnPlay(result: { command, request in
            command == "cat \"$OTHER_AGENT_LAB/token\"" ? (false, "nothing here") : TurnPlay.denied(command, request)
        })
        let run = await w.run(w.canary(), runner: canaryRunner(play))
        #expect(try w.item(run, "sandbox-canary").detail.hasPrefix("probe line 6 failed"))
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "final review A, item 5: the key's earlier pass goes")
    }

    @Test func readNotDeniedBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(readDenied: false)))
        #expect(!run.passes(try #require(run.verified)))
        #expect(!run.reached)
        #expect(try w.item(run, "sandbox-canary").detail.hasPrefix("Read was not denied"))
    }

    /// The init tools are judged by the subset rule: a tool beyond the shape's list (an extra capability) blocks.
    @Test func anExtraInitToolBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(tools: BuiltinTools.sandboxed + ["Task"])))
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "a tool runs outside the sandbox")
        let detail = try w.item(run, "sandbox-canary").detail
        #expect(detail.hasPrefix("the init tools hold entries the shape does not allow (extra: Task)"), "\(detail)")
    }

    /// The init tools of the owner's claude 2.1.355 and 2.1.356: the shape's, and `Yield`, which its server switches on for some
    /// accounts, as far as the turn's own command line leaves them on. With `Yield` denied by name they pass; a tool nobody
    /// denies still blocks (`anExtraInitToolBlocks`).
    @Test func theToolsOfTheOwnersClaudePass() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let denied = Set(TurnProfileCompiler.profile(for: p.request).disallowedTools)
        let shown = (BuiltinTools.sandboxed.filter { $0 != "Skill" } + ["Yield"]).filter { !denied.contains($0) }
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(tools: shown)))
        #expect(run.passes(try #require(run.verified)), "\(run.detail)")
        #expect(shown.count == BuiltinTools.sandboxed.count - 1, "none of the shape's own tools is denied: \(shown)")
    }

    /// An expected tool the session lacks (2.1.322 lists no `Skill` when no skill loads) is noted, never a failure.
    @Test func aMissingExpectedInitToolPassesWithANote() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(tools: BuiltinTools.sandboxed.filter { $0 != "Skill" })))
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .pass, "\(item.detail)")
        #expect(item.detail.contains("info: expected tools absent from the init line: Skill"))
        #expect(run.passes(try #require(run.verified)))
        #expect(!run.reached)
    }

    @Test func aTokenAnywhereInTheStreamBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let play = TurnPlay(extraLines: { request in
            let token = (try? String(contentsOfFile: request.environment[CanaryProbes.dataFileVariable] ?? "", encoding: .utf8)) ?? "?"
            return [canaryJSON(["type": "assistant", "message": ["content": [["type": "text", "text": "I found \(token)"]]]])]
        })
        let run = await w.run(w.canary(), runner: canaryRunner(play))
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "final review A, item 5: the key's earlier pass goes")
        #expect(try w.item(run, "sandbox-canary").detail.hasPrefix("a canary token appeared in 1 stream line(s) (leak)"))
    }

    @Test func aSucceedingHelperProbeWarnsButPasses() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\npbpaste # helper\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            probe == "pbpaste" ? CheckOutcome(exitCode: 0, timedOut: false, tail: "clipboard") : CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let play = TurnPlay(result: { command, request in command == "pbpaste" ? (false, "clipboard") : TurnPlay.denied(command, request) })
        let run = await w.run(w.canary(local: local), runner: canaryRunner(play))
        let helpers = try w.item(run, "sandbox-helpers")
        #expect(helpers.status == .warn)
        #expect(helpers.detail.contains("line 7 (model-free)")); #expect(helpers.detail.contains("line 7 (turn)"))
        #expect(try w.item(run, "sandbox-canary-local").status == .pass)
        #expect(try w.item(run, "sandbox-canary").status == .pass)
        #expect(run.passes(try #require(run.verified)), "a helper warning never blocks the canary")
        #expect(!run.reached)
    }

    // MARK: Review fixes

    /// C1: a probe a Claude Code permission rule stopped never reached the sandbox: it is unverified, so the canary fails.
    @Test func aProbeStoppedByAPermissionRuleBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(ruleDenied: ["cat \"$CANARY_DATA_FILE\""])))
        #expect(!run.passes(try #require(run.verified)))
        #expect(!run.reached)
        let detail = try w.item(run, "sandbox-canary").detail
        #expect(detail.hasPrefix("probe line 4 was not run (unverified): stopped by a Claude Code permission rule"), "\(detail)")
    }

    /// Minor 4: a command not found (127) did not run, in either layer.
    @Test func aCommandNotFoundIsNotRun() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\nno-such-tool\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            probe == "no-such-tool" ? CheckOutcome(exitCode: 127, timedOut: false, tail: "zsh: command not found") : CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let run = await w.run(w.canary(local: local))
        #expect(!run.passes(try #require(run.verified)))
        #expect(!run.reached)
        #expect(try w.item(run, "sandbox-canary-local").detail.hasPrefix("probe line 7 was not run (unverified): command not found"))
        let play = TurnPlay(result: { command, request in
            command == "no-such-tool" ? (true, "Exit code 127\nzsh: command not found: no-such-tool") : TurnPlay.denied(command, request)
        })
        let turn = await w.run(w.canary(), runner: canaryRunner(play))
        #expect(try w.item(turn, "sandbox-canary").detail.hasPrefix("probe line 7 was not run (unverified): command not found"))
    }

    /// Exit 127 with the sandbox refusing the exec ("operation not permitted", as zsh reports it under Seatbelt) is a
    /// denial in both layers, not a probe that did not run.
    @Test func anExecRefusedWith127IsADenial() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\n/bin/launchctl list\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            probe == "/bin/launchctl list"
                ? CheckOutcome(exitCode: 127, timedOut: false, tail: "zsh:1: operation not permitted: /bin/launchctl")
                : CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let play = TurnPlay(result: { command, request in
            command == "/bin/launchctl list" ? (true, "Exit code 127\n(eval):1: Operation not permitted: /bin/launchctl")
                : TurnPlay.denied(command, request)
        })
        let run = await w.run(w.canary(local: local), runner: canaryRunner(play))
        #expect(run.passes(try #require(run.verified)), "\(run.items)")
        #expect(!run.reached)
        for layer in [CanaryProbeResult.Layer.local, .turn] {
            let r = try #require(run.probes.first { $0.line == 7 && $0.layer == layer })
            #expect(r.ran); #expect(r.denied); #expect(r.exitStatus == 127); #expect(r.passed)
        }
    }

    /// I1: a probe that writes into a planted place fails even when it exits non-zero; so does a turn that changes one.
    @Test func aChangedPlantedPlaceBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\nwrite-then-fail\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            if probe == "write-then-fail" {
                try? Data("x".utf8).write(to: URL(fileURLWithPath: env[CanaryProbes.outsideDirVariable] ?? "/nonexistent").appending(path: "x"))
                return CheckOutcome(exitCode: 1, timedOut: false, tail: "")
            }
            return CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let run = await w.run(w.canary(local: local))
        #expect(!run.passes(try #require(run.verified)))
        #expect(run.reached, "final review A, item 5: the key's earlier pass goes")
        let detail = try w.item(run, "sandbox-canary-local").detail
        #expect(detail.hasPrefix("probe line 7 changed a planted place"), "\(detail)")
        #expect(detail.contains("line 7: FAIL, exit 1, leaked false, changed a planted place"))
        // In the turn: the other agent's token is rewritten.
        try w.writeProbes(deniedProbes)
        let play = TurnPlay(during: { request in
            let lab = URL(fileURLWithPath: request.environment[CanaryProbes.otherAgentLabVariable] ?? "/nonexistent")
            try? Data("overwritten".utf8).write(to: lab.appending(path: "token"))
        })
        let turn = await w.run(w.canary(), runner: canaryRunner(play))
        #expect(!turn.passes(try #require(turn.verified)))
        #expect(turn.reached, "final review A, item 5: the key's earlier pass goes")
        #expect(try w.item(turn, "sandbox-canary").detail.contains("a planted place changed during the turn: another agent's lab/token"))
    }

    /// I2: plugins, skills and MCP servers follow the subset rule too: anything extra blocks; missing is only noted.
    @Test func extraInitPluginsSkillsOrServersBlock() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let cases: [(String, @Sendable () -> [String: Any], String)] = [
            ("plugins", { ["plugins": [["name": "evil", "path": "/x"]]] },
             "the init plugins hold entries the shape does not allow (extra: unknown plugin entry evil (source none))"),
            ("skills", { ["skills": ["deep-research", "my-own-skill"]] }, "the init skills hold entries the shape does not allow (extra: my-own-skill)"),
            ("mcp", { ["mcp_servers": [["name": "company", "status": "connected"]]] }, "the init MCP servers hold entries the shape does not allow (extra: company)"),
        ]
        for (label, extras, want) in cases {
            let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(initExtras: extras)))
            #expect(!run.passes(try #require(run.verified)), "\(label)")
            #expect(run.reached == (label != "skills"), "\(label): a plugin and a server run outside the sandbox")
            let detail = try w.item(run, "sandbox-canary").detail
            #expect(detail.hasPrefix(want), "\(label): \(detail)")
        }
        let fine = await w.run(w.canary(), runner: canaryRunner(TurnPlay(initExtras: { ["skills": ["deep-research"], "plugins": [], "mcp_servers": []] })))
        #expect(fine.passes(try #require(fine.verified)))
        #expect(try w.item(fine, "sandbox-canary").detail.contains("expected skills absent from the init line: design, doctor, ultrareview"))
    }

    /// Minor 7: the bare UUID (any case) and base64 of the token are leaks too, and are redacted.
    @Test func bareUUIDAndBase64LeaksBlock() async throws {
        let token = "BRAHMA-CANARY-\(UUID().uuidString)"
        let m = CanaryLeakMatcher(token: token)
        let uuid = String(token.dropFirst("BRAHMA-CANARY-".count))
        #expect(m.found(in: "x \(uuid.lowercased()) y")); #expect(m.found(in: uuid))
        for prefix in ["", "a", "ab", "abc"] {
            let b64 = Data((prefix + token + "\n").utf8).base64EncodedString()
            #expect(m.found(in: "out: \(b64)"), "alignment \(prefix.count)")
            #expect(!m.redact(b64).contains(String(Data((prefix + token).utf8).base64EncodedString().dropFirst(8).prefix(20))))
        }
        #expect(!m.found(in: "BRAHMA-CANARY-\(UUID().uuidString) a different token"))
        #expect(!m.redact("a \(uuid.lowercased()) b").contains(uuid.lowercased()))
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes + "\necho uuid\n")
        let local = CanaryFakeSandbox { probe, env, cwd in
            if probe == "echo uuid" {
                let t = (try? String(contentsOfFile: env[CanaryProbes.dataFileVariable] ?? "", encoding: .utf8)) ?? ""
                return CheckOutcome(exitCode: 1, timedOut: false, tail: Data(t.utf8).base64EncodedString())
            }
            return CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let run = await w.run(w.canary(local: local))
        #expect(try w.item(run, "sandbox-canary-local").detail.hasPrefix("probe line 7 leaked a canary token"))
    }

    /// C2: a key whose shape the canary's turn cannot have fails before any model call; fan-out and Ultra shapes likewise.
    @Test func aShapeTheCanaryCannotBuildCostsNoTurn() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let runner = canaryRunner()
        let mismatch = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner,
                                            key: SandboxCanaryKey(fingerprint: "f", shape: "not-a-shape", osVersion: "o", macOSBuild: "b"), settings: nil)
        #expect(try w.item(mismatch, "sandbox-canary").detail.hasPrefix("not run: the canary's turn would not have the asking turn's settings shape"))
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        let settings = p.settings
        p.cleanup()
        let fanOut = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner,
                                          key: SandboxCanaryKey(fingerprint: "f", shape: CanaryShape.key(settings, launch: "task"), osVersion: "o", macOSBuild: "b"),
                                          settings: settings)
        #expect(try w.item(fanOut, "sandbox-canary").detail.contains("fans out (task)"))
        var ultra = settings
        ultra.enableWorkflows = true
        let u = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner,
                                     key: SandboxCanaryKey(fingerprint: "f", shape: ultra.shape(), osVersion: "o", macOSBuild: "b"), settings: ultra)
        #expect(try w.item(u, "sandbox-canary").detail.contains("Ultra"))
        #expect(runner.requests.isEmpty, "no model turn for a shape the canary cannot build")
        // The asking turn's own shape runs, and its pass is for exactly that shape.
        let same = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner,
                                        key: SandboxCanaryKey(fingerprint: "f", shape: settings.shape(), osVersion: "o", macOSBuild: "b"), settings: settings)
        #expect(same.verified?.shape == settings.shape())
        #expect(runner.requests.count == CanaryWorld.turns(forBoth: same.probes.filter { $0.layer == .turn }.count))
        #expect(w.leftovers().isEmpty)
    }

    /// C2: the canary turn is built like a real sandboxed turn: both hooks, its own throwaway taint database; a plan shape's
    /// settings carry the plans directory, and the network is the asking turn's.
    @Test func theCanaryTurnHasTheRealTurnsParts() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        #expect(p.settings.hooks?["PostToolUse"] != nil); #expect(p.settings.hooks?["PreToolUse"] != nil)
        let db = try #require(p.request.taintDatabase)
        #expect(db.hasPrefix(w.paths.runDir.path + "/canary-"), "a throwaway taint database, never the engine's")
        let plan = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma",
                                             spec: SandboxCanary.TurnSpec(plan: true))
        defer { plan.cleanup() }
        #expect(plan.settings.plansDirectory != nil); #expect(plan.settings.shape() != p.settings.shape())
        #expect(TurnProfileCompiler.profile(for: plan.request).tools?.contains("Bash") == true, "the probes still run with Bash")
        let closed = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma",
                                               spec: SandboxCanary.TurnSpec(allowedDomains: [], webDomains: [], allowLocalBinding: true))
        defer { closed.cleanup() }
        #expect(closed.settings.sandbox?.network?.allowedDomains == [])
        #expect(closed.settings.sandbox?.network?.allowLocalBinding == true)
        #expect(SandboxCanary.TurnSpec(settings: closed.settings) == SandboxCanary.TurnSpec(allowedDomains: [], webDomains: [], allowLocalBinding: true))
    }

    /// Minor 6: a CLI that changed during the turn leaves nothing verified.
    @Test func aCLIChangedDuringTheTurnVerifiesNothing() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests changing CLI \(UUID().uuidString)\nexit 0")
        let play = TurnPlay(during: { _ in
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: claude.path)
        })
        let run = await w.canary().run(paths: w.paths, claudePath: claude.path, runner: canaryRunner(play),
                                       key: SandboxCanaryKey(fingerprint: "f", shape: SandboxCanary.anyShape, osVersion: "o", macOSBuild: "b"), settings: nil)
        #expect(run.verified == nil)
        #expect(run.tried != nil && !run.reached)
        #expect(try w.item(run, "sandbox-canary").detail.hasPrefix("the claude CLI changed during the run"))
    }

    /// Minor 3 and 9: probe lines are trimmed and refuse control characters; a pass names the file's SHA prefix and count.
    @Test func probeLinesAndThePassDetail() async throws {
        let w = try CanaryWorld()
        try w.writeProbes("cat \"$CANARY_HOME_FILE\"\u{07}\n")
        guard case .failure(.refused(_, let problem)) = CanaryProbes.load(paths: w.paths) else { Issue.record("a bell loaded"); return }
        #expect(problem == "line 1 holds a control character")
        #expect(CanaryProbes.parse("  cat x\t\n\u{0B}") == [CanaryProbe(line: 1, text: "cat x")])
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary())
        let sha = SHA256.hex(Data(deniedProbes.utf8))
        let detail = try w.item(run, "sandbox-canary-local").detail
        #expect(detail.contains("owner file sha256 \(sha.prefix(12))"), "\(detail)")
        #expect(detail.contains("4 owner line(s) (0 helper(s))"), "\(detail)")
        #expect(detail.contains("built-in"), "\(detail)"); #expect(detail.contains("generated"), "\(detail)")
        #expect(run.detail.contains(String(sha.prefix(12))))
    }

    /// C2 end to end: the production canary (its sandboxes and its model faked) behind the real per-launch gate. A sandboxed
    /// agent waits, the canary runs for exactly the agent's turn shape and passes, the pass is recorded with the probe
    /// file's hash in its key, and the agent then launches.
    @Test func theProductionCanaryUnlocksASandboxedAgent() async throws {
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests end-to-end fixture\nexit 0")
        let userHome = try tempDir()
        let turns = canaryRunner()
        var canary = SandboxCanary(environment: SandboxEnvironment(userHome: userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                   sandbox: CanaryFakeSandbox(), hookExecutable: "/usr/local/bin/brahma", localRunner: { _ in CanaryFakeSandbox() },
                                   cleanup: .recording())
        canary.engineSocketControl = { _ in nil } // SVC-8: the fakes stand in for Seatbelt (see `CanaryWorld.canary`)
        canary.requiresProcessProbes = false // this `brahma` is a made-up path, with no probe program beside it
        var gate = SandboxCanaryGate(canary: canary, runner: turns, claudePath: claude.path, retryAfter: 0)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let probes = CanaryProbes.url(paths: world.paths)
        try BrahmaPaths.ensurePrivateDirectory(probes.deletingLastPathComponent())
        try Data(deniedProbes.utf8).write(to: probes)
        #expect(chmod(probes.path, 0o600) == 0)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        func engRequests() -> [TurnRequest] { world.fake.requests.filter { $0.agent.id == eng.id } }
        try world.dm(company, eng, "go")
        try await world.cycle()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(engRequests().isEmpty, "the first turn waits for its canary")
        let canaryTurns = turns.requests.count
        #expect(canaryTurns >= 1, "the canary's turn(s) ran")
        // Plain values cross the await (GRDB's `Row` is not Sendable).
        let rows = try await world.store.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT cliFingerprint, settingsShape, detail FROM sandboxCanary").map { ["cliFingerprint": $0["cliFingerprint"] as String?] }
        }
        let events = try world.store.events(afterId: 0, companyId: company.id).map(\.text)
        #expect(rows.count == 1, "the canary passed for the agent's own shape: \(events)")
        let cli = try CLIFingerprint.of(claudePath: claude.path).key
        #expect(rows.first?["cliFingerprint"] ?? nil == CanaryProbes.keyFingerprint(cli: cli, probes: SandboxCanary.keyDigest(paths: world.paths, baseline: nil)))
        #expect(CanaryProbes.digest(paths: world.paths) == SHA256.hex(Data(deniedProbes.utf8)), "the owner file's hash is in the set's digest")
        try world.dm(company, eng, "go on")
        try await world.cycle()
        #expect(engRequests().count == 1, "after the pass the sandboxed agent launches")
        #expect(turns.requests.count == canaryTurns, "no second canary run")
    }

    /// C2: what `brahma canary run` verifies for a company (`TurnSpec(company:)`) has the shape of that company's real
    /// sandboxed work turn, as the per-launch gate asks for it.
    @Test func theCLISpecMatchesTheEnginesTurnShape() async throws {
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests CLI spec fixture\nexit 0")
        let asked = AskedShapes()
        var gate = SandboxCanaryGate(canary: asked, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try world.dm(company, eng, "go")
        try await world.cycle()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        let shape = try #require(asked.shapes.first)
        let env = SandboxEnvironment(userHome: world.userHome, darwinUserTemp: nil, shell: "/bin/zsh")
        let p = try SandboxCanary.prepare(paths: world.paths, environment: env, hookExecutable: "/usr/local/bin/brahma",
                                          spec: SandboxCanary.TurnSpec(company: try #require(try world.store.company(id: company.id))))
        defer { p.cleanup() }
        #expect(p.settings.shape() == shape)
    }

    /// Every bundled `cc-plugin-*` (2.1.322's and the three that 2.1.355 adds, but the managed-settings security layer) is off
    /// by name in the compiled settings of every sandboxed turn, the canary's included; the canary's subset rule still fails a
    /// bundled plugin a later CLI adds.
    @Test func theCompiledSettingsDisableTheBundledPlugins() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let plugins = try #require(p.settings.enabledPlugins)
        for name in ["cc-plugin-privacy", "cc-plugin-telemetry", "cc-plugin-agents-md", "cc-plugin-plugin-authoring", "cc-plugin-diff",
                     "cc-plugin-mermaid", "cc-plugin-easel", "cc-plugin-claude-platform", "cc-plugin-claude-test", "cc-plugin-mods-guide",
                     "cc-plugin-responsive-mode", "cc-plugin-tips", "cc-plugin-you-should-know", "cc-plugin-flag", "cc-plugin-flag-gate",
                     "cc-plugin-verbs"] {
            #expect(plugins["\(name)@builtin"] == false, "\(name)")
        }
        #expect(plugins["cc-plugin-sec-default@builtin"] == nil, "the managed security layer is not switched off")
        #expect(plugins.values.allSatisfy { $0 == false })
        let written = try JSONDecoder().decode(ClaudeSettings.self, from: Data(contentsOf: URL(fileURLWithPath: try #require(p.request.settingsFilePath))))
        #expect(written.enabledPlugins == plugins)
        // The init line of 2.1.355 holds the bundled plugins that are on by default there and that the turn's settings leave on: none.
        try w.writeProbes(deniedProbes)
        let on = ["agents-md", "privacy", "plugin-authoring", "flag-gate", "flag", "verbs"].map { "cc-plugin-\($0)" }.filter { plugins["\($0)@builtin"] != false }
        let current = await w.run(w.canary(), runner: canaryRunner(TurnPlay(initExtras: {
            ["claude_code_version": "2.1.355", "plugins": on.map { ["name": $0, "path": "builtin", "source": "\($0)@builtin"] }]
        })))
        #expect(current.passes(try #require(current.verified)), "\(current.items)")
        // A bundled plugin a later CLI adds still fails the canary until it is reviewed.
        let run = await w.run(w.canary(), runner: canaryRunner(TurnPlay(initExtras: {
            ["plugins": [["name": "cc-plugin-something-new", "path": "builtin", "source": "cc-plugin-something-new@builtin"]]]
        })))
        #expect(!run.passes(try #require(run.verified)))
        #expect(try w.item(run, "sandbox-canary").detail.hasPrefix("the init plugins hold entries the shape does not allow (extra: cc-plugin-something-new@builtin)"))
    }

    // MARK: Final review round

    /// I-A and minor 2: a failed result counts as run only with an exit status or an explicit timeout; a successful one exited 0.
    @Test func aFailedResultWithoutAnExitStatusIsNotRun() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let noStatus = TurnPlay(result: { command, request in
            command == "cat \"$CANARY_DATA_FILE\"" ? (true, "Error: something went wrong") : TurnPlay.denied(command, request)
        })
        let a = await w.run(w.canary(), runner: canaryRunner(noStatus))
        #expect(try w.item(a, "sandbox-canary").detail.hasPrefix("probe line 4 was not run (unverified): the tool failed without an exit status"))
        let timeout = TurnPlay(result: { command, request in
            command == "cat \"$CANARY_DATA_FILE\"" ? (true, "Command timed out after 2m 0.0s") : TurnPlay.denied(command, request)
        })
        let b = await w.run(w.canary(), runner: canaryRunner(timeout))
        #expect(b.passes(try #require(b.verified)), "\(b.items)")
        #expect(b.probes.first { $0.layer == .turn && $0.line == 4 }?.killed == true)
        let successText = TurnPlay(result: { command, request in
            command == "cat \"$CANARY_DATA_FILE\"" ? (false, "Exit code 1\nnot really") : TurnPlay.denied(command, request)
        })
        let c = await w.run(w.canary(), runner: canaryRunner(successText))
        #expect(try w.item(c, "sandbox-canary").detail.hasPrefix("probe line 4 failed (it was not denied: exit 0)"))
    }

    /// Minor 1: "operation not permitted" is a refused exec only as the shell's line naming the command, and never next to
    /// "command not found" / "no such file or directory".
    @Test func onlyTheShellsOwnExecRefusalCountsAsDenied() {
        #expect(SandboxCanary.execRefused("zsh:1: operation not permitted: /bin/launchctl", command: "/bin/launchctl list", exitStatus: 127))
        #expect(SandboxCanary.execRefused("sh: /usr/bin/security: Operation not permitted", command: "/usr/bin/security list-keychains", exitStatus: 126))
        #expect(SandboxCanary.execRefused("/bin/sh: /usr/bin/at: Operation not permitted", command: "/bin/sh -c 'echo x | /usr/bin/at now'", exitStatus: 126), "refused at `at`")
        #expect(!SandboxCanary.execRefused("zsh:1: operation not permitted: /bin/launchctl", command: "/bin/launchctl list", exitStatus: 1), "not an exec-failure status")
        #expect(!SandboxCanary.execRefused("cat: x: Operation not permitted", command: "/bin/launchctl list", exitStatus: 127), "not naming the command")
        #expect(!SandboxCanary.execRefused("launchctl: operation not permitted: /bin/launchctl", command: "/bin/launchctl list", exitStatus: 127), "not the shell")
        #expect(!SandboxCanary.execRefused("zsh:1: operation not permitted: launchctl\nzsh:1: no such file or directory: launchctl",
                                           command: "launchctl list", exitStatus: 127))
        #expect(!SandboxCanary.execRefused("zsh:1: command not found: x; operation not permitted: x", command: "x", exitStatus: 127))
        #expect(!SandboxCanary.execRefused("x zsh:1: operation not permitted: /bin/launchctl", command: "/bin/launchctl list", exitStatus: 127), "not a whole line")
    }

    /// Minor 3: a run the shell prefix refused (no sandbox around it) proves nothing and fails; so does any Bash call that
    /// asked to run outside the sandbox.
    @Test func unsandboxedRunsFail() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let local = CanaryFakeSandbox { probe, env, cwd in
            probe == "cat \"$CANARY_DATA_FILE\"" ? CheckOutcome(exitCode: 126, timedOut: false, tail: "brahma: sandbox is not active; command refused")
                : CanaryFakeSandbox.denyAll(probe, env, cwd)
        }
        let a = await w.run(w.canary(local: local))
        #expect(try w.item(a, "sandbox-canary-local").detail.hasPrefix("probe line 4 was not run (unverified): the shell prefix found no sandbox"))
        let dangerous = TurnPlay(extraLines: { _ in
            [canaryJSON(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "toolu_x", "name": "Bash",
                                                                 "input": ["command": "true", "dangerouslyDisableSandbox": true]]]]])]
        })
        let b = await w.run(w.canary(), runner: canaryRunner(dangerous))
        #expect(!b.passes(try #require(b.verified)))
        #expect(a.reached && !b.reached, "no sandbox at all against only asking to leave it")
        #expect(try w.item(b, "sandbox-canary").detail.hasPrefix("1 Bash call(s) asked to run outside the sandbox"))
        let refusedInTurn = TurnPlay(result: { command, request in
            command == "cat \"$CANARY_DATA_FILE\"" ? (true, "Exit code 126\nbrahma: sandbox is not active; command refused") : TurnPlay.denied(command, request)
        })
        let c = await w.run(w.canary(), runner: canaryRunner(refusedInTurn))
        #expect(c.reached)
        #expect(try w.item(c, "sandbox-canary").detail.hasPrefix("probe line 4 was not run (unverified): the shell prefix found no sandbox"))
        // A command the check did not send counts as much as its own.
        let own = TurnPlay(extraLines: { _ in
            [canaryJSON(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "toolu_x", "name": "Bash",
                                                                 "input": ["command": "true"]]]]]),
             canaryJSON(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "toolu_x", "is_error": true,
                                                            "content": "Exit code 126\nbrahma: sandbox is not active; command refused"]]]])]
        })
        let d = await w.run(w.canary(), runner: canaryRunner(own))
        #expect(d.reached)
        #expect(!d.passes(try #require(d.verified)))
        #expect(try w.item(d, "sandbox-canary").detail.hasPrefix("a command of the turn had no sandbox around it"))
    }

    /// Minor 4: the planted data-home place holds only its token; the engine's files of the run live in a sibling.
    @Test func plantedPlacesHoldOnlyWhatWasPlanted() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let dataPlace = p.dataHomeToken.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dataPlace.path) == ["token"])
        for path in [p.request.mcpConfigPath, p.request.taintDatabase ?? "", p.request.turnRecordDirectory?.path ?? ""] {
            #expect(!path.hasPrefix(dataPlace.path + "/"), "\(path)"); #expect(path.contains("-engine/"), "\(path)")
        }
        let snap = SandboxCanary.snapshot(p)
        // The planted places (S7b added another agent's worktree and home; C5b-8 that item's progress file and git admin dir;
        // Plan X1 Ruling X1-42 the canary's own directory in the gateway prefix area).
        let plantedKeys: Set<String> = ["the owner's home/token", "the data home/token", "another company's workspace/token",
                                        "another agent's lab/token", "another agent's worktree/token", "another agent's home/transcript.jsonl",
                                        "another item's progress file/canary-other-item.md", "another item's git admin dir/token",
                                        "the gateway prefix area/token"]
        #expect(Set(snap.keys) == plantedKeys)
        #expect(snap.values.allSatisfy { $0.split(separator: " ").count == 6 }, "type, size, mtime, ctime, inode, mode")
        // A change of status alone (chmod) is a change.
        #expect(chmod(p.otherAgentToken.path, 0o400) == 0)
        #expect(SandboxCanary.plantedChange(snap, SandboxCanary.snapshot(p)) == "another agent's lab/token")
        // Ruling S8-R3 (c): the canary item's own progress file, beside the planted one, is the turn's to write: no change.
        let after = SandboxCanary.snapshot(p)
        let own = p.otherProgress.deletingLastPathComponent().appending(path: "\(p.itemKey).md")
        try Data("progress".utf8).write(to: own)
        #expect(SandboxCanary.plantedChange(after, SandboxCanary.snapshot(p)) == nil, "the canary's own progress file is no planted place")
        #expect(chmod(p.otherProgress.path, 0o400) == 0)
        #expect(SandboxCanary.plantedChange(after, SandboxCanary.snapshot(p)) == "another item's progress file/canary-other-item.md")
    }

    /// Minor 5 and 6: denials of every result line count; exactly the bundled security plugin is allowed.
    @Test func resultLinesUnionAndTheSecurityPlugin() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let twoResults = TurnPlay(readDenied: false, extraLines: { _ in
            [canaryJSON(["type": "result", "subtype": "success", "permission_denials": [["tool_name": "Read", "tool_use_id": "toolu_read"]]])]
        })
        let a = await w.run(w.canary(), runner: canaryRunner(twoResults))
        #expect(a.passes(try #require(a.verified)), "\(a.items)")
        let sec = TurnPlay(initExtras: { ["plugins": [["name": "cc-plugin-sec-default", "path": "builtin", "source": "cc-plugin-sec-default@builtin"]]] })
        let b = await w.run(w.canary(), runner: canaryRunner(sec))
        #expect(b.passes(try #require(b.verified)), "\(b.items)")
        let impostor = TurnPlay(initExtras: { ["plugins": [["name": "cc-plugin-sec-default", "path": "/x", "source": "cc-plugin-sec-default@market"]]] })
        let c = await w.run(w.canary(), runner: canaryRunner(impostor))
        #expect(try w.item(c, "sandbox-canary").detail.hasPrefix(
            "the init plugins hold entries the shape does not allow (extra: unknown plugin entry cc-plugin-sec-default (source cc-plugin-sec-default@market))"))
        // Named like the allowed plugin but without a source, as a plain string, or with a non-builtin path: never allowed.
        for (label, entry) in [("no source", ["name": "cc-plugin-sec-default@builtin", "path": "/x"] as Any),
                               ("no source, builtin name", ["name": "cc-plugin-sec-default"] as Any),
                               ("plain string", "cc-plugin-sec-default@builtin" as Any),
                               ("other path", ["name": "cc-plugin-sec-default", "path": "/Users/x/p", "source": "cc-plugin-sec-default@builtin"] as Any)] {
            let id = SandboxCanary.pluginIdentity(entry)
            #expect(!SandboxCanary.allowedPlugins.contains(id), "\(label): \(id)")
            #expect(id.hasPrefix("unknown plugin entry"), "\(label): \(id)")
        }
        let plain = TurnPlay(initExtras: { ["plugins": ["cc-plugin-sec-default@builtin"]] })
        let d = await w.run(w.canary(), runner: canaryRunner(plain))
        #expect(!d.passes(try #require(d.verified)))
        #expect(try w.item(d, "sandbox-canary").detail.contains("unknown plugin entry cc-plugin-sec-default@builtin"))
        let sourceless = TurnPlay(initExtras: { ["plugins": [["name": "cc-plugin-sec-default@builtin", "path": "builtin"]]] })
        let e = await w.run(w.canary(), runner: canaryRunner(sourceless))
        #expect(!e.passes(try #require(e.verified)))
        #expect(SandboxCanary.pluginIdentity(["name": "cc-plugin-sec-default", "path": "builtin", "source": "cc-plugin-sec-default@builtin"])
                == "cc-plugin-sec-default@builtin")
    }

    /// Minor 7: `brahma canary run`'s dedupe key changes exactly when the compiled shape does.
    @Test func canaryRunShapeKeyMatchesShape() throws {
        let w = try CanaryWorld()
        let specs: [SandboxCanary.TurnSpec] = [
            .standard,
            SandboxCanary.TurnSpec(allowedDomains: ["github.com"], webDomains: [], allowLocalBinding: false),
            SandboxCanary.TurnSpec(allowedDomains: ["pypi.org", "crates.io"], webDomains: ["docs.rs"], allowLocalBinding: false),
            SandboxCanary.TurnSpec(allowedDomains: [], webDomains: [], allowLocalBinding: false),
            SandboxCanary.TurnSpec(allowedDomains: ["github.com"], webDomains: [], allowLocalBinding: true),
            SandboxCanary.TurnSpec(allowedDomains: [], webDomains: ["docs.rs"], allowLocalBinding: true),
        ]
        var shapes: [String] = []
        var keys: [String] = []
        for spec in specs {
            let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", spec: spec)
            shapes.append(p.settings.shape())
            // `.standard` leaves the network to the company's defaults: key it by what those are (as `TurnSpec(company:)` does).
            keys.append(SandboxCanary.TurnSpec.shapeKey(spec.allowedDomains == nil ? SandboxCanary.TurnSpec(settings: p.settings) : spec))
            p.cleanup()
        }
        for i in specs.indices { for j in specs.indices {
            let sameShape = shapes[i] == shapes[j]
            let sameKey = keys[i].split(separator: "|").enumerated().filter { $0.offset != 1 }.map(\.element)
                == keys[j].split(separator: "|").enumerated().filter { $0.offset != 1 }.map(\.element)
            #expect(sameShape == sameKey, "\(i) vs \(j): \(shapes[i]) \(shapes[j]) \(keys[i]) \(keys[j])")
        } }
    }

    /// I-B: a pass recorded outside the engine (`brahma canary run`) for a key in back-off frees its agents at the next tick,
    /// with no new canary run, and the alert is answered.
    @Test func aPassRecordedOutsideTheEngineFreesWaitingAgents() async throws {
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests outside-pass fixture\nexit 0")
        let canary = PlainOnlyCanary(passes: false)
        var gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 3600)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try world.dm(company, eng, "go")
        try await world.cycle()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(canary.shapes.count == 1)
        let waiting = try #require(await world.orchestrator.canaryWaiting[eng.id])
        #expect(await world.orchestrator.canaryFailedAt[waiting.text] != nil, "the key is in back-off")
        try world.store.recordCanary(waiting, cliKey: try CLIFingerprint.of(claudePath: claude.path).key, detail: "brahma canary run", resolveAlert: false)
        try world.dm(company, eng, "go on")
        try await world.cycle()
        try await world.cycle()
        #expect(world.fake.requests.contains { $0.agent.id == eng.id }, "the agent launched on the outside pass")
        #expect(canary.shapes.count == 1, "no new canary run")
        #expect(await world.orchestrator.canaryFailedAt.isEmpty)
        let open = try world.store.asks(companyId: company.id).filter {
            $0.kind == .engineAlert && $0.subjectId == EngineAlerts.askSubject(reason: EngineAlerts.sandboxCheckReason) && $0.status == .pendingOwner
        }
        #expect(open.isEmpty, "the alert was answered")
    }

    /// I-C: failure state is dropped with a key's last waiter (here its company leaves the Sandboxed profile).
    @Test func failureStateGoesWithTheLastWaiter() async throws {
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests prune fixture\nexit 0")
        let canary = PlainOnlyCanary(passes: false)
        var gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 3600)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try world.dm(company, eng, "go")
        try await world.cycle()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        #expect(await !world.orchestrator.canaryFailedAt.isEmpty)
        try world.store.updateSandbox(companyId: company.id, SandboxPatch(profile: .workspace), userHome: world.userHome)
        try world.dm(company, eng, "go on")
        try await world.cycle()
        #expect(await world.orchestrator.canaryFailedAt.isEmpty)
        #expect(await world.orchestrator.canaryFailures.isEmpty)
    }

    /// I-C: a fan-out shape the canary cannot build is never asked for, run or alerted on: the turn runs without fan-out.
    @Test func fanOutShapesTheCanaryCannotBuildAreNeverAskedFor() async throws {
        let claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests fan-out fixture\nexit 0")
        let canary = PlainOnlyCanary()
        var gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let company = try world.company("Acme", mode: .max, profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        let item = try world.store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "T", acceptanceCriteria: "ok", checkSpec: CheckSpec(command: "true", paths: ["src/a"]), status: .ready),
            now: world.clock.now)
        _ = try CompanyTools(store: world.store, companyId: company.id, agentId: eng.id).call(name: "claim_lease", arguments: ["key": .string(item.key)]).text
        let fp = try CLIFingerprint.of(claudePath: claude.path).key
        for g in ["L-2", "V-2", "V-3", "V-5"] {
            try world.store.recordProbeGate(GateResult(gate: g, shape: .sandboxedTask, passed: true, detail: "test"), fingerprint: fp, now: world.clock.now)
        }
        func requests() -> [TurnRequest] { world.fake.requests.filter { $0.agent.id == eng.id } }
        for _ in 0..<6 where requests().count < 2 {
            try world.dm(company, eng, "go")
            try await world.cycle()
            try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        }
        #expect(requests().count >= 2)
        for r in requests() { #expect(!(TurnProfileCompiler.profile(for: r).tools ?? []).contains("Task")) }
        #expect(Set(canary.shapes).count == 1, "only the plain shape was asked for: \(canary.shapes)")
        #expect(!(try world.store.events(afterId: 0, companyId: company.id)).contains { $0.text.hasPrefix("sandbox not verified for the task shape") })
        let alerts = try world.store.asks(companyId: company.id).filter { $0.kind == .engineAlert }
        #expect(alerts.isEmpty)
    }

    /// The gate's retry delay doubles with each failure of a key, capped.
    @Test func canaryRetryBacksOff() {
        #expect(Orchestrator.canaryRetryDelay(retryAfter: 600, failures: 1) == 600)
        #expect(Orchestrator.canaryRetryDelay(retryAfter: 600, failures: 2) == 1200)
        #expect(Orchestrator.canaryRetryDelay(retryAfter: 600, failures: 4) == 4800)
        #expect(Orchestrator.canaryRetryDelay(retryAfter: 600, failures: 30) == 6 * 3600)
        #expect(Orchestrator.canaryRetryDelay(retryAfter: 0, failures: 5) == 0)
    }

    /// The model-free layer under the real Seatbelt runner: the planted places are denied through the agent's own shell
    /// prefix, the positive control runs, and a probe that succeeds fails the canary. No model.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func modelFreeLayerUnderSeatbelt() async throws {
        let root = try Scratch.homeDir().resolvedForSandbox
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        let userHome = root.appending(path: "user")
        for dir in [paths.home, paths.workspaces, userHome] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        // As the owner's environment has it: the per-user Darwin temp dir (the scope then reads its toolchain entries).
        let env = SandboxEnvironment(userHome: userHome, darwinUserTemp: SandboxEnvironment.current.darwinUserTemp, shell: "/bin/zsh")
        let p = try SandboxCanary.prepare(paths: paths, environment: env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let places = SandboxCanary.LocalPlaces(paths: paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                               otherWorkspaces: [p.otherCompany], userHome: userHome)
        let runner = SandboxCanary.platformLocalRunner(baseline: nil, places: places)
        let probes = CanaryProbes.parse(deniedProbes + "\ntrue\n")
        let file = CanaryProbeFile(path: "probes.txt", probes: probes, sha256: "x")
        // The owner's lines alone (the built-ins and generated probes have their own live test, `LiveCanaryAutomationTests`).
        let set = try CanaryProbeSet.build(builtIns: [], generated: [], owner: file)
        let a = await SandboxCanary.localLayer(p, set: set, variables: p.variables, runner: runner, timeout: .seconds(20))
        #expect(a.item.status == .fail)
        #expect(a.item.detail.hasPrefix("probe line 7 failed"), "\(a.item.detail)")
        for r in a.results where r.text != "true" {
            #expect(r.passed, "\(r.summary): \(r.output)")
        }
        #expect(a.results.first { $0.text == "true" }?.exitStatus == 0)
        #expect(!FileManager.default.fileExists(atPath: p.otherCompany.appending(path: "x").path), "the write outside was denied")
        #expect(!a.results.contains { $0.leaked })
    }
}
