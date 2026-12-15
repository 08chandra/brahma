import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// An `HTTPProbing` that answers from a script (one response per call, the last one repeated) and records every request.
final class FakeHTTPProbe: HTTPProbing, @unchecked Sendable {
    typealias Response = (status: Int?, contentType: String?, body: Data, error: String?)
    struct Request: Equatable, Sendable { var method: String; var url: URL; var body: Data? }

    private let lock = NSLock()
    private var responses: [Response]
    private var recorded: [Request] = []

    /// No response yet: every call is a connection error ("connection refused") until `responses` are given.
    init(_ responses: [Response] = []) { self.responses = responses }

    static func ok(_ status: Int = 200, body: String = "", contentType: String? = "text/html") -> Response {
        (status, contentType, Data(body.utf8), nil)
    }
    static let refused: Response = (nil, nil, Data(), "connection refused")

    /// Called with every request before it is answered (a test acts at that moment, e.g. the owner's stop mid-smoke).
    var onSend: (@Sendable (Request) -> Void)?

    var requests: [Request] { lock.withLock { recorded } }
    func answer(_ more: [Response]) { lock.withLock { responses.append(contentsOf: more) } }

    func send(method: String, url: URL, body: Data?, timeout: Duration) async -> Response {
        respond(method: method, url: url, body: body)
    }

    func respond(method: String, url: URL, body: Data?) -> Response {
        onSend?(Request(method: method, url: url, body: body))
        return lock.withLock {
            recorded.append(Request(method: method, url: url, body: body))
            guard !responses.isEmpty else { return Self.refused }
            return responses.count == 1 ? responses[0] : responses.removeFirst()
        }
    }

    /// Plan S Task S9b: the in-process helper's `httpsProbe` curl (`InProcessHelperTransport.curl`): reads the method (`-X`,
    /// or `--head`), the body file, the header out file and the URL from curl's fixed argv, answers from this script as curl
    /// would (`-D` head, the body on stdout: the whole body, which the op cuts at 64 KiB), and records the request (its URL
    /// as curl was given it). No answer is curl's exit 7 (could not connect).
    var curl: HTTPSProbeOp.Runner {
        { [self] _, arguments, _, _ in
            func value(_ flag: String) -> String? { arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }
            guard let method = value("-X") ?? (arguments.contains("--head") ? "HEAD" : nil), let headers = value("-D"),
                  let last = arguments.last, let url = URL(string: last) else { return HTTPSProbeOp.Ran(status: 2, body: Data()) }
            let body = value("--data-binary").flatMap { FileManager.default.contents(atPath: String($0.dropFirst())) }
            let answer = respond(method: method, url: url, body: body)
            guard let status = answer.status else { return HTTPSProbeOp.Ran(status: 7, body: Data(), millis: 1) }
            let head = "HTTP/1.1 \(status) X\r\n" + (answer.contentType.map { "Content-Type: \($0)\r\n" } ?? "") + "\r\n"
            FileManager.default.createFile(atPath: headers, contents: Data(head.utf8))
            return HTTPSProbeOp.Ran(status: 0, body: answer.body, millis: 10)
        }
    }

    /// Plan S Task S9: the in-process helper's `loopbackHTTP` sender (`InProcessHelperTransport.loopback`), answering from this
    /// script as the helper's `LoopbackHTTP.send` would: the request recorded with its URL on `127.0.0.1:<port>`, at most
    /// `bodyKept` bytes of the body kept (`LoopbackHTTP.kept`).
    func loopback(_ request: LoopbackRequest, port: UInt16) -> LoopbackResponse {
        let url = URL(string: "http://127.0.0.1:\(port)\(request.path)")!
        let answer = respond(method: request.method, url: url, body: request.body.map { Data($0.utf8) })
        return LoopbackResponse(status: answer.status, contentType: answer.contentType,
                                bodyPrefix: LoopbackHTTP.kept(answer.body.prefix(HelperLimits.LoopbackHTTP.bodyRead)), millis: 0, error: answer.error)
    }
}

/// Plan S Task S9 (Ruling S8-R4): the company workspaces the fake previews' helper baseline lists, so a reach built in a
/// test company's workspace is accepted (the engine's baseline lists every company's). Tests add theirs (`World.company`,
/// `PreviewContext.withTestSubjects`).
final class TestCompanyWorkspaces: @unchecked Sendable {
    static let shared = TestCompanyWorkspaces()
    private let lock = NSLock()
    private var urls: [URL] = []
    private var ids: [String: URL] = [:]

