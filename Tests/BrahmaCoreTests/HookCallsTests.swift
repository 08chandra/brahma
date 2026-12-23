import Testing
import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore

/// `HookCalls`: no tool call goes unrecorded because its post-tool hook was slow, killed or crashed. Here the files and what reads
/// them; real hook processes in `HookDeadlineProcessTests`.
@Suite(.scratch) struct HookCallsTests {
    struct Home {
        let dir: URL
        let store: Store
        let company: Company
        let eng: Agent, other: Agent
        var db: String { dir.appending(path: "brahma.db").path }

        init() throws {
            dir = try tempDir().appending(path: "home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            store = try Store(path: dir.appending(path: "brahma.db").path, migrations: .apply)
            company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: dir.deletingLastPathComponent().appending(path: "ws"))
            eng = try store.hire(companyId: company.id, name: "eng", role: "engineer", model: "sonnet")
            other = try store.hire(companyId: company.id, name: "other", role: "engineer", model: "sonnet")
        }

        func fresh(_ a: Agent) throws -> Agent { try #require(try store.agent(id: a.id)) }
        var paths: BrahmaPaths { BrahmaPaths(home: dir, workspaces: dir.deletingLastPathComponent().appending(path: "ws")) }
        func tools(_ a: Agent) -> CompanyTools { CompanyTools(store: store, companyId: company.id, agentId: a.id) }
        var files: [String] { (HookCalls.calls(home: dir, agentId: nil) ?? []).map(\.path) }
        func left(_ a: Agent) -> Bool { HookCalls.left(home: dir, agentId: a.id) }
        func decide(_ a: Agent) -> String? {
            do { _ = try CompanyTools(store: store, companyId: company.id, agentId: a.id).call(name: "decide", arguments: [:]).text; return nil } catch let e as ToolError { return e.message } catch { return "\(error)" }
        }
        /// The hook over `input`, its call's file made by `create`.
        func hook(_ input: Data, create: (String) -> Int32 = HookCalls.create,
                  open: @escaping (String) throws -> Store = { try Store(path: $0, migrations: .refuseIfPending) }) -> PostToolHook.Outcome {
            PostToolHook.attended(database: db, agentId: eng.id, home: dir, input: { input }, create: create, open: open) {
                PostToolHook.handle(stdin: $0, database: db, agentId: eng.id, environment: [:], open: open, pause: { _ in })
            }
        }
    }

    static func bash(_ command: String) -> Data {
        let value: JSONValue = .object(["hook_event_name": .string("PostToolUse"), "tool_name": .string("Bash"),
                                        "tool_input": .object(["command": .string(command)]), "session_id": .string("s")])
        return try! JSONEncoder().encode(value)
    }

    /// A full disk: nothing new can be made.
    static let full: @Sendable (String) -> Int32 = { _ in errno = ENOSPC; return -1 }

    @Test func theFileStandsWhileTheHookWorksAndGoesWithItsResult() throws {
        let h = try Home()
        var during: [String] = [], mode: mode_t = 0, leftDuring = true
        let outcome = PostToolHook.attended(database: h.db, agentId: h.eng.id, home: h.dir, input: {
            during = h.files   // before the input is read
            var st = stat()
            if let path = during.first, lstat(path, &st) == 0 { mode = st.st_mode & 0o777 }
            leftDuring = h.left(h.eng)
            return Self.bash("ls")
        }, handle: { PostToolHook.handle(stdin: $0, database: h.db, agentId: h.eng.id, environment: [:]) })
        #expect(during.count == 1); #expect(mode == 0o600)
        #expect(!leftDuring, "a hook at work: its call's result has reached nobody yet")
        #expect(outcome == .clean); #expect(h.files.isEmpty)
        #expect(!(try h.fresh(h.eng).sessionTainted)); #expect(h.decide(h.eng)?.contains(TaintPolicy.uncheckedSource) != true)
        guard case .tainted = h.hook(Self.bash("curl https://x")) else { Issue.record("not tainted"); return }
        #expect(h.files.isEmpty, "replaced by the mark"); #expect(try h.fresh(h.eng).sessionTainted)
    }

