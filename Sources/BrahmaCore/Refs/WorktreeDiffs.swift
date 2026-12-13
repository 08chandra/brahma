import Foundation

/// The helper a `Store` hands its worktree diffs and status checks to (Plan S Task S10). The engine sets its own
/// (`Store.useHelper`, at the orchestrator's start); a process that sets none (the CLI, an agent's `brahma mcp`, the app
/// without an engine) has none, and every such call refuses "unavailable (helper: …)" (spec §6.4.7: never an empty diff,
/// never clean). Tests install an in-process default (`Store.testDefaultHelper`).
final class StoreHelperSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var client: HelperClient?
    func get() -> HelperClient? { lock.withLock { client } }
    func set(_ new: HelperClient) { lock.withLock { client = new } }
}

extension Store {
    /// Tests only: the helper a store gets when none was set (nil in production).
    nonisolated(unsafe) static var testDefaultHelper: (@Sendable (Store) -> HelperClient)?

    /// The helper this store's worktree ops go through.
    public var helper: HelperClient {
        helperSlot.get() ?? Self.testDefaultHelper?(self)
            ?? .unavailable("no helper runs in this process; the engine computes worktree diffs and status")
    }

    /// Sets the helper (the engine's, at its start).
    public func useHelper(_ client: HelperClient) { helperSlot.set(client) }
}

/// What a worktree status check is about (Plan S Task S10): an item's worktree (`.worktree`, its holder's or owner's reach)
/// or the company's root checkout (`.companyRoot`, the owner's).
public enum WorktreeStatusSubject: Sendable, Equatable {
    case item(key: String)
    case root
}

extension Store {
    /// The uncommitted diff of item `key`'s worktree against `base` (a full commit id the caller resolved from engine
    /// records), computed by the helper's `worktreeDiff` (Plan S Task S10, spec §6.4.4): the subjects resolved once
    /// (`.worktree`), the worktree a verified place under the company's workspace, the git common dir an engine place.
    /// Refusals map to `SafeGitError` (`tooManyChanges`; a worktree not in place; anything else unavailable): never an empty
    /// diff.
    public func worktreeDiff(companyId: String, key: String, against base: String, patchSkipOver: Int? = nil,
                             context: Int? = nil, caller: Reader) async throws -> SafeGit.WorktreeDiff {
        if let route = engineRoute { return try Self.routedDiff(route, key: key, base: base, patchSkipOver: patchSkipOver, context: context) }
        let call = try worktreeDiffCall(companyId: companyId, key: key, base: base, patchSkipOver: patchSkipOver, context: context, caller: caller)
        let reply: HelperReply<WorktreeDiffResult>
        do throws(HelperError) {
            reply = try await helper.run(.worktreeDiff, args: call.args, principals: call.principals, places: call.places, network: .none)
        } catch {
            throw Self.worktreeError(error, key: key)
        }
        return try Self.worktreeDiff(reply, key: key)
    }

    /// `worktreeDiff` for a synchronous caller (the ref resolution, the changes snapshot; Ruling S10-R1 requested).
    public func worktreeDiffBlocking(companyId: String, key: String, against base: String, patchSkipOver: Int? = nil,
                                     context: Int? = nil, caller: Reader) throws -> SafeGit.WorktreeDiff {
        if let route = engineRoute { return try Self.routedDiff(route, key: key, base: base, patchSkipOver: patchSkipOver, context: context) }
        let call = try worktreeDiffCall(companyId: companyId, key: key, base: base, patchSkipOver: patchSkipOver, context: context, caller: caller)
        let reply: HelperReply<WorktreeDiffResult>
        do throws(HelperError) {
            reply = try helper.runBlocking(.worktreeDiff, args: call.args, principals: call.principals, places: call.places, network: .none)
        } catch {
            throw Self.worktreeError(error, key: key)
        }
        return try Self.worktreeDiff(reply, key: key)
    }

    /// Whether `subject`'s checkout differs from `head` (a full commit id the engine resolved: the item's branch, the root's
    /// `HEAD`), by the helper's `worktreeStatus` (Plan S Task S10). The engine's `.brahma` never counts. A helper failure
    /// throws (callers treat it as dirty or refuse, as before).
    public func worktreeIsDirty(companyId: String, subject: WorktreeStatusSubject, head: String, caller: Reader) async throws -> Bool {
        if let route = engineRoute { return try Self.routedStatus(route, subject: subject) }
        let call = try worktreeStatusCall(companyId: companyId, subject: subject, head: head, caller: caller)
        do throws(HelperError) {
            let reply: HelperReply<WorktreeStatusResult> = try await helper.run(.worktreeStatus, args: call.args, principals: call.principals,
                                                                                places: call.places, network: .none)
            defer { reply.finish() }
            return reply.result.dirty
        } catch {
            throw Self.statusError(error)
        }
    }

