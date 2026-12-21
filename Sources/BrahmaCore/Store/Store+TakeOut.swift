import Foundation
import GRDB
import BrahmaSafety

/// What the owner's take-out came to (`Store.takeOutOfMain`).
package enum MainTakeOut: Equatable, Sendable {
    /// `head`, the commit that was asked about or the `main` that has it already, has none of Brahma's folders: nothing moved.
    case nothing(head: String)
    /// `main` is at `head` now, which is that commit without them.
    case adopted(head: String)
    /// The company lands by pull requests: nothing local moved. `commit` is kept under `ref`, and what was told has the line that pushes it.
    case kept(ref: String, commit: String)
}

/// A `main` that tracks one of Brahma's own folders (an older engine landed it): one command takes it out, and every text the owner reads
/// about it names that command.
extension Store {
    /// `brahma merge take-out`: `main` goes on to itself without the engine's folders, in one commit made under main's lock, and nothing of the
    /// owner's in the main checkout is asked for or changed. With `ref` (a commit, or a ref Brahma saved) `main` goes to that without
    /// them, which is an adopt with an adopt's rules (`changeMain`, the same path). Owner only, never from an agent process.
    /// `told` gets every word for the owner: what left `main`, the branches that still track such a folder, and with landing by pull requests
    /// the line that pushes the commit.
    @discardableResult
    package func takeOutOfMain(companyId: String, ref: String? = nil, now: Date = Store.now(), owner: OwnerPrincipal,
                              told: (String) -> Void = { _ in }) throws -> MainTakeOut {
        try ProcessRole.refuseInAgentProcess()
        return try changeMain(companyId: companyId, by: .owner, commit: ref, expecting: nil, takesOut: true, now: now, command: "change", told: told)
    }

