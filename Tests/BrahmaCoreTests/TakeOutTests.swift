import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `brahma merge take-out`: the one command that takes the engine's folders out of a `main` an older engine let track them. Nothing of the
/// owner's in the root is asked for, changed or lost by it, and what an adopt or the guard's restore would lose is kept or refused.
@Suite(.scratch) struct TakeOutTests {
    typealias Place = TakeOutPlace

    // MARK: The mend

    @Test(arguments: Place.Owner.allCases, Place.Planted.allCases)
    func theOwnersWorkStaysAsItIs(_ owner: Place.Owner, _ planted: Place.Planted) throws {
        let p = try Place(planted, owner), before = try p.look()
        #expect(try p.takeOut() == .adopted(head: p.main))
        try p.expectMended(from: p.old)
        let after = try p.look(), lost = try p.lost()
        #expect(after == before && lost.isEmpty, "\(after)\n\(before)")
        #expect(planted == .link ? !p.isLink(".brahma") : p.text(planted.rawValue) == nil)
        #expect(try p.said().contains("main adopted at \(p.main.prefix(7)) by the owner"))
        // The owner's own git runs nothing that was planted.
        _ = try GitFixture.plainGit(["checkout", "-q"], in: p.root, allowFailure: true)
        #expect(!FileManager.default.fileExists(atPath: p.ran.path))
        // A second time there is nothing to do. (That checkout calls off a half-done revert.)
        let then = try p.look()
        #expect(try p.takeOut() == .nothing(head: p.main) && p.look() == then)
    }

    /// Nothing to take out: no commit is made, no ref, nothing moves and nothing is written.
    @Test(arguments: [false, true]) func nothingToTakeOutChangesNothing(named: Bool) throws {
        let p = try Place(.hook, .staged)
        func objects() throws -> String { try p.git("cat-file", "--batch-all-objects", "--batch-check") }
        if !named { try p.takeOut() }
        let head = try p.main, words = try p.said(), all = try objects(), refs = try p.refs("refs/"), look = try p.look()
        #expect(try p.takeOut(named ? p.landed : nil) == .nothing(head: named ? p.landed : head))
        #expect(try p.main == head && p.said() == words && objects() == all && p.refs("refs/") == refs && p.look() == look)
    }

    /// Main moved under the owner's own commit, which is not recorded yet: it is part of what the command takes, and stays.
    @Test func whatStandsOnMainStaysInIt() throws {
        let p = try Place(.hook)
        try p.m.write("own.txt", "the owner's\n", in: p.root); try p.git("add", "own.txt"); try p.git("commit", "-q", "-m", "own")
        let own = try p.main
        #expect(try p.takeOut() == .adopted(head: p.main))
        try p.expectMended(from: own)
        #expect(p.text("own.txt") == "the owner's\n")
        // It was not the engine's: what it tracks there may be, so the file stays and the owner reads where it is.
        #expect(try p.text(Place.Planted.hook.rawValue) == nil || p.said().contains("post-checkout"))
    }

    // MARK: A saved head that tracks the folder

    /// The way back for a head that left `main`: the same command with its ref. It is an adopt like any other, so work that is saved nowhere
    /// stops it, also what is only in the index; and then nothing has changed.
    @Test(arguments: Place.Owner.allCases) func aSavedHeadComesBackWithoutIt(_ owner: Place.Owner) throws {
        var p = try Place(.hook)
        try p.adopt(p.base)
        let ref = try #require(try p.refs("refs/brahma/foreign/").first { $0.value == p.old }?.key), alert = try #require(try p.alerts().first { $0.contains(ref) })
        #expect(alert.contains("brahma merge take-out \(p.m.company.slug) \(ref)") && Self.asksForNoGit(alert), "\(alert)")
        #expect(p.refusal { try p.adopt(ref) }.contains("brahma merge take-out \(p.m.company.slug) \(p.old)"))
        // (The half-done ones need a `main` with something to conflict with or to revert.)
        if owner == .halfDoneMerge || owner == .halfDoneRevert { try p.adopt(p.landed) }
        try p.stand(owner)
        let before = try p.look(), main = try p.main
        if owner.hasEdits {
            let why = p.refusal { try p.takeOut(ref) }
            #expect(why.contains("uncommitted changes"), "\(why)")
            let same = try p.look() == before && p.main == main && p.company.mainCommit == main
            #expect(try same && p.lost().isEmpty)
            guard owner != .halfDoneMerge else { return }  // (Theirs to finish; git stashes none.)
            try p.git("stash", "-u")
        }
        #expect(try p.takeOut(ref) == .adopted(head: p.main))
        try p.expectMended(from: p.old)
        let gone = try p.lost()
        #expect(gone.isEmpty && (owner == .onABranch || owner == .detached || p.text("a.txt") == "main's\n"), "\(gone)")
    }