    /// `worktreeIsDirty` for a synchronous caller (`GitWorkspace.isDirty`).
    public func worktreeIsDirtyBlocking(companyId: String, subject: WorktreeStatusSubject, head: String, caller: Reader) throws -> Bool {
        if let route = engineRoute { return try Self.routedStatus(route, subject: subject) }
        let call = try worktreeStatusCall(companyId: companyId, subject: subject, head: head, caller: caller)
        do throws(HelperError) {
            let reply: HelperReply<WorktreeStatusResult> = try helper.runBlocking(.worktreeStatus, args: call.args, principals: call.principals,
                                                                                  places: call.places, network: .none)
            defer { reply.finish() }
            return reply.result.dirty
        } catch {
            throw Self.statusError(error)
        }
    }

    // MARK: Commits (Plan S Task S10b)

    /// `subject`'s checkout staged and committed on `tip` by the helper's `worktreeCommit` (`GitWorkspace.commitStager`, set
    /// by `Store.gitWorkspace`): the subjects as for a status check (the holder's reach; the owner's fallback, S10-R3), the
    /// pack read from the quiescent `out/`. A refusal is `GitError` "could not stage the worktree (<code>)" (B11).
    func worktreeCommitBlocking(companyId: String, subject: WorktreeStatusSubject, tip: String, message: String,
                                roots: [String], caps: WorktreeCommitCaps) throws -> HelperStagedCommit {
        let status = try worktreeStatusCall(companyId: companyId, subject: subject, head: tip, caller: .owner)
        let args = WorktreeCommitArgs(commonDir: status.args.commonDir, worktree: status.args.worktree, tip: tip, message: message,
                                      roots: roots, caps: caps)
        do throws(HelperError) {
            let reply: HelperReply<WorktreeCommitResult> = try helper.runBlocking(.worktreeCommit, args: args, principals: status.principals,
                                                                                  places: status.places, network: .none)
            return try HelperStagedCommit(reply, caps: caps)
        } catch {
            throw HelperStagedCommit.gitError(error)
        }
    }

    // MARK: Through the engine (Plan S Task S10a)

    /// A turn's diff, computed by the engine (`EngineOp.worktreeDiff`, S10-R2 closed): the engine checks that the turn's agent
    /// may read the live diff and that `base` is reachable from the item's branch or `main`. A refusal is the `SafeGitError` a
    /// local diff would have thrown; no answer is `.io` unavailable (never an empty diff).
    static func routedDiff(_ route: any EngineRoute, key: String, base: String, patchSkipOver: Int?, context: Int?) throws -> SafeGit.WorktreeDiff {
        do throws(EngineRouteError) {
            return try route.call(.worktreeDiff, EngineDiffArgs(key: key, base: base, patchSkipOver: patchSkipOver, context: context),
                                  as: EngineDiffResult.self).diff
        } catch {
            throw safeGitError(error)
        }
    }

    /// A turn's status check, by the engine (`EngineOp.worktreeStatus`; the head is the engine's own). Any failure throws
    /// (callers treat it as dirty or refuse).
    static func routedStatus(_ route: any EngineRoute, subject: WorktreeStatusSubject) throws -> Bool {
        let key: String?
        switch subject {
        case .item(let k): key = k
        case .root: key = nil
        }
        do throws(EngineRouteError) {
            return try route.call(.worktreeStatus, EngineStatusArgs(key: key), as: EngineStatusResult.self).dirty
        } catch {
            throw GitError.failed(command: "status", status: -1, stderr: "\(error)")
        }
    }

    // MARK: Plumbing

    struct WorktreeCall<A: Sendable>: Sendable {
        let args: A
        let principals: PrincipalSet
        let places: HelperTargets
    }

