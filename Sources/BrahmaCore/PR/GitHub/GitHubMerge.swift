import Foundation

/// How GitHub merges a pull request (`merge_method`).
public enum MergeMethod: String, Codable, CaseIterable, Sendable {
    case merge, squash, rebase

    /// Controller Ruling X8-47: the method of EVERY merge the engine presses — squash, or none (nil when the repository does
    /// not allow squash merges; the merge is then held for the owner, who may merge it any way they choose). Only a squash lands
    /// exactly one commit on the default branch whose title and message are the engine's own (`MergePullRequest.engineText`):
    /// a merge commit keeps every one of the item's commits (their agent-written messages) in the default branch's history,
    /// and a rebase lands them directly — GitHub closes an issue for a closing keyword (`Fixes #3`) in any commit that reaches
    /// the default branch, and only the PR's own `Fixes #n` may close one (plan, Architecture: Import). Ruling X8-45′'s
    /// squash-only rule for an item that carries taint is now every item's.
    public static func forEngine(_ info: RepoInfo) -> MergeMethod? {
        info.allowSquashMerge ? .squash : nil
    }
}

/// GitHub's closing keywords (Ruling X8-47): `close`, `closes`, `closed`, `fix`, `fixes`, `fixed`, `resolve`, `resolves`,
/// `resolved`, any case, followed by an issue reference (`#3`, `owner/repo#3`, an issue URL, `GH-3`).
public enum GitHubClosing {
    /// Ruling X8-49 (b): no word boundaries — `hotfixes #3` counts too; over-matching only costs the engine's title.
    private static let keyword = #"(?i)(close|fix|resolve)"#
    private static let reference = #"(?i)(#|/|gh-[0-9])"#

    /// Whether GitHub could read `text` as closing an issue. Deliberately broad: any closing keyword anywhere (inside a word too)
    /// together with anything that could be an issue reference anywhere (`#`, a `/`, `GH-<digit>`) counts, so no spelling GitHub
    /// accepts (`Fixes: #3`, `fixes o/r#3`, a URL) slips through; `Fix the login bug` does not. Judged on the compatibility form
    /// with format characters dropped (Ruling X8-49 (b)): `cloſes`, `ﬁxes`, `clo<ZWSP>ses` and a fullwidth `＃` are caught.
    public static func mayClose(_ text: String) -> Bool {
        let t = PRBody.dropFormat(text.precomposedStringWithCompatibilityMapping)
        return t.range(of: keyword, options: .regularExpression) != nil && t.range(of: reference, options: .regularExpression) != nil
    }
}

/// The body of `PUT /repos/{o}/{r}/pulls/{n}/merge` (the `merge-pr` action), and all of it: the head commit the owner approved
/// (`sha`: GitHub refuses with 409 if the branch moved since), the method (always `squash`, Ruling X8-47), and the commit
/// title and message (`commit_title`, `commit_message`: `MergePullRequest.engineText`, Rulings 47 and X8-47), so GitHub's
/// default message (the PR title, every commit message of the branch) never reaches the default branch. There is no other field — no bypass, no admin override —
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

    /// Controller Ruling X8-47: the `commit_title` and `commit_message` of every engine merge (a squash: `MergeMethod.forEngine`),
    /// so GitHub's default text — for a squash, every commit message of the branch — never reaches the default branch. An item
    /// that carries taint: `<KEY>: (untrusted)` for both (Ruling 47). Otherwise the title is `<KEY>: <title> (PR <n>)` (no `#`: a
    /// `#<n>` after a title saying `Fix …` would read as a reference), and the
    /// message the engine's fixed sentence. Each text is the first of its candidates `GitHubClosing.mayClose` finds nothing in
    /// (the title without the item's title, then without the key; the bare `(untrusted)`): neither can ever close an issue —
    /// only the PR's own `Fixes #n` (its body) does.
    ///
    /// Ruling X8-49 (a): the item's title is cleaned first — format characters (bidi controls, zero-width) dropped, every skip-CI
    /// token removed (`[skip ci]`, `[ci skip]`, `[no ci]`, `[skip actions]`, `[actions skip]`, `skip-checks: true`: GitHub
    /// would skip the default branch's workflows for the squash), white space one space — then flattened to 200 characters and
    /// neutralised as the PR title is (`PRBody.neutralise`: `@`, `#`, `://`, `GH-<digit>`). The whole title is at most `maxTitle`.
    public static func engineText(key: String, title: String, number: Int, tainted: Bool) -> (title: String, message: String) {
        func safe(_ candidates: [String]) -> String {
            let pick = candidates.first { !GitHubClosing.mayClose($0) && !hasSkipCI($0) } ?? candidates[candidates.count - 1]
            return pick.count > maxTitle ? String(pick.prefix(maxTitle)) : pick
        }
        if tainted {
            let text = safe([untrustedText(key: key), "(untrusted)"])
            return (text, text)
        }
        let flat = PRBody.neutralise(Store.flat(cleanTitle(title), max: 200))
        return (safe((flat.isEmpty ? [] : ["\(key): \(flat) (PR \(number))"]) + ["\(key) (PR \(number))", "Pull request \(number)"]),
                "Landed by Brahma from pull request \(number).")
    }

    /// The longest `commit_title` the engine sends (the card shows it whole: `PRActionCard.commitTitleMax`).
    public static let maxTitle = 512

    /// GitHub's skip-CI tokens in a commit message, any case and spacing.
    static let skipCIPattern = #"(?i)\[\s*(skip\s+ci|ci\s+skip|no\s+ci|skip\s+actions|actions\s+skip)\s*\]|skip-checks\s*:\s*true"#

    /// Whether `text` holds a skip-CI token (on its compatibility form, format characters dropped).
    public static func hasSkipCI(_ text: String) -> Bool {
        PRBody.dropFormat(text.precomposedStringWithCompatibilityMapping).range(of: skipCIPattern, options: .regularExpression) != nil
    }

    /// The item's title without format characters or skip-CI tokens, white space one space, trimmed.
    static func cleanTitle(_ title: String) -> String {
        var t = PRBody.dropFormat(title)
        // Repeated: removing one token may join the halves of another (`[skip [skip ci]ci]`).
        while let r = t.range(of: skipCIPattern, options: .regularExpression) { t.replaceSubrange(r, with: " ") }
        while hasSkipCI(t) {
            t = PRBody.dropFormat(t.precomposedStringWithCompatibilityMapping)
            while let r = t.range(of: skipCIPattern, options: .regularExpression) { t.replaceSubrange(r, with: " ") }
        }
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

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
