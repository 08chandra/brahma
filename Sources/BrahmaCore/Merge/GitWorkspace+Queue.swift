import Foundation
import BrahmaSafety

/// The git methods the merge queue uses (Plan 4a Task 1b). Every one goes through 3a's hardened command (`GitWorkspace`'s `main`
/// for the workspace repository, `engineCommand` for the engine's own merge repository): forced `-c` overrides, no global config,
/// attributes from the empty tree, the repository config allowlist. No method builds its own argv for a bare `git`.
///
/// The queue's rebase and merge work is done in the engine's merge repository (`<home>/run/merge/<companyId>.git`, made afresh,
/// fed by SHA, fsck'd), exactly as 3a's `landVerified` does, never in a checkout inside the agent-writable workspace
/// (`<ws>/.brahma/wt/.merge` was retired by 3a). The finished candidate's objects go back to the workspace by bundle
/// (`handBack`), where the secret scan, the export for the check and the landing read them. The caller holds the company's
/// `GitLock`; the methods that move `main` also take 3a's main lock (shared with owner accepts and quarantines).
public enum FastForwardResult: Equatable, Sendable {
    case ok
    /// `main` moved, but the root checkout could not follow it (its files and index still hold the old tree). Nothing is rolled
    /// back; the caller records the landing and holds the queue for the owner (never an index-only update that would make
    /// the old files look like the owner's edits).
    case mainMovedRootBehind
    /// The root checkout's own edits (an untracked file in the way, a modified one) stop the fast-forward; nothing moved.
    case blockedByLocalChanges
    /// `main` is not an ancestor of the commit (it moved): nothing moved.
    case notFastForward
    /// The root checkout is not on `main` (`ref`, or "a detached HEAD"): nothing moved.
    case rootNotOnMain(ref: String)
}

/// What building a candidate (the item's verified commit on top of `main`) came to.
enum CandidateResult: Equatable, Sendable {
    /// `rebased` is the verified commit replayed on the base (the commit itself when the base is already its ancestor);
    /// `candidate` is what lands: `rebased`, or the `--no-ff` merge commit over it.
    case built(rebased: String, candidate: String)
    /// The rebase conflicted; `files` are exact names (NUL-split), `mainSide` is the base.
    case conflict(files: [String], mergeBase: String, mainSide: String)
}

extension GitWorkspace {
    // MARK: Reads

    /// The commit `rev` names, nil when there is none. `main` means `refs/heads/main` (a tag called `main` never stands in).
    public func revParse(_ rev: String) throws -> String? {
        try Self.validRef(rev)
        return try head(of: rev == "main" ? Self.mainRef : rev)
    }

    /// `git rev-list --count <range>`.
    public func revListCount(_ range: String) throws -> Int {
        try Self.validRef(range)
        let out = try main.run(["rev-list", "--count", range])
        guard let n = Int(out.text) else {
            throw GitError.failed(command: "rev-list --count", status: -1, stderr: "unreadable count")
        }
        return n
    }

    /// `git diff --shortstat <base> <head>` (` 1 file changed, 1 insertion(+)`; empty when nothing differs).
    public func shortstat(base: String, head: String) throws -> String {
        try Self.validRef(base); try Self.validRef(head)
        return try main.run(["diff", "--shortstat", "--no-ext-diff", "--no-textconv", base, head]).text
    }

    /// The full ref the root checkout is on; nil for a detached `HEAD`.
    public func rootBranch() throws -> String? { try checkedOutRef() }

    /// Writes one of the engine's own refs (`refs/brahma/...`): the pre-merge marker, say. Nothing else is accepted.
    public func updateRef(_ ref: String, to commit: String) throws {
        try Self.validRef(ref); try Self.validCommit(commit)
        guard PathBytes.hasPrefix(ref, "refs/brahma/"), !ref.contains("..") else {
            throw GitError.failed(command: "update-ref \(ref.prefix(60))", status: -1, stderr: "only refs/brahma/ refs are written here")
        }
        try main.run(["update-ref", "--no-deref", ref, commit])
    }

