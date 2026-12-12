import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// Plan S Task S9 fix round 1 (Ruling S9-R1): a literal port in a surface's URL is the agent's choice, so no readiness, demo
/// or smoke request goes there unless the listener is the preview's own process group; the engine's own listeners are never
/// a preview's port. Live: the real `lsof` probe and the real `LoopbackHTTP` (the helper in process), real servers.
@Suite(.scratch, .serialized) struct PreviewPortOwnershipTests {
    static let policy = ValidatedPolicy.fixture(writable: [URL(fileURLWithPath: "/nowhere")])

    /// A context for `kind` with a literal URL on `port`, the live listen probe and the real loopback client.
    static func live(kind: String, port: Int, run: String, smoke: [SmokeRequest] = [],
                     ready: Duration = .seconds(20)) throws -> (context: PreviewContext, deps: PreviewDependencies) {
        let dir = try tempDir()
        let runDir = dir.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let layout = EngineLayout(workspace: dir.appending(path: "ws", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: layout.workspace, withIntermediateDirectories: true)
        _ = try EngineFiles.directory(workspace: layout.workspace, ".brahma/preview/logs")
        let now = Date()
        let surface = PreviewSurface(id: "s1", companyId: "c1", name: "web", kind: kind, position: 0, build: nil, run: run,
                                     url: "http://127.0.0.1:\(port)/", smoke: smoke, setById: "owner", createdAt: now, updatedAt: now)
        let company = Company(id: "c1", name: "Acme", slug: "acme", goal: "g", workspacePath: layout.workspace.path, status: .running,
                              usageMode: .low, priorityWeight: 1, createdAt: now)
        let context = try PreviewContext(surface: surface, company: company, layout: layout, run: runDir, commit: String(repeating: "a", count: 40),
                                         port: port, policy: policy, environment: ["PATH": "/bin:/usr/bin"],
                                         logURL: layout.previewLog(name: "web"), timeouts: PreviewTimeouts(ready: ready, poll: .milliseconds(100)),
                                         redactor: CLIAdapterTests.redactor())
            .withTestSubjects()
        let deps = PreviewDependencies(sandbox: FakeSandbox(), helper: .fakePreviews(http: nil), listen: LsofListenProbe(),
                                       processes: SpawnedProcesses(), unsandboxed: FakeSandbox())
        return (context, deps)
    }

    static func stop(_ update: PreviewUpdate, _ deps: PreviewDependencies) async {
        guard let pid = update.process else { return }
        await deps.processes.process(pid)?.terminate(grace: .seconds(2))
        deps.processes.remove(pid)
    }

    static func held(_ port: Int) -> String { "port \(port) is held by a process outside the preview; use {port} in run and url" }

    /// Another process's listener on the literal port (here: this test process, as another company's dev host or the owner's
    /// service would be) gets no request at all: the web start fails with the engine's reason, the backend start sends neither
    /// its readiness GET nor its smoke requests, and the server is stopped.
    @Test func foreignListenerOnLiteralPortGetsNoRequest() async throws {
        let foreign = try LoopbackHelperTests.Server()
        defer { foreign.stop() }
        let port = Int(foreign.port)
        let web = try Self.live(kind: "web", port: port, run: "sleep 300")
        let started = await WebAdapter.startServer(web.context, deps: web.deps)
        await Self.stop(started, web.deps)
        #expect(started.status == .failed && started.message == Self.held(port), "\(started)")
        #expect(web.deps.processes.count == 0)

        let api = try Self.live(kind: "backend", port: port, run: "sleep 300",
                                smoke: [SmokeRequest(method: "POST", path: "/admin/delete", body: "{}")])
        let backend = await BackendAdapter(deps: api.deps).start(api.context)
        await Self.stop(backend, api.deps)
        #expect(backend.status == .failed && backend.message == Self.held(port), "\(backend)")
        #expect(backend.smokeResults.isEmpty)
        #expect(foreign.connections == 0, "a request reached the foreign listener")
    }

    /// The preview's own server on its literal port answers readiness and smoke through the helper.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no python3"))
    func ownListenerOnLiteralPortWorks() async throws {
        let port = try PortAllocator.allocate(excluding: [])
        let serve = "exec /usr/bin/python3 -m http.server --bind 127.0.0.1 \(port)"
        let api = try Self.live(kind: "backend", port: port, run: serve, smoke: [SmokeRequest(method: "GET", path: "/")])
        let update = await BackendAdapter(deps: api.deps).start(api.context)
        await Self.stop(update, api.deps)
        #expect(update.status == .running && update.message == "1/1 smoke requests ok", "\(update)")
    }

    /// The engine's own listeners (an egress proxy here; the dev host registers the same way) are never a preview's literal
    /// port, and never answer one's request even if one were recorded.
    @Test func enginePortsRefused() async throws {
        let proxy = try EgressProxy(allow: [])
        let port = Int(proxy.port)
        #expect(EngineListeners.holds(port))
        let t = try PreviewStoreTests.T()
        let surface = try t.store.upsertPreviewSurface(companyId: t.acme.id, by: .owner,
                                                       PreviewDraft(name: "web", kind: "web", run: "npm start", url: "http://127.0.0.1:\(port)/"))
        let engines = "port \(port) is one of the engine's own; use {port} in run and url"
        #expect(PreviewStoreTests.message { _ = try PortAllocator.port(for: surface, store: t.store) } == engines)
        #expect(LsofListenProbe().ownership(port: port, group: 4242) == .foreign(engines))
        let web = try Self.live(kind: "web", port: port, run: "sleep 300")
        let started = await WebAdapter.startServer(web.context, deps: web.deps)
        await Self.stop(started, web.deps)
        #expect(started.status == .failed && started.message == engines, "\(started)")
        proxy.stop()
        #expect(!EngineListeners.holds(port), "a stopped proxy's port is dropped")
    }

    /// The decision: every listener in the group and one on `127.0.0.1` (or `*`) is own; another group's, the engine's pid,
    /// an unreadable group or a non-preview group is foreign; none (or could not tell) is not listening.
    @Test func ownershipDecision() {
        let me = getpid()
        func groups(_ pid: Int32) -> Int32? { [100: 100, 101: 100, 200: 200][pid] }
        func decide(_ l: [(pid: Int32, address: String)]?, _ g: Int32 = 100) -> PortOwnership {
            PortOwnership.decide(port: 47999, listeners: l, group: g, groupOf: groups)
        }
        #expect(decide([(100, "127.0.0.1")]) == .own)
        #expect(decide([(100, "*"), (101, "[::1]")]) == .own)
        #expect(decide([(100, "[::1]")]) == .notListening, "IPv4 only: a ::1-only server is not reached")
        #expect(decide(nil) == .notListening)
        #expect(decide([]) == .notListening)
        #expect(decide([(100, "127.0.0.1"), (200, "*")]) == .foreign(Self.held(47999)))
        #expect(decide([(300, "127.0.0.1")]) == .foreign(Self.held(47999)), "a pid whose group cannot be read")
        #expect(decide([(me, "127.0.0.1")], me) == .foreign(Self.held(47999)), "the engine's own group")
        #expect(decide([(100, "127.0.0.1")], 1) == .foreign(Self.held(47999)))
        #expect(LsofListenProbe.parseListeners("p100\nf3\nn127.0.0.1:47999\np200\nf4\nn*:47999\nn[::1]:47999\n")?.map { "\($0.pid) \($0.address)" }
                == ["100 127.0.0.1", "200 *", "200 [::1]"])
        #expect(LsofListenProbe.parseListeners("n127.0.0.1:47999\n") == nil, "a name before any pid")
    }
}