    /// The company's workspace (resolved and verified), its git common dir as an engine place, and the reach `principals`
    /// get there; `held` is the item key the subjects were resolved for (its worktree is in their reach).
    private func helperWorkspace(companyId: String, principals: PrincipalSet, held: String?) throws
        -> (workspace: CompanyWorkspace, commonDir: HelperEnginePlace, reach: Reach?) {
        guard let workspace = try companyWorkspace(id: companyId) else { throw SafeGitError.badRef }
        let root = URL(fileURLWithPath: workspace.place.resolvedPath, isDirectory: true)
        let commonDir = try GitWorkspace(root: root).helperCommonDir()
        var handles: [String: String] = [:]
        for member in principals.members {
            guard case .agent(let a) = member, let agent = try agent(id: a.agentId), agent.companyId == companyId else { continue }
            handles[a.agentId] = agent.name
        }
        let reach = HelperReach.of(principals, workspace: workspace) { agent in
            handles[agent.agentId].map { HelperReach.AgentLayout(handle: $0, itemKeys: held.map { [$0] } ?? []) }
        }
        return (workspace, commonDir, reach)
    }

    /// An item worktree's subjects for `caller` (Ruling S10-R3, accepted for owner callers only): a checkout no agent holds or
    /// owns (an owner-made item's) is read as the engine, the narrowest set (its places only, no reach), when the owner asks;
    /// any other caller is refused (`nil`). Any other unresolved set goes on as resolved, and the helper's policy refuses it.
    func worktreePrincipals(companyId: String, key: String, caller: Reader) -> PrincipalSet? {
        let resolver = PrincipalResolver(store: self, ceiling: nil)
        switch resolver.worktreeSubjects(companyId: companyId, key: key) {
        case .resolved(let set):
            // An orphan checkout whose item is gone (the worktree sweep commits it before removing it) has no agent to
            // stand for; for the owner it is the engine's, as an unheld item is (S10-R3). Agents still get nothing.
            guard caller == .owner, set.hasUnknown, itemIsGone(companyId: companyId, key: key) else { return set }
            return resolver.resolve(.engine)
        case .unheld: return caller == .owner ? resolver.resolve(.engine) : nil
        }
    }

    /// True only when the item row is read and absent; a failed read is not "gone".
    private func itemIsGone(companyId: String, key: String) -> Bool {
        do { return try workItem(companyId: companyId, key: key) == nil } catch { return false }
    }

    private func worktreeDiffCall(companyId: String, key: String, base: String, patchSkipOver: Int?,
                                  context: Int?, caller: Reader) throws -> WorktreeCall<WorktreeDiffArgs> {
        do { try GitWorkspace.validKey(key) } catch { throw SafeGitError.badRef }
        guard SafeGit.isFullSha(base) else { throw SafeGitError.badRev }
        guard let principals = worktreePrincipals(companyId: companyId, key: key, caller: caller) else {
            throw SafeGitError.io("no agent holds or owns \(key), so only the owner can see its live diff")
        }
        let found: (workspace: CompanyWorkspace, commonDir: HelperEnginePlace, reach: Reach?)
        do { found = try helperWorkspace(companyId: companyId, principals: principals, held: key) } catch let e as SafeGitError { throw e } catch {
            throw SafeGitError.io("the worktree diff is unavailable")
        }
        let tree = URL(fileURLWithPath: found.workspace.place.resolvedPath + "/.brahma/wt/" + key, isDirectory: true)
        let worktree: Place
        do {
            worktree = try Place.verify(tree, kind: .directory, under: URL(fileURLWithPath: found.workspace.place.resolvedPath, isDirectory: true))
        } catch {
            throw SafeGitError.io("the worktree of \(key) is not in place")
        }
        let caps = WorktreeDiffCaps(patchSkipOver: patchSkipOver, context: context.map { min(max($0, SafeGit.contextRange.lowerBound), SafeGit.contextRange.upperBound) })
        let args = WorktreeDiffArgs(commonDir: found.commonDir.place.resolvedPath, worktree: worktree.resolvedPath, base: base, caps: caps)
        return WorktreeCall(args: args, principals: principals,
                            places: HelperTargets(targets: [worktree], engine: [found.commonDir], reach: found.reach))
    }

