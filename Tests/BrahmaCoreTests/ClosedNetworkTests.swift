import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `brahma network <company> close`: a shell command of a turn with no way out, started on clean ground, does not mark its session;
/// in every other turn the rule for commands stays as it is.
@Suite(.scratch, .serialized) struct ClosedNetworkTests {
    /// Ordinary offline work that the rule for commands marks.
    static let offline = ["npm test", "npm init -y", "node -e 'console.log(1)'", "git add -A && git commit -m work", "git log --oneline | cat"]

    private struct W {
        let world: World
        let company: Company
        let eng: Agent
        var store: Store { world.store }

        init(closed: Bool = true, profile: PermissionProfile = .sandboxed, managedSettings: Bool = false) throws {
            world = try World(managedSettings: managedSettings)
            let made = try world.company("Acme", profile: profile)
            try world.store.updateSandbox(companyId: made.id, .network(closed: closed), userHome: world.userHome)
            company = try #require(try world.store.company(id: made.id))
            eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        }

        func fresh() throws -> Agent { try #require(try store.agent(id: eng.id)) }
        func sources() throws -> String { try fresh().taintSources }
        func set(closed: Bool) throws { try store.updateSandbox(companyId: company.id, .network(closed: closed), userHome: world.userHome) }

        /// One turn whose agent runs `commands` in its shell, after `first` (the turn has started then); the request the runner was given.
        @discardableResult
        func turn(_ commands: [String] = ClosedNetworkTests.offline, input: [String: JSONValue] = [:],
                  first: (@Sendable () throws -> Void)? = nil) async throws -> TurnRequest {
            let sid = try fresh().sessionId
            let calls = commands.map { StreamEvent.toolCall(name: "Bash", input: input.merging(["command": .string($0)]) { $1 }) }
            world.fake.script("eng-1", .init(make: { _ in
                do { try first?() } catch { Issue.record(error) }
                return [.initialized(sessionId: sid, model: "sonnet")] + calls
                    + [.result(TurnResult(isError: false, subtype: "success", text: "done", costUSD: 0.01, apiErrorStatus: nil, sessionId: sid))]
            }))
            try world.dm(company, eng)
            try await world.cycle()
            return try #require(world.fake.requests.last { $0.agent.id == eng.id })
        }

        func item() throws -> WorkItem {
            let item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(
                type: .task, title: "Do it", acceptanceCriteria: "it works", checkSpec: CheckSpec(command: "true", paths: ["src/a"]),
                status: .ready), now: world.clock.now)
            _ = try CompanyTools(store: store, companyId: company.id, agentId: eng.id).call(name: "claim_lease", arguments: ["key": .string(item.key)])
            return item
        }

        func exec(_ sql: String, _ args: StatementArguments) throws { try store.writer.write { try $0.execute(sql: sql, arguments: args) } }
    }

    private static func saysClosed(_ r: TurnRequest) -> Bool { r.postToolHook?.args.contains("--closed") == true }

    // MARK: The turn

