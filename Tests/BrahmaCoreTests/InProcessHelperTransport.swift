import Foundation
@testable import BrahmaSafety

/// Plan S Task S8 (spec §10.2): a helper transport for unit tests. It runs the helper's real op code in this process
/// (`HelperServer.handle`) against temp trees, with no Seatbelt and no child, and speaks the real wire format both ways
/// (`HelperWire`), so a caller's behaviour tests exercise the same request and response decoding as the live transport.
/// `delay` holds each call, `hold` until it is fired (pool tests); `onCall` sees every op that reached the transport.
struct InProcessHelperTransport: HelperTransport {
    let helperDirectory: URL
    var baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                   darwinUserTemp: nil, darwinUserCache: nil)
    var delay: Duration = .zero
    var hold: Signal?
    var onCall: (@Sendable (HelperOp) -> Void)?
    var onReturn: (@Sendable (HelperOp) -> Void)?
    /// The git the engine resolved (`ToolPaths.git`), which the client puts into a worktree op's request (M5).
    var engineGit: String?
    /// Sees the git each request carried (nil for an op that runs none).
    var onGit: (@Sendable (String?) -> Void)?
    /// Plan S Task S9: answers `loopbackHTTP`'s requests in place of the socket (nil: the real `LoopbackHTTP.send`).
    var loopback: (@Sendable (LoopbackRequest, UInt16) -> LoopbackResponse)?
    /// Sees each `loopbackHTTP` call's args (one call per start, demo or readiness GET).
    var onLoopback: (@Sendable (LoopbackHTTPArgs) -> Void)?
    /// The baseline, when it is not the fixed `baseline` (the fake previews' lists the test companies' workspaces).
    var baselineProvider: (@Sendable () -> SandboxBaseline)?
    /// Plan S Task S9b: runs `httpsProbe`'s curl in place of the real one (nil: the real `HTTPSProbeOp.live`).
    var curl: HTTPSProbeOp.Runner?
    /// Sees each `httpsProbe` call's args (one call per smoke round).
    var onHTTPS: (@Sendable (HTTPSProbeArgs) -> Void)?
    /// Plan S Task S11: sees `stageCopy`'s bytes counted so far after each chunk it copies (nil: none).
    var stageProgress: StageCopyOp.Progress?
    /// Plan S Task S11: rewrites a reply before the client sees it (a forged manifest or kind); nil: the op's own.
    var forge: (@Sendable (HelperOp, Data, URL) -> Data)?
    /// Plan S Task S12b: sees each request's bytes as the helper would read them (nil: none).
    var onRequest: (@Sendable (HelperOp, Data) -> Void)?
    /// Plan S combine (should-fix 6): `HelperClient.run` holds its slot off the cooperative pool (`callsOffPool`), as over
    /// the live transport; and each blocking call is held this long first.
    var offPool = false
    var blockingDelay: Duration = .zero
    var callsOffPool: Bool { offPool }
    /// The egress proxy port it reports for any allow-list (nil: none, `.unavailable`).
    var proxyPort: UInt16? = 47_998

    init(helperDirectory: URL) {
        self.helperDirectory = URL(fileURLWithPath: SandboxPath.resolve(helperDirectory.path), isDirectory: false)
    }

    func policyBaseline() -> SandboxBaseline { baselineProvider?() ?? baseline }

    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        onCall?(op)
        onGit?(git)
        defer { onReturn?(op) }
        if let hold { await hold.wait() }
        if delay > .zero {
            do { try await Task.sleep(for: delay) } catch { throw .failed("cancelled") }
        }
        if let loopbackArgs = args as? LoopbackHTTPArgs { onLoopback?(loopbackArgs) }
        if let httpsArgs = args as? HTTPSProbeArgs { onHTTPS?(httpsArgs) }
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        onRequest?(op, request)
        var response = HelperServer.handle(request, op: op.rawValue, callDir: callDir.path, loopback: loopback ?? LoopbackHTTP.send,
                                           curl: curl ?? HTTPSProbeOp.live, stageProgress: stageProgress)
        if let forge { response = forge(op, response, callDir) }
        return try HelperWire.reply(response)
    }

    /// Plan S Task S10: the same call on this thread (no `delay`).
    func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                    limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R> {
        onCall?(op)
        onGit?(git)
        defer { onReturn?(op) }
        if blockingDelay > .zero { usleep(UInt32(blockingDelay.components.attoseconds / 1_000_000_000_000) + UInt32(blockingDelay.components.seconds) * 1_000_000) }
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        onRequest?(op, request)
        var response = HelperServer.handle(request, op: op.rawValue, callDir: callDir.path, loopback: loopback ?? LoopbackHTTP.send,
                                           curl: curl ?? HTTPSProbeOp.live, stageProgress: stageProgress)
        if let forge { response = forge(op, response, callDir) }
        return try HelperWire.reply(response)
    }

    func egressProxyPort(for allow: [String]) throws(HelperError) -> UInt16 {
        guard let proxyPort else { throw .unavailable("no egress proxy in this test") }
        return proxyPort
    }
}
