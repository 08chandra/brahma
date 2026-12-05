import Foundation
@testable import BrahmaSafety

/// Plan S Task S8 (spec §10.2): a helper transport for unit tests. It runs the helper's real op code in this process
/// (`HelperServer.handle`) against temp trees, with no Seatbelt and no child, and speaks the real wire format both ways
/// (`HelperWire`), so a caller's behaviour tests exercise the same request and response decoding as the live transport.
/// `delay` holds each call (pool tests); `onCall` sees every op that reached the transport.
struct InProcessHelperTransport: HelperTransport {
    let helperDirectory: URL
    var baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                   darwinUserTemp: nil, darwinUserCache: nil)
    var delay: Duration = .zero
    var onCall: (@Sendable (HelperOp) -> Void)?
    var onReturn: (@Sendable (HelperOp) -> Void)?
    /// The git the engine resolved (`ToolPaths.git`), which the client puts into a worktree op's request (M5).
    var engineGit: String?
    /// Sees the git each request carried (nil for an op that runs none).
    var onGit: (@Sendable (String?) -> Void)?

    init(helperDirectory: URL) {
        self.helperDirectory = URL(fileURLWithPath: SandboxPath.resolve(helperDirectory.path), isDirectory: false)
    }

    func policyBaseline() -> SandboxBaseline { baseline }

    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        onCall?(op)
        onGit?(git)
        defer { onReturn?(op) }
        if delay > .zero {
            do { try await Task.sleep(for: delay) } catch { throw .failed("cancelled") }
        }
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        let response = HelperServer.handle(request, op: op.rawValue, callDir: callDir.path)
        return try HelperWire.reply(response)
    }
}
