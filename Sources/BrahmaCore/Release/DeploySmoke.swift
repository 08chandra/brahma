import Foundation
import BrahmaSafety

/// Where a deployed-site smoke goes (Plan S Task S9b, spec §6.4.4; B12): an https site's host, reached by `httpsProbe` through
/// the egress proxy for exactly that host, or the engine's own dev host (`DevHostServer`, L's local dev release), reached by
/// `loopbackHTTP` on its one loopback port. Any other base is refused before a helper starts.
public enum SmokeTransport: Equatable, Sendable {
    case https(host: String)
    case devHost(port: UInt16)

    public static let refusal = "the smoke base must be an https host or Brahma's dev host"

    /// - `https` with a host name (no IP literal), no user, no port but 443 → `.https(host:)`;
    /// - `http://127.0.0.1:<port>` or `http://localhost:<port>` where a dev host the engine started listens now
    ///   (`DevHosts`) → `.devHost(port:)`;
    /// - anything else → `.deny(refusal)`.
    public static func route(base: URL) -> Decision<SmokeTransport> {
        guard let parts = URLComponents(url: base, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), let rawHost = parts.host, !rawHost.isEmpty else { return .deny(refusal) }
        let host = rawHost.lowercased()
        switch scheme {
        case "https":
            guard parts.port == nil || parts.port == 443, HTTPSProbeOp.isSiteHost(host) else { return .deny(refusal) }
            return .allow(.https(host: host), because: "an https site's host name")
        case "http":
            guard host == "127.0.0.1" || host == "localhost", let port = parts.port.flatMap({ UInt16(exactly: $0) }),
                  DevHosts.holds(port) else { return .deny(refusal) }
            return .allow(.devHost(port: port), because: "the engine's dev host")
        default:
            return .deny(refusal)
        }
    }
}

/// What a deployed-site smoke's helper calls run as (Plan S Task S9b): the client and the subjects resolved once for the
/// release (`PrincipalResolver.resolve(holding: .release(…))`), with their reach in the company's workspace.
public struct SmokeHelper: Sendable {
    public let helper: HelperClient
    public let subjects: HelperSubjects

    public init(helper: HelperClient, subjects: HelperSubjects) { self.helper = helper; self.subjects = subjects }
}

/// The smoke check of a deployed site (Plan L Task 7): the hosting's smoke requests against the adapter's smoke base, in
/// rounds until every request passes in the same round or `attempts` rounds have run, `interval` apart (CDN propagation).
///
/// - No requests means `GET /` (as the deploy proposal says).
/// - A request passes when its status is its `expectStatus`, or any 2xx when it has none. A redirect is never followed
///   (the helper answers the 3xx itself), so `GET / ` answered 301 fails unless it expects 301.
/// - `expectText`, when set, must be in the first 64 KB of the body of the `GET /` request (a `GET /` is added for it when
///   the list has none, a `HEAD /` or `POST /` not counting: S9b fix round 2, so the text is never silently unchecked). A dev host round keeps 4 KiB of a body
///   (`loopbackHTTP`'s `bodyKept`), so its text is looked for there.
/// - Every URL is the base with the request's path appended, and must stay on the base's host.
/// - Cancellation (the owner's stop, the engine's shutdown) ends it at once: no further request or wait, and not `ok`.
/// Plan S Task S9b: each round is ONE helper call (`httpsProbe` through the egress proxy, or `loopbackHTTP` to the dev host,
/// per `SmokeTransport`); a helper error fails every request of the round ("unavailable (helper: …)"), never an ok.
/// The results are the last round's. Response bodies and errors are agent-controlled text (`SmokeResult`).
/// S9b fix round 2: the whole smoke, every round and wait, runs within `budget` (awake time, `AwakeTime`): a wait is cut to what is
/// left, no round starts past it, and a round still running when it is spent is cancelled (the helper is stopped) and
/// fails every request with `overBudget`, so a blackholed site fails the release (the owner's notice, its rollback hint).
public enum DeploySmoke {
    public static let attempts = 6
    public static let interval: Duration = .seconds(10)
    /// Each request's own timeout (`SmokeRequest`'s pinned 10 s).
    public static let requestTimeout: Duration = .seconds(10)
    /// How much of a body `expectText` is looked for in.
    public static let textWindow = 65_536
    /// The longest the whole smoke takes, every round and wait included (S9b fix round 2).
    public static let budget: Duration = .seconds(300)

    /// The error of every request of a round the budget ended.
    public static func overBudget(_ budget: Duration) -> String {
        let seconds = budget.components.seconds
        let span = seconds >= 60 && seconds % 60 == 0 && budget.components.attoseconds == 0 ? "\(seconds / 60)-minute"
            : "\(Int((Double(seconds) + Double(budget.components.attoseconds) / 1e18) * 1000)) ms"
        return "the smoke check ran past its \(span) budget"
    }

