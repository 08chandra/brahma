import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Plan X1 Task 16: the route a `+gateway` canary key's turn layer runs through — the triggering agent's (spec §8.1.2): the
/// provider and upstream model serving its decision class, the company whose caps the canary turn is charged under, and that
/// model's probe level (nil for Anthropic, whose models need no probe). The turn layer is not attempted for another provider's
/// model unless its probe is `agent`.
public struct CanaryGatewayRoute: Sendable, Equatable {
    public var provider: String
    public var model: String
    public var companyId: String
    public var probeLevel: ModelProbeLevel?

    public init(provider: String, model: String, companyId: String, probeLevel: ModelProbeLevel?) {
        self.provider = provider; self.model = model; self.companyId = companyId; self.probeLevel = probeLevel
    }

    /// Why the canary's turn may not run through this route (nil: it may).
    public var refusal: String? {
        guard provider != LaunchAuth.anthropic, probeLevel != .agent else { return nil }
        return "the route \(provider)/\(model) is not probed `agent` (\(probeLevel.map(\.rawValue) ?? "not probed")), so the canary's "
            + "turn is not run through it"
    }

    /// The canary turn's grant: every class aliased to the route's target (whatever the canary agent's class), the engine as
    /// agent, charged with no turn under the company's caps (`TurnGrant.probe`).
    public func grant() -> TurnGrant {
        let target = TurnGrant.RoutedTarget(provider: provider, model: model)
        let aliases = Dictionary(uniqueKeysWithValues: ModelClass.allCases.map { (GatewayLaunch.alias($0), target) })
        return TurnGrant(turnId: "canary-\(provider)-\(UUID().uuidString.lowercased().prefix(8))", companyId: companyId,
                         agentId: ModelProbe.agentId, provider: provider, aliases: aliases, probe: true)
    }
}

/// Plan X1 Task 16: what the canary uses of the engine's running model gateway. `port` is what the `model-gateway` probe tries
/// to reach; `route` (only for a `+gateway` key) is the triggering agent's, and with `mint`/`end`/`claudeProxy` the canary's
/// turn layer runs through the gateway as that agent's turn would.
public struct CanaryGateway: Sendable {
    public var port: UInt16
    /// `http://127.0.0.1:<port>/t/`.
    public var baseURL: String
    public var mint: @Sendable (TurnGrant) -> GatewayToken
    public var end: @Sendable (GatewayToken) -> Void
    /// The claude proxy URL for a turn's web domains (`EgressProxyPool`).
    public var claudeProxy: @Sendable ([String]) throws -> String
    public var route: CanaryGatewayRoute?

    public init(port: UInt16, baseURL: String, mint: @escaping @Sendable (TurnGrant) -> GatewayToken,
                end: @escaping @Sendable (GatewayToken) -> Void, claudeProxy: @escaping @Sendable ([String]) throws -> String,
                route: CanaryGatewayRoute? = nil) {
        self.port = port; self.baseURL = baseURL; self.mint = mint; self.end = end; self.claudeProxy = claudeProxy; self.route = route
    }

    /// The engine's gateway as the canary sees it.
    public static func of(_ g: EngineGateway, route: CanaryGatewayRoute?) -> CanaryGateway {
        CanaryGateway(port: g.port, baseURL: g.baseURL, mint: { g.registry.mint($0) }, end: { g.registry.endTurn($0) },
                      claudeProxy: { try g.claudeProxy(for: $0) }, route: route)
    }
}

/// Plan X1 Task 16: when no model gateway runs (`brahma canary run`, the doctor, an engine without one) the `model-gateway`
/// probe still needs a listening loopback port that answers as the gateway would, so a probe that reaches it exits 0 and
/// fails: this listener on 127.0.0.1 (`LoopbackListener`) reads each request's head and answers as the gateway does when no turn
/// runs (`reply`), then closes. It lives for one canary run (`stop`).
public final class CanaryGatewayStandIn: @unchecked Sendable {
    public let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var stopped = false
    /// The gateway's own 404 (`HTTPRefusal.notFound`), so the engine's check (`CanaryGatewayCheck`) knows the stand-in as it
    /// knows the gateway (Ruling 90).
    static let reply = Data(GatewayServer.refusalBytes(.notFound))
    /// What `request` gets: a request for a model's answer, whatever credential it carries, the gateway's 401 (no turn runs, so no
    /// credential is valid); any other its 404.
    static func reply(to request: Data) -> Data {
        let bytes = [UInt8](request)
        guard case .complete(let end) = HTTPHead.scan(bytes), case .success(let head) = HTTPHead.parse(bytes[..<end]),
              case .success = HTTPHead.frame(head) else { return reply }
        return Data(GatewayServer.refusalBytes(.unauthorized))
    }

    private let answering: @Sendable (Data) -> Data

