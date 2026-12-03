import Foundation

/// What the remote `main` fetch (Plan X8 Task 6) asks of the company's own repository after a fetch, through the hardened git
/// (`main`: attributes read from the empty tree, hooks and filters off). Blocking: call them on the engine's `Blocking`.
extension GitWorkspace {
    /// The parents of `sha` (`rev-list --parents -n 1`); empty for a root commit. Throws when the repository has no such commit.
    public func commitParents(_ sha: String) throws -> [String] {
        try Self.validCommit(sha)
        let out = try main.run(["rev-list", "--parents", "-n", "1", sha, "--"], allowFailure: true)
        guard out.status == 0 else { throw GitError.failed(command: "rev-list --parents", status: out.status, stderr: "no commit \(sha.prefix(12))") }
        let fields = out.text.split(separator: " ").map(String.init)
        guard fields.first == sha else { throw GitError.failed(command: "rev-list --parents", status: -1, stderr: "unexpected output") }
        let parents = Array(fields.dropFirst())
        for parent in parents { try Self.validCommit(parent) }
        return parents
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
        guard parents.count == 2, let tree = try commitTree(sha) else { return false }
        let merged = try main.run(["merge-tree", "--write-tree", "--no-messages", parents[0], parents[1]], allowFailure: true)
        guard merged.status == 0, let first = merged.text.split(separator: "\n").first else { return false }
        return String(first) == tree
    }

    /// Rulings X8-37 (2) and X8-38: whether `sha` — associated by GitHub with a merged PR whose head is `head` — carries only
    /// the PR's own content, judged against `base`, the trusted `main` tip before the PR came back (the engine's local `main`):
    /// - in the PR's range: the head or an ancestor of it that is NOT an ancestor of `base` (history below the base gets no
    ///   trust from the PR; it must be trusted on `main` on its own);
    /// - a squash: exactly the head's tree;
    /// - a merge commit: exactly two parents, the head the SECOND, the first `base` itself, on `base`'s history, or
    ///   `otherParentTrusted` (a commit of this fetch already judged trusted, as route (d)), and a tree that is the clean
    ///   automatic merge of the two (`isCleanMerge`).
    /// A commit, head or base the repository does not have: false. The caller treats a thrown error as untrusted.
    public func prContentMatches(_ sha: String, head: String, base: String,
                                 otherParentTrusted: (String) throws -> Bool = { _ in false }) throws -> Bool {
        try Self.validCommit(sha); try Self.validCommit(head); try Self.validCommit(base)
        guard let tree = try commitTree(sha), let headTree = try commitTree(head), try commitTree(base) != nil else { return false }
        if try isAncestor(sha, of: head) {
            return try !isAncestor(sha, of: base)
        }
        if tree == headTree { return true }
        let parents = try commitParents(sha)
        guard parents.count == 2, parents[1] == head else { return false }
        let other = parents[0]
        guard try other == base || isAncestor(other, of: base) || otherParentTrusted(other) else { return false }
        return try isCleanMerge(sha)
    }
}
