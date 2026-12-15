import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O3 (spec §6.1.4; M2, M3): `brahma owner-mcp serve` as a process. Every start-up refusal exits non-zero with one
/// line on stderr and nothing on stdout; a good start serves JSON-RPC only on stdout.
@Suite(.scratch) struct OwnerMCPServeTests {
    static let session = [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}}}"#,
        #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}"#,
    ].joined(separator: "\n") + "\n"

    struct Rig {
        let owner: OwnerTestHome
        let paths: BrahmaPaths
        let outside: URL
        init() throws {
            owner = try OwnerTestHome()
            paths = ownerPaths(owner.url)
            outside = try tempDir()
            let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
            try #require(made.status == 0, "\(made.stderr)")
            let paired = try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url)
            try #require(paired.status == 0, "\(paired.stderr)")
        }
        func serve(env: [String: String] = [:], cwd: URL? = nil, stdin: String = OwnerMCPServeTests.session)
            throws -> (status: Int32, stdout: String, stderr: String) {
            try planOBrahma(["owner-mcp", "serve", "--client", "laptop"], home: owner.url, env: env, stdin: stdin, cwd: cwd ?? outside)
        }
    }

    @Test func servesJSONRPCOnly() throws {
        let r = try Rig()
        let run = try r.serve()
        #expect(run.status == 0, "\(run.stderr)")
        let lines = run.stdout.split(separator: "\n").map(String.init)
        #expect(lines.count == 3, "\(run.stdout)")
        for line in lines {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            #expect(obj?["jsonrpc"] as? String == "2.0")
        }
        #expect(lines[0].contains(#""name":"brahma-owner""#))
        for name in ["status", "facts", "search", "open"] { #expect(lines[1].contains(#""name":"\#(name)""#)) }
        #expect(lines[2].contains(#""isError":false"#), "\(lines[2])")
        #expect(lines[2].contains("acme"))
        let calls = try Store(path: r.paths.database.path, migrations: .apply).writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ownerClientCall") }
        #expect(calls == 1)
    }

    /// OwnerServerRefusedInTurn: one leg each.
    @Test func OwnerServerRefusedInTurn() throws {
        let r = try Rig()
        for name in ["BRAHMA_AGENT_ID", TurnContainment.markerVariable, MCPConfig.tokenVariable] {
            let run = try r.serve(env: [name: "x"])
            #expect(run.status != 0, "\(name)"); #expect(run.stdout.isEmpty, "\(name)")
            #expect(run.stderr.contains("\(name) is set"), "\(name): \(run.stderr)")
        }
        // A recorded running-turn leader among the ancestors: this test process.
        let me = getpid()
        let start = try #require(ProcessTable.entry(me)?.start)
        let turns = r.paths.runDir.appending(path: "turns", directoryHint: .isDirectory)
        try TurnRecords.add(TurnRecord(leader: me, leaderStart: start, since: start, machMarker: nil), agentId: "a-fixture", in: turns)
        let inTurn = try r.serve()
        #expect(inTurn.status != 0); #expect(inTurn.stdout.isEmpty)
        #expect(inTurn.stderr.contains("turn"), "\(inTurn.stderr)")
        try FileManager.default.removeItem(at: turns)
        #expect(try r.serve().status == 0)
    }

    @Test func refusedWithoutTheToken() throws {
        let r = try Rig()
        let client = try #require(try Store(path: r.paths.database.path, migrations: .apply).ownerClient(name: "laptop"))
        try FileManager.default.removeItem(at: r.paths.home.appending(path: "owner/clients/\(client.id)"))
        let run = try r.serve()
        #expect(run.status != 0); #expect(run.stdout.isEmpty)
        #expect(run.stderr.contains("brahma owner-mcp pair --client laptop --replace"), "\(run.stderr)")
    }

    @Test func refusedForARevokedOrUnknownClient() throws {
        let r = try Rig()
        #expect(try planOBrahma(["owner-mcp", "revoke", "laptop"], home: r.owner.url).status == 0)
        let run = try r.serve()
        #expect(run.status != 0); #expect(run.stdout.isEmpty)
        let unknown = try planOBrahma(["owner-mcp", "serve", "--client", "desk"], home: r.owner.url, stdin: Self.session, cwd: r.outside)
        #expect(unknown.status != 0); #expect(unknown.stdout.isEmpty)
    }

    @Test func refusedWhenTheDatabaseIsALink() throws {
        let r = try Rig()
        let db = r.paths.database
        let moved = try tempDir().appending(path: "brahma.sqlite")
        try FileManager.default.moveItem(at: db, to: moved)
        try FileManager.default.createSymbolicLink(at: db, withDestinationURL: moved)
        let run = try r.serve()
        #expect(run.status != 0); #expect(run.stdout.isEmpty)
        #expect(run.stderr.contains("symlink"), "\(run.stderr)")
    }

    /// ServeRefusedInsideWorkspace (process leg): a client started inside a company workspace or the data home is refused.
    @Test func ServeRefusedInsideWorkspace() throws {
        let r = try Rig()
        let ws = try #require(try Store(path: r.paths.database.path, migrations: .apply).companies().first).workspacePath
        try FileManager.default.createDirectory(atPath: ws, withIntermediateDirectories: true)
        let inWorkspace = try r.serve(cwd: URL(fileURLWithPath: ws))
        #expect(inWorkspace.status != 0); #expect(inWorkspace.stdout.isEmpty)
        #expect(inWorkspace.stderr.contains("refusing to serve a client opened inside a company workspace (acme)"), "\(inWorkspace.stderr)")
        let inHome = try r.serve(cwd: r.paths.home)
        #expect(inHome.status != 0); #expect(inHome.stdout.isEmpty)
    }

    /// The opt-in for weak profiles: refused on a Workspace profile, served once the owner opts in.
    @Test func weakProfileRefusesServe() throws {
        let owner = try OwnerTestHome()
        #expect(try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "5"], home: owner.url).status == 0)
        #expect(try planOBrahma(["owner-mcp", "pair", "--client", "laptop"], home: owner.url).status == 0)
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let company = try #require(try store.companies().first)
        try store.updateSandbox(companyId: company.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
        let outside = try tempDir()
        let refused = try planOBrahma(["owner-mcp", "serve", "--client", "laptop"], home: owner.url, stdin: Self.session, cwd: outside)
        #expect(refused.status != 0); #expect(refused.stdout.isEmpty)
        #expect(refused.stderr.contains("Workspace or Full profile"), "\(refused.stderr)")
    }
}

/// Fix round 1 (A2): the owner client's server never migrates; a pending migration refuses and the database is left as it was.
@Suite(.scratch) struct OwnerMCPServeMigrationTests {
    @Test func serveNeverMigrates() throws {
        let owner = try OwnerTestHome()
        let paths = ownerPaths(owner.url)
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: paths.database.path)
        try Migrations.migrator().migrate(queue, upTo: try MigrationVOTests.previous())
        try queue.close()
        let run = try planOBrahma(["owner-mcp", "serve", "--client", "laptop"], home: owner.url, stdin: "", cwd: try tempDir())
        #expect(run.status != 0); #expect(run.stdout.isEmpty)
        let after = try DatabaseQueue(path: paths.database.path)
        #expect(try after.read { try $0.tableExists("ownerClient") } == false, "the client's server migrated the database")
    }
}
