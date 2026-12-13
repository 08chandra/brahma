import Foundation

/// What the helper's `worktreeCommit` made (Plan S Task S10b): a commit on the tip with its tree and pack, or nothing to
/// commit (`commit` empty); the paths it left out either way.
public struct HelperStagedCommit: Sendable {
    public var commit: String
    public var tree: String
    public var pack: Data
    public var problems: [WorktreeCommitProblem]
    public var problemCount: Int

    public var nothingToCommit: Bool { commit.isEmpty }

    public init(commit: String, tree: String, pack: Data, problems: [WorktreeCommitProblem], problemCount: Int) {
        self.commit = commit; self.tree = tree; self.pack = pack; self.problems = problems; self.problemCount = problemCount
    }

    /// The reply read: the pack (when a commit was made) from the quiescent `out/`, at most `caps.maxPackBytes`; the call dir
    /// goes.
    init(_ reply: HelperReply<WorktreeCommitResult>, caps: WorktreeCommitCaps) throws(HelperError) {
        defer { reply.finish() }
        let r = reply.result
        var pack = Data()
        if !r.nothingToCommit {
            guard SafeGit.isFullSha(r.commit), SafeGit.isFullSha(r.tree) else { throw HelperError.failed("the commit or tree is not an object id") }
            guard let file = reply.files.first(where: { $0.name == WorktreeCommitOp.packName }), reply.files.count == 1 else {
                throw HelperError.failed("the commit came without its pack")
            }
            guard file.size <= caps.maxPackBytes else { throw HelperError.failed("the pack is larger than \(caps.maxPackBytes) bytes") }
            pack = try reply.read(file, limit: caps.maxPackBytes)
        }
        self.init(commit: r.commit, tree: r.tree, pack: pack, problems: r.problems, problemCount: r.problemCount)
    }

    /// B11: a helper failure is the commit's refusal, never "nothing to commit".
    static func gitError(_ error: HelperError) -> GitError {
        switch error {
        case .refused(let r): return .failed(command: "stage", status: -1, stderr: "could not stage the worktree (\(r.code)): \(r.detail)")
        default: return .failed(command: "stage", status: -1, stderr: "could not stage the worktree (unavailable): \(error)")
        }
    }
}

/// How `GitWorkspace.commitAll` stages a checkout (`Store.worktreeCommitBlocking`, set by `Store.gitWorkspace`).
public typealias CommitStager = @Sendable (_ subject: WorktreeStatusSubject, _ tip: String, _ message: String, _ roots: [String],
                                           _ caps: WorktreeCommitCaps) throws -> HelperStagedCommit

extension GitWorkspace {
    /// The helper's commit of `dir` (`subject`) on `tip`, imported and verified; nil when there was nothing to commit. The
    /// paths it left out are reported (`onUnsafeEngineFile`) whatever happens next. No ref moves here.
    func helperCommit(_ git: GitCommand, dir: URL, subject: WorktreeStatusSubject, tip: String, message: String) throws -> (commit: String, tree: String)? {
        guard let stager = commitStager ?? Self.testDefaultCommitStager?(root) else {
            throw GitError.failed(command: "stage", status: -1, stderr: "could not stage the worktree (unavailable): no helper runs in this process")
        }
        let roots = Array(Set([dir.path, dir.standardizedFileURL.path, dir.resolvingSymlinksInPath().path]))
        let staged = try stager(subject, tip, message, roots, commitCaps.op)
        for p in staged.problems { onUnsafeEngineFile?(UnsafeEngineFile(path: dir.path + "/" + p.path, problem: p.problem)) }
        if staged.nothingToCommit { return nil }
        try importPack(git, staged.pack)
        try verifyCommit(git, staged.commit, parent: tip, tree: staged.tree, message: message)
        return (staged.commit, staged.tree)
    }

    /// The helper's pack into the repository's own objects: `index-pack --stdin --strict --fix-thin` (`GitHardening`).
    func importPack(_ git: GitCommand, _ pack: Data) throws {
        guard !pack.isEmpty, pack.count <= commitCaps.maxPackBytes else {
            throw GitError.failed(command: "index-pack", status: -1, stderr: "the helper's pack is empty or larger than \(commitCaps.maxPackBytes) bytes")
        }
        try git.run(["index-pack", "--stdin", "--strict", "--fix-thin"], stdin: .data(pack))
    }

    /// The helper's commit checked in the engine before any ref moves: a commit object whose only parent is `tip`, whose
    /// tree is `tree`, made by the engine's identity with `message`; at most `maxObjects` new objects; no changed path at or
    /// under one of the engine's directories (by folded name) or `.git`.
    func verifyCommit(_ git: GitCommand, _ commit: String, parent tip: String, tree: String, message: String) throws {
        func refuse(_ why: String) -> GitError { .failed(command: "verify \(commit.prefix(12))", status: -1, stderr: why) }
        guard SafeGit.isFullSha(commit), SafeGit.isFullSha(tree) else { throw refuse("not an object id") }
        guard try git.run(["cat-file", "-t", commit]).text == "commit" else { throw refuse("is not a commit") }
        let raw = try git.run(["cat-file", "commit", commit]).text
        guard let split = raw.range(of: "\n\n") else { throw refuse("has no message") }
        let headers = raw[..<split.lowerBound].split(separator: "\n").map(String.init)
        guard headers.filter({ $0.hasPrefix("parent ") }) == ["parent \(tip)"] else { throw refuse("does not have \(tip.prefix(12)) as its only parent") }
        guard headers.first == "tree \(tree)" else { throw refuse("is not on the helper's tree") }
        let identity = "Brahma <engine@brahma.local> "
        guard headers.contains(where: { $0.hasPrefix("author " + identity) }), headers.contains(where: { $0.hasPrefix("committer " + identity) }) else {
            throw refuse("is not the engine's")
        }
        let body = String(raw[split.upperBound...]).trimmingCharacters(in: .newlines)
        guard body == message.trimmingCharacters(in: .newlines) else { throw refuse("does not carry the engine's message") }
        let objects = try git.run(["rev-list", "--objects", commit, "--not", tip], maxOutput: commitCaps.maxListingBytes)
        guard !objects.cut, objects.text.split(separator: "\n").count <= commitCaps.maxObjects else { throw refuse("brings more than \(commitCaps.maxObjects) objects") }
        let changed = try git.run(["diff-tree", "-r", "-z", "--no-renames", "--name-only", tip, commit], maxOutput: commitCaps.maxListingBytes)
        guard !changed.cut else { throw refuse("changes more paths than can be checked") }
        for path in changed.stdout.split(separator: 0, omittingEmptySubsequences: true) {
            guard let first = path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true).first else { continue }
            if Self.isEngineName(Array(first)) || Self.foldedName(Array(first)) == ".git" { throw refuse("changes a path under an engine directory or .git") }
        }
    }
}

/// The engine's caps on a helper commit: the op's (`WorktreeCommitCaps`) and the most new objects one may bring.
public struct EngineCommitCaps: Sendable {
    public var op = WorktreeCommitCaps()
    public var maxObjects = 100_000
    public var maxPackBytes: Int { op.maxPackBytes }
    public var maxListingBytes: Int { op.maxListingBytes }
    public init() {}
}
