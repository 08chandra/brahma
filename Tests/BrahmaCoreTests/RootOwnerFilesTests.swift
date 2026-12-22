import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// The root checkout is the owner's. When the engine puts it back to `main` (a quarantine, the main guard's restore, the owner's
/// adopt), only a file it saved, and that is still what it saved, may leave it. Real git throughout.
@Suite(.scratch) struct RootOwnerFilesTests {
    static let stamp = "20261220-120000"

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var times: Int { lock.withLock { count } }
    }

    private func text(_ f: GitFixture, _ path: String) -> String? {
        FileManager.default.contents(atPath: f.root.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    private func files(_ f: GitFixture, _ rev: String) throws -> Set<String> {
        Set(try f.git(["ls-tree", "-r", "--name-only", rev]).split(separator: "\n").map(String.init))
    }

    /// `f`'s workspace, which runs `change` once, after everything was saved and the checkout reset, before saved files go.
    private func changing(_ f: GitFixture, _ seen: Seen, _ change: @escaping @Sendable () throws -> Void) -> GitWorkspace {
        var ws = f.ws
        ws.testHook = { stage in
            guard stage == "saved" else { return }
            seen.add()
            do { try change() } catch { Issue.record("the change failed: \(error)") }
        }
        return ws
    }

    /// A foreign commit on `main` with `files`; the recorded head before it, and the foreign one.
    private func foreign(_ f: GitFixture, _ files: [String: String]) throws -> (recorded: String, tip: String) {
        let recorded = try f.git(["rev-parse", "refs/heads/main"])
        for (path, text) in files { try f.write(path, text) }
        try f.git(["add", "-A"])
        try f.git(["commit", "--quiet", "-m", "a change outside the queue"])
        return (recorded, try f.git(["rev-parse", "refs/heads/main"]))
    }

    // MARK: What only an uncommitted `.gitignore` named

    /// The engine lists with the `.gitignore` in the checkout, so it never saves what that names; the reset puts `main`'s back.
    /// A clean after it deleted those files, without a word. `forced`: the owner also ran `git add -f`, so the old index holds
    /// the file and the reset itself deleted it. `inMain`: `main` has a `.gitignore` and the owner edited it, which is where the
    /// clean deleted the files; a new one still stood while it ran.
    @Test(arguments: [false, true], [false, true])
    func quarantineKeepsWhatOnlyTheUncommittedIgnoreFileNamed(forced: Bool, inMain: Bool) throws {
        let f = try GitFixture(files: inMain ? ["a.txt": "one", ".gitignore": "build/"] : ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        try f.write(".gitignore", "notes.txt\nlocal/\n")
        try f.write("notes.txt", "the owner's notes")
        try f.write("local/deep/settings", "the owner's settings")
        if forced { try f.git(["add", "-f", "notes.txt", "local"]) }
        let q = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(try files(f, q.commit) == ["a.txt", ".gitignore"], "the two files were never saved")
        #expect(text(f, ".gitignore") == (inMain ? "build/" : nil), "the checkout has main's, or none")
        #expect(text(f, "notes.txt") == "the owner's notes")
        #expect(text(f, "local/deep/settings") == "the owner's settings")
        #expect(q.stayed == ["local/deep/settings", "notes.txt"])
    }

    @Test func restoreKeepsWhatOnlyTheForeignIgnoreFileNamed() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        try f.write("notes.txt", "the owner's notes")
        let (recorded, tip) = try foreign(f, [".gitignore": "notes.txt\n", "src/foreign.txt": "nobody reviewed this"])
        try f.write("draft.txt", "not committed")
        let restored = try #require(try f.ws.restoreMain(to: recorded, from: tip, stamp: Self.stamp, recordStillStands: { true }))
        #expect(restored.rootReset)
        #expect(try files(f, restored.savedCommit) == ["a.txt", ".gitignore", "src/foreign.txt", "draft.txt"])
        for path in [".gitignore", "src/foreign.txt", "draft.txt"] { #expect(text(f, path) == nil, "\(path) is still there") }
        #expect(text(f, "notes.txt") == "the owner's notes")
    }

    /// The owner's adopt of a commit whose `.gitignore` does not name the file yet.
    @Test func adoptKeepsWhatTheAdoptedCommitDoesNotIgnore() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let (earlier, tip) = try foreign(f, [".gitignore": "notes.txt\n", "later.txt": "later"])
        try f.write("notes.txt", "the owner's notes")
        let ws = f.ws
        #expect(try ws.withMainLock { try ws.swapMainLocked(to: earlier, expecting: tip, recorded: tip) })
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == earlier)
        #expect(text(f, ".gitignore") == nil && text(f, "later.txt") == nil)
        #expect(text(f, "notes.txt") == "the owner's notes")
    }

    // MARK: What was saved goes, what changed since stays

    /// Everything saved leaves the checkout: nested, executable, a link inside the checkout, an empty file, and one the owner
    /// had staged; `main`'s own files are back. (Directories may stay, empty.)
    @Test func savedFilesLeaveTheCheckout() throws {
        let f = try GitFixture(files: ["a.txt": "one", "src/b.txt": "two"])
        let main = try f.git(["rev-parse", "main"])
        try f.write("a.txt", "edited")
        try f.write("new/deep/x.txt", "x")
        try f.write("src/empty.txt", "")
        let tool = try f.write("tool.sh", "#!/bin/sh\n")
        try FakeTools.fixtureMode(0o755, at: tool)
        try FileManager.default.createSymbolicLink(atPath: f.root.appending(path: "alias").path, withDestinationPath: "a.txt")
        try f.write("staged.txt", "staged")
        try f.git(["add", "staged.txt"])
        let q = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(try files(f, q.commit) == ["a.txt", "src/b.txt", "new/deep/x.txt", "src/empty.txt", "tool.sh", "alias", "staged.txt"])
        #expect(try f.git(["status", "--porcelain", "--ignored"]).split(separator: "\n").allSatisfy { $0.contains(".brahma") })
        #expect(text(f, "a.txt") == "one" && text(f, "src/b.txt") == "two")
        #expect(throws: (any Error).self) { try FileManager.default.attributesOfItem(atPath: f.root.appending(path: "alias").path) }
    }

    enum Change: String, CaseIterable, Sendable { case text, mode, link, directory, staged }

    /// Between the saving and the removal a saved file became another: it stays, whole, and the next look saves it again.
    @Test(arguments: Change.allCases) func aFileChangedAfterItWasSavedStays(_ change: Change) throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        let draft = try f.write("draft.txt", "first")
        try f.write("other.txt", "unchanged")
        if change == .staged { try f.git(["add", "draft.txt"]) }
        let seen = Seen()
        let ws = changing(f, seen) {
            switch change {
            case .text, .staged: try Data("second".utf8).write(to: draft)
            case .mode: try FakeTools.fixtureMode(0o755, at: draft)
            case .link:
                try FileManager.default.removeItem(at: draft)
                try FileManager.default.createSymbolicLink(atPath: draft.path, withDestinationPath: "a.txt")
            case .directory:
                try FileManager.default.removeItem(at: draft)
                try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: false)
                try Data("second".utf8).write(to: draft.appending(path: "inner"))
            }
        }
        let q = try #require(try ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(seen.times == 1)
        #expect(try f.git(["show", "\(q.commit):draft.txt"]) == "first")
        #expect(text(f, "other.txt") == nil, "an unchanged one goes")
        switch change {
        case .text, .staged: #expect(text(f, "draft.txt") == "second")
        case .mode: #expect(text(f, "draft.txt") == "first")
        case .link: #expect(try FileManager.default.destinationOfSymbolicLink(atPath: draft.path) == "a.txt")
        case .directory: #expect(text(f, "draft.txt/inner") == "second")
        }
        let next = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: "20261220-120100"))
        #expect(next.commit != q.commit && next.nameStatus.contains { $0.contains("draft.txt") }, "\(next.nameStatus)")
    }

    /// A directory on the way swapped for a link to one outside, with the same file in it: nothing is removed through it.
    @Test func removalFollowsNoLink() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        try f.write("new/x.txt", "the same bytes")
        let outside = try tempDir()
        let twin = outside.appending(path: "x.txt")
        try Data("the same bytes".utf8).write(to: twin)
        let seen = Seen(), new = f.root.appending(path: "new")
        let ws = changing(f, seen) {
            try FileManager.default.removeItem(at: new)
            try FileManager.default.createSymbolicLink(at: new, withDestinationURL: outside)
        }
        _ = try #require(try ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(seen.times == 1)
        #expect(FileManager.default.contents(atPath: twin.path) == Data("the same bytes".utf8))
    }

    // MARK: Files that cannot be saved

    enum Odd: String, CaseIterable, Sendable { case unreadable, hardLink, trackedHardLink, trackedUnreadable, linkOutside }

    /// Puts a file that staging refuses into `f`'s root (over `main`'s `tracked.txt` for a tracked one); its name.
    private func plant(_ odd: Odd, _ f: GitFixture) throws -> String {
        let outside = try tempDir().appending(path: "outside.txt")
        try Data("the owner's own bytes".utf8).write(to: outside)
        let name = odd == .trackedHardLink || odd == .trackedUnreadable ? "tracked.txt" : "odd.txt"
        let url = f.root.appending(path: name)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        switch odd {
        case .unreadable, .trackedUnreadable:
            try Data("the owner's own bytes".utf8).write(to: url)
            try FakeTools.fixtureMode(0, at: url)
        case .hardLink, .trackedHardLink: try FileManager.default.linkItem(at: outside, to: url)
        case .linkOutside: try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        }
        return name
    }

    /// The planted file is there as it was planted.
    private func stands(_ odd: Odd, _ name: String, _ f: GitFixture) throws -> Bool {
        let url = f.root.appending(path: name)
        switch odd {
        case .unreadable, .trackedUnreadable: try FakeTools.fixtureMode(0o600, at: url)
        case .hardLink, .trackedHardLink: break
        case .linkOutside: guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil else { return false }
        }
        return text(f, name) == "the owner's own bytes"
    }

    /// With one such file in the root nothing at all is done there: no ref, no reset, and the owner's other edits stay too.
    @Test(arguments: Odd.allCases) func quarantineIsRefusedWhileAFileCannotBeSaved(_ odd: Odd) throws {
        let f = try GitFixture(files: ["a.txt": "one", "tracked.txt": "main's"])
        let main = try f.git(["rev-parse", "main"])
        try f.write("a.txt", "edited")
        try f.write("stray.txt", "stray")
        let name = try plant(odd, f)
        #expect(try f.ws.rootSnapshot(over: main).refused.map(\.path) == [f.root.path + "/" + name])
        var refused: [UnsafeEngineFile] = []
        do { _ = try f.ws.quarantineRoot(expectedMain: main, stamp: Self.stamp) }
        catch let refusal as GitWorkspace.RootFilesRefused { refused = refusal.files }
        #expect(refused.count == 1 && f.ws.refusedNames(refused, max: 3).hasPrefix("\(name) ("), "\(f.ws.refusedNames(refused, max: 3))")
        #expect(try stands(odd, name, f))
        #expect(text(f, "a.txt") == "edited" && text(f, "stray.txt") == "stray")
        #expect(try f.git(["for-each-ref", "refs/brahma/quarantine/"]).isEmpty)
    }

    /// Too many to commit is for an item; for the root each is named, whatever their number.
    @Test func manyFilesThatCannotBeSavedAreAllNamed() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        let outside = try tempDir().appending(path: "outside.txt")
        try Data("x".utf8).write(to: outside)
        for n in 1...3 { try FileManager.default.linkItem(at: outside, to: f.root.appending(path: "h\(n)")) }
        var ws = f.ws
        ws.unsafeAddLimit = 1
        let snapshot = try ws.rootSnapshot(over: main)
        #expect(!snapshot.differs && snapshot.refused.count == 3)
        #expect(ws.refusedNames(snapshot.refused, max: 2).hasSuffix("; and 1 more"))
    }

    /// The guard: `main` goes back and what can be saved is saved, but the root stays as it is, the queue holds and one alert
    /// names the file. (It is not the alert about a root on another branch.) The queue does not go on by itself then, so the alert
    /// and the refused resume tell the order that loses nothing: move the file, reset, resume.
    @Test(arguments: Odd.allCases) func restoreLeavesARootWithAFileThatCannotBeSaved(_ odd: Odd) throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, ["tracked.txt": "main's"])
        let (recorded, tip) = try foreign(f, ["foreign.txt": "nobody reviewed this"])
        try f.write("draft.txt", "not committed")
        let name = try plant(odd, f)
        // An alert of the queue's is open already; its "goes on by itself" must not stay.
        try m.store.raiseRootFilesAlert(company: m.company, names: "an earlier look", now: m.now)
        guard case .restored(let ref, let to) = try MainGuardTests().check(m) else { Issue.record("expected a restore"); return }
        #expect(to == recorded)
        func resume() throws { try m.store.resumeMergeQueue(companyId: m.company.id, by: .owner, now: m.now) }
        var refusal = ""
        do { try resume() } catch { refusal = "\(error)" }
        #expect(refusal.contains(name) && refusal.contains("out of the checkout first"), "\(refusal)")
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == recorded)
        #expect(try f.git(["rev-parse", "\(ref)^"]) == tip)
        #expect(try f.git(["show", "\(ref):draft.txt"]) == "not committed")
        #expect(try stands(odd, name, f))
        #expect(text(f, "foreign.txt") == "nobody reviewed this" && text(f, "draft.txt") == "not committed")
        let hold = try #require(try m.store.company(id: m.company.id)?.mergeHold)
        #expect(hold.hasPrefix(Store.rootBehindHoldPrefix), "\(hold)")
        let alerts = try MainGuardTests().openAlerts(m, reason: Store.rootFilesAlertReason(m.company.id))
        let told = try #require(alerts.first?.summary)
        #expect(alerts.count == 1 && told.contains(name) && told.contains(ref) && !told.contains("by itself"), "\(told)")
        let steps = ["Move each", "git reset --hard main", "brahma merge resume"].compactMap { told.range(of: $0)?.lowerBound }
        #expect(steps.count == 3 && steps == steps.sorted(), "\(told)")
        #expect(try MainGuardTests().openAlerts(m, reason: Store.mainHeadAlertReason(m.company.id)).isEmpty)
        // The owner does as told: the file is kept, and the queue is free.
        let kept = try tempDir().appending(path: "kept")
        try FileManager.default.moveItem(at: f.root.appending(path: name), to: kept)
        try f.git(["reset", "--hard", "--quiet", "main"])
        try FileManager.default.removeItem(at: f.root.appending(path: "draft.txt"))
        try resume()
        #expect(try m.store.company(id: m.company.id)?.mergeHold == nil)
        #expect(FileManager.default.contents(atPath: kept.path) == Data("the owner's own bytes".utf8))
    }

    /// The owner's own commands say which file is in the way, and move nothing.
    @Test(arguments: Odd.allCases) func adoptAndAcceptRefuseAndNameTheFile(_ odd: Odd) throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, ["tracked.txt": "main's"])
        let main = try f.git(["rev-parse", "refs/heads/main"])
        try f.write("stray.txt", "stray")
        let git = m.store.gitWorkspace(root: m.root, companyId: m.company.id)
        try m.store.quarantineRoot(company: m.company, git: git, expectedMain: main, now: m.now)
        let ref = try f.git(["for-each-ref", "--format=%(refname)", "refs/brahma/quarantine/"])
        let saved = try f.git(["rev-parse", ref])
        let name = try plant(odd, f)
        func refusal(_ body: () throws -> Void) -> String { do { try body(); return "" } catch { return "\(error)" } }
        let adopt = refusal { _ = try m.store.adoptMain(companyId: m.company.id, commit: saved, now: m.now, owner: .test) }
        let accept = refusal { _ = try m.store.acceptMainCommit(companyId: m.company.id, ref: ref, owner: .test) }
        #expect(adopt.contains(name) && adopt.contains("cannot save"), "\(adopt)")
        #expect(accept.contains(name) && accept.contains("cannot save"), "\(accept)")
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == main)
        #expect(try stands(odd, name, f))
    }

    // MARK: The queue

    /// The owner's uncommitted `.gitignore`, all the way: the ask names the file that stayed, an accept is refused by its name,
    /// and goes through once `.git/info/exclude` names it. (`.gitignore` itself is in `main` from then on.)
    @Test func theAskAndTheRefusalNameWhatStayed() throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        let main = try f.git(["rev-parse", "refs/heads/main"])
        try f.write(".gitignore", "notes.txt\n")
        try f.write("notes.txt", "the owner's notes")
        let git = m.store.gitWorkspace(root: m.root, companyId: m.company.id)
        try m.store.quarantineRoot(company: m.company, git: git, expectedMain: main, now: m.now)
        let asks = try m.store.writer.read { db in
            try Ask.filter(Column("companyId") == m.company.id && Column("category") == Store.quarantineCategory).fetchAll(db)
        }
        let summary = try #require(asks.first?.summary)
        #expect(asks.count == 1 && summary.contains("| notes.txt") && summary.contains(".git/info/exclude"), "\(summary)")
        let ref = try f.git(["for-each-ref", "--format=%(refname)", "refs/brahma/quarantine/"])
        func accept() throws { _ = try m.store.acceptMainCommit(companyId: m.company.id, ref: ref, owner: .test) }
        var refusal = ""
        do { try accept() } catch { refusal = "\(error)" }
        #expect(refusal.contains("notes.txt") && refusal.contains(".git/info/exclude"), "\(refusal)")
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == main)
        let exclude = f.root.appending(path: ".git/info/exclude")
        try Data((try String(contentsOf: exclude, encoding: .utf8) + "\nnotes.txt\n").utf8).write(to: exclude)
        try accept()
        #expect(try f.git(["show", "refs/heads/main:.gitignore"]) == "notes.txt")
        #expect(text(f, "notes.txt") == "the owner's notes")
    }

    /// The merge waits, uncounted, with one alert; while it is open no batch is made for another look; the alert ends by itself
    /// and the merge lands once the owner has moved the file away.
    @Test func theQueueWaitsForTheOwnerAndGoesOnByItself() async throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        let i = try await m.approved()
        let main = try f.git(["rev-parse", "refs/heads/main"])
        let name = try plant(.hardLink, f)
        func alerts() throws -> [Ask] { try MainGuardTests().openAlerts(m, reason: Store.rootFilesAlertReason(m.company.id)) }
        try await m.cycle()
        let first = try alerts()
        #expect(first.count == 1 && first.first?.summary.contains(name) == true, "\(first)")
        let batches = try m.store.mergeBatches(companyId: m.company.id).count
        for _ in 1...3 { m.world.clock.advance(120); try await m.cycle() }
        #expect(try alerts().count == 1)
        #expect(try m.store.mergeBatches(companyId: m.company.id).count == batches)
        #expect(try stands(.hardLink, name, f))
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == main)
        #expect(try f.git(["for-each-ref", "refs/brahma/quarantine/"]).isEmpty)
        let request = try #require(try m.store.latestMergeRequest(itemId: i.id))
        #expect(request.status == .queued && request.requeues == 0)
        try FileManager.default.removeItem(at: f.root.appending(path: name))
        m.world.clock.advance(120)
        try await m.cycle()
        #expect(try alerts().isEmpty)
        #expect(try m.fresh(i).status == .done)
    }

    /// As before: a quarantine the owner accepted and the merge after it leave exactly `main` in the root, and the owner's
    /// ignored file beside it.
    @Test func afterAnAcceptAndALandingTheRootIsMain() async throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, [".gitignore": "notes.txt\n"])
        let i = try await m.approved()
        try f.write("notes.txt", "the owner's notes")
        try f.write("stray.txt", "the owner's file")
        try await m.cycle()
        let ref = try f.git(["for-each-ref", "--format=%(refname)", "refs/brahma/quarantine/"])
        #expect(GitWorkspace.isQuarantineRef(ref), "\(ref)")
        #expect(text(f, "stray.txt") == nil && text(f, "notes.txt") == "the owner's notes")
        _ = try m.store.acceptMainCommit(companyId: m.company.id, ref: ref, owner: .test)
        m.world.clock.advance(120)
        try await m.cycle()
        #expect(try m.fresh(i).status == .done)
        #expect(try f.git(["status", "--porcelain"]).isEmpty)
        #expect(text(f, "stray.txt") == "the owner's file" && text(f, "notes.txt") == "the owner's notes")
        #expect(text(f, "src/work.txt") != nil)
    }
}