    private func worktreeStatusCall(companyId: String, subject: WorktreeStatusSubject, head: String,
                                    caller: Reader) throws -> WorktreeCall<WorktreeStatusArgs> {
        guard SafeGit.isFullSha(head) else { throw GitError.failed(command: "status", status: -1, stderr: "the checkout's head is not a commit id") }
        let principals: PrincipalSet
        let held: String?
        switch subject {
        case .item(let key):
            do { try GitWorkspace.validKey(key) } catch { throw GitError.failed(command: "status", status: -1, stderr: "not a valid item key") }
            // Ruling S10-R3 (owner callers only), as for the diff.
            guard let set = worktreePrincipals(companyId: companyId, key: key, caller: caller) else {
                throw GitError.failed(command: "status", status: -1, stderr: "no agent holds or owns \(key), so only the owner can check it")
            }
            principals = set
            held = key
        case .root:
            principals = PrincipalResolver(store: self, ceiling: nil).resolve(.companyRoot(companyId: companyId))
            held = nil
        }
        let found: (workspace: CompanyWorkspace, commonDir: HelperEnginePlace, reach: Reach?)
        do { found = try helperWorkspace(companyId: companyId, principals: principals, held: held) } catch {
            throw GitError.failed(command: "status", status: -1, stderr: "the checkout cannot be checked: \(error)")
        }
        let root = URL(fileURLWithPath: found.workspace.place.resolvedPath, isDirectory: true)
        let checkout: Place
        do {
            switch subject {
            case .item(let key): checkout = try Place.verify(root.appending(path: ".brahma/wt/\(key)", directoryHint: .isDirectory), kind: .directory, under: root)
            case .root: checkout = found.workspace.place
            }
        } catch {
            throw GitError.failed(command: "status", status: -1, stderr: "the checkout is not in place")
        }
        let args = WorktreeStatusArgs(commonDir: found.commonDir.place.resolvedPath, worktree: checkout.resolvedPath, head: head, excludeEngineDir: true)
        return WorktreeCall(args: args, principals: principals,
                            places: HelperTargets(targets: [checkout], engine: [found.commonDir], reach: found.reach))
    }

    /// The diff from the helper's reply: its changed paths and patch read from the quiescent `out/` (checked again against
    /// the listing), then the call dir goes.
    static func worktreeDiff(_ reply: HelperReply<WorktreeDiffResult>, key: String) throws -> SafeGit.WorktreeDiff {
        defer { reply.finish() }
        let paths: [ChangedPath]
        let patch: String
        do throws(HelperError) {
            let listing = try reply.read(reply.result.filesFile, limit: HelperLimits.WorktreeDiff.maxOutputBytes * 2)
            do { paths = try JSONDecoder().decode([ChangedPath].self, from: listing) } catch {
                throw HelperError.failed("the changed paths could not be read")
            }
            guard paths.count == reply.result.count else { throw HelperError.failed("the changed paths are not the count listed") }
            // As the walker did (C1b): a name with a control, bidi or zero-width character refuses the whole diff, never a skip.
            for p in paths {
                do { _ = try SafeFS.components(p.path) } catch { throw HelperError.failed("a changed path has a name the engine refuses") }
            }
            if let patchFile = reply.result.patchFile {
                patch = String(decoding: try reply.read(patchFile, limit: HelperLimits.WorktreeDiff.maxOutputBytes), as: UTF8.self)
            } else {
                patch = ""
            }
        } catch {
            throw worktreeError(error, key: key)
        }
        let files = paths.map { p in
            (path: p.path, status: p.status, added: p.added, removed: p.removed, bytes: p.bytes, mtime: p.mtime.map { Date(timeIntervalSince1970: $0) })
        }
        return SafeGit.WorktreeDiff(files: files, patch: patch, truncated: reply.result.truncated, skipped: paths.filter(\.skipped).map(\.path))
    }

    /// A helper error as `SafeGitError` (spec §6.4.7): `tooManyChanges` as such; a worktree not in place; anything else the
    /// diff being unavailable, with the helper's reason when it is one (B4).
    /// A status check's helper failure as `GitError` (callers treat it as dirty or refuse); an LFS refusal says so plainly.
    static func statusError(_ error: HelperError) -> GitError {
        if case .refused(let r) = error, r.code == HelperRefusal.lfsUnsupported {
            return GitError.failed(command: "status", status: -1, stderr: HelperGitEnv.lfsMessage)
        }
        return GitError.failed(command: "status", status: -1, stderr: "the worktree status is \(error)")
    }

    static func worktreeError(_ error: HelperError, key: String) -> SafeGitError {
        switch error {
        case .refused(let r) where r.code == HelperRefusal.tooManyChanges:
            let parts = r.detail.split(separator: " ").compactMap { Int($0) }
            return .tooManyChanges(files: parts.first ?? 0, bytes: parts.count > 1 ? parts[1] : 0)
        case .refused(let r) where r.code == HelperRefusal.notInPlace:
            return .io("the worktree of \(key) is not in place")
        case .refused(let r) where r.code == HelperRefusal.lfsUnsupported:
            return .io(HelperGitEnv.lfsMessage)
        case .unavailable, .busy:
            return .io("the worktree diff is \(error)")
        case .refused, .failed, .timedOut:
            return .io("the worktree diff is unavailable")
        }
    }
}