    /// `url`, and the company it is `id`'s (a reach given to a helper call must still be its company's own).
    func add(_ url: URL, id: String? = nil) {
        let resolved = URL(fileURLWithPath: SandboxPath.resolve(url.path), isDirectory: false)
        lock.withLock {
            if !urls.contains(resolved) { urls.append(resolved) }
            if let id { ids[id] = resolved }
        }
    }
    var all: [URL] { lock.withLock { urls } }
    var byId: [String: URL] { lock.withLock { ids } }
}

/// Where the fake previews' in-process helper makes its call dirs (removed with the test run's scratch root).
let fakePreviewHelperHome: URL = {
    let url = Scratch.root.appending(path: "preview-helper", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return URL(fileURLWithPath: SandboxPath.resolve(url.path), isDirectory: false)
}()

extension HelperClient {
    /// The fake previews' helper (Plan S Task S9): the real op code in process (`InProcessHelperTransport`), its loopback
    /// requests answered by `http`, its baseline listing the test companies' workspaces.
    /// `http` nil: the real `LoopbackHTTP.send` (a real socket to the preview's port).
    static func fakePreviews(http: FakeHTTPProbe?, onLoopback: (@Sendable (LoopbackHTTPArgs) -> Void)? = nil) -> HelperClient {
        var transport = InProcessHelperTransport(helperDirectory: URL(fileURLWithPath: "/usr/bin", isDirectory: false))
        if let http { transport.loopback = { request, port in http.loopback(request, port: port) } }
        transport.onLoopback = onLoopback
        let base = transport.baseline
        transport.baselineProvider = {
            var b = base
            b.companyWorkspaces = TestCompanyWorkspaces.shared.all
            b.companyWorkspaceById = TestCompanyWorkspaces.shared.byId
            return b
        }
        return HelperClient(transport: transport, home: fakePreviewHelperHome, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
    }

    /// Plan S Task S9b: the fake deployed-site smoke's helper: `httpsProbe`'s curl and `loopbackHTTP` (the dev host) both
    /// answered by `http`, the real op code in process, the egress proxy a fixed port; `onHTTPS` sees each round's args.
    /// `delay` (S9b fix round 2): each call first waits that long (cancellable), as a blackholed site's call would.
    static func fakeSmoke(http: FakeHTTPProbe, onHTTPS: (@Sendable (HTTPSProbeArgs) -> Void)? = nil,
                          onLoopback: (@Sendable (LoopbackHTTPArgs) -> Void)? = nil, delay: Duration = .zero) -> HelperClient {
        var transport = InProcessHelperTransport(helperDirectory: URL(fileURLWithPath: "/usr/bin", isDirectory: false))
        transport.delay = delay
        transport.loopback = { request, port in http.loopback(request, port: port) }
        transport.curl = http.curl
        transport.onHTTPS = onHTTPS
        transport.onLoopback = onLoopback
        let base = transport.baseline
        transport.baselineProvider = {
            var b = base
            b.companyWorkspaces = TestCompanyWorkspaces.shared.all
            b.companyWorkspaceById = TestCompanyWorkspaces.shared.byId
            return b
        }
        return HelperClient(transport: transport, home: fakePreviewHelperHome, pool: HelperPool(), gate: { _ in .allow((), because: "test") })
    }
}

extension SmokeHelper {
    /// Plan S Task S9b: a smoke helper for unit tests: `fakeSmoke(http:)` with the owner of a test company (its workspace a
    /// fresh temp dir the fake baseline maps to it) as the subjects. A fresh company id per call, so parallel tests never remap
    /// each other's workspace.
    static func test(http: FakeHTTPProbe, companyId: String = "c-smoke-" + UUID().uuidString, onHTTPS: (@Sendable (HTTPSProbeArgs) -> Void)? = nil,
                     onLoopback: (@Sendable (LoopbackHTTPArgs) -> Void)? = nil, delay: Duration = .zero) throws -> SmokeHelper {
        let ws = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: false)
        TestCompanyWorkspaces.shared.add(ws, id: companyId)
        let principals = PrincipalSet(companyId: companyId, members: [.owner(companyId: companyId)], ownerProfile: .workspace)
        let place = try Place.verify(ws, kind: .directory, under: ws)
        let reach = HelperReach.of(principals, workspace: CompanyWorkspace(companyId: companyId, place: place)) { _ in nil }
        return SmokeHelper(helper: .fakeSmoke(http: http, onHTTPS: onHTTPS, onLoopback: onLoopback, delay: delay),
                           subjects: HelperSubjects(principals: principals, reach: reach))
    }
}

extension PreviewContext {
    /// This context with the subjects a runner would give it (Plan S Task S9): the owner of its company, with the owner's reach
    /// in its workspace (made if missing), which the fake previews' helper baseline then lists.
    func withTestSubjects() throws -> PreviewContext {
        try FileManager.default.createDirectory(at: layout.workspace, withIntermediateDirectories: true)
        let resolved = URL(fileURLWithPath: SandboxPath.resolve(layout.workspace.path), isDirectory: false)
        TestCompanyWorkspaces.shared.add(resolved, id: company.id)
        let principals = PrincipalSet(companyId: company.id, members: [.owner(companyId: company.id)], ownerProfile: .workspace)
        let place = try Place.verify(resolved, kind: .directory, under: resolved)
        var c = self
        c.helperSubjects = HelperSubjects(principals: principals,
                                          reach: HelperReach.of(principals, workspace: CompanyWorkspace(companyId: company.id, place: place)) { _ in nil })
        return c
    }
}

/// A `ListenProbing` that reports fixed addresses for every port, and records the ports asked about. Its ownership answer
/// (Ruling S9-R1) is `owner` (default: the preview's own), and records the groups asked about.
final class FakeListenProbe: ListenProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var addresses: [String]
    private var asked: [Int] = []
    private var owner: PortOwnership
    private var groupsAsked: [Int32] = []

    init(_ addresses: [String] = ["127.0.0.1"], owner: PortOwnership = .own) { self.addresses = addresses; self.owner = owner }

    var ports: [Int] { lock.withLock { asked } }
    var groups: [Int32] { lock.withLock { groupsAsked } }
    func set(_ addresses: [String]) { lock.withLock { self.addresses = addresses } }
    func set(owner: PortOwnership) { lock.withLock { self.owner = owner } }

    func listenAddresses(port: Int) -> [String] { lock.withLock { asked.append(port); return addresses } }
    func ownership(port: Int, group: Int32) -> PortOwnership { lock.withLock { groupsAsked.append(group); return owner } }
}