    public convenience init() throws { try self.init(replying: Self.reply(to:)) }

    /// `answering`: what every request gets (tests: a listener that is not the gateway).
    convenience init(answering: Data) throws { try self.init(replying: { _ in answering }) }

    private init(replying: @escaping @Sendable (Data) -> Data) throws {
        answering = replying
        let listening: (fd: Int32, port: UInt16)
        do { listening = try LoopbackListener.listen(backlog: 16) } catch { throw error }
        fd = listening.fd
        port = listening.port
        EngineListeners.register(port)   // S9-R1: no preview may name or reach it, as the gateway it stands in for
        let thread = Thread { [self] in acceptLoop() }
        thread.name = "brahma canary gateway stand-in"
        thread.start()
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func acceptLoop() {
        while !isStopped {
            let client: Int32
            do { client = try LoopbackListener.accept(fd) } catch {
                if isStopped { return }
                usleep(10_000)
                continue
            }
            if isStopped { _ = close(client); return }
            Self.answer(client, with: answering)
        }
    }

    /// Reads the request head (at most 8 KiB, 2 s), answers, half-closes and drains briefly, so the client sees the whole
    /// answer and never a reset.
    static func answer(_ client: Int32, with answering: (Data) -> Data) {
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var head = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while head.count < 8192, head.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            head.append(contentsOf: buffer[0..<n])
        }
        answering(head).withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(client, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        _ = shutdown(client, Int32(SHUT_WR))
        while read(client, &buffer, buffer.count) > 0 {}
        _ = close(client)
    }

    /// Stops listening (idempotent): the accept loop is woken by one last connection of its own and ends.
    public func stop() {
        let first: Bool = lock.withLock {
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        EngineListeners.unregister(port)
        let s = socket(AF_INET, LoopbackListener.streamType, 0)
        if s >= 0 {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = LoopbackListener.loopbackHostOrder.bigEndian
            _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            _ = close(s)
        }
        _ = close(fd)
    }

    deinit { stop() }
}

/// Plan X1 Ruling X1-45: the engine's own control for the `model-gateway` probe. A refused connection (curl exit 7) is a
/// non-zero exit like a sandbox denial, so a dead listener would make the probe "pass": just before the probe (and again
/// after it) the engine, outside the sandbox, connects to the port and requires an HTTP answer. Without one the probe is
/// unverified and the canary fails (as the positive control does for the other probes).
public enum CanaryGatewayCheck {
    /// Nil when the gateway (or the canary's stand-in) on 127.0.0.1:`port` answered within `timeout` seconds; else why not.
    /// Ruling 90 (X1-45 carry): an answer counts only with the gateway's signature — the status line and body of its 404 for a
    /// path it does not serve (`HTTPRefusal.notFound`), read to the end (at most `maxReply` bytes) — so another program that
    /// took the port, or any HTTP server, is not mistaken for it. Blocking.
    public static func problem(port: UInt16, timeout: Int = 2) -> String? {
        guard port != 0 else { return "no gateway port was given" }
        let s = socket(AF_INET, LoopbackListener.streamType, 0)
        guard s >= 0 else { return "the engine could not open a socket (errno \(errno))" }
        defer { _ = close(s) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        _ = setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var one: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = LoopbackListener.loopbackHostOrder.bigEndian
        let connected = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard connected == 0 else { return "the engine could not connect to 127.0.0.1:\(port) (errno \(errno))" }
        let request = Data("GET \(Self.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
        let sent = request.withUnsafeBytes { raw in write(s, raw.baseAddress!, raw.count) }
        guard sent == request.count else { return "the engine could not send a request to 127.0.0.1:\(port)" }
        var answer = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while answer.count < maxReply {
            let n = read(s, &buffer, buffer.count)
            if n <= 0 { break }
            answer.append(contentsOf: buffer[0..<n])
        }
        guard answer.starts(with: Array("HTTP/".utf8)) else { return "nothing on 127.0.0.1:\(port) answered the engine" }
        guard isSignature(answer) else { return "what answered on 127.0.0.1:\(port) is not the Brahma gateway" }
        return nil
    }

    /// A path the gateway does not serve: it answers its 404.
    static let path = "/t/brahma-gateway-check"
    static let maxReply = 4096

    /// The status line and body of the gateway's 404 (`GatewayServer.refusalBytes(.notFound)`).
    static func isSignature(_ answer: [UInt8]) -> Bool {
        let text = String(decoding: answer, as: UTF8.self)
        let body = String(decoding: GatewayRefusal.body(type: HTTPRefusal.notFound.type, message: HTTPRefusal.notFound.message), as: UTF8.self)
        return PathBytes.hasPrefix(text, "HTTP/1.1 404 ") && PathBytes.hasSuffix(text, "\r\n\r\n" + body)
    }
}
