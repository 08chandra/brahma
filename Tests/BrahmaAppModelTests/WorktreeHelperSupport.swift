import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S10: the app-model tests' worktree diffs and status checks, through the helper's real op code in this process
/// (`HelperServer.handle`, no Seatbelt), as `BrahmaCoreTests/WorktreeHelperSupport.swift` does for the core tests.
struct AppInProcessHelperTransport: HelperTransport {
    let helperDirectory = URL(fileURLWithPath: "/usr/bin", isDirectory: false)
    let engineGit: String?
    let workspaces: @Sendable () -> [String: URL]

    func policyBaseline() -> SandboxBaseline {
        var b = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                darwinUserTemp: nil, darwinUserCache: nil)
        let byId = workspaces().mapValues { URL(fileURLWithPath: SandboxPath.resolve($0.path), isDirectory: true) }
        b.companyWorkspaces = Array(byId.values)
        b.companyWorkspaceById = byId
        return b
    }

    func available() -> Decision<Void> { .allow((), because: "in process") }

    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        try callBlocking(op, args: args, git: git, policy: policy, callDir: callDir, limits: limits)
    }

    func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                    limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R> {
        let request = try HelperWire.request(op, args: args, git: git, callDir: callDir)
        return try HelperWire.reply(HelperServer.handle(request, op: op.rawValue, callDir: callDir.path))
    }

    func egressProxyPort(for allow: [String]) throws(HelperError) -> UInt16 { throw .unavailable("no egress proxy in this test") }
}

enum AppWorktreeTestHelper {
    static let engineGit: String? = {
        if case .success(let tools) = ToolPaths.resolve(path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", forbiddenRoots: [],
                                                         xcrunFind: ToolPaths.systemXcrunFind) { return tools.git }
        return nil
    }()

    /// One for the process, as the core tests': a store asks for its helper on whatever thread needs it first, often an engine's,
    /// which belongs to no test. Each call makes a directory of its own inside.
    static let home: URL = {
        let url = Scratch.root.appending(path: "preview-helper", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: SandboxPath.resolve(url.path), isDirectory: true)
    }()

    static func client(for store: Store) -> HelperClient {
        let transport = AppInProcessHelperTransport(engineGit: engineGit, workspaces: {
            var map: [String: URL] = [:]
            for company in (try? store.companies()) ?? [] { map[company.id] = URL(fileURLWithPath: company.workspacePath, isDirectory: true) }
            return map
        })
        return HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") },
                            limits: { HelperLimits.forOp($0) }, log: { _ in }, gitCandidates: { engineGit.map { [$0] } ?? [] })
    }
}

/// Installed on every test's first `tempDir()`.
let worktreeHelperInstalled: Void = { Store.testDefaultHelper = { AppWorktreeTestHelper.client(for: $0) } }()
