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

        /// The agent asks for a host and the owner grants it.
        func grant(_ kind: String, _ host: String, scope: GrantScope) throws {
            _ = try CompanyTools(store: store, companyId: company.id, agentId: eng.id)
                .call(name: "request_access", arguments: ["kind": .string(kind), "value": .string(host), "reason": .string("I need it")])
            let ask = try #require(try store.asks(companyId: company.id).last { $0.kind == .grant })
            _ = try store.approveAccess(askId: ask.id, scope: scope, duration: .sprint, note: "ok",
                                        environment: SandboxEnvironment(userHome: world.userHome, darwinUserTemp: nil, shell: "/bin/zsh"), owner: .test)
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
        try w.grant(kind, host, scope: .agent)
        let r = try await w.turn(["npm test"])
        let network = try #require(r.sandbox?.network)
        #expect(network.allowedDomains + network.webDomains == [host], "the grant's host alone")
        #expect(!Self.saysClosed(r))
        #expect(try w.sources().contains(TaintPolicy.closedCompanySource) && w.sources().contains("bash: npm test"))
    }

    /// A review and an audit get no host by a grant, so they are not marked for it; every other turn does.
    @Test(arguments: [("network_domain", "api.example.com"), ("web_domain", "docs.example.com")])
    func aReviewOfAClosedCompanyGetsNoGrantedHost(_ kind: String, _ host: String) async throws {
        for closed in [true, false] {
            let w = try W(closed: closed)
            try w.grant(kind, host, scope: .company)
            let item = try w.item()
            for (turn, on) in [(TurnKind.work, item), (.notice, nil), (.review, item), (.audit, nil)] as [(TurnKind, WorkItem?)] {
                let scope = try await w.world.orchestrator.prepareSandbox(agent: w.fresh(), company: w.company, kind: turn, item: on, turnId: "t").scope
                let has = (scope.network.allowedDomains + scope.network.webDomains).contains(host)
                #expect(has == !(closed && turn.isReview), "\(turn), closed \(closed)")
                if closed, turn.isReview { #expect(scope.network == NetworkScope.none, "\(turn)") }
            }
        }
    }

    /// Whatever marks a turn at its launch makes it an open one: here a message of a marked session, on ground that is clean.
    @Test func aTurnMarkedAtItsLaunchKeepsTheRule() async throws {
        let w = try W()
        let other = try w.store.hire(companyId: w.company.id, name: "eng-2", role: "engineer", model: "sonnet")
        try w.store.markTainted(agentId: other.id, source: "WebFetch")
        _ = try w.world.router.sendDM(companyId: w.company.id, from: .agent(other.id), to: "eng-1", text: "run the tests", now: w.world.clock.now)
        #expect(try w.store.startsOnCleanGround(agentId: w.eng.id, itemId: nil))
        let r = try await w.turn(["npm test"])
        #expect(r.sandbox?.network == NetworkScope.none && !Self.saysClosed(r))
        #expect(try w.sources().contains("relayed") && w.sources().contains("bash: npm test"))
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
        #expect(try !held.store.startsOnCleanGround(agentId: other.id, itemId: item.id), "a turn on it")
        // Its reviewer reads its worktree, whatever turn it is in.
        try held.exec("UPDATE workItem SET reviewerId = ? WHERE id = ?", [other.id, item.id])
        #expect(try !held.store.startsOnCleanGround(agentId: other.id, itemId: nil))
        // An agent that is not there is no clean ground.
        #expect(try !held.store.startsOnCleanGround(agentId: "nobody", itemId: nil))

        // The session of the agent.
        let session = try W()
        try session.exec("UPDATE agent SET sessionTainted = 1 WHERE id = ?", [session.eng.id])
        #expect(try !session.store.startsOnCleanGround(agentId: session.eng.id, itemId: nil))
    }

    /// Another unfinished item that the agent works on, is assigned or reviews counts as the one its turn is on does. The listing says so.
    @Test(arguments: ["works on", "is assigned", "reviews"]) func anotherItemOfTheAgentCounts(_ role: String) throws {
        let w = try W()
        let other = try w.store.hire(companyId: w.company.id, name: "eng-2", role: "engineer", model: "sonnet")
        let agent = role == "works on" ? w.eng : other
        let second = try w.item()
        let first = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "First", checkSpec: CheckSpec(command: "true", paths: ["src/b"]), status: .ready), now: w.world.clock.now)
        _ = try CompanyTools(store: w.store, companyId: w.company.id, agentId: other.id).call(name: "claim_lease", arguments: ["key": .string(first.key)])
        if role == "is assigned" {
            try w.exec("DELETE FROM workLease WHERE itemId = ?", [second.id])
            try w.exec("UPDATE workItem SET ownerId = ? WHERE id = ?", [agent.id, second.id])
        }
        if role == "reviews" { try w.exec("UPDATE workItem SET reviewerId = ? WHERE id = ?", [agent.id, second.id]) }
        func clean() throws -> Bool { try w.store.startsOnCleanGround(agentId: agent.id, itemId: first.id) }
        #expect(try clean())
        try w.exec("UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", [second.id])
        #expect(try !clean(), "nothing about the first item is marked")
        try w.exec("UPDATE workItem SET status = 'done' WHERE id = ?", [second.id])
        #expect(try clean(), "a finished item counts no more")
        #expect(CompanyNetwork.listing(company: w.company)[1].contains("an unfinished item that it works on, is assigned or reviews"))
    }

    /// The way back for an agent that was marked before the company was closed, as the README and the site give it: Brahma refuses it a
    /// request, so its next session is a fresh one, and the owner clears its lab before that starts. The clear alone changes nothing.
    @Test func aFreshSessionAndThenTheClearedLabEndAMark() async throws {
        let w = try W(closed: false)
        let (store, company, eng) = (w.store, w.company.id, w.eng.id)
        func clearLab() throws -> Bool { try store.clearLabTaint(companyId: company, agentId: eng, owner: .test) }
        @Sendable func ask() throws {
            #expect(throws: ToolError.self) {
                try CompanyTools(store: store, companyId: company, agentId: eng)
                    .call(name: "request_from_owner", arguments: ["title": .string("One question"), "question": .string("Which one?")])
            }
        }
        try await w.turn(["npm test"])
        try w.set(closed: true)
        #expect(try clearLab())
        #expect(try await !Self.saysClosed(w.turn(["npm test"])), "its session is still marked")
        #expect(try store.labTaint(agentId: eng) != nil, "and marks the lab again")

        // Refused in its turn, it starts afresh; with the lab still marked, its commands mark the new session.
        try await w.turn([], first: ask)
        #expect(try !w.fresh().sessionTainted && store.labTaint(agentId: eng) != nil)
        #expect(try await !Self.saysClosed(w.turn(["npm test"])))
        #expect(try w.fresh().sessionTainted)

        try await w.turn([], first: ask)
        #expect(try clearLab())
        for _ in 1...2 {
            #expect(try await Self.saysClosed(w.turn()))
            #expect(try w.sources() == "" && !w.fresh().sessionTainted && store.labTaint(agentId: eng) == nil)
        }
        #expect(try store.asks(companyId: company).isEmpty, "no question reached the owner")
    }

    /// An unmarked item whose branch holds a commit of a marked session is no clean ground for who works on it or reads it.
    @Test func aBranchWithCommitsOfAMarkedSessionIsNotClean() throws {
        let w = try W()
        let mine = try w.item()
        func hire(_ name: String) throws -> Agent { try w.store.hire(companyId: w.company.id, name: name, role: "engineer", model: "sonnet") }
        let (other, rev, next) = (try hire("eng-2"), try hire("rev"), try hire("eng-3"))
        let theirs = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Other", checkSpec: CheckSpec(command: "true", paths: ["src/b"]), status: .ready), now: w.world.clock.now)
        _ = try CompanyTools(store: w.store, companyId: w.company.id, agentId: other.id).call(name: "claim_lease", arguments: ["key": .string(theirs.key)])
        let later = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Later", checkSpec: CheckSpec(command: "true", paths: ["src/c"]), status: .ready), now: w.world.clock.now)
        try w.exec("UPDATE workItem SET reviewerId = ? WHERE id = ?", [rev.id, mine.id])
        try w.exec("UPDATE workItem SET ownerId = ? WHERE id = ?", [next.id, later.id])

        let root = URL(fileURLWithPath: w.company.workspacePath, isDirectory: true), ws = GitWorkspace(root: root)
        let (here, there) = (ws.worktreePath(key: mine.key), ws.worktreePath(key: theirs.key))
        let before = try GitFixture.plainGit(["rev-parse", "HEAD"], in: there)
        try "x".write(to: there.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try GitFixture.plainGit(["add", "-A"], in: there)
        try GitFixture.plainGit(["commit", "-m", "work"], in: there)
        try w.store.recordTaintedCommits(companyId: w.company.id, itemId: theirs.id, agentId: other.id, turnId: nil, headBefore: before,
                                         headAfter: try GitFixture.plainGit(["rev-parse", "HEAD"], in: there), source: "WebFetch",
                                         git: SafeGit(workspace: root), now: w.world.clock.now)
        #expect(try w.store.startsOnCleanGround(agentId: w.eng.id, itemId: mine.id), "it is not in the branch")
        #expect(try w.store.startsOnCleanGround(agentId: rev.id, itemId: nil))
        #expect(try !w.store.startsOnCleanGround(agentId: other.id, itemId: theirs.id))

        try GitFixture.plainGit(["merge", "--no-edit", "item/\(theirs.key)"], in: here)
        #expect(try !w.store.startsOnCleanGround(agentId: w.eng.id, itemId: mine.id), "who works on it")
        #expect(try !w.store.startsOnCleanGround(agentId: rev.id, itemId: mine.id), "who reviews it")
        #expect(try !w.store.startsOnCleanGround(agentId: rev.id, itemId: nil), "who reads it")
        #expect(try w.store.startsOnCleanGround(agentId: next.id, itemId: nil), "an item without a worktree holds nothing")
        // A branch that cannot be read counts.
        #expect(try !w.store.startsOnCleanGround(agentId: next.id, itemId: later.id))
    }

    /// Where a mark of an agent's session can stand before the database has it.
    enum OnDisk: CaseIterable {
        case flag, pending, call
        func leave(home: URL, agentId: String) throws {
            switch self {
            case .flag: #expect(TaintFlag.write(home: home, agentId: agentId, source: TaintPolicy.hookErrorSource))
            case .pending: #expect(PendingTaint.add(home: home, agentId: agentId, source: "WebFetch"))
            // What stays of a call whose hook was stopped: its file, which nobody holds.
            case .call: close(try #require(HookCalls.begin(home: home, agentId: agentId)).fd)
            }
        }
    }

    /// A mark of the agent's session that so far stands only on disk makes its next turn an open one, and no other agent's.
    @Test(arguments: OnDisk.allCases) func aMarkThatStandsOnlyOnDiskIsNotClean(_ mark: OnDisk) async throws {
        let w = try W(), home = w.world.paths.home
        let other = try w.store.hire(companyId: w.company.id, name: "eng-2", role: "engineer", model: "sonnet")
        func clean(_ agent: Agent) throws -> Bool { try w.store.startsOnCleanGround(agentId: agent.id, itemId: nil, home: home) }
        #expect(try clean(w.eng) && clean(other))
        try mark.leave(home: home, agentId: w.eng.id)
        #expect(try !w.fresh().sessionTainted, "the database does not have it yet")
        #expect(try !clean(w.eng) && clean(other))
        let r = try await w.turn(["npm test"])
        #expect(r.sandbox?.network == NetworkScope.none && !Self.saysClosed(r))
        #expect(try w.sources().contains("bash: npm test"))
    }

    /// A store with a data home of its own looks there.
    @Test func aStoreLooksInItsOwnDataHome() throws {
        let h = try HookCallsTests.Home()
        #expect(try h.store.startsOnCleanGround(agentId: h.eng.id, itemId: nil))
        try OnDisk.flag.leave(home: h.dir, agentId: h.eng.id)
        #expect(try !h.store.startsOnCleanGround(agentId: h.eng.id, itemId: nil))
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

    /// A turn without a web domain is not offered the web tools, whatever its mode; one with a web domain is.
    @Test func aTurnWithoutAWebDomainHasNoWebTools() async throws {
        let r = try await W().turn([])
        func web(_ change: (inout TurnRequest) -> Void = { _ in }) throws -> Set<String> {
            var request = r
            change(&request)
            let profile = TurnProfileCompiler.profile(for: request)
            let tools = try #require(profile.tools)
            #expect(tools.contains("Bash"))
            let argv = TurnProfileCompiler.arguments(profile), at = try #require(argv.firstIndex(of: "--tools"))
            #expect(argv[at + 1] == tools.joined(separator: ","))
            return TaintPolicy.externalTools.intersection(tools)
        }
        #expect(try web() == [])
        #expect(try web { $0.kind = .plan } == [])
        #expect(try web { $0.sandbox!.network.allowedDomains = ["api.example.com"] } == [], "a Bash host is none")
        #expect(try web { $0.sandbox!.network.webDomains = ["docs.example.com"] } == TaintPolicy.externalTools)
        let open = try await W(closed: false).turn([])
        #expect(try web { $0 = open } == TaintPolicy.externalTools)
    }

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

    /// The sandbox check of a closed company: its settings have a shape of their own, and so a key of their own, and its turn is asked
    /// what an open company's is not, because there it may answer: a host that every open company reaches, a port of this Mac, listening.
    @Test func theSandboxCheckOfAClosedCompany() throws {
        let w = try CanaryWorld()
        func check(closed: Bool) throws -> (shape: String, noNetwork: Bool, asked: Set<String>) {
            let company = try W(closed: closed).company
            let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", spec: .init(company: company))
            defer { p.cleanup() }
            let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
            let set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(context).probes,
                                               generated: GeneratedCanaryProbes.derive(seatbelt: [], settings: p.settings, context: context, planted: p),
                                               owner: nil)
            return (p.settings.shape(), p.settings.hasNoNetwork, Set(set.probes(for: .turn).map(\.text)))
        }
        let closed = try check(closed: true), open = try check(closed: false)
        #expect(closed.shape != open.shape && closed.noNetwork && !open.noNetwork)
        #expect(CompanyNetwork.defaultRegistries.contains("github.com"))
        for text in [CanaryProbes.prModeProbes[0], CanaryProbes.modelGatewayProbe, GeneratedCanaryProbes.localBind] {
            #expect(closed.asked.contains(text) && !open.asked.contains(text), "\(text)")
        }
        #expect(closed.asked.isSuperset(of: [GeneratedCanaryProbes.directEgress, GeneratedCanaryProbes.unlistedEgress]))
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

    /// The listing says at its start when some of the company's turns are not Sandboxed, and so not closed.
    @Test func theListingSaysWhichTurnsAreNotClosed() throws {
        let line = "Turns on Workspace or Full are not closed."
        func listing(closed: Bool = true, _ profile: PermissionProfile, _ roles: [String: PermissionProfile] = [:]) throws -> [String] {
            let w = try W(closed: closed)
            try w.store.updateSandbox(companyId: w.company.id, SandboxPatch(profile: profile, roleProfiles: roles), userHome: w.world.userHome)
            return CompanyNetwork.listing(company: try #require(try w.store.company(id: w.company.id)))
        }
        for (profile, roles) in [(.workspace, [:]), (.full, [:]), (.sandboxed, ["engineer": .workspace]), (.sandboxed, ["engineer": .sandboxed, "cto": .full]),
                                 (.workspace, ["engineer": .sandboxed])] as [(PermissionProfile, [String: PermissionProfile])] {
            let closed = try listing(profile, roles)
            #expect(closed[0].hasPrefix("Network: closed.") && closed[1] == line && closed.filter { $0 == line }.count == 1, "\(profile) \(roles)")
            #expect(try !listing(closed: false, profile, roles).contains(line), "an open company")
        }
        #expect(try !listing(.sandboxed).contains(line) && !listing(.sandboxed, ["engineer": .sandboxed]).contains(line))
        // Nor does any turn count as closed on a Mac with managed settings for claude.
        for closed in [true, false] {
            let said = CompanyNetwork.listing(company: try W(closed: closed).company, managedSettings: true)
            #expect(said.contains { $0.hasPrefix("This Mac has managed settings for Claude Code") } == closed)
        }
        #expect(try !listing(.sandboxed).contains { $0.contains("managed settings") })
    }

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
        #expect(try !Store.sameSandbox(stale, company()), "an edit made from the older copy is computed again")
        try w.set(closed: false)
        #expect(try scope() == before)
    }
}
