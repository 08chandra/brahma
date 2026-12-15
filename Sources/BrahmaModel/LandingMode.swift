import Foundation
import GRDB
import BrahmaSafety
import BrahmaFoundation

/// How a company's approved items reach `main` (Plan X8). `local`: the merge queue fast-forwards the workspace's `main` itself.
/// `pr`: the queue pushes the verified commit to a `brahma/<KEY>` branch on GitHub and opens a pull request; `main` moves only
/// when that PR is merged there. Stored on `company.landing`; changed only through `Store.setLanding`.
public enum LandingMode: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case local, pr

    /// The channel actions a github channel must be granted before PR mode can be switched on.
    public static let requiredActionTypes: Set<String> = ["push-branch", "open-pr", "comment"]
    /// The further action `--engine-merge` needs: the engine merges a mergeable PR itself.
    public static let engineMergeActionType = "merge-pr"

    /// What `brahma company landing <co> pr` says while no connected github channel grants the required actions.
    public static let needsChannelText = "PR mode needs a github channel with a grant for push-branch (brahma/), open-pr and comment; "
        + "see brahma accounts grant"
    /// What `pr` says while the push token is flagged a test key (Ruling X8-17/X8-19: a test key may have been put in an agent's
    /// environment, so it can never be the push credential).
    public static let tokenNotEngineOnlyText = "GITHUB_PUSH_TOKEN must be an engine-only secret; re-set it without --test"
    /// What `--engine-merge` says without a `merge-pr` grant.
    public static let needsMergeGrantText = "--engine-merge needs a grant for \(engineMergeActionType); see brahma accounts grant"
}
