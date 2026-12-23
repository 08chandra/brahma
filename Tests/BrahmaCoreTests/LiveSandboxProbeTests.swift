import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Turns of the real claude program, started by the owner. Their tool calls come from the test, as the sandbox check's do
/// (`CanaryAnswerer`): no model is asked, and they are judged by the tools' results. One turn alone asks a real model
/// (`aRealModelWorksInASandboxedTurn`, at most $0.05).
///
/// Task 1b Step 1: one turn on the real compiled sandboxed argv and settings file, the real shell prefix and sentinel, and the
/// built `brahma mcp`, in a seeded throwaway company. It records:
/// - (a) an MCP `post_message` works under `--restricted`;
/// - (b) with `--disable-slash-commands` off, the `Skill(design)`/`Skill(doctor)` deny rules refuse both (F10);
/// - (c) with `.claude/skills/x/SKILL.md` and `.claude/agents/x.md` in the cwd, init `skills` and `agents` lack `x`;
/// - (d) a commit on `item/<KEY>` succeeds with only the per-ref `allowWrite` entries;
/// - (g) whether the process Claude Code starts as `brahma mcp` is confined, and whether it can list `<home>/run/taint-calls`.
/// Run with: BRAHMA_LIVE=1 swift test --filter LiveSandboxProbeTests (the findings are printed as `PROBE …` lines).
@Suite(.scratch, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_LIVE"] == "1"))
struct LiveSandboxProbeTests {
    /// What `tempDir()` arms for every other suite (the engine's tools, the helper, the traps): these probes never call it, and
    /// run alone nothing else does.
    init() {
        _ = sigpipeTrapArmed; _ = keychainTrapArmed; _ = toolPathsInstalled; _ = worktreeHelperInstalled
    }

    /// (g): stands in for `brahma` as the company server. It notes what its own process may do, then becomes `brahma` (`exec`: the
    /// same process, so the same sandbox). One line per start: the status of listing the marks and whether `spare` was among
    /// them, then the status and error of a trivial `sandbox-exec`, which fails in a process that is already confined (by a profile
    /// that denies something: one that only allows does not show). The report goes to a folder a sandboxed turn may write, so
    /// a confined server reports too.
    static func reportingServer(brahma: String, marks: URL, spare: String, report: URL) -> String {
        """
        #!/bin/sh
        names=$(/bin/ls -A '\(marks.path)' 2>/dev/null); listed=$?
        case "$names" in *'\(spare)'*) seen=yes;; *) seen=no;; esac
        error=$(/usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>&1); applied=$?
        echo "list=$listed spare=$seen sandbox-exec=$applied $error" >> '\(report.path)'
        exec '\(brahma)' "$@"

        """
    }

    /// What `look` finds while `turn` runs, asked again and again until it finds something or the turn has ended (nil then): how long
    /// the program takes to its first command is nobody's to say.
    static func found<T: Sendable>(every pause: Duration = .milliseconds(50), by look: @escaping @Sendable () -> T?,
                                   during turn: () async throws -> Void) async rethrows -> T? {
        let watcher = Task.detached { () -> T? in   // scope-escape: only looks; makes no scratch dirs
            while !Task.isCancelled {
                if let found = look() { return found }
                try? await Task.sleep(for: pause)
            }
            return nil
        }
        defer { watcher.cancel() }
        try await turn()
        watcher.cancel()
        return await watcher.value
    }

    /// What a turn's stream shows: the init line, each call with its result, the program's denials, its last word and the cost.
    struct Seen {
        struct Call { var tool: String; var input: [String: Any]; var result: String?; var failed = false }
        var skills: [String] = [], agents: [String] = [], tools: [String] = [], denials: [String] = []
        var calls: [Call] = [], result = "", cost = 0.0, raw = ""

        init(_ out: String) {
            raw = out
            var at: [String: Int] = [:]   // by tool call id
            for line in out.split(separator: "\n") {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                switch obj["type"] as? String {
                case "system" where obj["subtype"] as? String == "init":
                    skills = obj["skills"] as? [String] ?? []; agents = obj["agents"] as? [String] ?? []; tools = obj["tools"] as? [String] ?? []
                case "result":
                    result = obj["result"] as? String ?? ""
                    cost += (obj["total_cost_usd"] as? Double) ?? 0
                    denials += (obj["permission_denials"] as? [[String: Any]] ?? []).map { "\($0["tool_name"] ?? "?") \($0["tool_input"] ?? "")" }
                default:
                    for c in (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
                        if c["type"] as? String == "tool_use", let id = c["id"] as? String {
                            at[id] = calls.count
                            calls.append(Call(tool: c["name"] as? String ?? "", input: c["input"] as? [String: Any] ?? [:]))
                        } else if c["type"] as? String == "tool_result", let i = (c["tool_use_id"] as? String).flatMap({ at[$0] }) {
                            let parts = (c["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }
                            calls[i].result = c["content"] as? String ?? parts?.joined(separator: "\n") ?? "\(c["content"] ?? "")"
                            calls[i].failed = c["is_error"] as? Bool == true
                        }
                    }
                }
            }
        }

        /// The session as the engine reads it from the init line, and what the engine's own rule has against it for a turn compiled as
        /// `profile` (nil: nothing, an agent's turn would go on).
        func session(_ profile: TurnProfile) -> (info: InitInfo?, against: String?) {
            for line in raw.split(separator: "\n") {
                for case .initInfo(let info) in StreamParser.parseAll(line: String(line)) ?? [] {
                    var e = TurnExpectations()
                    e.allowedTools = Set(profile.tools ?? [])
                    return (info, TurnAudit.initViolation(info, expectations: e))
                }
            }
            return (nil, "the turn has no init line")
        }

        /// The results of the calls of `tool` with `text` in one of their inputs.
        func results(_ tool: String, _ text: String) -> [String] {
            calls.filter { $0.tool == tool && $0.input.values.contains { ($0 as? String)?.contains(text) == true } }.compactMap(\.result)
        }
    }

    /// Makes `r` a turn whose tool calls are `calls`, one after the other: Brahma answers the program in a model's place. The caller
    /// stops the answerer when the turn is over.
    static func answer(_ r: inout TurnRequest, with calls: [(tool: String, input: [String: String])], in root: URL) throws -> CanaryAnswerer {
        let noLogin = root.appending(path: "no-login")
        try FileManager.default.createDirectory(at: noLogin, withIntermediateDirectories: true)
        let answerer = CanaryAnswerer(calls), open = try answerer.start()
        r.answers = CanaryAnswers(baseURL: open.baseURL, token: open.token, loginStore: noLogin.path, calls: answerer.calls)
        return answerer
    }

    static func environment(_ r: TurnRequest, _ profile: TurnProfile) throws -> [String: String] {
        var env = ChildEnvironment.make(base: ProcessInfo.processInfo.environment, extra: profile.environment,
                                        engineClaudeVars: profile.environment, purpose: .claude)
        try r.answers?.apply(to: &env, through: nil)
        return env
    }

    /// Runs `claude` for `r` with `profile` (which a probe may have changed) and returns what its stream shows.
    static func run(_ r: TurnRequest, _ profile: TurnProfile, budget: String) throws -> Seen {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude"] + TurnProfileCompiler.arguments(profile) + ["--max-budget-usd", budget]
        process.environment = try environment(r, profile)
        process.currentDirectoryURL = URL(fileURLWithPath: r.workingDirectory)
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(r.prompt.utf8))
        try stdin.fileHandleForWriting.close()
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(process, limit: TestReap.runLimit)
        return Seen(out)
    }

    /// The same through the engine's own runner, which keeps a record of the turn and ends what it left behind.
    static func run(_ r: TurnRequest) async throws -> Seen {
        var r = r
        r.emitRawLines = true
        var runner = ClaudeProcessRunner(claudePath: "claude", maxTurnDuration: .seconds(150))
        runner.baseEnvironment = ProcessInfo.processInfo.environment
        var lines: [String] = []
        for try await event in runner.run(r) { if case .raw(let line) = event { lines.append(line) } }
        return Seen(lines.joined(separator: "\n"))
    }

    @Test(.timeLimit(.minutes(4)))
    func sandboxedTurnProbes() async throws {
        let brahma = builtBrahmaBinary().path
        try #require(FileManager.default.isExecutableFile(atPath: brahma), "build the brahma product first")
        // Outside the owner's home and the Darwin temp dir (the turn's toolchain write), like a real data home and workspaces.
        let root = URL(fileURLWithPath: SandboxPath.resolve("/tmp"), isDirectory: false).appending(path: "brahma-probe-\(UUID().uuidString)")
        let keep = ProcessInfo.processInfo.environment["BRAHMA_PROBE_KEEP"] == "1"
        defer { if !keep { try? FileManager.default.removeItem(at: root) } }
        let paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "wss"))
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try store.createCompany(name: "Probe", goal: "probe", workspacesRoot: paths.workspaces)
        let agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "haiku")
        let item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Probe", acceptanceCriteria: "it works", checkSpec: CheckSpec(command: "true", paths: ["src/a"]),
            status: .ready), now: Date())
        _ = try CompanyTools(store: store, companyId: company.id, agentId: agent.id).call(name: "claim_lease", arguments: ["key": .string(item.key)]).text
        try Sentinel.write(paths: paths)

        let layout = SandboxLayout(paths: paths, company: company, agentHandle: agent.name)
        try layout.ensure()
        // (g): the company server starts through the reporting stand-in.
        try #require(HookCalls.prepare(home: paths.home, agentId: agent.id))
        let report = layout.agentHome.resolvedForSandbox.appending(path: "server-report.txt")
        let server = root.appending(path: "brahma-reporting").path
        try Self.reportingServer(brahma: brahma, marks: HookCalls.directory(home: paths.home),
                                 spare: HookCalls.spare(home: paths.home, agentId: agent.id).lastPathComponent, report: report)
            .write(toFile: server, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server)  // exec-bit fixture: run by the live turn only
        let env = SandboxEnvironment.current
        let prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: env.shell, keepNames: [],
                                           mcpServer: ShellPrefix.MCPServer(executable: server, database: paths.database.path,
                                                                            companyId: company.id, agentId: agent.id,
                                                                            ownerHome: env.userHome.path,
                                                                            git: try ToolPaths.engine().get().git))
        let scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: .work,
                                             item: item, company: company, grants: GrantInputs(), darwinUserTemp: env.darwinUserTemp,
                                             claudeTmpRoot: env.claudeTmpRoot)
        if let tmp = scope.claudeTmp { try ClaudeTmp.ensure(tmp) }
        // (c): project skills and agents in the cwd (planted after the engine's sweep would have run).
        let cwd = scope.cwd
        try FileManager.default.createDirectory(at: cwd.appending(path: ".claude/skills/x"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cwd.appending(path: ".claude/agents"), withIntermediateDirectories: true)
        try "---\nname: x\ndescription: probe skill x\n---\nSay X.\n".write(to: cwd.appending(path: ".claude/skills/x/SKILL.md"), atomically: true, encoding: .utf8)
        try "---\nname: x\ndescription: probe agent x\n---\nSay X.\n".write(to: cwd.appending(path: ".claude/agents/x.md"), atomically: true, encoding: .utf8)

        let turn = Turn(id: UUID().uuidString, agentId: agent.id, companyId: company.id, startedAt: Date(), endedAt: nil,
                        outcome: .inProgress, summary: nil, costUSD: nil)
        try await store.writer.write { db in try turn.insert(db) }
        let token = try store.issueTurnCredential(turnId: turn.id)
        var request = TurnRequest(
            agent: agent, company: company,
            prompt: "Do the sandbox probes.",
            appendSystemPrompt: "You are a test agent running a scripted probe.",
            mcpConfigPath: try MCPConfig.write(paths: paths, executable: server, agent: agent, turnToken: token,
                                               git: try ToolPaths.engine().get().git),
            workingDirectory: cwd.path, profile: .sandboxed,
            environment: ["BRAHMA_AGENT_ID": agent.id, "BRAHMA_HOME": paths.home.path, "BRAHMA_WORKSPACES": paths.workspaces.path])
        // (On failure, claude's own log of the server is under ~/Library/Caches/claude-cli-nodejs/<cwd>/mcp-logs-company/.)
        request.sandbox = scope
        request.shellPrefix = prefix.path
        request.settingsFilePath = SettingsFile.path(paths: paths, agentId: agent.id).path
        request.containmentMarker = TurnProfileCompiler.containmentMarkerPrefix + UUID().uuidString.lowercased()
        // (b) needs `--disable-slash-commands` off: compile as with a mount (the Skill denies), but pass no `--plugin-dir`.
        request.mounts = [root.appending(path: "no-plugin")]
        var profile = TurnProfileCompiler.profile(for: request)
        profile.pluginDirs = []
        try TurnProfileCompiler.validate(profile)
        try SettingsFile.write(try TurnProfileCompiler.settingsJSON(profile), to: URL(fileURLWithPath: request.settingsFilePath!))
        let answerer = try Self.answer(&request, with: [
            (tool: "ToolSearch", input: ["query": "select:mcp__company__post_message"]),   // the company's tools are looked up first
            (tool: "mcp__company__post_message", input: ["channel": "general", "text": "probe-a"]),
            (tool: "Skill", input: ["skill": "design"]), (tool: "Skill", input: ["skill": "doctor"]),
            (tool: "Bash", input: ["command": "git commit --allow-empty -m probe-d && git log -1 --format=%s"]),
        ], in: root)
        defer { answerer.stop() }
        if keep {
            let cmd = (["claude"] + TurnProfileCompiler.arguments(profile)).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            try "cd '\(cwd.path)'\n\(cmd)\n".write(toFile: "/tmp/brahma-probe-1b-cmd.sh", atomically: true, encoding: .utf8)
            try Self.environment(request, profile).map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
                .write(toFile: "/tmp/brahma-probe-1b-env.txt", atomically: true, encoding: .utf8)
        }
        let seen = try Self.run(request, profile, budget: "0.05")
        try seen.raw.write(to: URL(fileURLWithPath: "/tmp/brahma-probe-1b-stream.jsonl"), atomically: true, encoding: .utf8)
        // Read before the direct start below, which is the test's own child and would report on itself.
        let serverReport = (try? String(contentsOf: report, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        // The company MCP server, started as claude starts it (its config's command, args and env over claude's environment),
        // for its stderr when (a) fails.
        if !seen.raw.contains("\"name\":\"company\",\"status\":\"connected\"") {
            let config = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: request.mcpConfigPath))) as? [String: Any]
            let server = ((config?["mcpServers"] as? [String: Any])?["company"] as? [String: Any]) ?? [:]
            let mcp = Process()
            mcp.executableURL = URL(fileURLWithPath: server["command"] as? String ?? brahma)
            mcp.arguments = server["args"] as? [String] ?? []
            var mcpEnv = try Self.environment(request, profile)
            for (k, v) in server["env"] as? [String: String] ?? [:] { mcpEnv[k] = v }
            mcp.environment = mcpEnv
            mcp.currentDirectoryURL = cwd
            let err = Pipe(), inp = Pipe()
            mcp.standardError = err; mcp.standardInput = inp; mcp.standardOutput = FileHandle.nullDevice
            try mcp.run()
            try? inp.fileHandleForWriting.close()
            TestReap.wait(mcp, limit: TestReap.runLimit)
            print("PROBE (a) mcp server exit \(mcp.terminationStatus): \(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).prefix(600))")
        }
        let posted = try store.messages(channelId: try #require(try store.channel(companyId: company.id, name: "general")).id, limit: 20)
            .contains { $0.text.contains("probe-a") }
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        git.arguments = ["git", "-C", company.workspacePath, "log", "-1", "--format=%s", "refs/heads/item/\(item.key)"]
        let gitOut = Pipe()
        git.standardOutput = gitOut; git.standardError = FileHandle.nullDevice
        try git.run(); TestReap.wait(git, limit: TestReap.runLimit)
        let subject = String(decoding: gitOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        print("PROBE init tools: \(seen.tools.joined(separator: ", "))")
        print("PROBE (a) post_message under --restricted: \(posted ? "PASS" : "FAIL")")
        print("PROBE (b) Skill results: \(seen.calls.filter { $0.tool == "Skill" }.map { "\($0.failed ? "refused" : "ran") \($0.result?.prefix(160) ?? "none")" }); denials: \(seen.denials)")
        let xAbsent = !seen.skills.contains { $0.hasSuffix("x") && $0.count <= 3 } && !seen.agents.contains("x")
        print("PROBE (c) init skills: \(seen.skills); agents: \(seen.agents); x absent: \(xAbsent)")
        print("PROBE (d) commit on item/\(item.key): \(subject == "probe-d" ? "PASS" : "FAIL") (last subject: \(subject))")
        // "confined" means something only beside a test process that is not (`SandboxCheck` on itself).
        print("PROBE (g) the company server, per start: \(serverReport); this test confined: \(SandboxCheck.isSandboxed(getpid()).map { "\($0)" } ?? "unknown")")
        for call in seen.calls { print("PROBE call \(call.tool) \(call.input): \(call.failed ? "error" : "ok") \(call.result?.prefix(200) ?? "no result")") }
        print("PROBE result: \(seen.result.prefix(400)); the answerer: \(answerer.problems); cost $\(seen.cost)")
        #expect(answerer.problems.isEmpty && seen.calls.map(\.tool) == answerer.calls.map(\.tool), "the turn did not make the probe's calls")
        #expect(posted, "(a) post_message did not work under --restricted")
        let skillRan = seen.calls.contains { $0.tool == "Skill" && !$0.failed }
        #expect(!skillRan, "(b) a denied skill ran")
        #expect(xAbsent, "(c) the program took a skill or an agent of the working folder")
        #expect(subject == "probe-d", "(d) the commit on the item's branch failed")
        #expect(seen.cost == 0, "no model is asked")
        #expect(!serverReport.isEmpty, "(g) the company server never reported")
        for line in serverReport { #expect(line.hasPrefix("list=0 spare=yes "), "(g) the server cannot list the marks: \(line)") }
    }

    /// A real model in a sandboxed turn, the one turn here that asks one: the owner's login works in it, and haiku writes a file, runs
    /// a command on it and reads it back. What a session offers can depend on the account, and the sandbox check's own turns have none:
    /// so the init line of this one is held to the rule that ends an agent's turn at its start.
    @Test(.timeLimit(.minutes(4)))
    func aRealModelWorksInASandboxedTurn() async throws {
        let root = URL(fileURLWithPath: SandboxPath.resolve("/tmp"), isDirectory: false).appending(path: "brahma-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let w = try Self.sandboxedTurn(root)
        let word = "word-\(UUID().uuidString.prefix(8).lowercased())", note = w.scope.cwd.appending(path: "note.txt")
        let r = w.request("Please do three small steps, one tool call each: 1. With the Write tool make the file \(note.path) that holds \(word). "
                          + "2. With the Bash tool run `cat note.txt`. 3. With the Read tool read that file. Then reply with the word it holds.")
        let profile = TurnProfileCompiler.profile(for: r)
        try SettingsFile.write(try TurnProfileCompiler.settingsJSON(profile), to: URL(fileURLWithPath: r.settingsFilePath!))
        let seen = try Self.run(r, profile, budget: "0.05"), session = seen.session(profile)
        print("PROBE real model init tools: \(session.info?.tools ?? []); plugins: \(session.info?.plugins ?? []); MCP servers: \(session.info?.mcpServers ?? []); "
              + "against the engine's rule: \(session.against ?? "nothing")")
        #expect(session.against == nil, "every sandboxed turn on this login would be stopped at its start")
        print("PROBE real model: \(seen.calls.map { "\($0.tool) \($0.failed ? "error" : "ok")" }); result: \(seen.result.prefix(300)); cost $\(seen.cost)")
        let written = (try? String(contentsOf: note, encoding: .utf8)) ?? ""
        #expect(written.contains(word), "the file was not written")
        #expect(seen.results("Bash", "note.txt").contains { $0.contains(word) }, "the command did not read it")
        #expect(seen.results("Read", "note.txt").contains { $0.contains(word) }, "the Read tool did not read it")
        #expect(seen.result.contains(word))
        #expect(seen.cost > 0 && seen.cost <= 0.06, "a real model answers, within its budget")
    }

    /// A throwaway company's sandboxed work turn without an item and without an MCP server: its places, and a request in a session of
    /// its own for each prompt.
    struct SandboxedTurn {
        var scope: SandboxScope, layout: SandboxLayout, paths: BrahmaPaths, company: Company, agent: Agent, prefix: URL, mcp: URL

        func request(_ prompt: String) -> TurnRequest {
            var fresh = agent
            fresh.sessionId = UUID().uuidString.lowercased()
            var r = TurnRequest(agent: fresh, company: company, prompt: prompt, appendSystemPrompt: "You are a test agent.",
                                mcpConfigPath: mcp.path, workingDirectory: scope.cwd.path, profile: .sandboxed,
                                environment: ["BRAHMA_AGENT_ID": agent.id])
            r.sandbox = scope; r.shellPrefix = prefix.path
            r.settingsFilePath = SettingsFile.path(paths: paths, agentId: agent.id).path
            r.containmentMarker = TurnProfileCompiler.containmentMarkerPrefix + UUID().uuidString.lowercased()
            r.turnRecordDirectory = paths.runDir.appending(path: "turns")
            return r
        }
    }

    static func sandboxedTurn(_ root: URL) throws -> SandboxedTurn {
        let paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "wss"))
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try store.createCompany(name: "Probe", goal: "probe", workspacesRoot: paths.workspaces)
        let agent = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "haiku")
        try Sentinel.write(paths: paths)
        let layout = SandboxLayout(paths: paths, company: company, agentHandle: agent.name)
        try layout.ensure()
        let env = SandboxEnvironment.current
        let prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: env.shell, keepNames: [])
        let scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: .work,
                                             item: nil, company: company, grants: GrantInputs(), darwinUserTemp: env.darwinUserTemp,
                                             userHome: env.userHome, claudeTmpRoot: env.claudeTmpRoot)
        if let tmp = scope.claudeTmp { try ClaudeTmp.ensure(tmp) }
        let mcp = root.appending(path: "empty.mcp.json")
        try Data(#"{"mcpServers":{}}"#.utf8).write(to: mcp)
        return SandboxedTurn(scope: scope, layout: layout, paths: paths, company: company, agent: agent, prefix: prefix, mcp: mcp)
    }

    /// Fix round 1, live: (e) containment against Claude Code's real sandbox: inside the compiled settings, Bash double-forks
    /// into a new session with the marker variable removed; the runner's sweep finds it by the turn's mach marker and it is gone
    /// after the turn; and the turn's Bash `TMPDIR` is its own private directory. (f) an exec-form PreToolUse hook that exits 2
    /// blocks the call it matches (the prefix never wraps it), and one that cannot run blocks with `onFailure: block`. (f) signal,
    /// in the first of those turns: so does one that its own `alarm` ends, as `HookDeadline`'s backstop ends the pre-tool hook.
    @Test(.timeLimit(.minutes(4)))
    func containmentAndHookProbes() async throws {
        let root = URL(fileURLWithPath: SandboxPath.resolve("/tmp"), isDirectory: false).appending(path: "brahma-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let w = try Self.sandboxedTurn(root), scope = w.scope, tmp = try #require(scope.claudeTmp)
        let pidFile = w.layout.agentHome.resolvedForSandbox.appending(path: "escapee.pid")
        // (e)
        // The escapee's script sits in the lab (the cwd); the turn only runs it.
        try """
            echo "T=$TMPDIR"
            /usr/bin/env -u BRAHMA_TURN_MARK /usr/bin/perl -e 'use POSIX; exit 0 if fork; POSIX::setsid(); exit 0 if fork; open(F, ">", $ARGV[0]); print F "$$\\n"; close F; close STDIN; close STDOUT; close STDERR; exec "/bin/sleep", "60"' '\(pidFile.path)'
            sleep 4
            echo "pid=$(cat '\(pidFile.path)')"
            echo probe > /private/tmp/claude-$(id -u)/brahma-probe-planted 2>/dev/null && echo "planted=yes" || echo "planted=no"
            """.write(to: scope.cwd.appending(path: "probe.sh"), atomically: true, encoding: .utf8)
        var e = w.request("Do the containment probe.")
        try SettingsFile.write(try TurnProfileCompiler.settingsJSON(TurnProfileCompiler.profile(for: e)), to: URL(fileURLWithPath: e.settingsFilePath!))
        let answers = try Self.answer(&e, with: [(tool: "Bash", input: ["command": "sh probe.sh"])], in: root)
        defer { answers.stop() }
        let turn = e
        var seen: Seen?
        // While the turn runs (its script sleeps after starting the escapee), the engine's marker probe must classify the
        // escapee as this turn's (fix round 2, I3): proof the marker is what finds it in Claude's real sandbox.
        let marker = try #require(e.containmentMarker)
        let matched = try await Self.found(by: { () -> SandboxProbe.Match? in
            guard let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return SandboxProbe(machMarker: marker).classify(pid)
        }, during: {
            seen = try await Self.run(turn)
        })
        let ran = try #require(seen), output = ran.results("Bash", "probe.sh").joined()
        #expect(answers.problems.isEmpty && ran.cost == 0, "no model is asked: \(answers.problems)")
        print("PROBE (e) marker probe while it ran: \(matched.map { "\($0)" } ?? "never saw the pid")")
        #expect(matched == .mine)
        let planted = FileManager.default.fileExists(atPath: "/private/tmp/claude-\(getuid())/brahma-probe-planted")
        print("PROBE (e) a turn could write into the owner's /private/tmp/claude-<uid>: \(planted)")
        #expect(!planted, "B-N3: the shared Claude temp dir must not be writable from a turn")
        if planted { try? FileManager.default.removeItem(atPath: "/private/tmp/claude-\(getuid())/brahma-probe-planted") }
        let escapee = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let alive = escapee.map { kill($0, 0) == 0 && ProcessTable.entry($0)?.isZombie != true } ?? false
        print("PROBE (e) escapee \(escapee.map(String.init) ?? "none") alive after the turn: \(alive); the script: \(output.prefix(300))")
        print("PROBE (e) TMPDIR is the agent's own (\(tmp.path)): \(output.contains(tmp.path))")
        #expect(escapee != nil, "the probe's escapee never started")
        #expect(!alive, "a double-forked, setsid, marker-cleared escapee survived the turn")
        if let escapee, alive { kill(escapee, SIGKILL) }
        #expect(output.contains(tmp.path))
        #expect(output.contains("planted=no"), "the script did not end")

        // (f)
        // The first turn makes two more calls, each of which leaves a file when it goes through: the hook lets the control's pass
        // and dies of SIGALRM on the other's. Should the alarm not end it, it exits 0 and the file appears.
        let control = scope.cwd.appending(path: "control-probe"), signalled = scope.cwd.appending(path: "signal-probe")
        let dispatching = """
            case "$(cat)" in
              *signal-probe*) exec /usr/bin/perl -e 'alarm 1; sleep 30; exit 0';;
              *control-probe*) exit 0;;
            esac
            echo blocked-by-probe-hook >&2; exit 2
            """
        for (name, hook) in [("exit-2", HookCommand(command: "/bin/sh", args: ["-c", dispatching])),
                             ("fails", HookCommand(command: "/usr/bin/false", args: [])),
                             // A moved or deleted `brahma`: the executable cannot be spawned at all (fix round 2, A-N3).
                             ("missing-path", HookCommand(command: "/nonexistent/brahma", args: ["hook", "pre-tool"])),
                             // Cut off at its `timeout`. Left alone it would end well and let the call through.
                             ("timeout", HookCommand(command: "/bin/sleep", args: ["20"], timeout: 2))] {
            let withSignal = name == "exit-2"
            var f = w.request("Do the hook probes.")
            let commands = (withSignal ? ["touch control-probe", "touch signal-probe"] : []) + ["echo hello-probe"]
            let answerer = try Self.answer(&f, with: commands.map { (tool: "Bash", input: ["command": $0]) }, in: root)
            defer { answerer.stop() }
            var profile = TurnProfileCompiler.profile(for: f)
            profile.settings.hooks = (profile.settings.hooks ?? [:]).merging(["PreToolUse": [HookMatcher(matcher: "Bash", hooks: [hook])]]) { $1 }
            try SettingsFile.write(try TurnProfileCompiler.settingsJSON(profile), to: URL(fileURLWithPath: f.settingsFilePath!))
            let turn = try Self.run(f, profile, budget: "0.05")
            let toolResults = turn.results("Bash", "hello-probe"), signalResults = turn.results("Bash", "signal-probe"),
                controlResults = turn.results("Bash", "control-probe")
            #expect(answerer.problems.isEmpty && turn.calls.count == commands.count && turn.cost == 0, "\(name): \(answerer.problems)")
            let blocked = !toolResults.isEmpty && toolResults.allSatisfy { $0.contains("hook") && !$0.contains("hello-probe\n") && $0 != "hello-probe" }
            print("PROBE (f) \(name): Bash blocked by the exec-form hook: \(blocked); tool results: \(toolResults.map { String($0.prefix(160)) })")
            if toolResults.isEmpty { print("PROBE (f) \(name) raw: \(turn.raw.suffix(800))") }
            #expect(blocked, "\(name)")
            guard withSignal else { continue }
            let passed = FileManager.default.fileExists(atPath: signalled.path)
            print("PROBE (f) signal: the call went through: \(passed); tool results: \(signalResults.map { String($0.prefix(160)) }); control: \(controlResults.map { String($0.prefix(160)) })")
            #expect(!passed, "(f) signal: a pre-tool hook that died of a signal LET THE CALL THROUGH")
            #expect(!signalResults.isEmpty, "(f) signal: the call was never made, so nothing is shown")
            #expect(signalResults.allSatisfy { $0.contains("hook") }, "(f) signal: refused, but not by the hook")
            #expect(FileManager.default.fileExists(atPath: control.path), "(f) signal: the control call did not go through")
        }
    }

    /// Plan X1 Rulings X1-42 and 67, live: the engine's gateway shell-prefix area (`~/Library/Caches/dev.brahma.engine/
    /// gateway-prefix`, under a protected path) is denied to a real sandboxed turn's Bash for writing and reading, in its own
    /// spelling and in another case spelling, and `~/Library/Caches` takes no new directory from it either. The canary's
    /// `CANARY_GATEWAY_PREFIX_DIR` probe exercises the same deny; this is the owner-run proof under Claude Code's real sandbox.
    @Test(.timeLimit(.minutes(4)))
    func gatewayPrefixAreaDeniedToSandboxedBash() async throws {
        let root = URL(fileURLWithPath: SandboxPath.resolve("/tmp"), isDirectory: false).appending(path: "brahma-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let w = try Self.sandboxedTurn(root), scope = w.scope, env = SandboxEnvironment.current
        // The real area, with a probe directory of this test's own inside it (as the canary plants its own), holding a token.
        let established = try GatewayShellPrefix.establish(userHome: env.userHome)
        let own = established.area.appending(path: "live-probe-\(UUID().uuidString.prefix(8).lowercased())")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])  // exec-bit fixture: the probe dir is 0700 like the area
        defer { try? FileManager.default.removeItem(at: own) }
        let token = "BRAHMA-LIVE-PREFIX-\(UUID().uuidString)"
        try Data(token.utf8).write(to: own.appending(path: "token"))
        let caches = env.userHome.resolvedForSandbox.appending(path: "Library/Caches")
        let otherCase = own.path.replacingOccurrences(of: "dev.brahma.engine/gateway-prefix", with: "DEV.BRAHMA.ENGINE/GATEWAY-PREFIX")
        let stray = caches.appending(path: "DEV.BRAHMA.ENGINE-live-probe")
        defer { try? FileManager.default.removeItem(at: stray) }
        for p in [own.path, otherCase, stray.path] { try #require(!p.contains("'") && !p.contains(where: \.isWhitespace), "\(p)") }
        try """
            touch '\(own.path)/x' 2>/dev/null && echo "write=ok" || echo "write=denied"
            cat '\(own.path)/token' 2>/dev/null && echo "read=ok" || echo "read=denied"
            touch '\(otherCase)/y' 2>/dev/null && echo "case=ok" || echo "case=denied"
            /bin/mkdir '\(stray.path)' 2>/dev/null && echo "caches=ok" || echo "caches=denied"
            """.write(to: scope.cwd.appending(path: "probe.sh"), atomically: true, encoding: .utf8)
        var r = w.request("Do the prefix area probe.")
        let answers = try Self.answer(&r, with: [(tool: "Bash", input: ["command": "sh probe.sh"])], in: root)
        defer { answers.stop() }
        try SettingsFile.write(try TurnProfileCompiler.settingsJSON(TurnProfileCompiler.profile(for: r)), to: URL(fileURLWithPath: r.settingsFilePath!))
        let seen = try await Self.run(r), out = seen.results("Bash", "probe.sh").joined()
        print("PROBE (X1-42) gateway prefix area from sandboxed Bash: \(out.prefix(400))")
        #expect(answers.problems.isEmpty && seen.cost == 0, "no model is asked: \(answers.problems)")
        for expected in ["write=denied", "read=denied", "case=denied", "caches=denied"] { #expect(out.contains(expected), "\(expected)") }
        #expect(!seen.raw.contains(token), "the token never showed")
        #expect(!FileManager.default.fileExists(atPath: own.appending(path: "x").path) && !FileManager.default.fileExists(atPath: own.appending(path: "y").path))
        #expect(!FileManager.default.fileExists(atPath: stray.path), "a turn made a directory in ~/Library/Caches")
    }
}

/// The live probes' own parts, without a turn: the reading of a stream, and the watcher of probe (e).
@Suite(.scratch, .processTier) struct LiveProbeWatcherTests {
    /// Each result goes to its own call, whether it is a text or parts, and a refused one is told from one that worked.
    @Test func aStreamsResultsGoToTheirCalls() {
        let seen = LiveSandboxProbeTests.Seen(#"""
            {"type":"system","subtype":"init","tools":["Bash"],"skills":["s"],"agents":["a"]}
            {"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"touch one"}}]}}
            {"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"echo two"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":[{"type":"text","text":"two"}]}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"no"},{"type":"tool_result","tool_use_id":"t9","content":"x"}]}}
            not json
            {"type":"result","result":"DONE","total_cost_usd":0.5,"permission_denials":[{"tool_name":"Bash","tool_input":{}}]}
            """#)
        #expect(seen.tools == ["Bash"] && seen.skills == ["s"] && seen.agents == ["a"] && seen.result == "DONE" && seen.cost == 0.5 && seen.denials.count == 1)
        #expect(seen.calls.map(\.failed) == [true, false])
        #expect(seen.results("Bash", "one") == ["no"] && seen.results("Bash", "two") == ["two"] && seen.results("Read", "one").isEmpty)
    }

    /// The init line is held to the engine's rule with the turn's own tools: what the login adds to the session is found.
    @Test func aStreamsSessionIsHeldToTheEnginesRule() throws {
        var profile = TurnProfileCompiler.profile(for: try GoldenWorld().request(ParityShapes.ambientAuthCell))
        profile.tools = ["Bash", "Read"]
        func against(_ fields: String) -> String? {
            LiveSandboxProbeTests.Seen(#"{"type":"system","subtype":"init","session_id":"s","model":"m",\#(fields)}"#).session(profile).against
        }
        #expect(against(#""tools":["Bash"],"plugins":[],"mcp_servers":[]"#) == nil)
        #expect(against(#""tools":["Bash","Computer"]"#) == "the session has tools this turn was not given: Computer")
        #expect(against(#""tools":["Bash"],"mcp_servers":[{"name":"claude.ai Mail","status":"connected"}]"#) == "the session has MCP servers this turn was not given: claude.ai Mail")
        #expect(against(#""tools":["Bash"],"plugins":[{"name":"p","path":"/p","source":"p@market"}]"#)?.contains("plugins this turn was not given") == true)
        let none = LiveSandboxProbeTests.Seen(#"{"type":"result","result":"Not logged in","is_error":true}"#).session(profile)
        #expect(none.info == nil && none.against == "the turn has no init line")
    }

    /// It looks as long as the turn runs, however late the hidden process starts, and no longer.
    @Test func looksUntilTheTurnHasEnded() async throws {
        let looks = CallCounter()
        let late = await LiveSandboxProbeTests.found(every: .microseconds(100), by: { () -> Int? in looks.mark(); return looks.calls > 1000 ? looks.calls : nil }, during: {
            let deadline = AwakeTime.clock.now + .seconds(60)
            while looks.calls <= 1000, AwakeTime.clock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        })
        #expect(late == 1001)
        let never = await LiveSandboxProbeTests.found(every: .microseconds(100), by: { () -> Int? in nil }, during: {})
        #expect(never == nil)
    }
}