    // MARK: The root checkout
    //
    // There is deliberately no method that commits what is uncommitted at the root onto `main`: 3a quarantines it
    // (`quarantineRoot`) and it reaches `main` only through the owner's accept (Plan 4a Task 1b fix round, ruling S1).
    // `restoreMain` below commits such edits only onto the *foreign* tip it saves, never onto `main`.

    /// Where the main guard keeps a tip of `main` that was not the engine's (`refs/brahma/foreign/<yyyyMMdd-HHmmss>-<n>`), and an
    /// adopt a head that it takes out of `main` (`keepLeaving`). The engine never deletes one.
    static let foreignPrefix = "refs/brahma/foreign/"
    /// Where a take-out keeps its commit until the owner has pushed it, when the company lands by pull requests (`Store.takeOutOfMain`).
    static let takeOutPrefix = "refs/brahma/take-out/"

    /// Keeps `commit` under `refs/brahma/foreign/<stamp>-<n>`, `n` the smallest free suffix (created, never overwritten).
    func saveForeign(_ commit: String, stamp: String, under prefix: String = foreignPrefix) throws -> String {
        let zero = String(repeating: "0", count: commit.count)
        for n in 1...999 {
            let name = prefix + "\(stamp)-\(n)"
            let out = try main.run(["update-ref", "--no-deref", name, commit, zero], allowFailure: true)
            if out.status == 0 { return name }
            if out.timedOut { throw GitTimedOut(command: "update-ref") }
            // The next name only when this one is taken; any other failure would meet the next one too.
            guard try main.run(["rev-parse", "--verify", "--quiet", name], allowFailure: true).status == 0 else {
                throw GitError.failed(command: "update-ref \(name)", status: out.status, stderr: String(out.stderr.prefix(2000)))
            }
        }
        throw GitError.failed(command: "update-ref foreign", status: -1, stderr: "no free foreign ref name")
    }

    /// A head that an adopt takes out of `main`, the ref that keeps it, and how many of its commits the new `main` has not.
    struct LeftMain: Equatable, Sendable {
        var head: String
        var ref: String
        var commits: Int
        /// The engine's own folders that head tracks: with one it cannot be adopted as it is.
        var engineNames: [String]
    }

    /// Before the owner's adopt makes `new` the record of `main`: of `heads` (the recorded one, and `main` as it stands) each that `new`
    /// does not contain is kept (`saveForeign`). In no ref any more its commits would be lost, and the guard would call that right.
    /// One that another kept head contains needs no ref of its own. A commit that is no longer in the repository is passed
    /// over: there is nothing to keep. Everything else that cannot be said or saved throws, and nothing may then be adopted (a ref that was
    /// made by then stays).
    func keepLeaving(_ heads: [String], for new: String, stamp: String) throws -> [LeftMain] {
        var leaving: [String] = []
        for head in heads where !leaving.contains(head) {
            if try head == new || !hasCommit(head) || strictlyIsAncestor(head, of: new) { continue }
            if try leaving.contains(where: { try strictlyIsAncestor(head, of: $0) }) { continue }
            leaving = try leaving.filter { try !strictlyIsAncestor($0, of: head) } + [head]
        }
        let counted = try leaving.map { (head: $0, commits: try revListCount("\(new)..\($0)"), names: try engineNames(trackedBy: $0)) }
        return try counted.map { LeftMain(head: $0.head, ref: try saveForeign($0.head, stamp: stamp), commits: $0.commits, engineNames: $0.names) }
    }

