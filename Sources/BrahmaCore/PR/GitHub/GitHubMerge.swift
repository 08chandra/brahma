import Foundation

/// How GitHub merges a pull request (`merge_method`). The engine takes the repository's own choice, read fresh
/// (`allow_merge_commit`, `allow_squash_merge`, `allow_rebase_merge`), preferring a merge commit, then squash, then rebase.
public enum MergeMethod: String, Codable, CaseIterable, Sendable {
    case merge, squash, rebase

    /// The method the repository allows, in that order of preference; nil when it allows none (the engine never changes the
    /// repository's settings to make one allowed).
    public static func preferred(_ info: RepoInfo) -> MergeMethod? {
        if info.allowMergeCommit { return .merge }
        if info.allowSquashMerge { return .squash }
        if info.allowRebaseMerge { return .rebase }
        return nil
    }

    /// Ruling X8-45′: the method for an item that carries taint — squash only. A rebase lands the item's own commits under
    /// their own (agent-written) messages, and a merge commit keeps every one of them in `main`'s history too; only a squash
    /// leaves one commit whose title and message are `<KEY>: (untrusted)`. nil when the repository does not allow squash
    /// merges (the merge is then held for the owner).
    public static func preferredKeyOnly(_ info: RepoInfo) -> MergeMethod? {
        info.allowSquashMerge ? .squash : nil
    }
}

/// The body of `PUT /repos/{o}/{r}/pulls/{n}/merge` (the `merge-pr` action), and all of it: the head commit the owner approved
/// (`sha`: GitHub refuses with 409 if the branch moved since), the method, and — Ruling 47, only for an item that carries taint
/// — the commit title and message (`commit_title`, `commit_message`: `<KEY>: (untrusted)`), so GitHub's default message (the
/// PR title, the branch) never puts an untrusted title onto `main`. There is no other field — no bypass, no admin override —
/// and none can be added by a caller; an absent title or message is left out of the JSON.
public struct MergePullRequest: Equatable, Sendable, Encodable {
    public let sha: String
    public let mergeMethod: MergeMethod
    public let commitTitle: String?
    public let commitMessage: String?

    public init(sha: String, mergeMethod: MergeMethod, commitTitle: String? = nil, commitMessage: String? = nil) {
        self.sha = sha; self.mergeMethod = mergeMethod; self.commitTitle = commitTitle; self.commitMessage = commitMessage
    }

    /// Ruling 47: the title and message of the merge of an item that carries taint — its key and `(untrusted)`, nothing an
    /// agent or an outside account wrote.
    public static func untrustedText(key: String) -> String { "\(key): (untrusted)" }

    private enum CodingKeys: String, CodingKey {
        case sha, mergeMethod = "merge_method", commitTitle = "commit_title", commitMessage = "commit_message"
    }
}

/// GitHub's answer to a merge (`200 { sha, merged, message }`): `sha` is the commit `main` now points at for this PR (the merge
/// commit, the squashed commit, or the last rebased one).
public struct GitHubMergeResult: Equatable, Sendable {
    public var sha: String
    public var merged: Bool
    public var message: String

    public init(sha: String, merged: Bool, message: String) { self.sha = sha; self.merged = merged; self.message = message }
}
