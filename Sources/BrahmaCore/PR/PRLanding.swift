import Foundation
import GRDB

/// Where one item's PR landing is (Plan X8). Written by the engine's PR step; the item's merge request stays open until the PR
/// is merged upstream and the fetched `main` carries the pushed commit.
public enum PRLandingState: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case pushing, pushed, opening, open, checksFailed, changesRequested, mergeable, merging, merged, closedUpstream, abandoned

    /// Still being watched: not yet merged, closed upstream or abandoned.
    public var isOpen: Bool { !Self.closed.contains(self) }

    static let closed: Set<PRLandingState> = [.merged, .closedUpstream, .abandoned]
}

/// Whose words a landing's hold carries (Ruling X8-36): recorded with the hold, never read back from its text. The owner's
/// alert marks a `remote` hold `GitHub said:`.
public enum PRHoldOrigin: String, Codable, Equatable, Sendable, DatabaseValueConvertible {
    /// Brahma's own words.
    case engine
    /// GitHub's, or git's talking to GitHub: a refused push or credential, a refused open or merge.
    case remote
}

/// One item's pull request on GitHub, table `prLanding` (`"vX5-pr"`). One row per item: a resubmit updates it.
public struct PRLanding: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "prLanding"

    public var itemId: String
    public var companyId: String
    /// `brahma/<KEY>`.
    public var branch: String
    /// The verified commit the engine pushed (rebased onto the recorded `main`, secret-scanned).
    public var pushedSHA: String
    public var prNumber: Int? = nil
    public var prURL: String? = nil
    public var state: PRLandingState
    public var lastPolled: Date? = nil
    /// Why the landing waits or is held. A plain write is Brahma's own passing word (`durableHold` false, `holdOrigin` engine;
    /// nil clears both); a hold for good or GitHub's words are recorded with `hold(_:durable:origin:)`.
    public var lastError: String? = nil {
        didSet { durableHold = false; holdOrigin = lastError == nil ? nil : .engine }
    }
    /// Ruling X8-36 (`"vX5-pr-5"`): the hold `lastError` records is for good — no retry soon lifts it: GitHub refused the push
    /// (the branch moved, a stale lease, a hook), the push's credential, the open or the merge; a PR Brahma did not open is on
    /// the branch; the branch moved outside Brahma; a merge Brahma cannot press. Set by the code that knows (a porcelain flag,
    /// a status, the helper asked again), never read from the text.
    public var durableHold: Bool = false
    /// Whose words `lastError` carries (`"vX5-pr-5"`); nil when there is no hold.
    public var holdOrigin: PRHoldOrigin? = nil
    /// The merge commit (or `pushedSHA` for a rebase merge) once GitHub reports the PR merged.
    public var mergedSHA: String? = nil
    public var updatedAt: Date
    /// `PRBody.contentDigest` of the title and body the engine sent with its `open-pr` (`"vX5-pr-3"`): a PR on the branch is the
    /// engine's only when its content matches (Ruling 28). Nil until the engine has sent one.
    public var openDigest: String? = nil
    /// Ruling X8-31′ (`"vX5-pr-4"`): while a resubmit is `pushing` to the landing's own PR branch, the commit Brahma last pushed
    /// there and recorded — the only one its `--force-with-lease` may replace. Nil for a first push.
    public var leaseSHA: String? = nil
    /// Task 11 (`"vX5-pr-15"`, `PRFirstPushPassRate`): the commit this landing first pushed (a resubmit while it is open keeps
    /// it; a restart after a close sets the new one), whether its checks were judged yet, and how many of the item's landings
    /// were judged passed or failed on their first push (`Store.judgeFirstPush`).
    public var firstPushSHA: String? = nil
    public var firstPushJudged: Bool = false
    public var firstPushPassed: Int = 0
    public var firstPushFailed: Int = 0

    public init(itemId: String, companyId: String, branch: String, pushedSHA: String, prNumber: Int? = nil, prURL: String? = nil,
                state: PRLandingState, lastPolled: Date? = nil, lastError: String? = nil, mergedSHA: String? = nil, updatedAt: Date,
                openDigest: String? = nil, leaseSHA: String? = nil, durableHold: Bool = false, holdOrigin: PRHoldOrigin? = nil) {
        self.itemId = itemId
        self.companyId = companyId
        self.branch = branch
        self.pushedSHA = pushedSHA
        self.prNumber = prNumber
        self.prURL = prURL
        self.state = state
        self.lastPolled = lastPolled
        self.lastError = lastError
        self.mergedSHA = mergedSHA
        self.updatedAt = updatedAt
        self.openDigest = openDigest
        self.leaseSHA = leaseSHA
        self.durableHold = durableHold
        self.holdOrigin = lastError == nil ? nil : (holdOrigin ?? .engine)
    }

    /// Records a hold with what is known about it (Ruling X8-36): `durable` when no retry soon lifts it, `origin` whose words
    /// `why` carries.
    public mutating func hold(_ why: String, durable: Bool, origin: PRHoldOrigin) {
        lastError = why
        durableHold = durable
        holdOrigin = origin
    }
}