    public static func run(base: URL, requests: [SmokeRequest], expectText: String?, transport: SmokeTransport, via: SmokeHelper,
                           sleep: @Sendable (Duration) async -> Void, budget: Duration = DeploySmoke.budget) async -> (ok: Bool, results: [SmokeResult]) {
        var list = requests.isEmpty ? [SmokeRequest(method: "GET", path: "/")] : requests
        if let text = expectText, !text.isEmpty, !list.contains(where: checksText) {
            list.insert(SmokeRequest(method: "GET", path: "/"), at: 0)
        }
        var results: [SmokeResult] = []
        // Awake time (`AwakeTime`), as every deadline: a Mac asleep mid-smoke does not spend the budget.
        let clock = AwakeTime.clock
        let deadline = AwakeTime.deadline(after: budget)
        for attempt in 1...attempts {
            // Cancelled (the owner's stop, the engine's shutdown: `ReleaseExecutor.stoppable`): no further request or wait.
            if Task.isCancelled { break }
            // No round starts past the budget (the last round's results stand, not ok).
            let left = deadline - clock.now
            if left <= .zero { break }
            let (list, expectText) = (list, expectText)
            guard let got = await within(left, { await round(base: base, list: list, expectText: expectText, transport: transport, via: via) }) else {
                if Task.isCancelled { break }
                return (false, list.map { request in
                    let target = url(base: base, path: request.path)?.absoluteString ?? base.absoluteString + request.path
                    return SmokeResult(url: target, method: request.method, status: nil, millis: 0, bodyPrefix: "", ok: false,
                                       error: overBudget(budget))
                })
            }
            results = got
            if Task.isCancelled { break }
            if results.count == list.count, results.allSatisfy(\.ok) { return (true, results) }
            if attempt < attempts, !Task.isCancelled {
                let wait = min(interval, deadline - clock.now)
                if wait > .zero { await sleep(wait) }
            }
        }
        return (false, results)
    }

