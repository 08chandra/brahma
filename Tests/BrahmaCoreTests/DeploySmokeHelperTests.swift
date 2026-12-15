import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S9b (spec §6.4.4; B12): a deployed site's smoke goes through the helper, one call per round: `httpsProbe` (the
/// system curl with a fixed argv, through the egress proxy for exactly the site's host) for an https site, `loopbackHTTP` for
/// the engine's own dev host; any other base is refused before a helper starts.
@Suite(.scratch, .serialized) struct DeploySmokeHelperTests {
    final class Seen<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []
        func add(_ item: T) { lock.withLock { items.append(item) } }
        var all: [T] { lock.withLock { items } }
    }

    @Test func routeRefusesOtherBases() {
        for raw in ["http://example.com", "https://10.0.0.1", "https://[::1]", "file:///", "https://user@lumen.pages.dev",
                    "https://lumen.pages.dev:8443", "http://127.0.0.1:1", "ftp://lumen.pages.dev", "https://localhost"] {
            guard let url = URL(string: raw) else { continue }
            guard case .deny(let why) = SmokeTransport.route(base: url) else { Issue.record("\(raw) was routed"); continue }
            #expect(why == SmokeTransport.refusal)
        }
        guard case .allow(let t, _) = SmokeTransport.route(base: URL(string: "https://Lumen.Pages.dev/app/")!) else { Issue.record("https refused"); return }
        #expect(t == .https(host: "lumen.pages.dev"))
    }

    /// The dev host's base (`http://127.0.0.1:<port>` while a dev host listens there) goes to `loopbackHTTP` on that port:
    /// one call per round, no `httpsProbe`.
    @Test func devHostUsesLoopback() async throws {
        let dir = try tempDir()
        let server = try DevHostServer(base: dir)
        let port = UInt16(server.port)
        let loops = Seen<LoopbackHTTPArgs>(), probes = Seen<HTTPSProbeArgs>()
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "<title>Lumen</title>")])
        let via = try SmokeHelper.test(http: http, onHTTPS: { probes.add($0) }, onLoopback: { loops.add($0) })
        for host in ["127.0.0.1", "localhost"] {
            let base = URL(string: "http://\(host):\(port)/")!
            guard case .allow(let transport, _) = SmokeTransport.route(base: base) else { Issue.record("\(base) refused"); continue }
            #expect(transport == .devHost(port: port))
            let (ok, results) = await DeploySmoke.run(base: base, requests: [SmokeRequest(method: "GET", path: "/"), SmokeRequest(method: "GET", path: "/a")],
                                                      expectText: "Lumen", transport: transport, via: via, sleep: { _ in })
            #expect(ok, "\(results)")
        }
        #expect(loops.all.count == 2 && loops.all.allSatisfy { $0.port == port && $0.requests.count == 2 }, "\(loops.all)")
        #expect(probes.all.isEmpty)
        server.stop()
        guard case .deny = SmokeTransport.route(base: URL(string: "http://127.0.0.1:\(port)/")!) else {
            Issue.record("a stopped dev host's port is still routed"); return
        }
    }

    /// One round is ONE `httpsProbe` call with every request of the round, for exactly the site's host, the engine's curl and
    /// the egress proxy's port.
    @Test func smokeGoesThroughHelperOncePerRound() async throws {
        let probes = Seen<HTTPSProbeArgs>()
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200), FakeHTTPProbe.ok(200), FakeHTTPProbe.ok(201)])
        let via = try SmokeHelper.test(http: http, onHTTPS: { probes.add($0) })
        let requests = [SmokeRequest(method: "GET", path: "/"), SmokeRequest(method: "GET", path: "/health"),
                        SmokeRequest(method: "POST", path: "/api?x=1", body: "{}", expectStatus: 201)]
        let base = URL(string: "https://lumen.pages.dev/app")!
        let (ok, results) = await DeploySmoke.run(base: base, requests: requests, expectText: nil, transport: .https(host: "lumen.pages.dev"),
                                                  via: via, sleep: { _ in })
        #expect(ok, "\(results)")
        #expect(probes.all.count == 1)
        let args = try #require(probes.all.first)
        #expect(args.host == "lumen.pages.dev" && args.curl == "/usr/bin/curl" && args.proxyPort == 47_998)
        #expect(args.requests.map(\.path) == ["/app/", "/app/health", "/app/api?x=1"])
        #expect(args.requests.map(\.method) == ["GET", "GET", "POST"] && args.requests[2].body == "{}")
        #expect(http.requests.map(\.url.absoluteString) == ["https://lumen.pages.dev/app/", "https://lumen.pages.dev/app/health",
                                                            "https://lumen.pages.dev/app/api?x=1"])
        #expect(http.requests[2].body == Data("{}".utf8))
    }

    /// The expected text is looked for in the first 64 KB of `/`'s body, read back from the helper's out file (the response
    /// itself keeps 4 KiB).
    @Test func expectTextReadsTheBodyFile() async throws {
        let page = String(repeating: "x", count: 20_000) + "Lumen" + String(repeating: "y", count: 70_000)
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: page)])
        let via = try SmokeHelper.test(http: http)
        let (ok, results) = await DeploySmoke.run(base: URL(string: "https://lumen.pages.dev")!, requests: [], expectText: "Lumen",
                                                  transport: .https(host: "lumen.pages.dev"), via: via, sleep: { _ in })
        #expect(ok, "\(results)")
        #expect(results.first?.bodyPrefix.count == SmokeRequest.bodyKept)
        let late = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: String(repeating: "x", count: 70_000) + "Lumen")])
        let (lateOK, _) = await DeploySmoke.run(base: URL(string: "https://lumen.pages.dev")!, requests: [], expectText: "Lumen",
                                                transport: .https(host: "lumen.pages.dev"), via: try SmokeHelper.test(http: late), sleep: { _ in })
        #expect(!lateOK, "the text past the first 64 KB is not looked at")
    }

    /// The argv the op builds is exactly spec §6.4.4's: https only, no redirect, the proxy, no `.curlrc`, no URL globbing
    /// (S9b fix round 1), the body from the call dir with a fixed JSON content type, the head into `out/`, the body on
    /// stdout (the runner keeps its first 64 KiB, so no `--max-filesize`, S9b-R2), and `HEAD` as `--head` (a `-X HEAD`
    /// waits for a body).
    @Test func curlArgvIsFixed() {
        let args = HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 51_000, host: "lumen.pages.dev",
                                  requests: [LoopbackRequest(method: "GET", path: "/", timeoutMs: 10_000),
                                             LoopbackRequest(method: "POST", path: "/api?x=1", body: "{}", timeoutMs: 10_000),
                                             LoopbackRequest(method: "HEAD", path: "/h[1-2]", timeoutMs: 10_000)])
        #expect(HTTPSProbeOp.argv(args, request: args.requests[0], index: 0, callDir: "/c")
                == ["-q", "-sS", "--globoff", "--proto", "=https", "--max-redirs", "0", "--max-time", "10",
                    "--proxy", "http://127.0.0.1:51000", "--noproxy", "", "-X", "GET",
                    "-D", "/c/out/headers-0", "https://lumen.pages.dev/"])
        let post = HTTPSProbeOp.argv(args, request: args.requests[1], index: 1, callDir: "/c")
        #expect(post.first == "-q" && post.contains("--data-binary") && post[post.firstIndex(of: "--data-binary")! + 1] == "@/c/body-1")
        #expect(post.last == "https://lumen.pages.dev/api?x=1")
        // A body is sent as JSON (curl's `--data-binary` alone says form-urlencoded); a request with none sends no type.
        let typed = post.indices.filter { post[$0] == "-H" }.map { post[$0 + 1] }
        #expect(typed == ["Content-Type: application/json"], "\(post)")
        #expect(!HTTPSProbeOp.argv(args, request: args.requests[0], index: 0, callDir: "/c").contains("-H"))
        // HEAD is `--head`, never `-X HEAD`.
        let head = HTTPSProbeOp.argv(args, request: args.requests[2], index: 2, callDir: "/c")
        #expect(head.contains("--head") && !head.contains("-X") && !head.contains("HEAD"), "\(head)")
        for argv in [post, head] {
            #expect(argv.contains("--globoff") && !argv.contains("--max-filesize") && !argv.contains("-o"), "\(argv)")
        }
        // The args refuse another curl, an IP or wildcard host, port 0.
        for bad in [HTTPSProbeArgs(curl: "/opt/homebrew/bin/curl", proxyPort: 1, host: "a.dev", requests: args.requests),
                    HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 1, host: "10.0.0.1", requests: args.requests),
                    HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 1, host: "*.a.dev", requests: args.requests),
                    HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 0, host: "a.dev", requests: args.requests),
                    HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 1, host: "a.dev", requests: [])] {
            #expect(bad.problem != nil, "\(bad)")
        }
        #expect(args.problem == nil)
    }

    /// S9b-R2: a page over 64 KiB that says its length (`Content-Length`) is still searched in its first 64 KiB: the real
    /// curl with the op's own argv (only https, the proxy and the host swapped for a local dev host), through the op.
    @Test func bigPageWithLengthKeepsItsFirst64KiB() throws {
        let dir = try tempDir()
        try FileManager.default.createDirectory(at: dir.appending(path: "R-1"), withIntermediateDirectories: true)
        let page = Data((String(repeating: "x", count: 20_000) + "Lumen" + String(repeating: "y", count: 100_000)).utf8)
        try page.write(to: dir.appending(path: "R-1/index.html"))
        let server = try DevHostServer(base: dir)
        defer { server.stop() }
        server.serve(folder: "R-1")
        let (result, files, call) = try Self.runLocal(port: server.port, [LoopbackRequest(method: "GET", path: "/", timeoutMs: 10_000),
                                                                          LoopbackRequest(method: "HEAD", path: "/", timeoutMs: 5_000)])
        let responses = try #require(result.responses.count == 2 ? result.responses : nil, "\(result)")
        #expect(responses[0].status == 200 && responses[0].error == nil, "\(responses[0])")
        let file = try #require(files.first { $0.name == HTTPSProbeOp.bodyFile(0) }, "\(files)")
        let body = try #require(FileManager.default.contents(atPath: call.appending(path: "out/\(file.name)").path))
        #expect(body == page.prefix(HTTPSProbeOp.bodyBytes) && file.size == HTTPSProbeOp.bodyBytes)
        #expect(String(decoding: body, as: UTF8.self).contains("Lumen"))
        // HEAD answers at once (`--head`; `-X HEAD` would wait for the body the length promises, then fail).
        #expect(responses[1].status == 200 && responses[1].error == nil && responses[1].millis < 4_000, "\(responses[1])")
    }

    /// S9b-R2: the live runner keeps the first 64 KiB of a body that goes on and stops its curl there (no waiting for the
    /// rest, nor for its timeout).
    @Test func liveRunnerStopsPastTheCap() throws {
        let call = try tempDir()
        let started = Date()
        let ran = HTTPSProbeOp.live("/bin/sh", ["-c", "head -c 300000 /dev/zero; sleep 30"], [:], call.path)
        #expect(Date().timeIntervalSince(started) < 8, "the runner waited for the rest")
        #expect(ran.cut && ran.body.count == HTTPSProbeOp.bodyBytes, "\(ran.status) \(ran.body.count)")
        let small = HTTPSProbeOp.live("/bin/sh", ["-c", "printf abc"], [:], call.path)
        #expect(small == HTTPSProbeOp.Ran(status: 0, body: Data("abc".utf8), cut: false, millis: small.millis))
    }

    /// S9b fix round 1: the op's wall time covers its worst round (every request at its curl's longest run) with margin.
    @Test func wallCoversTheWorstRound() {
        let wall = HelperLimits.forOp(.httpsProbe).wall
        let worst = HTTPSProbeOp.requestWorstCase * HelperLimits.LoopbackHTTP.maxRequests
        #expect(wall >= worst + .seconds(20), "\(wall) vs \(worst)")
        #expect(HTTPSProbeOp.requestWorstCase >= HelperLimits.LoopbackHTTP.requestTimeout + .seconds(2))
    }

    /// Runs `requests` through `HTTPSProbeOp.run` with the real curl against `127.0.0.1:<port>` over http (the op's argv
    /// with `=https`, the proxy and the host swapped), in a fresh call dir.
    static func runLocal(port: Int, _ requests: [LoopbackRequest]) throws -> (HTTPSProbeResult, [HelperOutFile], URL) {
        let call = try tempDir()
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        let args = HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 1, host: "lumen.pages.dev", requests: requests)
        let site = "https://lumen.pages.dev"
        let (result, files) = HTTPSProbeOp.run(args, callDir: call.path) { curl, argv, env, dir in
            var local: [String] = []
            var i = 0
            while i < argv.count {
                let a = argv[i]
                if a == "--proxy" { i += 2; continue }
                local.append(a == "=https" ? "=http" : a.hasPrefix(site) ? "http://127.0.0.1:\(port)" + a.dropFirst(site.count) : a)
                i += 1
            }
            return HTTPSProbeOp.live(curl, local, env, dir)
        }
        guard case .ok(let value) = result else { throw HelperClientTests.HelperTestError("refused: \(result)") }
        return (value, files, call)
    }

    /// A helper that cannot run fails every request of the round, never an ok; the release does not advance.
    @Test func failingTransportFailsRelease() async throws {
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200)])
        let via = SmokeHelper(helper: .unavailable("helper down"), subjects: try SmokeHelper.test(http: http).subjects)
        let (ok, results) = await DeploySmoke.run(base: URL(string: "https://lumen.pages.dev")!, requests: [SmokeRequest(method: "GET", path: "/")],
                                                  expectText: nil, transport: .https(host: "lumen.pages.dev"), via: via, sleep: { _ in })
        #expect(!ok)
        #expect(results.count == 1 && results.allSatisfy { !$0.ok && $0.status == nil && $0.error?.hasPrefix("unavailable (helper: ") == true }, "\(results)")
        #expect(http.requests.isEmpty)

        let fx = try ReleaseExecutorTests.Fx(helper: .unavailable("helper down"))
        let approved = try fx.proposeAndApprove()
        await fx.advance()
        let r = try fx.reload(approved)
        #expect(r.status == .failed && r.smokeStatus == "failed", "\(r.status) \(String(describing: r.failedReason))")
        #expect(r.smokeResults.first?.error?.hasPrefix("unavailable (helper: ") == true, "\(r.smokeResults)")
        #expect(fx.http.requests.isEmpty)
    }

    /// S9b fix round 2: a HEAD carries no body (`--head` with `--data-binary` is curl's exit 2): `SmokeRequest.isValid`
    /// and the helper's `LoopbackRequest.problem` refuse one, the argv never has body args for a HEAD, and a stored HEAD
    /// with a body is sent without it.
    @Test func headCarriesNoBody() async throws {
        #expect(!SmokeRequest(method: "HEAD", path: "/", body: "{}").isValid)
        #expect(SmokeRequest(method: "HEAD", path: "/").isValid && SmokeRequest(method: "POST", path: "/", body: "{}").isValid)
        #expect(throws: (any Error).self) { try SmokeRequest.parse("HEAD / {\"a\":1}") }
        let head = LoopbackRequest(method: "HEAD", path: "/", body: "{}", timeoutMs: 10_000)
        #expect(head.problem == "a HEAD request carries no body")
        let args = HTTPSProbeArgs(curl: "/usr/bin/curl", proxyPort: 51_000, host: "lumen.pages.dev", requests: [head])
        let argv = HTTPSProbeOp.argv(args, request: head, index: 0, callDir: "/c")
        #expect(argv.contains("--head") && !argv.contains("--data-binary") && !argv.contains("-H"), "\(argv)")
        guard case .refused = HTTPSProbeOp.run(args, callDir: "/nonexistent").0 else { Issue.record("a HEAD with a body ran"); return }
        let probes = Seen<HTTPSProbeArgs>()
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200)])
        let (ok, results) = await DeploySmoke.run(base: URL(string: "https://lumen.pages.dev")!, requests: [SmokeRequest(method: "HEAD", path: "/", body: "{}")],
                                                  expectText: nil, transport: .https(host: "lumen.pages.dev"),
                                                  via: try SmokeHelper.test(http: http, onHTTPS: { probes.add($0) }), sleep: { _ in })
        #expect(ok, "\(results)")
        #expect(probes.all.first?.requests.first?.body == nil && http.requests.first?.body == nil)
    }

    /// S9b fix round 2: a long non-ASCII `Content-Type` is kept to at most `headerValueBytes` UTF-8 bytes (the result
    /// decoder's cap), so the round still decodes and passes.
    @Test func longNonASCIIContentTypeFitsTheDecoder() async throws {
        let long = "text/html; x=" + String(repeating: "é", count: 900)
        let head = Data("HTTP/1.1 200 OK\r\nContent-Type: \(long)\r\n\r\n".utf8)
        let kept = try #require(HTTPSProbeOp.contentType(head))
        #expect(kept.utf8.count <= HelperLimits.LoopbackHTTP.headerValueBytes, "\(kept.utf8.count)")
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "Lumen", contentType: long)])
        let (ok, results) = await DeploySmoke.run(base: URL(string: "https://lumen.pages.dev")!, requests: [], expectText: "Lumen",
                                                  transport: .https(host: "lumen.pages.dev"), via: try SmokeHelper.test(http: http), sleep: { _ in })
        #expect(ok, "\(results)")
    }

    /// S9b fix round 2: curl's exit 56 says only that receiving failed: the connection failed or the proxy refused it.
    @Test func exit56SaysConnectionOrProxy() {
        let (response, body) = HTTPSProbeOp.answer(HTTPSProbeOp.Ran(status: 56, body: Data()), headers: nil)
        #expect(body == nil && response.status == nil)
        #expect(response.error == HTTPSProbeOp.privateHostText)
        #expect(HTTPSProbeOp.privateHostText.hasPrefix("the connection failed or the egress proxy refused it"))
    }

    /// S9b fix round 2: a release whose site blackholes the smoke fails once the smoke budget is spent, with the owner's
    /// failure notice and its rollback hint (the deploy ran).
    @Test func blackholedSmokeFailsReleaseWithRollbackHint() async throws {
        let fx = try ReleaseExecutorTests.Fx(smokeBudget: .milliseconds(300))
        let approved = try fx.proposeAndApprove()
        fx.http.onSend = { _ in usleep(2_000_000) }
        let started = AwakeTime.now
        await fx.advance()
        #expect(AwakeTime.now - started < .seconds(30))
        let r = try fx.reload(approved)
        #expect(r.status == .failed && r.smokeStatus == "failed", "\(r.status) \(String(describing: r.failedReason))")
        #expect(r.failedReason?.contains(DeploySmoke.overBudget(.milliseconds(300))) == true, "\(String(describing: r.failedReason))")
        #expect(try fx.notices().contains { $0.title == "Release 0.1.0 failed" && $0.body.contains("brahma release rollback") },
                "\((try? fx.notices().map(\.body)) ?? [])")
    }

    /// S9b fix round 1: a build whose runner sweeps its run (Seatbelt) but reported no sweep is not staged (fail closed):
    /// nothing is uploaded or deployed.
    @Test func sweepingBuildWithNoReportIsNotStaged() async throws {
        let fx = try ReleaseExecutorTests.Fx()
        fx.sandbox.sweepsWithoutReport = true
        let approved = try fx.proposeAndApprove()
        await fx.advance()
        let r = try fx.reload(approved)
        #expect(r.status == .failed && r.failedReason == UploadStager.uncleanBuild, "\(r.status) \(String(describing: r.failedReason))")
        #expect(r.deployStartedAt == nil)
        #expect(!fx.sandbox.calls.contains { $0.command.contains("/node_modules/.bin/fake deploy ") })
        #expect(!FileManager.default.fileExists(atPath: try fx.upload().appending(path: "dist/index.html").path))
    }

    /// S9b fix round 1 (Ruling S9b-R1): the smoke's route and subjects are resolved before the deploy step, so a base no
    /// transport takes fails the release before anything goes live (no deploy step runs, nothing is smoked).
    @Test func smokeRouteRefusedBeforeDeploy() async throws {
        let fx = try ReleaseExecutorTests.Fx(configure: { $0.server = URL(string: "https://10.0.0.1") })
        let approved = try fx.proposeAndApprove()
        await fx.advance()
        let r = try fx.reload(approved)
        #expect(r.status == .failed && r.failedReason == SmokeTransport.refusal, "\(r.status) \(String(describing: r.failedReason))")
        #expect(r.deployStartedAt == nil, "the site was never touched")
        #expect(!fx.sandbox.calls.contains { $0.command.contains("/node_modules/.bin/fake deploy ") })
        #expect(fx.http.requests.isEmpty)
    }

    /// S9b fix round 1 (Ruling S9b-R1): a rollback whose smoke base no transport takes is refused before its steps run, so
    /// the rollback never deploys and then fails at its smoke.
    @Test func rollbackSmokeRouteRefusedBeforeSteps() async throws {
        let fx = try ReleaseExecutorTests.Fx(configure: { $0.smokesDeployURL = true })
        let r1 = try fx.proposeAndApprove()
        await fx.advance()
        #expect(try fx.reload(r1).status == .deployed)
        _ = try fx.store.setHosting(companyId: fx.company.id, by: .owner, productionURL: "https://10.0.0.1", now: fx.w.clock.now)
        _ = try fx.store.requestRollback(companyId: fx.company.id, releaseRef: r1.ref, by: .owner, now: fx.w.clock.now)
        let smoked = fx.http.requests.count
        await fx.advance()
        let back = try fx.reload(r1)
        #expect(back.rollbackStatus == .failed, "\(String(describing: back.rollbackStatus)) \(back.rollbackOutputTail ?? "")")
        #expect(!fx.sandbox.calls.contains { $0.command.contains("/node_modules/.bin/fake deploy rollback-") }, "no rollback step ran")
        #expect(fx.http.requests.count == smoked)
    }

    /// The stage runs only after the build's sweep was clean: none left, or every one killed.
    @Test func uploadStagerRequiresCleanSweep() throws {
        let base = try tempDir()
        let export = base.appending(path: "export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: export.appending(path: "dist"), withIntermediateDirectories: true)
        try Data("<title>x</title>".utf8).write(to: export.appending(path: "dist/index.html"))
        let survivor = StragglerReport(checkout: nil, result: SweepResult(killed: [], survivors: [4242], tableUnreadable: false))
        let unreadable = StragglerReport(checkout: nil, result: SweepResult(killed: [], survivors: [], tableUnreadable: true))
        for (i, report) in [survivor, unreadable].enumerated() {
            let upload = base.appending(path: "upload-\(i)", directoryHint: .isDirectory)
            #expect(throws: ReleaseError.stage("the build left processes running; output not staged")) {
                try UploadStager.stage(from: export, dirs: ["dist"], into: upload, buildSweep: report)
            }
            #expect(!FileManager.default.fileExists(atPath: upload.path), "nothing staged")
        }
        let killed = StragglerReport(checkout: nil, result: SweepResult(killed: [4242], survivors: [], tableUnreadable: false))
        for (i, report) in [killed, StragglerReport(checkout: nil, result: SweepResult()), nil].enumerated() {
            let upload = base.appending(path: "ok-\(i)", directoryHint: .isDirectory)
            try UploadStager.stage(from: export, dirs: ["dist"], into: upload, buildSweep: report)
            #expect(FileManager.default.fileExists(atPath: upload.appending(path: "dist/index.html").path))
        }
    }

    /// Live (spec §6.4.4, B12; no internet needed): the built helper under the real `.helper(.httpsProbe)` policy, with the
    /// egress proxy for `localtest.me` (which resolves to 127.0.0.1): the proxy refuses the private address, so the result is
    /// a failure with `privateHostText`, and a local server on 443 sees no request.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
          .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func privateResolutionFailsSmoke() async throws {
        let client = try Self.liveClient()
        let local = try? Self.Listener443()
        defer { local?.close() }
        let host = "localtest.me"
        let args = HTTPSProbeArgs(curl: ToolPaths.preferredCurl, proxyPort: try client.egressProxyPort(for: host), host: host,
                                  requests: [LoopbackRequest(method: "GET", path: "/", timeoutMs: 10_000)])
        let reply: HelperReply<HTTPSProbeResult> = try await client.run(.httpsProbe, args: args, principals: HelperLiveTests.engineSet,
                                                                         places: HelperTargets(), network: .fixed([host]))
        defer { reply.finish() }
        #expect(reply.result.responses.first?.status == nil && reply.result.responses.first?.error == HTTPSProbeOp.privateHostText,
                "\(reply.result)")
        #expect(local.map { $0.accepted() } ?? 0 == 0, "the local server was reached")
    }

    /// Live, `BRAHMA_LIVE=1` only (the internet): `GET https://example.com/` through the helper and the egress proxy → 200.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRAHMA_LIVE"] == "1", "BRAHMA_LIVE=1 only"),
          .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
          .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func publicHTTPS() async throws {
        let client = try Self.liveClient()
        let args = HTTPSProbeArgs(curl: ToolPaths.preferredCurl, proxyPort: try client.egressProxyPort(for: "example.com"), host: "example.com",
                                  requests: [LoopbackRequest(method: "GET", path: "/", timeoutMs: 10_000)])
        let reply: HelperReply<HTTPSProbeResult> = try await client.run(.httpsProbe, args: args, principals: HelperLiveTests.engineSet,
                                                                         places: HelperTargets(), network: .fixed(["example.com"]))
        defer { reply.finish() }
        #expect(reply.result.responses.first?.status == 200, "\(reply.result)")
    }

    /// The built helper over the live Seatbelt transport, with egress proxies.
    static func liveClient() throws -> HelperClient {
        let dataHome = try Scratch.homeDir().resolvedForSandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let verdict = HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome])
        guard case .allow = verdict else { throw HelperClientTests.HelperTestError("the built brahma-helper did not verify: \(verdict)") }
        return HelperClient.live(binary: verdict, tools: nil, home: dataHome, baseline: { SeatbeltRunnerTests.baseline(engineHomes: [dataHome]) },
                                 groups: nil, gate: { _ in .allow((), because: "test") })
    }

    /// A listener on 127.0.0.1:443 (macOS lets a user bind it), counting connections without blocking.
    final class Listener443: @unchecked Sendable {
        let fd: Int32
        init() throws {
            let s = socket(AF_INET, SOCK_STREAM, 0)
            var one: Int32 = 1
            _ = setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = UInt16(443).bigEndian
            let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard s >= 0, bound == 0, listen(s, 4) == 0 else {
                if s >= 0 { _ = Darwin.close(s) }
                throw HelperClientTests.HelperTestError("127.0.0.1:443 is not free")
            }
            _ = fcntl(s, F_SETFL, O_NONBLOCK)
            fd = s
        }
        func accepted() -> Int {
            var n = 0
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return n }
                n += 1
                _ = Darwin.close(c)
            }
        }
        func close() { _ = Darwin.close(fd) }
    }
}