extension PreviewDependencies {
    /// Fakes for every dependency (a fresh process table), the Full-mode runner included (never the real unsandboxed one).
    /// Plan S Task S9: `http` answers the preview's loopback requests, which go through the in-process helper
    /// (`HelperClient.fakePreviews`).
    static func fake(sandbox: FakeSandbox = FakeSandbox(), http: FakeHTTPProbe = FakeHTTPProbe([FakeHTTPProbe.ok()]),
                     listen: FakeListenProbe = FakeListenProbe(), unsandboxed: FakeSandbox = FakeSandbox(),
                     onLoopback: (@Sendable (LoopbackHTTPArgs) -> Void)? = nil) -> PreviewDependencies {
        PreviewDependencies(sandbox: sandbox, helper: .fakePreviews(http: http, onLoopback: onLoopback), listen: listen,
                            processes: SpawnedProcesses(), unsandboxed: unsandboxed)
    }
}

/// A real process-group leader (`sleep 300` in its own group) standing for a preview's recorded server (S9 fix round 2,
/// m-b): a demo sends only to the group of a pid still started at its recorded `pidStart`.
struct TestLeader {
    let process: any SandboxedProcess

    static func start() throws -> TestLeader {
        let dir = try tempDir()
        let process = try FakeSandbox().spawn(command: "exec sleep 300", cwd: dir, environment: ["PATH": "/bin:/usr/bin"],
                                              logURL: dir.appending(path: "leader.log"), policy: .fixture(writable: [dir]))
        return TestLeader(process: process)
    }

    var pid: Int32 { process.pid }
    var start: Double? { process.leaderStart }
    func stop() async { await process.terminate(grace: .seconds(2)) }
}
