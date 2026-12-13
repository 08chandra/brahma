import Foundation

/// `worktreeStatus`'s args (Plan S Task S10, spec §6.4.4): the repository's git common dir and the checkout (an item worktree
/// or the company's root checkout), both engine places, the commit the checkout is compared with (`head`, a full sha the
/// engine resolved from its own refs: the item's branch, or the root's `HEAD`; the helper's git reads the common dir, never
/// a worktree's admin dir, so it cannot find that by itself), and whether the engine's own `.brahma` is left out (it is
/// never "uncommitted work"). The git is the envelope's (S8 M5).
public struct WorktreeStatusArgs: Codable, Sendable, Equatable {
    public let commonDir: String
    public let worktree: String
    public let head: String
    public let excludeEngineDir: Bool

    public init(commonDir: String, worktree: String, head: String, excludeEngineDir: Bool) {
        self.commonDir = commonDir; self.worktree = worktree; self.head = head; self.excludeEngineDir = excludeEngineDir
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["commonDir", "worktree", "head", "excludeEngineDir"], type: "worktreeStatus request")
        commonDir = try HelperStrict.string(c, "commonDir", max: HelperLimits.pathBytes)
        worktree = try HelperStrict.string(c, "worktree", max: HelperLimits.pathBytes)
        head = try HelperStrict.string(c, "head", max: 64)
        excludeEngineDir = try c.decode(Bool.self, forKey: HelperKey("excludeEngineDir"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(commonDir, forKey: HelperKey("commonDir")); try c.encode(worktree, forKey: HelperKey("worktree"))
        try c.encode(head, forKey: HelperKey("head")); try c.encode(excludeEngineDir, forKey: HelperKey("excludeEngineDir"))
    }
}

/// `worktreeStatus`'s result: whether the checkout differs from `head` (a tracked change, or an untracked file git does not
/// ignore), as 3a's `status --porcelain --ignore-submodules=dirty` said.
public struct WorktreeStatusResult: Codable, Sendable, Equatable {
    public let dirty: Bool

    public init(dirty: Bool) { self.dirty = dirty }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["dirty"], type: "worktreeStatus result")
        dirty = try c.decode(Bool.self, forKey: HelperKey("dirty"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(dirty, forKey: HelperKey("dirty"))
    }
}

/// The `worktreeStatus` op (Plan S Task S10, spec §6.4.4): with a fresh index (`HelperGitEnv`; the agent's own index is never
/// read) `read-tree <head>`, `update-index -q --refresh`, then `diff-index --name-only` for tracked changes and `ls-files -o
/// --directory --exclude-standard` for untracked ones, each at most `HelperLimits.WorktreeStatus.maxOutputBytes`. Paths at or
/// under `.brahma` do not count when `excludeEngineDir`. Output past its cap refuses (never clean; callers treat it as dirty).
public enum WorktreeStatusOp {
    static let budget: Duration = .seconds(9)

    static func run(_ args: WorktreeStatusArgs, git: String, callDir: String,
                    runner: @escaping HelperGitRunner = WorktreeOpSupport.live) -> (HelperResult<WorktreeStatusResult>, [HelperOutFile]) {
        typealias S = WorktreeOpSupport
        guard S.isFullSha(args.head) else { return S.refused(HelperRefusal.badRequest, "the head is not a full commit id") }
        if let refusal = S.inPlace(commonDir: args.commonDir, tree: args.worktree) { return (.refused(refusal), []) }
        guard S.makeObjects(callDir: callDir) else { return S.refused(HelperRefusal.gitFailed, "the call's object directory could not be made") }
        let cap = HelperLimits.WorktreeStatus.maxOutputBytes
        let g = S.Git(git: git, environment: HelperGitEnv.make(commonDir: args.commonDir, workTree: args.worktree, callDir: callDir),
                      callDir: callDir, runner: runner, budget: budget)
        if let refusal = g.neutraliseFilters() { return (.refused(refusal), []) }
        func failed(_ step: String, _ run: HelperGitRun?) -> (HelperResult<WorktreeStatusResult>, [HelperOutFile]) {
            guard let run, !run.timedOut else { return S.refused(HelperRefusal.timedOut, "the status ran out of time at \(step)") }
            return S.refused(HelperRefusal.gitFailed, "git \(step) failed (\(run.status))")
        }
        func counts(_ path: String) -> Bool {
            !args.excludeEngineDir || !(path == ".brahma" || PathBytes.hasPrefix(path, ".brahma/"))
        }
        let read = g.run(["read-tree", "--end-of-options", args.head], cap: 4096)
        guard let read, read.status == 0, !read.timedOut else { return failed("read-tree", read) }
        let refresh = g.run(["update-index", "-q", "--refresh"], cap: cap)
        guard let refresh, [0, 1].contains(refresh.status), !refresh.timedOut else { return failed("update-index", refresh) }
        let tracked = g.run(["diff-index", "--name-only", "-z", "--ignore-submodules=dirty", "--no-textconv", "--no-ext-diff", "--end-of-options", args.head, "--"], cap: cap)
        guard let tracked, tracked.status == 0, !tracked.timedOut else { return failed("diff-index", tracked) }
        // S10 round 2 minors: a listing past its cap can't be LFS-checked whole, so it refuses (callers treat that as dirty).
        if tracked.cut { return S.refused(HelperRefusal.gitFailed, "too many changed paths to check") }
        guard let changed = S.strictRecords(tracked.stdout)?.filter(counts) else {
            return S.refused(HelperRefusal.gitFailed, "a changed path's name is not UTF-8")
        }
        // Ruling S10-R4: a changed LFS file refuses the check (it would always look modified); the caller says why.
        if let refusal = g.lfsRefusal(changed) { return (.refused(refusal), []) }
        if !changed.isEmpty { return (.ok(WorktreeStatusResult(dirty: true)), []) }
        let untracked = g.run(["ls-files", "-o", "--directory", "--no-empty-directory", "--exclude-standard", "-z"], cap: cap)
        guard let untracked, untracked.status == 0, !untracked.timedOut else { return failed("ls-files", untracked) }
        if untracked.cut { return S.refused(HelperRefusal.gitFailed, "too many untracked paths to check") }
        guard let listed = S.strictRecords(untracked.stdout) else { return S.refused(HelperRefusal.gitFailed, "an untracked path's name is not UTF-8") }
        let added = listed.map { PathBytes.dropping($0, suffix: "/") ?? $0 }.filter(counts)
        if let refusal = g.lfsRefusal(added) { return (.refused(refusal), []) }
        return (.ok(WorktreeStatusResult(dirty: !added.isEmpty)), [])
    }
}