    /// What the main guard saved and put back (`restoreMain`).
    public struct ForeignRestore: Equatable, Sendable {
        /// The engine's ref holding the other tip (with the root's uncommitted edits committed on top, when there were any).
        public var ref: String
        public var savedCommit: String
        /// The root checkout was on `main` and was reset to the recorded head; false when it was left alone: it sat elsewhere,
        /// or holds files that cannot be saved (`refused`).
        public var rootReset: Bool
        /// The ref the root checkout is on when it was left alone (nil for a detached `HEAD`, or when `rootReset`).
        public var rootRef: String?
        /// The files in a root on `main` that could not be saved; its files still hold the other tip then.
        var refused: [UnsafeEngineFile] = []
        /// Why the files of a root on `main` did not follow, when git itself failed there.
        var behind: String?
        /// What only the root's index had, or that it could not be saved: then nothing else has it, and the root was left alone for that.
        var staged: StagedWork?
        var stagedUnsaved = false
        /// The engine's folders that the other tip tracks: with one it cannot be adopted as it is.
        var engineNames: [String] = []
    }

    /// The main guard's restore (Plan 4a Task 3), under main's lock: `main` must still be `foreignTip` and the record must still
    /// stand (`recordStillStands`, read under this lock: `adopt-main` and 3a's quarantine accept write the record, and the
    /// accept its pending head, under main's lock, so a move of theirs since the guard's read is seen here); nil when either
    /// moved, or the root was switched while it was being saved (the next tick looks at it afresh). Then
    /// 1. with the root on `main` and dirty, its uncommitted edits are committed on top of `foreignTip` in a private index
    ///    (`quarantineRoot`'s way, `.brahma/` left out), and what only its index has is kept beside it (`stagedWork`), so the owner loses
    ///    nothing;
    /// 2. the tip (that commit, else `foreignTip`) goes under `refs/brahma/foreign/<stamp>-<n>`, `n` the smallest free suffix
    ///    (created, never overwritten);
    /// 3. `main` goes back to `recorded` by compare-and-swap against `foreignTip` (a symbolic `main` is refused: nil, the guard
    ///    leaves it to 3a's alert);
    /// 4. a root on `main` is reset to `recorded` (`resetRoot`: the saved files `recorded` does not have go, what was not
    ///    saved stays); a root elsewhere, or one with a file or an index that cannot be saved, is not touched (its files, index and
    ///    `HEAD` stay, but for the engine's own folders in the index: `leaveForeignEngineFiles`).
    /// Between 2 and 3 `say` tells the owner; when it throws, `main` does not move. It returns what takes those words back, run when `main`
    /// surely stayed. After 3 nothing throws: files that did not follow are in the result (`behind`).
    /// Authors and subjects are never read: only the record decides what `main` is.
    func restoreMain(to recorded: String, from foreignTip: String, stamp: String, recordStillStands: () throws -> Bool,
                     say: (ForeignRestore) throws -> () -> Void = { _ in {} }) throws -> ForeignRestore? {
        try Self.validCommit(recorded); try Self.validCommit(foreignTip)
        guard stamp.range(of: "^[0-9]{8}-[0-9]{6}$", options: .regularExpression) != nil else {
            throw GitError.failed(command: "restore main", status: -1, stderr: "invalid stamp")
        }
        return try withMainLock {
            guard try head(of: Self.mainRef) == foreignTip, try !mainIsSymbolic(), try recordStillStands() else { return nil }
            var rootRef = try checkedOutRef()
            let onMain = rootRef == Self.mainRef
            // Re-review minor 3: the root is checked before any ref moves, so a refusal leaves `main` and the foreign refs alone.
            if onMain { try requireCompanyRoot(command: "reset the root checkout") }
            var saved = foreignTip
            var refused: [UnsafeEngineFile] = []
            var staged: StagedWork?, behind: String?, stagedUnsaved = false
            // Plan S combine (final review, should-fix 4): the root's uncommitted work is saved whatever the helper's status
            // says: the engine snapshots the root itself before the reset and clean below, and keeps it when it differs.
            if onMain {
                let snapshot = try rootSnapshot(over: foreignTip)
                refused = snapshot.refused
                if snapshot.differs {
                    saved = try main.run(["commit-tree", snapshot.tree, "-p", foreignTip, "-m", "Uncommitted changes found in the main checkout when main was restored"]).text
                    try Self.validCommit(saved)
                }
                // An index that cannot be read cannot be saved: then the reset, which forgets it, does not run.
                do { staged = try stagedWork(on: foreignTip, base: snapshot.base, files: snapshot.tree) } catch {
                    behind = "what is staged there could not be saved: \(error)"
                    stagedUnsaved = true
                }
            }
            var resets = onMain && refused.isEmpty && behind == nil
            let leaving = try resets ? savedFiles(in: saved, notIn: recorded) : []
            // What was saved is of a root that stands elsewhere by now. Nothing has moved yet, and nothing was kept or said.
            guard try checkedOutRef() == rootRef else { return nil }
            let names = try leaveForeignEngineFiles(of: foreignTip, for: recorded, rootOnMain: onMain, .restored)
            let ref = try saveForeign(saved, stamp: stamp)
            if let work = staged { staged?.ref = try saveForeign(work.commit, stamp: stamp) }
            func result() -> ForeignRestore {
                ForeignRestore(ref: ref, savedCommit: saved, rootReset: resets, rootRef: resets ? nil : rootRef, refused: refused, behind: behind,
                               staged: staged, stagedUnsaved: stagedUnsaved, engineNames: names)
            }
            let takeBack = try say(result())
            let move = outcome(from: foreignTip, to: recorded) {
                try main.run(["update-ref", "--no-deref", Self.mainRef, recorded, foreignTip], allowFailure: true)
            }
            switch move {
            case .moved: break
            case .elsewhere: takeBack(); return nil
            case .stayed(let why): takeBack(); throw GitError.failed(command: "update-ref \(Self.mainRef)", status: -1, stderr: why)
            case .unknown(let why): throw GitError.failed(command: "update-ref \(Self.mainRef)", status: -1, stderr: why)
            }
            if resets {
                do {
                    if let left = try resetRoot(to: recorded, leaving: leaving) { resets = false; rootRef = left.ref }
                } catch { resets = false; behind = "\(error)" }
            }
            return result()
        }
    }

