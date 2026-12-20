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

    /// No room for the call's file: the spare one becomes it, whatever the call was; without a spare, the flag and the mark; with
    /// nothing at all the hook fails.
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
        #expect(h.left(h.eng))
        // A second call finds no spare, but the first's file stands.
        guard case .failedClosed = h.hook(Self.bash("ls"), create: Self.full, open: noDatabase) else { Issue.record("read as clean"); return }
        HookCalls.removeAll(home: h.dir, agentId: h.eng.id)
        #expect(!h.left(h.eng))
        guard case .unrecorded = h.hook(Self.bash("ls"), create: Self.full, open: noDatabase) else { Issue.record("read as recorded"); return }
        guard case .failedClosed = h.hook(Self.bash("ls"), create: Self.full) else { Issue.record("read as clean"); return }
        #expect(try h.fresh(h.eng).sessionTainted, "the database mark")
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