    /// `work`'s value, or nil when `limit` passes first (S9b fix round 2): then `work` is cancelled and not waited for (the
    /// helper's transport stops its call on cancellation; a call that does not still ends at its own wall). A cancelled
    /// caller cancels `work` and gets its value.
    static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
        let task = Task { await work() }
        let once = Once<T?>()
        let value: T? = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
                once.set(c)
                Task { once.resume(await task.value) }
                once.timer = Task {
                    // A timer cancelled (the work came first) resumes nothing.
                    do { try await AwakeTime.sleep(for: limit) } catch { return }
                    once.resume(nil)
                }
            }
        } onCancel: { task.cancel() }
        once.timer?.cancel()
        if value == nil { task.cancel() }
        return value
    }

    /// Resumes its continuation once, whichever of the work and the timer comes first.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var _timer: Task<Void, Never>?
        var timer: Task<Void, Never>? {
            get { lock.withLock { _timer } }
            set { lock.withLock { _timer = newValue } }
        }
        func set(_ c: CheckedContinuation<T, Never>) { lock.withLock { continuation = c } }
        func resume(_ value: T) {
            let c: CheckedContinuation<T, Never>? = lock.withLock { let c = continuation; continuation = nil; return c }
            c?.resume(returning: value)
        }
    }

    /// One request, once (the custom domain's check, recorded and never gating): routed as `base` is; a base no transport
    /// takes is a result with the refusal.
    public static func probe(base: URL, request: SmokeRequest, expectText: String?, via: SmokeHelper) async -> SmokeResult {
        switch SmokeTransport.route(base: base) {
        case .deny(let why):
            return SmokeResult(url: base.absoluteString + request.path, method: request.method, status: nil, millis: 0, bodyPrefix: "",
                               ok: false, error: why)
        case .allow(let transport, _):
            let results = await round(base: base, list: [request], expectText: expectText, transport: transport, via: via)
            return results.first ?? SmokeResult(url: base.absoluteString + request.path, method: request.method, status: nil, millis: 0,
                                                bodyPrefix: "", ok: false, error: "no response")
        }
    }

    /// One round: every request whose URL stays on the site in ONE helper call; the others fail without being sent. Cancelled
    /// before the call: nothing is sent (no results).
    static func round(base: URL, list: [SmokeRequest], expectText: String?, transport: SmokeTransport, via: SmokeHelper) async -> [SmokeResult] {
        if Task.isCancelled { return [] }
        let urls = list.map { url(base: base, path: $0.path) }
        var sent: [(index: Int, url: URL)] = []
        for (i, u) in urls.enumerated() { if let u { sent.append((i, u)) } }
        let timeoutMs = PreviewLoopback.millis(requestTimeout)
        // S9b fix round 2: a HEAD is sent without a body (a stored one is dropped; `SmokeRequest.isValid` refuses new ones).
        let requests = sent.map { LoopbackRequest(method: list[$0.index].method, path: PreviewLoopback.target($0.url),
                                                  body: list[$0.index].method == "HEAD" ? nil : list[$0.index].body, timeoutMs: timeoutMs) }
        var answers: [Int: (response: LoopbackResponse, body: String)] = [:]
        var failure: String?
        if !requests.isEmpty {
            switch await send(requests, transport: transport, via: via) {
            case .success(let got):
                for (k, item) in sent.enumerated() where k < got.count { answers[item.index] = got[k] }
            case .failure(let error):
                failure = error.description
            }
        }
        return list.enumerated().map { i, request in
            guard let target = urls[i] else {
                return SmokeResult(url: base.absoluteString + request.path, method: request.method, status: nil, millis: 0, bodyPrefix: "",
                                   ok: false, error: "the smoke path does not stay on \(base.host ?? "the site")")
            }
            guard let answer = answers[i] else {
                return SmokeResult(url: target.absoluteString, method: request.method, status: nil, millis: 0, bodyPrefix: "", ok: false,
                                   error: failure ?? "no response")
            }
            // S9b fix round 2: the text is looked for in a `GET /`'s body only (a HEAD has none, a POST's is its own).
            return judge(request, url: target, answer.response, body: answer.body, expectText: Self.checksText(request) ? expectText : nil)
        }
    }

    /// The round's helper call: `httpsProbe` (the egress proxy's port for the host; each answered body read back from its out
    /// file, at most `textWindow` bytes) or `loopbackHTTP` (the body kept in the response). One response per request.
    static func send(_ requests: [LoopbackRequest], transport: SmokeTransport,
                     via: SmokeHelper) async -> Result<[(response: LoopbackResponse, body: String)], HelperError> {
        let subjects = via.subjects
        do throws(HelperError) {
            switch transport {
            case .https(let host):
                let args = HTTPSProbeArgs(curl: ToolPaths.preferredCurl, proxyPort: try via.helper.egressProxyPort(for: host), host: host,
                                          requests: requests)
                let reply: HelperReply<HTTPSProbeResult> = try await via.helper.run(.httpsProbe, args: args, principals: subjects.principals,
                                                                                     places: HelperTargets(reach: subjects.reach),
                                                                                     network: .fixed([host]))
                defer { reply.finish() }
                guard reply.result.responses.count == requests.count else {
                    throw HelperError.failed("the helper answered \(reply.result.responses.count) of \(requests.count) requests")
                }
                var out: [(response: LoopbackResponse, body: String)] = []
                for (n, response) in reply.result.responses.enumerated() {
                    var body = response.bodyPrefix
                    if let file = reply.files.first(where: { $0.name == HTTPSProbeOp.bodyFile(n) }) {
                        body = String(decoding: try reply.read(file, limit: textWindow).prefix(textWindow), as: UTF8.self)
                    }
                    out.append((response, body))
                }
                return .success(out)
            case .devHost(let port):
                guard DevHosts.holds(port) else { throw HelperError.unavailable("the dev host on port \(port) is not running") }
                let reply: HelperReply<LoopbackHTTPResult> = try await via.helper.run(.loopbackHTTP, args: LoopbackHTTPArgs(port: port, requests: requests),
                                                                                       principals: subjects.principals,
                                                                                       places: HelperTargets(reach: subjects.reach),
                                                                                       network: .loopback(port))
                reply.finish()
                guard reply.result.responses.count == requests.count else {
                    throw HelperError.failed("the helper answered \(reply.result.responses.count) of \(requests.count) requests")
                }
                return .success(reply.result.responses.map { ($0, $0.bodyPrefix) })
            }
        } catch {
            return .failure(error)
        }
    }

    /// Whether `request` is the one `expectText` is looked for in: `GET /` (S9b fix round 2: never a HEAD or another method).
    static func checksText(_ request: SmokeRequest) -> Bool { request.method == "GET" && PathBytes.equal(request.path, "/") }

    /// A request's result from its answer: ok on its `expectStatus` (any 2xx without one), and, for `/` with `expectText`,
    /// only when the text is in `body`.
    static func judge(_ request: SmokeRequest, url: URL, _ answer: LoopbackResponse, body: String, expectText: String?) -> SmokeResult {
        var error = answer.error
        var ok = false
        if let status = answer.status, error == nil {
            if let expected = request.expectStatus { ok = status == expected } else { ok = (200...299).contains(status) }
            if !ok { error = request.expectStatus.map { "expected \($0), got \(status)" } ?? "expected a 2xx status, got \(status)" }
            if ok, let text = expectText, !text.isEmpty, !body.contains(text) {
                ok = false
                error = "the page does not contain the expected text"
            }
        } else if error == nil {
            error = "no response"
        }
        return SmokeResult(url: url.absoluteString, method: request.method, status: answer.status, millis: answer.millis,
                           bodyPrefix: String(answer.bodyPrefix.prefix(SmokeRequest.bodyKept)), ok: ok, error: error)
    }

    /// `base` with `path` appended (a trailing `/` of the base is dropped first), only when the result keeps the base's
    /// scheme, host and port.
    static func url(base: URL, path: String) -> URL? {
        guard SmokeRequest.isSmokePath(path) else { return nil }
        let prefix = PathBytes.trimmingTrailingSlashes(base.absoluteString, keepingRoot: false)
        guard let url = URL(string: prefix + path), url.scheme == base.scheme, url.host == base.host, url.port == base.port,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