    /// The root checkout as the engine itself sees it (Plan S combine, final review should-fix 4): its files staged over `base`
    /// in a private index (the quarantine's staging: `main`'s index untouched, `.brahma/` left out), the tree written, and
    /// whether that tree differs from `base`'s. Never the helper's word: what a reset or clean of the root would lose shows
    /// here even when the helper's status says "clean". What `base` tracks under `.brahma/` counts on neither side. `refused` are
    /// the files that could not be staged: they are not in the tree, so `differs` says nothing about them, and no caller may
    /// reset the root while there are any. `base` in the result is the tree of `base` that was compared. The root's own index is not
    /// looked at (`stagedWork`, `indexDiffers`).
    func rootSnapshot(over base: String) throws -> (tree: String, base: String, differs: Bool, refused: [UnsafeEngineFile]) {
        try Self.validCommit(base)
        ensureExclude()
        try? FileManager.default.createDirectory(at: gitTemp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let index = gitTemp.appending(path: "brahma-root-\(UUID().uuidString).index")
        defer { _ = try? EngineFiles.removeNoFollow(index, under: gitTemp) }
        let staged = main.withIndex(index)
        try staged.run(["read-tree", base])
        let baseTree = try dropEngineNames(staged, readFrom: base)
        let refused = try stageRoot(staged)
        let tree = try staged.run(["write-tree"]).text
        return (tree, baseTree, tree != baseTree, refused)
    }

    /// The owner's `adopt-main <commit>` (Plan 4a Task 3); the caller holds main's lock (`withMainLock`, not re-entrant).
    /// `main` moves from `current` to `commit` by compare-and-swap (false when it is no longer `current`, or is symbolic) and a
    /// root checkout on `main` follows (`resetRoot`); one with uncommitted edits refuses (`GitError`), since they would be
    /// overwritten: edited or new files, and what only its index has. A root elsewhere is left alone, but for the engine's own
    /// folders. `commit` must exist in the
    /// repository. `recorded`: the company's record of `main`. When `current` is another commit, its files in those folders may be
    /// the engine's own and stay; those of `recorded` go. All that can refuse comes before the first file goes, `beforeMove` as the
    /// last of it. After `main` has moved nothing throws: `rootBehind` hears why the root's files did not follow.
    ///
    /// When `commit` is `current` without the engine's folders (`isMend`) no file of the owner's changes. So nothing is asked of the root and
    /// nothing in it is reset: staged, edited and new files and a half-done merge stay as they are, and only the engine's folders leave
    /// it (`leaveEngineFolders`).
    func swapMainLocked(to commit: String, expecting current: String, recorded: String?, beforeMove: () throws -> Void = {},
                        rootBehind: (any Error) -> Void = { _ in }) throws -> Bool {
        try Self.validCommit(commit); try Self.validCommit(current)
        guard try head(of: Self.mainRef) == current, try !mainIsSymbolic() else { return false }
        guard try main.run(["cat-file", "-e", "\(commit)^{commit}"], allowFailure: true).status == 0 else {
            throw GitError.failed(command: "cat-file -e", status: -1, stderr: "no such commit in the workspace")
        }
        let onMain = try checkedOutRef() == Self.mainRef
        // Re-review minor 3: checked before `main` moves.
        if onMain { try requireCompanyRoot(command: "reset the root checkout") }
        let follows = try onMain && !isMend(commit, of: current)
        // Plan S combine (final review, should-fix 4): the helper's "clean" is not trusted alone before the reset: the
        // engine's own snapshot of the root must match `current` too.
        if follows {
            let snapshot = try rootSnapshot(over: current)
            try requireSavable(snapshot.refused, command: "adopt main")
            if try isDirty(in: root) || snapshot.differs || indexDiffers(from: current) {
                // A stash resets the checkout to `current`, and a `.brahma` that is a link there takes the place of the whole folder.
                let first = try engineNames(trackedBy: current).isEmpty ? "" : "take Brahma's own folder out of main first (brahma merge take-out), then "
                throw GitError.failed(command: "adopt main", status: -1, stderr: "the main checkout has uncommitted changes; \(first)commit or stash them"
                    + (first.isEmpty ? " first" : ""))
            }
        }
        // The root is `current`, so what `current` has and `commit` does not may go; a file `commit` no longer ignores stays.
        let leaving = try follows ? savedFiles(in: current, notIn: commit) : []
        try refuseEngineNames(in: commit)
        if follows, let left = try rootLeftMain() {
            throw GitError.failed(command: "adopt main", status: -1, stderr: "\(left); nothing was changed, try again")
        }
        try beforeMove()
        if recorded == current {
            _ = try leaveEngineFolders(of: current, for: commit, rootFollows: onMain)
        } else {
            if let recorded { try takeRecordedEngineFilesOut(of: recorded, for: commit) }
            try leaveForeignEngineFiles(of: current, for: commit, rootOnMain: onMain, .replaced)
        }
        switch outcome(from: current, to: commit, { try moveMainRef(from: current, to: commit) }) {
        case .moved: break
        case .elsewhere: return false
        case .stayed(let why): throw GitError.failed(command: "update-ref \(Self.mainRef)", status: -1, stderr: why)
        case .unknown(let why):
            throw GitError.failed(command: "update-ref \(Self.mainRef)", status: -1, stderr: "git does not say whether main moved to \(commit.prefix(12)); look at it, then try again (\(why))")
        }
        if follows {
            // (On another branch by now it is left alone, like a root that was there from the start.)
            do { _ = try resetRoot(to: commit, leaving: leaving) } catch { rootBehind(error) }
        }
        return true
    }

    /// Fast-forwards `main` to `commit` with the root checkout following, the checkout being on `main` (checked first, under
    /// main's lock). Never overwrites the root's own edits: they stop it (`blockedByLocalChanges`). Nothing moved unless `.ok`.
    public func fastForwardMain(to commit: String) throws -> FastForwardResult {
        try Self.validCommit(commit)
        return try withMainLock(infrastructure: true) {
            // A git that cannot say where the root stands is the company's fault, never the item's.
            guard let ref = try MergeInfrastructureError.wrapping({ try checkedOutRef() }) else { return .rootNotOnMain(ref: "a detached HEAD") }
            guard ref == Self.mainRef else { return .rootNotOnMain(ref: Self.shown(ref)) }
            guard try !mainIsSymbolic() else {
                throw GitError.failed(command: "update-ref refs/heads/main", status: -1, stderr: "main is a symbolic ref")
            }
            guard let current = try head(of: Self.mainRef), try isAncestor(current, of: commit) else { return .notFastForward }
            // Not `merge --ff-only`: it rewrites the root's files and index before it updates the ref, so a ref it cannot lock
            // (the company's fault) would leave the root half-advanced and the next batch would commit that as the owner's edits.
            // Here nothing is touched until the two-tree update is known to be possible (`read-tree --dry-run` never overwrites an
            // edit or an untracked file), then `main` moves by compare-and-swap, then the root follows (3a's `moveMainLocked`).
            try refuseEngineNames(in: commit, infrastructure: true)
            let from = try MergeInfrastructureError.wrapping { try leaveEngineFolders(of: current, for: commit, rootFollows: true) }
            // `read-tree` goes by the times in the index: a file that was only touched, or unstaged again, would block every landing on it.
            bestEffort("refreshing the root checkout's index") { try main.run(["update-index", "-q", "--refresh"], allowFailure: true) }
            guard try main.run(["read-tree", "-m", "-u", "-n", from, commit], allowFailure: true).status == 0 else {
                return .blockedByLocalChanges
            }
            let moved = try moveMainRef(from: current, to: commit, infrastructure: true)
            guard moved.status == 0 else {
                // The ref could not be written: a lock something else holds is the company's fault; anything else, main moved.
                if moved.stderr.contains(".lock") {
                    throw MergeInfrastructureError(underlying: GitError.failed(command: "update-ref \(Self.mainRef)", status: moved.status,
                                                                                stderr: String(moved.stderr.prefix(2000))))
                }
                return .notFastForward
            }
            // `main` has moved: from here nothing may throw (the caller would put a landed request back in the queue). A
            // `read-tree` that cannot run at all (no temporary space, git cannot be started) is the same as one that fails.
            do {
                try followProbe?()
                guard try main.run(["read-tree", "-m", "-u", from, commit], allowFailure: true).status == 0 else {
                    return .mainMovedRootBehind
                }
            } catch {
                return .mainMovedRootBehind
            }
            return .ok
        }
    }

    /// The merge queue's self-heal (3a's A3), under main's lock: git lock files in the workspace repository that are left behind
    /// and a planted `shallow` or `info/grafts` are removed; the names are returned for the owner's alert. Anything
    /// else that blocks a merge stays and fails it as the company's fault.
    func healWorkspace() throws -> [String] {
        try withMainLock(infrastructure: true) { try MergeInfrastructureError.wrapping { try healWorkspaceRepositoryLocked() } }
    }

    /// Throws, as the company's fault, while a git holds the index of the main checkout: the batch goes back and is tried again, and
    /// nothing is saved aside or moved under that git. `git commit -a` and `git commit <path>` hold it for as long as their message is
    /// open in an editor. A plain `git commit` after `git add`, or with `--amend`, holds nothing then, and is not waited for.
    func requireFreeCheckout() throws {
        for _ in 0..<3 {
            if SandboxPath.kind(gitDir.appending(path: "index.lock").path) == .missing { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw MergeInfrastructureError(underlying: GitError.failed(
            command: "look at the main checkout", status: -1,
            stderr: "a git command is at work there, or a commit is open in an editor; if neither is, delete .git/index.lock"))
    }

    // MARK: Candidates (the engine's merge repository)

    /// Builds what the queue would land for `head` (the request's verified commit) on `base` (`main`'s head, read under the lock):
    /// inside the engine lock, in a repository made afresh with only `base` and `head` fetched into it by SHA,
    /// - when `base` is not an ancestor of `head`, `head` is rebased onto it (`rebase --onto base <merge base> head`, 3a's
    ///   flags; the rebase is never aborted, its state is cleared by the engine) and 3a's `checkRebase` accepts the result
    ///   only if it is exactly the replay (commit count and tree against `merge-tree`);
    /// - `mergeMessage` non-nil (the `merge` strategy): the candidate is a `--no-ff` merge commit over the rebased head (parents
    ///   `base` and the rebased head, the rebased head's tree: what `merge --no-ff` produces when `base` is its ancestor);
    /// - the candidate's objects are handed to the workspace by bundle (no ref moves anywhere).
    /// A conflict lists the files exactly (`diff --name-only --diff-filter=U -z`, split on NUL). A commit git cannot fetch, check
    /// out, rebase or compare fails as `GitError` (the item's); the engine's own steps fail as `MergeInfrastructureError`.
    func buildCandidate(key: String, head verified: String, onto base: String, mergeMessage: String?,
                        tamper: ([String]) -> Void = { _ in }) throws -> CandidateResult {
        try Self.validKey(key); try Self.validCommit(verified); try Self.validCommit(base)
        return try withEngineLock {
            let git = try MergeInfrastructureError.wrapping {
                let fresh = try freshEngineRepository()
                retireWorkspaceMergeCheckouts()
                return fresh
            }
            try fetchLandingInputs(git, mainHead: base, verified: verified, tamper: tamper)
            dropPreviousEngineRepository()
            guard let mergeBase = try Self.mergeBase(git, base, verified) else {
                throw GitError.failed(command: "merge-base", status: -1, stderr: "item/\(key) shares no history with main")
            }
            var rebased = verified
            if try !Self.isAncestor(git, base, of: verified) {
                try MergeInfrastructureError.wrapping { try assertEngineState() }
                // `checkoutDetached`: the engine repository's working tree is made to be the commit, nothing left over.
                try MergeInfrastructureError.wrapping { try requireEngineMergeTree(command: "check out the merge tree") }
                try git.run(["checkout", "--quiet", "--force", "--no-recurse-submodules", "--detach", verified])
                try git.run(["clean", "-ffdx", "--quiet"])
                rebaseProbe?(.before)
                let out = try git.run(Self.rebaseConfig + [
                    "rebase", "--quiet", "--no-update-refs", "--no-autostash", "--no-autosquash", "--reapply-cherry-picks",
                    "--empty=keep", "--no-fork-point", "--onto", base, mergeBase, verified,
                ], allowFailure: true)
                rebaseProbe?(.after)
                guard out.status == 0 else {
                    let listing = try git.run(["diff", "--no-ext-diff", "--no-textconv", "--name-only", "-z", "--diff-filter=U"], allowFailure: true)
                    let files = String(decoding: listing.stdout, as: UTF8.self)
                        .split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
                    try MergeInfrastructureError.wrapping { try clearMergeState(admin: mergeRepositoryPath, detachAt: base) }
                    guard !files.isEmpty else {
                        // Not a conflict: git could not rebase at all.
                        throw GitError.failed(command: "rebase --onto \(base.prefix(7))", status: out.status, stderr: String(out.stderr.prefix(2000)))
                    }
                    return .conflict(files: files, mergeBase: mergeBase, mainSide: base)
                }
                // HEAD is read once and from then on only that SHA is used.
                rebased = try git.run(["rev-parse", "--verify", "HEAD^{commit}"]).text
                try Self.validCommit(rebased)
                try MergeInfrastructureError.wrapping { try clearMergeState(admin: mergeRepositoryPath, detachAt: rebased) }
                try checkRebase(git, rebased, of: verified, base: mergeBase, onto: base, key: key)
            }
            var candidate = rebased
            if let mergeMessage {
                let tree = try git.run(["rev-parse", "--verify", "\(rebased)^{tree}"]).text
                candidate = try git.run(["commit-tree", tree, "-p", base, "-p", rebased, "-m", mergeMessage]).text
                try Self.validCommit(candidate)
            }
            if candidate != verified {
                try MergeInfrastructureError.wrapping { try handBack(git, result: candidate, prerequisites: [base, verified]) }
            }
            return .built(rebased: rebased, candidate: candidate)
        }
    }
}
