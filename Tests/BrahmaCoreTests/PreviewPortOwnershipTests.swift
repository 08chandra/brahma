import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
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
    static let wildcard = "listens on *; bind to 127.0.0.1 (the engine sets HOST and PORT)"
    static let daemonized = "the server left the preview's process group; run it in the foreground"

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

    /// The model gateway's loopback port is one of the engine's own listeners too (follow-up to Ruling S9-R1): a preview
    /// naming it is refused, and the port is dropped once the gateway stops.
    @Test func gatewayPortRefused() async throws {
        let h = GatewayHarness()
        let port = Int(try h.server.start())
        #expect(EngineListeners.holds(port))
        let t = try PreviewStoreTests.T()
        let surface = try t.store.upsertPreviewSurface(companyId: t.acme.id, by: .owner,
                                                       PreviewDraft(name: "web", kind: "web", run: "npm start", url: "http://127.0.0.1:\(port)/"))
        let engines = "port \(port) is one of the engine's own; use {port} in run and url"
        #expect(PreviewStoreTests.message { _ = try PortAllocator.port(for: surface, store: t.store) } == engines)
        h.server.stop()
        #expect(!EngineListeners.holds(port), "a stopped gateway's port is dropped")
        h.server.stop()
        #expect(!EngineListeners.holds(port), "a second stop drops nothing more")
    }

    /// The decision: every listener in the group and one on exactly `127.0.0.1` (none on `*`) is own; another group's, the engine's pid,
    /// an unreadable group or a non-preview group is foreign; none (or could not tell) is not listening.
    @Test func ownershipDecision() {
        let me = getpid()
        func groups(_ pid: Int32) -> Int32? { [100: 100, 101: 100, 200: 200][pid] }
        func decide(_ l: [(pid: Int32, address: String)]?, _ g: Int32 = 100) -> PortOwnership {
            PortOwnership.decide(port: 47999, listeners: l, group: g, groupOf: groups)
        }
        #expect(decide([(100, "127.0.0.1")]) == .own)
        // S9 fix round 2 (m-a): lsof prints `*` for a v6-only wildcard too, so `*` never counts as accepting 127.0.0.1; an
        // own-group `*` listener fails at once with the bind message, and `own` needs exactly 127.0.0.1.
        #expect(decide([(100, "*"), (101, "[::1]")]) == .foreign(Self.wildcard))
        #expect(decide([(100, "*")]) == .foreign(Self.wildcard))
        #expect(decide([(100, "127.0.0.1"), (101, "*")]) == .foreign(Self.wildcard))
        #expect(decide([(100, "127.0.0.1"), (101, "[::1]")]) == .own)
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

    /// S9 fix round 2 (m-a), live: an own server bound to the wildcard fails its start at once with the bind message, no
    /// request sent (before: `*` counted as accepting 127.0.0.1 and the readiness GET went out).
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no python3"))
    func ownWildcardListenerFailsAtOnce() async throws {
        let port = try PortAllocator.allocate(excluding: [])
        let web = try Self.live(kind: "web", port: port, run: "exec /usr/bin/python3 -m http.server --bind 0.0.0.0 \(port)")
        let started = await WebAdapter.startServer(web.context, deps: web.deps)
        await Self.stop(started, web.deps)
        #expect(started.status == .failed && started.message == Self.wildcard, "\(started)")
        #expect(web.deps.processes.count == 0)
    }

    /// S9 fix round 2 (m-b): a demo sends only to the group of a pid still started at its recorded `pidStart` (the proof a
    /// stop uses), never to a recorded pid alone, which may since have been reused.
    @Test func demoNeedsTheRecordedStart() async throws {
        let leader = try TestLeader.start()
        defer { Task { await leader.stop() } }
        let start = try #require(leader.start)
        let w = try WebAdapterTests.setup()
        let api = try BackendAdapterTests.setup(smoke: [SmokeRequest(method: "GET", path: "/health")], http: FakeHTTPProbe([FakeHTTPProbe.ok()]))
        func state(_ pidStart: Double?) -> PreviewState {
            PreviewState(surfaceId: "s1", companyId: "c1", status: .running, resolvedURL: "http://127.0.0.1:47100/", pid: leader.pid,
                         updatedAt: Date(), pidStart: pidStart)
        }
        for unproven in [nil, start + 1] {
            let web = await WebAdapter(deps: w.deps).demo(w.context, state: state(unproven))
            #expect(!web.ok && web.line.hasPrefix("web: refused: "), "\(web)")
            let backend = await api.adapter.demo(api.context, state: state(unproven))
            #expect(!backend.ok && backend.line == "api: 0/1 smoke requests ok", "\(backend)")
        }
        #expect(w.http.requests.isEmpty && api.http.requests.isEmpty, "a request went to an unproven group")
        #expect(await WebAdapter(deps: w.deps).demo(w.context, state: state(start)) == DemoCapture(ok: true, line: "web: HTTP 200"))
        #expect(await api.adapter.demo(api.context, state: state(start)) == DemoCapture(ok: true, line: "api: 1/1 smoke requests ok"))
    }

    /// S9 fix round 2: a server that left the preview's group (it daemonized: a new session, still a descendant of the
    /// leader, or holding the run's sandbox) is told to run in the foreground, not to use {port}; it gets no request.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no python3"))
    func daemonizedServerIsToldToStayInTheForeground() async throws {
        let port = try PortAllocator.allocate(excluding: [])
        let dir = try tempDir()
        let pidFile = dir.appending(path: "daemon.pid")
        let script = "import os,http.server as h; os.setsid(); open('\(pidFile.path)','w').write(str(os.getpid())); "
            + "h.HTTPServer(('127.0.0.1',\(port)),h.SimpleHTTPRequestHandler).serve_forever()"
        let web = try Self.live(kind: "web", port: port, run: "/usr/bin/python3 -c \"\(script)\" & exec sleep 300")
        let started = await WebAdapter.startServer(web.context, deps: web.deps)
        await Self.stop(started, web.deps)
        if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(text) { kill(pid, SIGKILL) }
        #expect(started.status == .failed && started.message == Self.daemonized, "\(started)")
        // Pure: a listener of another group that left this one is told so; any other is held elsewhere.
        func groups(_ pid: Int32) -> Int32? { [100: 100, 300: 300, 400: 400][pid] }
        #expect(PortOwnership.decide(port: 47999, listeners: [(300, "127.0.0.1")], group: 100, groupOf: groups, leftGroup: { $0 == 300 })
                == .foreign(Self.daemonized))
        #expect(PortOwnership.decide(port: 47999, listeners: [(400, "127.0.0.1")], group: 100, groupOf: groups, leftGroup: { $0 == 300 })
                == .foreign(Self.held(47999)))
        #expect(PortOwnership.decide(port: 47999, listeners: [(getpid(), "127.0.0.1")], group: 100, groupOf: groups, leftGroup: { _ in true })
                == .foreign(Self.held(47999)), "the engine itself never counts as the run's")
    }

    /// S9 fix round 2, live under the real Seatbelt runner and the real preview policy: an own listener's process group is
    /// the preview process's pid (the leader `PortOwnership` is asked about), so the real probe answers `own`.
    @Test(.enabled(if: Toolchain.seatbeltAvailable && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no sandbox-exec or python3"))
    func ownListenerGroupIsThePreviewPidUnderSeatbelt() async throws {
        let home = try Scratch.homeDir().resolvedForSandbox
        let run = home.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let ws = home.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let layout = EngineLayout(workspace: ws)
        _ = try EngineFiles.directory(workspace: ws, ".brahma/preview/logs")
        let port = try PortAllocator.allocate(excluding: [])
        let company = Company(id: "c1", name: "Acme", slug: "acme", goal: "g", workspacePath: ws.path, status: .running,
                              usageMode: .low, priorityWeight: 1, createdAt: Date())
        let policy = try #require(PreviewPolicy.server(layout, run: run, company: company, port: port))
        let realHome = FileManager.default.homeDirectoryForCurrentUser.resolvedForSandbox  // raw-temp-api: read-only, the home the policy denies
        let baseline = SandboxBaseline.current(paths: BrahmaPaths(home: realHome.appending(path: "Library/Application Support/Brahma"),
                                                                  workspaces: realHome.appending(path: "Brahma")),
                                               otherWorkspaces: [], backupTargets: [])
        let proxies = EgressProxyPool()
        let runner = SeatbeltRunner(baseline: { baseline }, proxies: proxies)
        let env = PreviewContext.environment(base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"], port: port)
        let process = try runner.spawn(command: "/usr/bin/python3 -m http.server --bind 127.0.0.1 \(port)", cwd: run, environment: env,
                                       logURL: layout.previewLog(name: "web"), policy: policy)
        let probe = LsofListenProbe()
        var ownership = PortOwnership.notListening
        let deadline = AwakeTime.deadline(after: .seconds(30))
        while ownership == .notListening, AwakeTime.now < deadline, process.isAlive() {
            try await Task.sleep(for: .milliseconds(200))
            ownership = probe.ownership(port: port, group: process.pid)
        }
        // Each listener's group, read while the server still runs.
        let listeners = (LsofListenProbe.parseListeners(Self.lsof(port)) ?? []).map { (pid: $0.pid, address: $0.address, pgid: ProcessTable.entry($0.pid)?.pgid) }
        await process.terminate(grace: .seconds(2))
        await proxies.stopAll()
        #expect(ownership == .own, "\(ownership) log: \(PreviewLog.tail(layout, name: "web", lines: 20))")
        #expect(!listeners.isEmpty && listeners.allSatisfy { $0.pgid == process.pid },
                "listeners \(listeners.map { "\($0.pid)@\($0.address) pgid \(String(describing: $0.pgid))" }), preview pid \(process.pid)")
    }

    /// `lsof -nP -iTCP:<port> -sTCP:LISTEN -Fpn`'s output (empty when it cannot run).
    static func lsof(_ port: Int) -> String {
        let result = GroupExec.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpn"],
                                   environment: ChildEnvironment.make(base: ProcessInfo.processInfo.environment),
                                   output: .capture(cap: 65_536, stderr: false), timeout: 5)
        return String(decoding: result.output, as: UTF8.self)
    }
}
