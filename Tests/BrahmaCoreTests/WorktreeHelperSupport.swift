import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S10: the in-process helper the unit tests' worktree diffs and status checks go through (the real op code and
/// the real git, no Seatbelt; `InProcessHelperTransport`). `install()` makes it every store's default helper and is idempotent;
/// `GitFixture`, `World` and `MergeFixture` call it.
enum WorktreeTestHelper {
    /// The git the engine would resolve here (the Xcode or Homebrew git, never the shim).
    static let engineGit: String = {
        switch ToolPaths.resolve(path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", forbiddenRoots: [], xcrunFind: ToolPaths.systemXcrunFind) {
        case .success(let tools): return tools.git
        case .failure(let error): return "/nonexistent-git (\(error))"
        }
    }()

    static let home: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "brahma-worktree-helper-\(ProcessInfo.processInfo.processIdentifier)",   // raw-temp-api: the process-wide home of the in-process helper client
                                                                  directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: SandboxPath.resolve(url.path), isDirectory: true)
    }()

    /// A transport whose baseline maps `workspaces` (company id → workspace) and accepts `engineGit`.
    static func transport(workspaces: @escaping @Sendable () -> [String: URL]) -> InProcessHelperTransport {
        var transport = InProcessHelperTransport(helperDirectory: URL(fileURLWithPath: "/usr/bin", isDirectory: false))
        transport.engineGit = engineGit
        let base = transport.baseline
        transport.baselineProvider = {
            var b = base
            let byId = workspaces().mapValues { URL(fileURLWithPath: SandboxPath.resolve($0.path), isDirectory: true) }
            b.companyWorkspaces = Array(byId.values)
            b.companyWorkspaceById = byId
            return b
        }
        return transport
    }

    static func client(_ transport: any HelperTransport) -> HelperClient {
        HelperClient(transport: transport, home: home, pool: HelperPool(), gate: { _ in .allow((), because: "test") },
                     limits: { HelperLimits.forOp($0) }, log: { _ in }, gitCandidates: { [engineGit] })
    }

    /// A store's default helper: its own companies' workspaces in the baseline.
    static func client(for store: Store) -> HelperClient {
        client(transport(workspaces: {
            var map: [String: URL] = [:]
            for company in (try? store.companies()) ?? [] { map[company.id] = URL(fileURLWithPath: company.workspacePath, isDirectory: true) }
            return map
        }))
    }

    private static let installed: Void = {
        Store.testDefaultHelper = { store in WorktreeTestHelper.client(for: store) }
        GitWorkspace.testDefaultDirtyCheck = { root in WorktreeTestHelper.dirtyCheck(root: root) }
        GitWorkspace.testDefaultCommitStager = { root in WorktreeTestHelper.commitStager(root: root) }
    }()
    static func install() { _ = installed }

    /// `GitWorkspace.dirtyCheck` for a workspace no store made (`GitFixture`): the helper's `worktreeStatus` with the engine as
    /// the subject (its places only, no reach), over the in-process transport.
    static func dirtyCheck(root: URL) -> @Sendable (WorktreeStatusSubject, String) throws -> Bool {
        { subject, head in
            let resolved = URL(fileURLWithPath: SandboxPath.resolve(root.path), isDirectory: true)
            let checkout: URL
            switch subject {
            case .root: checkout = resolved
            case .item(let key): checkout = resolved.appending(path: ".brahma/wt/\(key)", directoryHint: .isDirectory)
            }
            let common = try GitWorkspace(root: resolved).helperCommonDir()
            let place = try Place.verify(checkout, kind: .directory, under: resolved)
            let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
            let args = WorktreeStatusArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, head: head, excludeEngineDir: true)
            do throws(HelperError) {
                let reply: HelperReply<WorktreeStatusResult> = try client(transport(workspaces: { [:] }))
                    .runBlocking(.worktreeStatus, args: args, principals: engine, places: HelperTargets(targets: [place], engine: [common]), network: .none)
                defer { reply.finish() }
                return reply.result.dirty
            } catch {
                throw GitError.failed(command: "status", status: -1, stderr: "the worktree status is \(error)")
            }
        }
    }

    /// `GitWorkspace.commitStager` for a workspace no store made (`GitFixture`): the helper's `worktreeCommit` with the engine
    /// as the subject, over the in-process transport (Plan S Task S10b).
    static func commitStager(root: URL) -> CommitStager {
        { subject, tip, message, roots, caps in
            let resolved = URL(fileURLWithPath: SandboxPath.resolve(root.path), isDirectory: true)
            let checkout: URL
            switch subject {
            case .root: checkout = resolved
            case .item(let key): checkout = resolved.appending(path: ".brahma/wt/\(key)", directoryHint: .isDirectory)
            }
            let common = try GitWorkspace(root: resolved).helperCommonDir()
            let place = try Place.verify(checkout, kind: .directory, under: resolved)
            let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
            let args = WorktreeCommitArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, tip: tip, message: message,
                                          roots: roots, caps: caps)
            do throws(HelperError) {
                let reply: HelperReply<WorktreeCommitResult> = try client(transport(workspaces: { [:] }))
                    .runBlocking(.worktreeCommit, args: args, principals: engine, places: HelperTargets(targets: [place], engine: [common]), network: .none)
                return try HelperStagedCommit(reply, caps: caps)
            } catch {
                throw HelperStagedCommit.gitError(error)
            }
        }
    }
}


/// Installed on every test's first `tempDir()` (as `toolPathsInstalled`).
let worktreeHelperInstalled: Void = WorktreeTestHelper.install()
