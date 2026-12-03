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

    /// Ruling X8-37 (2): whether `sha` — associated by GitHub with a merged PR whose head is `head` — carries only the head's
    /// content: it is the head or an ancestor of it; or a squash with exactly the head's tree; or a merge commit with the head as
    /// a parent whose tree is the clean automatic merge of its parents. A commit or head the repository does not have: false.
    public func prContentMatches(_ sha: String, head: String) throws -> Bool {
        try Self.validCommit(sha); try Self.validCommit(head)
        guard let tree = try commitTree(sha), let headTree = try commitTree(head) else { return false }
        if sha == head { return true }
        if try isAncestor(sha, of: head) { return true }
        if tree == headTree { return true }
        let parents = try commitParents(sha)
        guard parents.contains(head) else { return false }
        return try isCleanMerge(sha)
    }
}