    /// Every place that decides on taint reads a call left behind as one, with a reason, and only for its own agent.
    @Test func aCallLeftBehindIsReadAsOutsideContent() throws {
        let h = try Home()
        let call = try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id))
        #expect(!h.left(h.eng))
        close(call.fd)   // what the kernel does when the hook dies
        _ = HookCalls.settled(home: h.dir, agentId: h.eng.id, within: 20)   // a program another test starts just now holds a copy of it until it runs
        #expect(h.left(h.eng)); #expect(!h.left(h.other))
        #expect(h.decide(h.eng) == TaintPolicy.refusal(tool: "decide", source: TaintPolicy.uncheckedSource))
        #expect(h.decide(h.other)?.contains(TaintPolicy.uncheckedSource) != true)
        #expect(PreToolHook.Context.tainted(flagFile: nil, database: h.db, agentId: h.eng.id))
        #expect(!PreToolHook.Context.tainted(flagFile: nil, database: h.db, agentId: h.other.id))
        // Once its turn is over it is an ordinary mark, and the file goes.
        try h.store.absorbPendingTaint(home: h.dir, agentId: h.eng.id)
        #expect(try h.fresh(h.eng).taintSources.contains(TaintPolicy.uncheckedSource)); #expect(h.files.isEmpty)
        #expect(!(try h.fresh(h.other).sessionTainted))
    }

    /// Two calls at once: one's clean end does not take the other's file away.
    @Test func twoCallsAtOnce() throws {
        let h = try Home()
        let first = try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id)), second = try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id))
        #expect(h.files.count == 2)
        HookCalls.end(first)
        #expect(!h.left(h.eng), "the other is at work")
        close(second.fd)
        _ = HookCalls.settled(home: h.dir, agentId: h.eng.id, within: 20)   // a program another test starts just now holds a copy of it until it runs
        #expect(h.left(h.eng)); #expect(h.files.count == 1)
    }

    /// A hook that still holds its file when the turn is over (stopped, or hanging) counts too; so does one at engine start.
    @Test func aHookStillAtWorkWhenTheTurnIsOverCounts() throws {
        let h = try Home()
        let held = try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id)); defer { close(held.fd) }
        try h.store.absorbPendingTaint(home: h.dir, agentId: h.eng.id)
        #expect(try h.fresh(h.eng).taintSources.contains(TaintPolicy.uncheckedSource)); #expect(h.files.isEmpty)
        let late = try #require(HookCalls.begin(home: h.dir, agentId: h.other.id)); defer { close(late.fd) }
        try h.store.absorbPendingTaint(home: h.dir)
        #expect(try h.fresh(h.other).sessionTainted)
    }

    /// The mark fails at turn end: the file stays, so the session still reads as tainted.
    @Test func aFailedMarkKeepsTheFile() throws {
        let h = try Home()
        close(try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id)).fd)
        try h.store.writer.write { try $0.execute(sql: "CREATE TRIGGER no_taint BEFORE UPDATE ON agent BEGIN SELECT RAISE(ABORT, 'no'); END") }
        #expect(throws: (any Error).self) { try h.store.absorbPendingTaint(home: h.dir, agentId: h.eng.id) }
        #expect(h.left(h.eng))
    }

    /// No room for the call's file: the spare one stands for it with its mode gone (nothing is made and nothing renamed, which a
    /// full volume refuses both), whatever the call was; without a spare, the flag and the mark; with nothing at all the hook fails.
    @Test func aFullDiskNeverReadsAsClean() throws {
        let h = try Home()
        let noDatabase: (String) throws -> Store = { _ in throw StoreError.newerSchema(unknown: ["vZZ"]) }
        #expect(HookCalls.prepare(home: h.dir, agentId: h.eng.id)); #expect(HookCalls.prepare(home: h.dir, agentId: h.eng.id), "made once, then kept")
        #expect(!h.left(h.eng), "the spare is no call")
        // The flag cannot be written either: a folder that takes nothing new.
        let flags = h.dir.appending(path: "run/taint", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: flags, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])   // exec-bit fixture: a folder that takes nothing new
        defer { chmod(flags.path, 0o700) }   // exec-bit fixture: the same folder, removable again
        guard case .failedClosed = h.hook(Self.bash("ls"), create: Self.full, open: noDatabase) else { Issue.record("read as clean"); return }
        #expect(h.left(h.eng)); #expect(!h.left(h.other))
        let spare = HookCalls.spare(home: h.dir, agentId: h.eng.id).path
        #expect(h.files == [spare], "nothing was made or renamed")
        #expect(!HookCalls.prepare(home: h.dir, agentId: h.eng.id), "a turn that starts now starts tainted")
        // A second call: it stands for both.
        guard case .failedClosed = h.hook(Self.bash("ls"), create: Self.full, open: noDatabase) else { Issue.record("read as clean"); return }
        HookCalls.removeAll(home: h.dir, agentId: h.eng.id)
        #expect(!h.left(h.eng))
        guard case .unrecorded = h.hook(Self.bash("ls"), create: Self.full, open: noDatabase) else { Issue.record("read as recorded"); return }
        guard case .failedClosed = h.hook(Self.bash("ls"), create: Self.full) else { Issue.record("read as clean"); return }
        #expect(try h.fresh(h.eng).sessionTainted, "the database mark")
    }

    /// The spare is ready again once the mark has landed, at turn end and at engine start, and not before.
    @Test func theSpareIsReadyAgainOnlyOnceTheMarkLanded() throws {
        for agentId in [true, false] {
            let h = try Home()
            let id = h.eng.id
            #expect(HookCalls.prepare(home: h.dir, agentId: id)); #expect(HookCalls.leaveSpare(home: h.dir, agentId: id))
            try h.store.writer.write { try $0.execute(sql: "CREATE TRIGGER no_taint BEFORE UPDATE ON agent BEGIN SELECT RAISE(ABORT, 'no'); END") }
            #expect(throws: (any Error).self) { try h.store.absorbPendingTaint(home: h.dir, agentId: agentId ? id : nil) }
            h.store.removeStaleSpares(home: h.dir)
            #expect(h.left(h.eng))
            try h.store.writer.write { try $0.execute(sql: "DROP TRIGGER no_taint") }
            try h.store.absorbPendingTaint(home: h.dir, agentId: agentId ? id : nil)
            #expect(try h.fresh(h.eng).taintSources.contains(TaintPolicy.uncheckedSource))
            #expect(!h.left(h.eng)); #expect(HookCalls.readySpares(home: h.dir) == [id]); #expect(HookCalls.prepare(home: h.dir, agentId: id))
        }
    }

    /// Engine start removes the spares of agents that are gone or killed, and none that stands for a call.
    @Test func sparesOfAgentsThatAreGoneAreRemoved() throws {
        let h = try Home()
        for id in [h.eng.id, h.other.id, "gone", "gone-full"] { #expect(HookCalls.prepare(home: h.dir, agentId: id)) }
        #expect(HookCalls.leaveSpare(home: h.dir, agentId: "gone-full"))
        try h.store.writer.write { try $0.execute(sql: "UPDATE agent SET state = 'killed' WHERE id = ?", arguments: [h.other.id]) }
        h.store.removeStaleSpares(home: h.dir)
        #expect(HookCalls.readySpares(home: h.dir) == [h.eng.id]); #expect(HookCalls.left(home: h.dir, agentId: "gone-full"))
    }

    /// Each place that decides on taint, with a call left behind and no flag: what it says with the file and without it.
    struct Reader: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let says: @Sendable (Home) throws -> Bool
        init(_ name: String, _ says: @escaping @Sendable (Home) throws -> Bool) { testDescription = name; self.says = says }
    }
    static let readers: [Reader] = [
        Reader("writesTainted") { h in try h.store.writer.read { try h.store.writesTainted(db: $0, actorId: h.eng.id) } },
        Reader("markHeldItemsIfTainted") { h in
            let item = try h.store.createWorkItem(companyId: h.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "held"))
            try h.store.markHeldItemsIfTainted(agentId: h.eng.id, heldAtStart: [item.id])
            return try #require(try h.store.workItem(id: item.id)).taintedOrigin
        },
        Reader("turnEndTaint") { h in try h.store.turnEndTaint(agentId: h.eng.id, home: h.dir) },
        Reader("refuseActiveSessions") { h in
            do { try LabProvenance.refuseActiveSessions(store: h.store, paths: h.paths, companies: [h.company]); return false } catch is LabProvenance.ClearRefused { return true }
        },
        Reader("currentTaint") { h in try h.store.currentTaint(agentId: h.eng.id, paths: h.paths) == TaintPolicy.uncheckedSource },
        Reader("request_human_task") { h in
            do {
                _ = try h.tools(h.eng).call(name: "request_human_task", arguments: ["title": .string("x"), "reason": .string("r"),
                                                                                    "steps": .array([.string("do it")])]).text
                return false
            } catch let e as ToolError { return e.message == HumanTaskPolicy.taintedRefusal }
        },
        Reader("callerTaint") { h in if case .tainted(let why) = h.tools(h.eng).callerTaint { return why == TaintPolicy.uncheckedSource }; return false },
        Reader("refuseUnderTaint") { h in h.decide(h.eng) == TaintPolicy.refusal(tool: "decide", source: TaintPolicy.uncheckedSource) },
        Reader("PushBranchStage.sessionTainted") { h in
            let item = try h.store.createWorkItem(companyId: h.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "pushed"))
            try h.store.writer.write { try $0.execute(sql: "UPDATE workItem SET ownerId = ? WHERE id = ?", arguments: [h.eng.id, item.id]) }
            return try PushBranchStage.sessionTainted(try #require(try h.store.workItem(id: item.id)), store: h.store)
        },
        Reader("an ask's filing taint") { h in
            try h.store.requestFromOwner(companyId: h.company.id, by: .agent(h.eng.id), title: "Which?", question: "Which?", requestId: "r-1")
                .filedTaint == TaintPolicy.uncheckedSource
        },
        Reader("PreToolHook") { h in PreToolHook.Context.tainted(flagFile: nil, database: h.db, agentId: h.eng.id) },
    ]

    @Test(arguments: readers) func everyReaderCountsACallLeftBehind(_ reader: Reader) throws {
        let clean = try Home()
        #expect(try !reader.says(clean), "clean")
        let h = try Home()
        close(try #require(HookCalls.begin(home: h.dir, agentId: h.eng.id)).fd)
        #expect(try reader.says(h), "a call left behind")
        let others = try Home()
        close(try #require(HookCalls.begin(home: others.dir, agentId: others.other.id)).fd)
        #expect(try !reader.says(others) || reader.testDescription == "refuseActiveSessions", "another agent's (the owner's clear asks for the whole company)")
    }

    /// The reader in the engine's event loop: a gateway turn's grant loses the provider's own tools as soon as the stream moves.
    @Test func aGatewayTurnLosesTheProvidersTools() async throws {
        let rig = try await GatewayTurnTests.Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let start = Gate(), end = Gate()
        rig.world.fake.script("eng", FakeTurnRunner.Script(gate: start, pauseAfter: 1, pauseGate: end))
        try rig.world.dm(c, eng)
        let token = try #require(try await rig.launch(eng, count: 1).gateway).token
        let registry = rig.gateway.registry
        registry.allowServerTools(["web_search_20250305"], token: token)
        #expect(registry.admit(token.value)?.serverTools.isEmpty == false)
        close(try #require(HookCalls.begin(home: rig.world.paths.home, agentId: eng.id)).fd)
        start.open()
        #expect(await eventually(within: 60) { registry.admit(token.value)?.serverTools.isEmpty == true }, "still granted while the turn runs")
        end.open()
        try await rig.settle()
    }

    /// The reader before an Ultra launch: a call left behind since admission refuses the run, uncharged.
    @Test func anUltraRunIsRefused() async throws {
        let u = try UltraWorld(tag: "anUltraRunIsRefused")
        try u.approveRun()
        let (home, id) = (u.world.paths.home, u.eng.id)
        let usage = try #require(u.world.fake.controlResponder)
        // (The usage is asked for at admission, whose own check reads the agent's row.)
        u.world.fake.controlResponder = { a, b in
            if let call = HookCalls.begin(home: home, agentId: id) { close(call.fd) }
            return usage(a, b)
        }
        u.world.fake.script(u.eng.name, FakeTurnRunner.Script())
        try await u.runToUltraTurn()
        let t = try u.lastTurn()
        #expect(t.mode != "ultra"); #expect(t.modeReason?.contains("Ultra not admitted: the session read outside content") == true)
        #expect(try u.store.ultraReservations(companyId: u.company.id).isEmpty, "released uncharged")
    }

    /// Neither the flag nor the mark could be written for a call that read something: its own file is the record.
    @Test func whatCannotBeRecordedStays() throws {
        let h = try Home()
        #expect(HookCalls.prepare(home: h.dir, agentId: h.eng.id))
        let flags = h.dir.appending(path: "run/taint", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: flags, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])   // exec-bit fixture: a folder that takes nothing new
        defer { chmod(flags.path, 0o700) }   // exec-bit fixture: the same folder, removable again
        guard case .failedClosed = h.hook(Data("not json".utf8), open: { _ in throw StoreError.newerSchema(unknown: ["vZZ"]) }) else { Issue.record("not failed closed"); return }
        #expect(h.left(h.eng))
    }

    @Test func anUnreadableFolderReadsAsTainted() throws {
        let h = try Home()
        #expect(HookCalls.prepare(home: h.dir, agentId: h.eng.id))
        let dir = HookCalls.directory(home: h.dir).path
        chmod(dir, 0); defer { chmod(dir, 0o700) }   // exec-bit fixture: the folder under test, removable again
        #expect(h.left(h.eng)); #expect(!HookCalls.left(home: h.dir, agentId: "../x"), "no agent id")
    }

    /// Through the engine: a turn whose hook died (a sub-agent's call: nothing of it but the tool's name is on the stream) ends
    /// tainted, with the reason on the turn.
    @Test func aTurnWhoseHookDiedEndsTainted() async throws {
        let w = try World()
        let company = try w.company("Acme")
        let ceo = try w.hire(company, "ceo", role: "ceo")
        let (home, id) = (w.paths.home, ceo.id)
        let spare = HookCalls.spare(home: home, agentId: id)
        w.fake.script("ceo", .init(events: [.initialized(sessionId: ceo.sessionId, model: "sonnet"),
            .result(TurnResult(isError: false, subtype: "success", text: "done", costUSD: 0.01, apiErrorStatus: nil, sessionId: ceo.sessionId))],
            sideEffect: { _ in
                #expect(TaintFlag.exists(spare), "made ready before the turn")
                close(try #require(HookCalls.begin(home: home, agentId: id)).fd)
            }))
        try w.dm(company, ceo)
        try await w.cycle()
        #expect(try #require(try w.store.agent(id: id)).taintSources.contains(TaintPolicy.uncheckedSource))
        #expect(try w.turns(ceo).last?.taintSource == TaintPolicy.uncheckedSource)
        #expect(HookCalls.calls(home: home, agentId: id)?.isEmpty == true)
    }
}