    @Test func aClosedTurnsCommandsDoNotMarkIt() async throws {
        let w = try W()
        let r = try await w.turn()
        #expect(r.sandbox?.network == NetworkScope.none)
        #expect(try w.sources() == "" && !w.fresh().sessionTainted)
        #expect(try w.store.labTaint(agentId: w.eng.id) == nil)
        #expect(Self.saysClosed(r))
        // The settings the turn ran with say the same as its request, and their hook says it is closed.
        let text = try String(contentsOfFile: try #require(r.settingsFilePath), encoding: .utf8)
        #expect(text == (try TurnProfileCompiler.settingsJSON(TurnProfileCompiler.profile(for: r))))
        let settings = try JSONDecoder().decode(ClaudeSettings.self, from: Data(text.utf8))
        #expect(settings.hasNoNetwork && text.contains("--closed"))
    }

    @Test func anOpenTurnKeepsTheRule() async throws {
        let w = try W(closed: false)
        let r = try await w.turn()
        #expect(!Self.saysClosed(r))
        for command in Self.offline { #expect(try w.sources().contains("bash: \(command)"), "\(command)") }
    }

    /// What reads from outside by its name marks a closed turn too, and so does a command that asks to run outside the sandbox.
    @Test func whatIsOutsideTheSandboxStillMarksAClosedTurn() async throws {
        let w = try W()
        let sid = try w.fresh().sessionId
        w.world.fake.script("eng-1", .init(events: [.initialized(sessionId: sid, model: "sonnet"),
                                                    .toolCall(name: "WebFetch", input: ["url": .string("https://docs.example.com")]),
                                                    .toolCall(name: "mcp__browser__goto", input: [:]),
                                                    .result(TurnResult(isError: false, subtype: "success", text: "done", costUSD: 0.01,
                                                                       apiErrorStatus: nil, sessionId: sid))]))
        try w.world.dm(w.company, w.eng)
        try await w.world.cycle()
        #expect(try w.sources().contains("WebFetch") && w.sources().contains("mcp:browser"))

        let other = try W()
        let r = try await other.turn(["npm test"], input: ["dangerouslyDisableSandbox": .bool(true)])
        #expect(Self.saysClosed(r))
        #expect(try other.sources().contains("bash: npm test"))
    }

    @Test(arguments: [("network_domain", "api.example.com"), ("web_domain", "docs.example.com")])
    func aGrantedHostOpensTheTurnAndMarksIt(_ kind: String, _ host: String) async throws {
        let w = try W()
        _ = try CompanyTools(store: w.store, companyId: w.company.id, agentId: w.eng.id)
            .call(name: "request_access", arguments: ["kind": .string(kind), "value": .string(host), "reason": .string("I need it")])
        let ask = try #require(try w.store.asks(companyId: w.company.id).last { $0.kind == .grant })
        _ = try w.store.approveAccess(askId: ask.id, scope: .agent, duration: .sprint, note: "ok",
                                      environment: SandboxEnvironment(userHome: w.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh"), owner: .test)
        let r = try await w.turn(["npm test"])
        let network = try #require(r.sandbox?.network)
        #expect(network.allowedDomains + network.webDomains == [host], "the grant's host alone")
        #expect(!Self.saysClosed(r))
        #expect(try w.sources().contains(TaintPolicy.closedCompanySource) && w.sources().contains("bash: npm test"))
    }

    @Test func groundAMarkedSessionLeftIsNotClean() async throws {
        // The lab of the agent.
        let lab = try W()
        #expect(try lab.store.startsOnCleanGround(agentId: lab.eng.id, itemId: nil))
        try lab.exec("INSERT INTO labTaint (agentId, source, markedAt) VALUES (?, ?, ?)", [lab.eng.id, "WebFetch", lab.world.clock.now])
        var r = try await lab.turn(["npm test"])
        #expect(r.sandbox?.network == NetworkScope.none && !Self.saysClosed(r))
        #expect(try lab.sources().contains("bash: npm test"))

        // The item it works on.
        let held = try W()
        let item = try held.item()
        #expect(try held.store.startsOnCleanGround(agentId: held.eng.id, itemId: item.id))
        try held.exec("UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", [item.id])
        r = try await held.turn(["npm test"])
        #expect(r.sandbox?.network == NetworkScope.none && !Self.saysClosed(r))
        #expect(try held.sources().contains("bash: npm test"))
        // Another agent, to whom the item is nothing, starts on clean ground.
        let other = try held.store.hire(companyId: held.company.id, name: "eng-2", role: "engineer", model: "sonnet")
        #expect(try held.store.startsOnCleanGround(agentId: other.id, itemId: nil))
        // Its reviewer reads its worktree, whatever turn it is in.
        try held.exec("UPDATE workItem SET reviewerId = ? WHERE id = ?", [other.id, item.id])
        #expect(try !held.store.startsOnCleanGround(agentId: other.id, itemId: nil))
        // An agent that is not there is no clean ground.
        #expect(try !held.store.startsOnCleanGround(agentId: "nobody", itemId: nil))
    }

    @Test func managedSettingsKeepTheTurnOpen() async throws {
        let w = try W(managedSettings: true)
        let r = try await w.turn(["npm test"])
        #expect(r.sandbox?.network == NetworkScope.none && !Self.saysClosed(r))
        #expect(try w.sources().contains("bash: npm test"))
    }

    @Test func anUnconfinedTurnKeepsTheRule() async throws {
        let w = try W(profile: .workspace)
        let r = try await w.turn(["npm test"])
        #expect(!Self.saysClosed(r))
        #expect(try w.sources().split(separator: "\n") == ["bash: npm test"], "the rule for commands, and nothing at the launch")
    }

    /// The turn is judged by what it started with, whichever way the owner changes the setting meanwhile; the next turn has the new one.
    @Test func aChangeWhileATurnRunsCountsFromTheNextTurn() async throws {
        let closed = try W()
        let (store, id, home) = (closed.store, closed.company.id, closed.world.userHome)
        var r = try await closed.turn(["npm test"], first: { try store.updateSandbox(companyId: id, .network(closed: false), userHome: home) })
        #expect(try Self.saysClosed(r) && !closed.fresh().sessionTainted)
        #expect(try closed.store.company(id: id)?.networkClosed == false)
        r = try await closed.turn(["npm test"])
        #expect(try !Self.saysClosed(r) && closed.fresh().sessionTainted)

        let open = try W(closed: false)
        let (store2, id2, home2) = (open.store, open.company.id, open.world.userHome)
        r = try await open.turn(["npm test"], first: { try store2.updateSandbox(companyId: id2, .network(closed: true), userHome: home2) })
        #expect(try !Self.saysClosed(r) && open.fresh().sessionTainted, "it had a network")
        #expect(try open.store.company(id: id2)?.networkClosed == true)
        #expect(try !open.store.startsOnCleanGround(agentId: open.eng.id, itemId: nil), "and its lab is marked")
    }

    // MARK: The settings

    /// Any one way out makes the compiled settings open.
    @Test func everyWayOutCounts() async throws {
        let w = try W()
        let r = try await w.turn([])
        func closed(_ change: (inout TurnRequest) -> Void) -> Bool {
            var request = r
            change(&request)
            return TurnProfileCompiler.profile(for: request).settings.hasNoNetwork
        }
        #expect(closed { _ in })
        #expect(!closed { $0.sandbox!.network.allowLocalBinding = true }, "local listening")
        #expect(!closed { $0.sandbox!.network.allowedDomains = ["registry.npmjs.org"] }, "a Bash host")
        #expect(!closed { $0.sandbox!.network.webDomains = ["docs.example.com"] }, "a WebFetch host")
        #expect(!closed { $0.sandbox = nil; $0.profile = .workspace }, "no sandbox")
        func settings(_ change: (inout ClaudeSettings.Sandbox) -> Void) -> Bool {
            var settings = TurnProfileCompiler.profile(for: r).settings
            change(&settings.sandbox!)
            return settings.hasNoNetwork
        }
        #expect(settings { _ in })
        #expect(!settings { $0.allowUnsandboxedCommands = true })
        #expect(!settings { $0.failIfUnavailable = false })
        #expect(!settings { $0.enabled = nil })
        #expect(!settings { $0.network = nil })
        #expect(!settings { $0.network!.allowedDomains = nil })
        #expect(!settings { $0.network!.allowAllUnixSockets = true })
        #expect(!ClaudeSettings().hasNoNetwork)
    }

    @Test func managedSettingsAreFoundWhereverClaudeReadsThem() throws {
        let dir = try tempDir()
        let (file, mdm, config) = (dir.appending(path: "lib/managed-settings.json"), dir.appending(path: "mdm.plist"), dir.appending(path: "claude"))
        for folder in [file.deletingLastPathComponent(), config] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        func found() -> Bool { Doctor.hasManagedSettings(path: file.path, preferences: [mdm.path], configDir: config) }
        #expect(!found())
        for place in [file, file.deletingLastPathComponent().appending(path: "managed-settings.d"), mdm, config.appending(path: "remote-settings.json")] {
            try Data("{}".utf8).write(to: place)
            #expect(found(), "\(place.lastPathComponent)")
            try FileManager.default.removeItem(at: place)
        }
        // A link that leads nowhere is there all the same.
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: dir.appending(path: "gone"))
        #expect(found())
    }

    // MARK: The hook

    /// The hook, told the turn is closed, and the engine's reading of the stream answer alike for every call.
    @Test func theHookAndTheEngineJudgeAlike() throws {
        let calls: [(String, [String: JSONValue], marked: (closed: Bool, open: Bool))] = Self.offline.map { ("Bash", ["command": .string($0)], (false, true)) } + [
            ("Bash", ["command": .string("curl https://a")], (false, true)),
            ("Bash", ["command": .string("ls")], (false, false)),
            ("Bash", ["command": .string("npm test"), "dangerouslyDisableSandbox": .bool(false)], (false, true)),
            ("Bash", ["command": .string("npm test"), "dangerouslyDisableSandbox": .bool(true)], (true, true)),
            ("Bash", ["command": .string("npm test"), "dangerouslyDisableSandbox": .string("true")], (true, true)),
            ("Bash", ["command": .string("ls"), "dangerouslyDisableSandbox": .bool(true)], (false, false)),
            ("WebFetch", ["url": .string("https://a")], (true, true)), ("WebSearch", ["query": .string("a")], (true, true)),
            ("mcp__browser__goto", [:], (true, true)), ("Skill", ["skill": .string("other:skill")], (true, true)), ("Read", ["file_path": .string("/a")], (false, false)),
        ]
        for (tool, input, marked) in calls {
            for closed in [true, false] {
                let root = try tempDir(), dir = root.appending(path: "home", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let store = try Store(path: dir.appending(path: "brahma.db").path, migrations: .apply)
                let company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: root.appending(path: "ws"))
                let eng = try store.hire(companyId: company.id, name: "eng", role: "engineer", model: "sonnet")
                let body = try JSONEncoder().encode(JSONValue.object(["hook_event_name": .string("PostToolUse"), "tool_name": .string(tool),
                                                                      "tool_input": .object(input), "session_id": .string("s")]))
                let hook = TaintPolicy.postToolHook(executable: "/x/brahma", database: dir.appending(path: "brahma.db").path, agentId: eng.id, closed: closed)
                #expect(hook.args.contains("--closed") == closed)
                _ = PostToolHook.handle(stdin: body, database: dir.appending(path: "brahma.db").path, agentId: eng.id, environment: [:], closed: closed)
                let source = TaintPolicy.source(toolName: tool, toolInput: input, closed: closed, publisher: { _ in nil })
                let expected = closed ? marked.closed : marked.open
                #expect(try #require(try store.agent(id: eng.id)).sessionTainted == expected, "hook: \(tool) \(input) closed \(closed)")
                #expect((source != nil) == expected, "engine: \(tool) \(input) closed \(closed)")
            }
        }
    }

    // MARK: The setting

    @Test func closingKeepsTheListsAndOpeningGivesThemBack() throws {
        let w = try W(closed: false)
        try w.store.updateSandbox(companyId: w.company.id, SandboxPatch(allowedDomains: ["api.example.com"], webDomains: ["docs.example.com"]),
                                  userHome: w.world.userHome)
        func company() throws -> Company { try #require(try w.store.company(id: w.company.id)) }
        func scope() throws -> NetworkScope { CompanyNetwork.scope(company: try company(), grantDomains: [], grantWebDomains: []) }
        let before = try scope()
        #expect(before.allowedDomains.contains("api.example.com") && before.allowLocalBinding)
        #expect(CompanyNetwork.listing(company: try company()).first == "Network: open")
        let stale = try company()
        try w.set(closed: true)
        #expect(try scope() == NetworkScope.none)
        #expect(try company().allowedDomains == ["api.example.com"] && company().allowLocalBinding)
        let listing = CompanyNetwork.listing(company: try company())
        #expect(listing.first?.hasPrefix("Network: closed.") == true && listing.filter { $0 == "  (none)" }.count == 3)
        #expect(listing.contains("Local binding: off: agents may not listen on this Mac or connect to programs that listen on it"))
        // Another setting saved from an older copy of the company does not open it.
        var renamed = stale
        renamed.goal = "Ship it today"
        try w.store.updateCompany(renamed)
        #expect(try company().networkClosed && company().goal == "Ship it today")
        #expect(try Store.sandboxNarrowed(from: stale, to: company()) && !Store.sandboxNarrowed(from: company(), to: stale))
        try w.set(closed: false)
        #expect(try scope() == before)
    }
}
