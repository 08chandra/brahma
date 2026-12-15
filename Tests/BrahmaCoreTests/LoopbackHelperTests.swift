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

/// Plan S Task S9 (spec §6.4.4; B4, B6): a preview's readiness, demo and smoke requests go through `brahma-helper`'s
/// `loopbackHTTP`, all of a start's smoke requests in ONE call, to the preview's own port only. A helper that is unavailable
/// fails every request with "unavailable (helper: …)" (never `n/n ok`); live, the helper reaches no other local service.
@Suite(.scratch) struct LoopbackHelperTests {
    /// Records the `loopbackHTTP` calls a transport saw.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [LoopbackHTTPArgs] = []
        func add(_ a: LoopbackHTTPArgs) { lock.withLock { seen.append(a) } }
        var all: [LoopbackHTTPArgs] { lock.withLock { seen } }
    }

    static let smoke = [SmokeRequest(method: "GET", path: "/health"), SmokeRequest(method: "POST", path: "/items", body: "{\"a\":1}", expectStatus: 201),
                        SmokeRequest(method: "DELETE", path: "/items/1?force=1")]

    /// The kernel's caps are the engine's: the body a smoke result keeps, and the methods.
    @Test func capsMatchTheSmokeRequest() {
        #expect(HelperLimits.LoopbackHTTP.bodyKept == SmokeRequest.bodyKept)
        #expect(LoopbackRequest.methods == SmokeRequest.methods)
        #expect(HelperLimits.LoopbackHTTP.maxRequests >= SmokeRequest.max)
    }

    @Test func smokeGoesThroughHelperOnce() async throws {
        let calls = Calls()
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(), FakeHTTPProbe.ok(200), FakeHTTPProbe.ok(201), FakeHTTPProbe.ok(204)])
        var s = try BackendAdapterTests.setup(smoke: Self.smoke, http: http)
        s = BackendAdapterTests.Setup(dir: s.dir, context: s.context, sandbox: s.sandbox, http: http,
                                      deps: .fake(sandbox: s.sandbox, http: http, onLoopback: { calls.add($0) }))
        let update = await s.adapter.start(s.context)
        #expect(update.status == .running && update.message == "3/3 smoke requests ok", "\(update)")
        // The readiness GET (one call, one request), then ONE call with the three smoke requests, all to the preview's port.
        let seen = calls.all
        #expect(seen.map(\.requests.count) == [1, 3], "\(seen)")
        #expect(seen.allSatisfy { $0.port == 47100 })
        try #require(seen.count == 2)
        #expect(seen[1].requests.map(\.method) == ["GET", "POST", "DELETE"])
        #expect(seen[1].requests.map(\.path) == ["/health", "/items", "/items/1?force=1"])
        #expect(seen[1].requests[1].body == "{\"a\":1}")
        #expect(seen[1].requests.allSatisfy { $0.timeoutMs == 10_000 })
        // The demo: one more call, again all three.
        http.answer([FakeHTTPProbe.ok(201), FakeHTTPProbe.ok(204)])   // after the last start answer (204, repeated): 204, 201, 204
        let demo = await s.adapter.demo(s.context, state: BackendAdapterTests.running(update))
        #expect(demo.ok, "\(demo)")
        #expect(calls.all.map(\.requests.count) == [1, 3, 3])
        await s.stop(update)
    }

    /// A transport that answers its first `answered` calls (in process) and then fails every call with `error`.
    struct FailingTransport: HelperTransport {
        let inner: InProcessHelperTransport
        let answered: Int
        let error: HelperError
        let count = Counter()

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
        }

        var helperDirectory: URL { inner.helperDirectory }
        func policyBaseline() -> SandboxBaseline { inner.policyBaseline() }
        func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
            if count.next() > answered { throw error }
            return try await inner.call(op, args: args, git: git, policy: policy, callDir: callDir, limits: limits)
        }
    }

    static func failingDeps(_ sandbox: FakeSandbox, http: FakeHTTPProbe, answered: Int, error: HelperError) -> PreviewDependencies {
        var inner = InProcessHelperTransport(helperDirectory: URL(fileURLWithPath: "/usr/bin", isDirectory: false))
        inner.loopback = { request, port in http.loopback(request, port: port) }
        inner.baselineProvider = {
            SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [], darwinUserTemp: nil,
                            darwinUserCache: nil, companyWorkspaces: TestCompanyWorkspaces.shared.all)
        }
        let helper = HelperClient(transport: FailingTransport(inner: inner, answered: answered, error: error), home: fakePreviewHelperHome,
                                  pool: HelperPool(), gate: { _ in .allow((), because: "test") })
        return PreviewDependencies(sandbox: sandbox, helper: helper, listen: FakeListenProbe(), processes: SpawnedProcesses(), unsandboxed: FakeSandbox())
    }

    /// The helper is unavailable after the readiness GET: every smoke request fails with "unavailable (helper: …)", and the
    /// message is `0/3`, never `3/3`. With no subjects for the start, the readiness itself is unavailable and the server is
    /// stopped; a demo whose helper is down says so.
    @Test func failingTransportFailsSmoke() async throws {
        let http = FakeHTTPProbe([FakeHTTPProbe.ok()])
        var s = try BackendAdapterTests.setup(smoke: Self.smoke, http: http)
        s = BackendAdapterTests.Setup(dir: s.dir, context: s.context, sandbox: s.sandbox, http: http,
                                      deps: Self.failingDeps(s.sandbox, http: http, answered: 1, error: .unavailable("helper down")))
        let update = await s.adapter.start(s.context)
        await s.stop(update)
        #expect(update.status == .running && update.message == "0/3 smoke requests ok", "\(update)")
        #expect(update.smokeResults.count == 3)
        #expect(update.smokeResults.allSatisfy { !$0.ok && $0.status == nil && $0.error == "unavailable (helper: helper down)" }, "\(update.smokeResults)")
        let demo = await s.adapter.demo(s.context, state: BackendAdapterTests.running(update))
        #expect(!demo.ok && demo.line == "api: 0/3 smoke requests ok", "\(demo)")
        // A web demo whose helper is down.
        let leader = try TestLeader.start()
        defer { Task { await leader.stop() } }
        let web = await WebAdapter(deps: s.deps).demo(s.context, state: PreviewState(surfaceId: "s1", companyId: "c1", status: .running,
                                                                                    resolvedURL: "http://127.0.0.1:47100/", pid: leader.pid,
                                                                                    updatedAt: Date(), pidStart: leader.start))
        #expect(web == DemoCapture(ok: false, line: "api: unavailable (helper: helper down)"))
        // S9-R1: no process recorded, so its port cannot be proved its own: refused, nothing sent.
        let unknown = await WebAdapter(deps: s.deps).demo(s.context, state: PreviewState(surfaceId: "s1", companyId: "c1", status: .running,
                                                                                        resolvedURL: "http://127.0.0.1:47100/", updatedAt: Date()))
        #expect(unknown == DemoCapture(ok: false, line: "api: refused: the preview's process is not known, so its port cannot be checked"))

        // Refused or failed from the first call: the readiness GET ends the start, unavailable, its server stopped.
        for error in [HelperError.unavailable("helper down"), .refused(HelperRefusal(code: HelperRefusal.policy, detail: "no")), .failed("bad")] {
            let w = try WebAdapterTests.setup()
            let deps = Self.failingDeps(w.sandbox, http: w.http, answered: 0, error: error)
            let started = await WebAdapter.startServer(w.context, deps: deps)
            #expect(started.status == .unavailable && started.message == error.description && started.process == nil, "\(started)")
            #expect(deps.processes.count == 0)
        }
        // No subjects resolved for the start: unavailable at the first readiness GET.
        var bare = try WebAdapterTests.setup()
        var context = bare.context
        context.helperSubjects = nil
        bare = WebAdapterTests.Setup(dir: bare.dir, context: context, sandbox: bare.sandbox, http: bare.http, listen: bare.listen, deps: bare.deps)
        let none = await WebAdapter.startServer(bare.context, deps: bare.deps)
        #expect(none.status == .unavailable && none.message?.hasPrefix("unavailable (helper: ") == true, "\(none)")
        #expect(bare.http.requests.isEmpty)
    }

    /// Live (spec §6.4.4: SSRF to any other local service is impossible at the kernel level): the built helper under the real
    /// `.helper(.loopbackHTTP)` policy gets an answer from the preview's port, while a second local server on another port
    /// gets no connection, even when the request names that port (the policy's `.loopbackConnect` is the preview's).
    @Test(.serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
          .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func otherLocalServiceUnreachable() async throws {
        let scratch = try Scratch.homeDir().resolvedForSandbox
        let dataHome = scratch.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let client = try HelperLiveTests.live(dataHome)
        let preview = try Server(), other = try Server()
        defer { preview.stop(); other.stop() }
        let get = [LoopbackRequest(method: "GET", path: "/health", timeoutMs: 3000)]
        let ok: HelperReply<LoopbackHTTPResult> = try await client.run(.loopbackHTTP, args: LoopbackHTTPArgs(port: preview.port, requests: get),
                                                                        principals: HelperLiveTests.engineSet, places: HelperTargets(),
                                                                        network: .loopback(preview.port))
        #expect(ok.result.responses.map(\.status) == [200], "\(ok.result)")
        ok.finish()
        let denied: HelperReply<LoopbackHTTPResult> = try await client.run(.loopbackHTTP, args: LoopbackHTTPArgs(port: other.port, requests: get),
                                                                            principals: HelperLiveTests.engineSet, places: HelperTargets(),
                                                                            network: .loopback(preview.port))
        #expect(denied.result.responses.first?.status == nil && denied.result.responses.first?.error != nil, "\(denied.result)")
        denied.finish()
        #expect(other.connections == 0, "the other local service was reached")
        #expect(preview.connections == 1)
    }

    /// A loopback server answering every connection `200 ok`, counting them.
    final class Server: @unchecked Sendable {
        let fd: Int32
        let port: UInt16
        private let lock = NSLock()
        private var count = 0

        init() throws {
            let listener = try HelperLiveTests.Listener()
            fd = listener.fd
            port = listener.port
            Thread { [self] in self.serve() }.start()
        }

        var connections: Int { lock.withLock { count } }

        private func serve() {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                lock.withLock { count += 1 }
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = recv(c, &buffer, buffer.count, 0)
                let answer = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
                _ = answer.withUnsafeBytes { send(c, $0.baseAddress, $0.count, 0) }
                _ = Darwin.close(c)
            }
        }

        func stop() {
            shutdown(fd, Int32(SHUT_RDWR))
            _ = Darwin.close(fd)
        }
    }
}