    /// With landing by pull requests the local `main` only follows the remote's: it is mended there, or the next fetch would find a
    /// rewritten `main`. So the commit is kept under a ref and the owner pushes it to a branch, in one line.
    func keepTakeOut(_ commit: String, of base: String, company: Company, git: GitWorkspace, now: Date, told: (String) -> Void) throws -> MainTakeOut {
        let ref = try git.saveForeign(commit, stamp: MainGuard.stamp(now), under: GitWorkspace.takeOutPrefix)
        let branch = "brahma-take-out-" + (PathBytes.dropping(ref, prefix: GitWorkspace.takeOutPrefix) ?? ""), repository = try landingRepository(of: company)
        try writer.write { db in
            try ActivityEvent(companyId: company.id, agentId: nil, turnId: nil, kind: .merge,
                              text: "the owner had Brahma's own folder taken out of \(base.prefix(7)); the commit is kept as \(ref) for a pull request", createdAt: now).insert(db)
        }
        told("This line pushes it to a branch of its own" + (repository == nil ? " (put the repository's owner and name in place of OWNER/REPOSITORY):" : ":"))
        told("git -C \(SecretGate.shellQuoted(company.workspacePath)) push \(repository?.pushURL ?? "https://github.com/OWNER/REPOSITORY.git") \(ref):refs/heads/\(branch)")
        told("Then open a pull request for that branch on GitHub. The local main follows by itself once it is merged.")
        return .kept(ref: ref, commit: commit)
    }

    /// The repository the company's pull requests are in, as far as the company's own records say: that of its latest one, or the one it was
    /// imported from. Never a guess: the owner pushes to it.
    func landingRepository(of company: Company) throws -> GitHubRepoRef? {
        let pull = try writer.read { db in
            try String.fetchOne(db, sql: "SELECT prURL FROM prLanding WHERE companyId = ? AND prURL IS NOT NULL ORDER BY prNumber DESC LIMIT 1", arguments: [company.id])
        }
        for url in [pull, company.importedFrom].compactMap({ $0 }) {
            guard let path = PathBytes.dropping(url, prefix: "https://github.com/") else { continue }
            let parts = PathBytes.components(path, omittingEmpty: true).prefix(2)
            if parts.count == 2, let last = parts.last, let owner = parts.first,
               let found = GitHubRepoRef.parse(slug: "\(owner)/\(PathBytes.dropping(last, suffix: ".git") ?? last)") { return found }
        }
        return nil
    }

    // MARK: What the owner reads

    /// The command, ready to paste. `commit`: the ref or the full id it is to start from, `main` when nil.
    static func takeOutCommand(_ company: Company, _ commit: String? = nil) -> String {
        "brahma merge take-out \(SecretGate.shellQuoted(company.slug))" + (commit.map { " \($0)" } ?? "")
    }

    /// Goes before every text that sends the owner to `git switch main` or `git reset --hard main`: while `main` tracks a file or a link named
    /// `.brahma`, git puts that in the place of the whole folder, with every agent's unsaved work in it. Empty when `main` tracks no such name.
    func takeOutFirst(_ company: Company, git: GitWorkspace? = nil) -> String {
        let git = git ?? gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        var names: [String] = []
        bestEffort("looking for Brahma's folder in main") { names = try git.surely(headOf: GitWorkspace.mainRef).map { try git.engineNames(trackedBy: $0) } ?? [] }
        guard !names.isEmpty else { return "" }
        return "First run \(Self.takeOutCommand(company))\(company.landing == .pr ? " and wait until main has followed" : ""): main "
            + "\(GitWorkspace.engineNamesFault(names)), and git would put that in the place of the folder, with the agents' unsaved work in it. Only after that: "
    }

    /// `main` is at `head` and the files of the main checkout did not follow it: `why`, and what to do. The queue is held until then.
    /// `saved`: where what is in it is kept already.
    func rootBehindText(_ company: Company, at head: String, why: String, saved: String = "", git: GitWorkspace) -> String {
        "\(company.name): main is at \(head.prefix(7)), but the files in the main checkout did not follow (\(Self.flat(why, max: 300))), so merges are held. "
            + takeOutFirst(company, git: git) + "Save what you still need there\(saved), reset the checkout to main "
            + "(git reset --hard main), take out untracked files that are left, then run brahma merge resume \(SecretGate.shellQuoted(company.slug))."
    }

    /// What only the index of the main checkout had, and where it is now.
    static func stagedText(_ work: GitWorkspace.StagedWork) -> String {
        "What was staged in the main checkout and is in none of its files is kept as \(work.ref) (git show \(work.ref):<file> gives one back)"
            + (work.conflicts.isEmpty ? "." : "; of each file in conflict there it has every side, named <file>~base, ~ours and ~theirs: "
                + work.conflicts.prefix(5).map { flat($0, max: 80) }.joined(separator: ", ") + (work.conflicts.count > 5 ? " and \(work.conflicts.count - 5) more" : "") + ".")
    }

    /// The owner's branches that still track one of the engine's folders, and how to mend them where it does no harm. Not in the main checkout,
    /// also not on such a branch: git writes the link back there even when it refuses the merge. Nil when there are none.
    static func branchesText(_ company: Company, git: GitWorkspace) -> String? {
        let name = flat(company.name, max: 100), how = "In a folder of its own it does no harm: git worktree add <folder> <branch>, and there git merge main."
        do {
            let branches = try git.branchesWithEngineNames()
            guard !branches.isEmpty else { return nil }
            let shown = branches.prefix(10).map { flat($0, max: 100) }.joined(separator: ", ") + (branches.count > 10 ? " and \(branches.count - 10) more" : "")
            return "\(name): these branches of yours still have Brahma's own folder among their files: \(shown). Merge main into each before you switch the main checkout to it, "
                + "or git puts that in the place of the folder, with the agents' unsaved work in it. \(how) If the main checkout is on one of them now, "
                + "switch it to main first, and do not merge there."
        } catch {
            return "\(name): Brahma could not look through your branches (\(flat("\(error)", max: 200))). One that still has .brahma among its files must not be checked out "
                + "in the main checkout before main is merged into it. \(how)"
        }
    }

    // MARK: Told without a merge

    static func mainEngineNamesReason(_ companyId: String, _ commit: String) -> String { "main-engine-names:\(companyId)@\(commit)" }

    /// The main guard's look at a recorded `main` (`commit`): one that tracks an engine folder is told now, not when a merge is next sent back,
    /// which in an idle company is never. git is asked once for each head and company; a look or a word that failed is tried again at the next
    /// tick. Never throws.
    func lookForEngineNames(in commit: String, company: Company, git: GitWorkspace, now: Date) {
        guard !headsLookedAt.has(commit, companyId: company.id) else { return }
        bestEffort("looking for Brahma's folder in main") {
            let names = try git.engineNames(trackedBy: commit)
            if !names.isEmpty { try tellMainTracksEngineNames(names, commit: commit, company: company, now: now) }
            headsLookedAt.add(commit, companyId: company.id)
        }
    }
}

/// The recorded head of each company that the main guard has looked into (`Store.lookForEngineNames`), in memory only.
final class HeadsLookedAt: @unchecked Sendable {
    private let lock = NSLock()
    private var heads: [String: String] = [:]
    func has(_ commit: String, companyId: String) -> Bool { lock.withLock { heads[companyId] == commit } }
    func add(_ commit: String, companyId: String) { lock.withLock { heads[companyId] = commit } }
}
