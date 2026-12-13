import Foundation

/// What the remote `main` fetch (Plan X8 Task 6) asks of the company's own repository after a fetch, through the hardened git
/// (`main`: attributes read from the empty tree, hooks and filters off). Blocking: call them on the engine's `Blocking`.
extension GitWorkspace {
    /// The parents of `sha` (`rev-list --parents -n 1`); empty for a root commit. Throws when the repository has no such commit.
    public func commitParents(_ sha: String) throws -> [String] {
        try Self.fullSHA(sha)
        let out = try main.run(["rev-list", "--parents", "-n", "1", sha, "--"], allowFailure: true)
        guard out.status == 0 else { throw GitError.failed(command: "rev-list --parents", status: out.status, stderr: "no commit \(sha.prefix(12))") }
        let fields = out.text.split(separator: " ").map(String.init)
        guard fields.first == sha else { throw GitError.failed(command: "rev-list --parents", status: -1, stderr: "unexpected output") }
        let parents = Array(fields.dropFirst())
        for parent in parents { try Self.validCommit(parent) }
        return parents
    }

    /// Ruling 42: moves `GitFetch.remoteRef` to `tip` only from `expected` (nil: it must not exist yet), `--no-deref`; false when
    /// it moved meanwhile. Both must be full object names of commits the repository has.
    public func moveRemoteMainRef(to tip: String, expecting expected: String?) throws -> Bool {
        try Self.fullSHA(tip)
        if let expected { try Self.fullSHA(expected) }
        guard try hasCommit(tip) else { return false }
        let out = try main.run(["update-ref", "--no-deref", GitFetch.remoteRef, tip, expected ?? ""], allowFailure: true)
        return out.status == 0
    }

    /// Ruling 38: only a full object name (40 or 64 lowercase hex), never an abbreviation git would resolve for us.
    static func fullSHA(_ sha: String) throws {
        guard RemoteCommit.isSHA(sha) else { throw GitError.failed(command: "commit \(sha.prefix(40))", status: -1, stderr: "not a full commit sha") }
    }

    /// The tree of the clean automatic merge of `a` and `b` (`merge-tree --write-tree`, exit 0), or nil when it conflicts or
    /// either is missing.
    func cleanMergeTree(_ a: String, _ b: String) throws -> String? {
        let merged = try main.run(["merge-tree", "--write-tree", "--no-messages", a, b], allowFailure: true)
        guard merged.status == 0, let first = merged.text.split(separator: "\n").first else { return nil }
        let tree = String(first)
        return RemoteCommit.isSHA(tree) ? tree : nil
    }

    /// The tree of `sha`, or nil when the repository has no such commit.
    func commitTree(_ sha: String) throws -> String? {
        try Self.validCommit(sha)
        let out = try main.run(["rev-parse", "--verify", "--quiet", "\(sha)^{tree}"], allowFailure: true)
        return out.status == 0 && !out.text.isEmpty ? out.text : nil
    }

    /// Route (d)'s check: `sha` has exactly two parents and its tree is the conflict-free automatic merge of them (`git
    /// merge-tree --write-tree`): nothing of its own is hidden in the merge. False for anything else, or a commit not here.
    public func isCleanMerge(_ sha: String) throws -> Bool {
        let parents: [String]
        do { parents = try commitParents(sha) } catch let e as GitError where !e.isRepositoryRefusal { return false }
        guard parents.count == 2, let tree = try commitTree(sha), let merged = try cleanMergeTree(parents[0], parents[1]) else { return false }
        return merged == tree
    }

    /// Ruling 39: every ancestry question on the trust path is answered "yes" or "no" by git, or it throws: never a failed or
    /// timed-out `merge-base` read as "no" (the public `isAncestor` does that, which a negation would turn into trust). Full SHAs.
    public func strictlyIsAncestor(_ ancestor: String, of descendant: String) throws -> Bool {
        try Self.fullSHA(ancestor); try Self.fullSHA(descendant)
        return try Self.isAncestor(main, ancestor, of: descendant)
    }