    // MARK: What is only in the index

    /// An adopt that is not the mend resets the root: work that only the index has would be in no file and no ref.
    @Test(arguments: [false, true]) func workOnlyInTheIndexStopsAnotherAdopt(unmerged: Bool) throws {
        var p = try Place(.hook)
        try p.takeOut()
        if unmerged { try p.stand(.halfDoneMerge); try p.git("checkout", "-q", "main", "--", "b.txt"); try p.m.write("a.txt", "main's\n", in: p.root) }
        else { try p.stand(.onlyInTheIndex) }
        let head = try p.main, before = try p.look()
        #expect(p.refusal { try p.adopt(p.landed) }.contains("uncommitted changes"))
        #expect(try p.main == head && p.look() == before && p.lost().isEmpty)
        try p.git("reset", "-q", "--hard")
        #expect(try p.adopt(p.landed) == p.landed)
    }

    /// The guard cannot refuse: what only the index has is kept under a ref that its notice names, each side of a conflict too, and the commit
    /// that was being merged.
    @Test(arguments: [Place.Owner.onlyInTheIndex, .editedAfterStaging, .halfDoneMerge, .staged, .dirty, .clean])
    func theGuardKeepsWhatOnlyTheIndexHas(_ owner: Place.Owner) throws {
        var p = try Place(.hook)
        try p.takeOut()
        try p.m.write("own.txt", "the owner's\n", in: p.root); try p.git("add", "own.txt"); try p.git("commit", "-q", "-m", "own")
        try p.stand(owner)
        let recorded = try #require(try p.company.mainCommit), merging = try? p.git("rev-parse", "--verify", "-q", "MERGE_HEAD")
        guard case .restored(let ref, recorded) = try MainGuardTests().check(p.m) else { Issue.record("not restored"); return }
        let lost = try p.lost(p.own + ["the owner's\n"]), refs = try p.refs("refs/brahma/foreign/")
        #expect(lost.isEmpty, "\(lost)")
        #expect(refs.count == ([.onlyInTheIndex, .editedAfterStaging, .halfDoneMerge].contains(owner) ? 2 : 1), "\(refs)")
        let notice = try #require(try p.store.allNotices().last { $0.title == "main restored" }?.body)
        #expect(refs.keys.allSatisfy(notice.contains) && notice.contains(ref), "\(notice)")
        if let merging { #expect(try !p.git("for-each-ref", "--contains", merging).isEmpty, "the merged commit is in a ref") }
        #expect(try p.main == recorded && !p.m.ws.isDirty(in: p.root) && p.git("status", "--porcelain").isEmpty)
    }

    /// The queue's quarantine resets the root too.
    @Test(arguments: [Place.Owner.onlyInTheIndex, .editedAfterStaging]) func theQuarantineKeepsWhatOnlyTheIndexHas(_ owner: Place.Owner) throws {
        var p = try Place(.hook)
        try p.takeOut(); try p.stand(owner)
        try p.store.quarantineRoot(company: p.company, git: p.store.gitWorkspace(root: p.root, companyId: p.m.company.id), expectedMain: p.main, now: p.m.now)
        let lost = try p.lost()
        #expect(try lost.isEmpty && p.git("status", "--porcelain").isEmpty, "\(lost)")
    }

    // MARK: The word before the move

    /// The database refuses the word: nothing moves, neither for the owner's command nor for the guard.
    @Test(arguments: ["ask", "ownerNotice", "activityEvent"]) func noWordNoMove(_ table: String) throws {
        let p = try Place(.hook)
        try p.takeOut()
        try p.m.write("own.txt", "the owner's\n", in: p.root); try p.git("add", "own.txt"); try p.git("commit", "-q", "-m", "own")
        let tip = try p.main, recorded = try p.company.mainCommit
        try p.m.exec("CREATE TRIGGER refuse BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END")
        if table != "ownerNotice" {
            #expect(throws: (any Error).self) { try p.adopt(p.base) }
            #expect(try p.main == tip && p.company.mainCommit == recorded && p.text("own.txt") == "the owner's\n")
        }
        if table != "ask" {
            #expect(throws: (any Error).self) { try MainGuardTests().check(p.m) }
            #expect(try p.main == tip && p.text("own.txt") == "the owner's\n")
        }
        try p.m.exec("DROP TRIGGER refuse")
        #expect(try p.adopt(p.base) == p.base)
        #expect(try p.lost(["the owner's\n"]).isEmpty)
    }

    /// The record cannot be written after `main` moved: what left was told before, the refusal says where `main` stands, and the guard puts it back.
    @Test func aRecordThatFailsIsNoSilence() throws {
        let p = try Place(.hook)
        try p.m.write("own.txt", "the owner's\n", in: p.root); try p.git("add", "own.txt"); try p.git("commit", "-q", "-m", "own")
        let recorded = try p.company.mainCommit
        try p.m.exec("CREATE TRIGGER refuse BEFORE UPDATE OF mainCommit ON company BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END")
        let why = p.refusal { try p.adopt(p.base) }
        #expect(why.contains("could not record") && why.contains(p.base.prefix(7)), "\(why)")
        #expect(try p.lost(["the owner's\n"]).isEmpty, "the ref that keeps it was told")
        try p.m.exec("DROP TRIGGER refuse")
        guard case .restored = try MainGuardTests().check(p.m) else { Issue.record("not restored"); return }
        #expect(try p.main == recorded)
    }

    // MARK: What the owner reads

    /// Every text the owner reads about such a `main` names the command, and asks for no git.
    @Test(arguments: [false, true]) func theAlertsNameTheCommand(pullRequests: Bool) throws {
        let p = try Place(.hook)
        var company = p.m.company
        if pullRequests { company.landing = .pr }
        p.store.alertMainTracksEngineNames([".brahma"], commit: p.old, company: company, now: p.m.now)
        let left = GitWorkspace.LeftMain(head: p.old, ref: "refs/brahma/foreign/20261221-120000-1", commits: 2, engineNames: [".brahma"])
        let alert = try #require(try p.alerts().first), saved = Store.leftMainText(left, now: p.base, company: company), slug = company.slug
        #expect(alert.contains("brahma merge take-out \(slug)" + (pullRequests ? " \(p.old)" : "")) && Self.asksForNoGit(alert), "\(alert)")
        #expect(saved.contains("brahma merge take-out \(slug) \(left.ref)") && Self.asksForNoGit(saved), "\(saved)")
        let refused = p.refusal { try p.adopt(nil) }
        #expect(refused.contains("brahma merge take-out \(slug)") && Self.asksForNoGit(refused), "\(refused)")
    }
    static func asksForNoGit(_ text: String) -> Bool {
        !["git switch", "git rm", "git commit", "git branch", "GIT_INDEX_FILE", "commit-tree"].contains(where: text.contains) && !text.contains("\n")
    }

    // MARK: A `.brahma` that is a link

    /// Whatever sends the owner back to `main` while `main` tracks the folder's name as a link says the command first: `git switch main` and
    /// `git reset --hard main` would put the link in the place of the whole folder.
    @Test func theCommandComesBeforeASwitchOrAReset() throws {
        let p = try Place(.link), company = try p.company, command = "brahma merge take-out \(p.m.company.slug)"
        try p.git("switch", "-q", "-c", "feature", p.base)
        try p.store.raiseMainHeadAlert(company: company, ref: "refs/heads/feature", now: p.m.now)
        try p.store.raiseRootFilesAlert(company: company, names: "odd", restoredTo: p.old, savedAs: "refs/brahma/foreign/x", now: p.m.now)
        try p.store.setMergeHold(companyId: company.id, reason: "\(Store.rootBehindHoldPrefix) when main was restored", now: p.m.now)
        let texts = try p.alerts() + [p.refusal { try p.store.resumeMergeQueue(companyId: company.id, by: .owner, now: p.m.now) }]
        #expect(texts.count == 3)
        for text in texts {
            let first = try #require(text.range(of: command)?.lowerBound, "\(text)"), then = try #require((text.range(of: "to main") ?? text.range(of: "reset --hard"))?.lowerBound, "\(text)")
            #expect(first < then, "\(text)")
        }
        // The owner does as told, with an agent's unsaved work in the folder.
        try? FileManager.default.removeItem(at: p.root.appending(path: ".brahma"))
        try p.m.write(".brahma/wt/K-1/w.txt", "an agent's\n", in: p.root)
        #expect(try p.takeOut() == .adopted(head: p.main))
        try p.git("switch", "-q", "main"); try p.git("reset", "-q", "--hard", "main")
        #expect(p.text(".brahma/wt/K-1/w.txt") == "an agent's\n")
        // A main without it needs none of this.
        try p.store.writer.write { db in try p.store.resolveEngineAlerts(db, reasons: [Store.mainHeadAlertReason(company.id)], now: p.m.now) }
        try p.store.raiseMainHeadAlert(company: company, ref: nil, now: p.m.now)
        #expect(try p.alerts().contains("\(company.name): main checkout is on a detached HEAD; switch it back to main. Brahma merges nothing there until you do."))
    }

    /// An adopt over work that is saved nowhere asks for a commit or a stash, and a stash resets the checkout to `main`: the same order.
    @Test func theCommandComesBeforeAStash() throws {
        let p = try Place(.link, .dirty), why = p.refusal { try p.adopt(p.base) }
        let first = try #require(why.range(of: "brahma merge take-out")?.lowerBound, "\(why)"), then = try #require(why.range(of: "stash")?.lowerBound, "\(why)")
        #expect(why.contains("uncommitted changes") && first < then, "\(why)")
        try FileManager.default.removeItem(at: p.root.appending(path: ".brahma"))
        try p.m.write(".brahma/wt/K-1/w.txt", "an agent's\n", in: p.root)
        #expect(try p.takeOut() == .adopted(head: p.main))
        try p.git("stash", "-q")
        #expect(try p.text(".brahma/wt/K-1/w.txt") == "an agent's\n" && p.lost().isEmpty)
        // A main without the folder needs none of this.
        try p.git("stash", "pop", "-q")
        #expect(p.refusal { try p.adopt(p.base) }.hasSuffix("uncommitted changes; commit or stash them first"))
    }

    /// The owner stood on a branch that tracks the link while it was taken out. The engine made its folder again since; the switch back to
    /// `main`, which the engine asks for, leaves it alone.
    @Test(arguments: [Place.Owner.onABranch, .detached]) func theSwitchBackKeepsTheFolder(_ owner: Place.Owner) throws {
        let p = try Place(.link, owner)
        try p.takeOut()
        try p.m.write(".brahma/wt/K-1/w.txt", "an agent's\n", in: p.root)
        try p.git("switch", "-q", "main")
        #expect(try p.text(".brahma/wt/K-1/w.txt") == "an agent's\n" && p.lost().isEmpty)
    }

    // MARK: Told without a merge

    /// An idle company hears of it from the guard's own look, once, and the guard does not ask git again about the same head.
    @Test func theGuardTellsAnIdleCompany() throws {
        let p = try Place(.hook)
        for n in 0..<3 { #expect(try MainGuardTests().check(p.m, now: p.m.now.addingTimeInterval(Double(n) * 60)) == .ok) }
        #expect(try p.alerts().count == 1 && p.alerts()[0].contains("brahma merge take-out"))
        try p.takeOut()
        #expect(try p.alerts().isEmpty, "the mend closes it")
        #expect(try MainGuardTests().check(p.m) == .ok && p.alerts().isEmpty)
    }

    /// After a restore to such a `main` too. The notice names the command for a foreign tip that tracks the folder.
    @Test func theGuardTellsAfterARestore() throws {
        let p = try Place(.hook)
        try p.git("commit", "-q", "--allow-empty", "-m", "foreign")
        guard case .restored(let ref, _) = try MainGuardTests().check(p.m) else { Issue.record("not restored"); return }
        #expect(try p.alerts().contains { $0.contains("main at \(p.old.prefix(7)) has .brahma") })
        let notice = try #require(try p.store.allNotices().last?.body)
        #expect(notice.contains("brahma merge take-out \(p.m.company.slug) \(ref)") && !notice.contains("adopt-main"), "\(notice)")
    }

    /// The owner's branches that still track it are named, in the output and in one alert, and what they say to do is safe.
    @Test func theBranchesThatStillTrackItAreNamed() throws {
        let p = try Place(.link)
        try p.git("branch", "feature/one", p.old); try p.git("branch", "clean", p.landed); try p.git("branch", "item/ACME-9", p.old)
        var told: [String] = []
        try p.takeOut { told.append($0) }
        let said = told.joined(separator: "\n"), alerts = try p.alerts()
        #expect(said.contains("feature/one") && !said.contains("clean") && !said.contains("item/") && alerts.count == 1 && alerts[0].contains("feature/one"), "\(said)")
        try p.m.write(".brahma/wt/K-1/w.txt", "an agent's\n", in: p.root)
        let other = try tempDir().appending(path: "feature")
        try p.git("worktree", "add", "-q", other.path, "feature/one")
        _ = try GitFixture.plainGit(["merge", "-q", "--no-edit", "main"], in: other)
        try p.git("worktree", "remove", other.path)
        try p.git("switch", "-q", "feature/one")
        #expect(p.text(".brahma/wt/K-1/w.txt") == "an agent's\n")
    }
}