    /// Whether the repository has `sha` as a commit (`rev-parse --verify --quiet <sha>^{commit}`: exit 1 is "missing"); any
    /// other failure throws (Ruling 40, M3).
    public func hasCommit(_ sha: String) throws -> Bool {
        try Self.fullSHA(sha)
        let out = try main.run(["rev-parse", "--verify", "--quiet", "\(sha)^{commit}"], allowFailure: true)
        guard out.status == 0 || out.status == 1 else {
            throw GitError.failed(command: "cat-file -e", status: out.status, stderr: String(out.stderr.prefix(2000)))
        }
        return out.status == 0
    }

    /// Rulings X8-37 (2), X8-38, 38 and 39: whether `sha` — associated by GitHub with a merged PR whose head is `head` — carries
    /// only the PR's own content, judged against `base`, the trusted `main` tip before the PR came back (the engine's local
    /// `main`), and `prBase`, the PR's own `base.sha` as GitHub reports it:
    /// - in the PR's range: the head or an ancestor of it that is an ancestor of neither `base` nor `prBase` (history below
    ///   either gets no trust from the PR; it must be trusted on `main` on its own);
    /// - a squash (one parent `P`): its tree is the clean automatic merge of `P` and the head (`merge-tree --write-tree P head`)
    ///   — an honest squash after `main` moved on matches; one that reverts what `P` gained after the head's base does not, even
    ///   when its tree equals the head's;
    /// - a merge commit: exactly two parents, the head the SECOND, the first `base` itself, on `base`'s history, or
    ///   `otherParentTrusted` (a commit of this fetch already judged trusted, as route (d)), and a tree that is the clean
    ///   automatic merge of the two (`isCleanMerge`) — never a tree merely equal to the head's.
    /// Only full SHAs. A commit, head, base or PR base the repository does not have: false. Every ancestry question is
    /// `strictlyIsAncestor` (Ruling 39): git's failure throws, and the caller treats a thrown error as untrusted.
    public func prContentMatches(_ sha: String, head: String, base: String, prBase: String,
                                 otherParentTrusted: (String) throws -> Bool = { _ in false }) throws -> Bool {
        try Self.fullSHA(sha); try Self.fullSHA(head); try Self.fullSHA(base); try Self.fullSHA(prBase)
        guard try hasCommit(sha), try hasCommit(head), try hasCommit(base), try hasCommit(prBase), let tree = try commitTree(sha) else {
            return false
        }
        if try strictlyIsAncestor(sha, of: head) {
            return try !strictlyIsAncestor(sha, of: base) && !strictlyIsAncestor(sha, of: prBase)
        }
        let parents = try commitParents(sha)
        if parents.count == 1 {
            return try cleanMergeTree(parents[0], head) == tree
        }
        guard parents.count == 2, parents[1] == head else { return false }
        let other = parents[0]
        guard try other == base || strictlyIsAncestor(other, of: base) || otherParentTrusted(other) else { return false }
        return try isCleanMerge(sha)
    }

    /// How many commits `to` has that `from` does not (`rev-list --count to ^from`); throws when git cannot tell.
    public func newCommitCount(from: String, to: String) throws -> Int {
        try Self.fullSHA(from); try Self.fullSHA(to)
        let out = try main.run(["rev-list", "--count", to, "^\(from)", "--"], allowFailure: true)
        guard out.status == 0, let n = Int(out.text) else {
            throw GitError.failed(command: "rev-list --count", status: out.status, stderr: String(out.stderr.prefix(2000)))
        }
        return n
    }

    /// The commits `to` has that `from` does not, parents before children (`rev-list --topo-order --reverse`: Ruling 39 —
    /// never by date, which the author sets), at most `limit`. Throws when git cannot tell.
    public func newCommits(from: String, to: String, limit: Int) throws -> [String] {
        try Self.fullSHA(from); try Self.fullSHA(to)
        guard try newCommitCount(from: from, to: to) <= limit else {
            throw GitError.failed(command: "rev-list", status: -1, stderr: "more than \(limit) new commits")
        }
        let out = try main.run(["rev-list", "--topo-order", "--reverse", to, "^\(from)", "--"], allowFailure: true, maxOutput: (limit + 1) * 70)
        guard out.status == 0 else { throw GitError.failed(command: "rev-list", status: out.status, stderr: String(out.stderr.prefix(2000))) }
        let shas = out.text.split(separator: "\n").map(String.init)
        for sha in shas { try Self.fullSHA(sha) }
        return shas
    }
}
