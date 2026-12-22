import Testing
import Foundation
import CryptoKit
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// A company as an engine start leaves it (`core.hooksPath` set the product's way), a `main` that an older engine let track one of the
/// engine's folders, and the owner somewhere in the root with work of their own. What the trials of the take-out share.
struct TakeOutPlace {
    enum Planted: String, CaseIterable, Sendable {
        case hook = ".brahma/hooks/post-checkout", spelled = ".BRAHMA/hooks/post-checkout", link = ".brahma"
    }
    enum Owner: String, CaseIterable, Sendable {
        case clean, staged, editedAfterStaging, dirty, untracked, onlyInTheIndex, onABranch, detached, halfDoneMerge, halfDoneRevert, tagNamedMain, tagNamedTakeOut
        /// Their work in the root is saved nowhere: a commit that is not the mend may not go over it.
        var hasEdits: Bool { ![.clean, .onABranch, .detached, .tagNamedMain, .tagNamedTakeOut].contains(self) }
    }

    private(set) var m: MergeFixture
    /// `main` as the older engine left it and recorded it; `landed` is its parent, without the folder; `base` that one's.
    let old: String, landed: String, base: String
    /// Written by a planted hook that runs.
    let ran: URL
    /// The texts of the owner's own work, each in a file, the index or a ref when the trial starts.
    private(set) var own: [String] = []

    var store: Store { m.store }
    var root: URL { m.root }
    var company: Company { get throws { try #require(try m.store.company(id: m.company.id)) } }
    var main: String { get throws { try #require(try m.ws.head(of: GitWorkspace.mainRef)) } }

    /// Plain git of the trial's own: no hook runs.
    @discardableResult
    func git(_ arguments: String..., env: [String: String] = [:], allowFailure: Bool = false) throws -> String {
        try GitFixture.plainGit(["-c", "core.hooksPath=/dev/null"] + arguments, in: root, env: env, allowFailure: allowFailure)
    }
    func text(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }
    func isLink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: root.appending(path: path).path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    init(_ planted: Planted, _ owner: Owner = .clean) throws {
        m = try MergeFixture()
        ran = try tempDir().appending(path: "ran")
        let f = GitFixture(existing: m.root), quiet = ["-c", "core.hooksPath=/dev/null"]
        try Self.installHooks(m)
        func commit(_ text: String) throws -> String {
            try f.write("a.txt", text); try f.write("b.txt", "b\n")
            try f.git(quiet + ["add", "a.txt", "b.txt"]); try f.git(quiet + ["commit", "-q", "-m", text])
            return try f.git(["rev-parse", "HEAD"])
        }
        base = try commit("base\n"); landed = try commit("main's\n")
        let index = ["GIT_INDEX_FILE": try tempDir().appending(path: "index").path]
        let body = planted == .link ? "src" : "#!/bin/sh\necho \"$0\" >> '\(ran.path)'\n"
        let file = try tempDir().appending(path: "blob"); try body.write(to: file, atomically: true, encoding: .utf8)
        let blob = try f.git(["hash-object", "-w", file.path])
        try f.git(["read-tree", landed], env: index)
        try f.git(["update-index", "--add", "--cacheinfo", "\(planted == .link ? "120000" : "100755"),\(blob),\(planted.rawValue)"], env: index)
        old = try f.git(["commit-tree", try f.git(["write-tree"], env: index), "-p", landed, "-m", "planted"])
        // What the older engine's landing did: `main` moved and the root followed.
        if planted == .link, FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma").path) {
            try FileManager.default.removeItem(at: m.root.appending(path: ".brahma"))
        }
        try f.git(quiet + ["update-ref", "refs/heads/main", old]); try f.git(quiet + ["read-tree", "-m", "-u", landed, old])
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        try #require(planted == .link ? isLink(".brahma") : FileManager.default.fileExists(atPath: m.root.appending(path: planted.rawValue).path))
        try stand(owner)
    }

    /// The hooks as an engine start installs them: wherever that is, git takes its hooks from there.
    static func installHooks(_ m: MergeFixture) throws {
        for name in ["pre-commit", "post-checkout"] { ScratchScope.current?.allowExecutable(named: name) }
        try CompanyHooks.install(layout: SandboxLayout(paths: m.world.paths, company: m.company, agentHandle: "engine"),
                                 git: m.store.gitWorkspace(root: m.root, companyId: m.company.id))
        try #require(try !GitFixture.plainGit(["config", "core.hooksPath"], in: m.root).isEmpty, "the fixture holds: the product's own setting")
    }

    /// The owner goes there.
    mutating func stand(_ owner: Owner) throws {
        func write(_ path: String, _ text: String) throws { try m.write(path, text, in: root); own.append(text) }
        switch owner {
        case .clean: break
        case .staged: try write("mine.txt", "staged\n"); try git("add", "mine.txt")
        case .editedAfterStaging: try write("a.txt", "staged first\n"); try git("add", "a.txt"); try write("a.txt", "edited after\n")
        case .dirty: try write("a.txt", "edited\n")
        case .untracked: try write("notes.txt", "never added\n")
        case .onlyInTheIndex:
            // Staged, and then the file taken away, or put back as `main` has it.
            try write("gone.txt", "staged, file gone\n"); try write("a.txt", "staged, file as before\n"); try git("add", "gone.txt", "a.txt")
            try FileManager.default.removeItem(at: root.appending(path: "gone.txt")); try m.write("a.txt", "main's\n", in: root)
        case .onABranch: try git("switch", "-q", "-c", "feature"); try write("mine.txt", "on a branch\n"); try git("add", "mine.txt"); try write("notes.txt", "never added\n")
        case .detached: try git("switch", "-q", "--detach"); try write("mine.txt", "detached\n"); try git("add", "mine.txt")
        case .halfDoneMerge:
            let side = try GitFixture(existing: root).plantCommit(parent: base, path: "a.txt", text: "their side\n", message: "side")
            try git("merge", side, allowFailure: true); own.append("their side\n")
            try #require(try !git("ls-files", "-u").isEmpty, "the fixture holds: a conflict"); try write("mine.txt", "staged in the merge\n"); try git("add", "mine.txt")
        case .halfDoneRevert: try git("revert", "--no-commit", landed); try write("notes.txt", "never added\n")
        case .tagNamedMain, .tagNamedTakeOut:
            let evil = try GitFixture(existing: root).plantCommit(parent: base, path: "evil.txt", text: "nobody reviewed it", message: "evil")
            for tag in owner == .tagNamedMain ? ["main"] : ["brahma-take-out", "take-out", "brahma/take-out"] { try git("update-ref", "refs/tags/\(tag)", evil) }
        }
    }

    /// A place as it stands, to start from it many times without making it anew (some forty git runs).
    struct Saved {
        private let place: TakeOutPlace, copy: URL, database: DatabaseQueue
        /// All that the place has on the disk: the data home, the workspaces, the owner's home.
        private var there: URL { place.m.world.root }

        init(_ place: TakeOutPlace) throws {
            self.place = place
            copy = try tempDir().appending(path: "saved")
            database = try DatabaseQueue()
            try FileManager.default.copyItem(at: place.m.world.root, to: copy)
            try place.store.writer.backup(to: database)
        }

        /// The place as it was saved, where it was (its git and its database name that folder), with a store and an engine that never saw
        /// what was done there since.
        func again() throws -> TakeOutPlace {
            try #require(Scratch.mayRemove(there))
            try FileManager.default.removeItem(at: there)
            try FileManager.default.copyItem(at: copy, to: there)
            let store = try Store.inMemory()
            try database.backup(to: store.writer)
            var p = place
            p.m = try MergeFixture(place.m, store: store)
            // The files are other ones for git, which has only looked at the old ones: it looks again, as it had when the place was made.
            try p.git("update-index", "-q", "--refresh", allowFailure: true)
            return p
        }
    }

    // MARK: What is there

    private static func isEngines(_ path: Substring) -> Bool { GitWorkspace.isEngineName(Array((path.split(separator: "/").first ?? "").utf8)) }

    /// Everything of the root that is not the engine's: each file, the index entry by entry, where `HEAD` stands, what is half done.
    func look() throws -> [String] {
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0 != ".git" && !$0.hasPrefix(".git/") && !Self.isEngines($0[...]) }
        let index = try git("-c", "core.quotePath=false", "ls-files", "--stage").split(separator: "\n").filter { !Self.isEngines($0.split(separator: "\t").last ?? "") }
        let half = ["MERGE_HEAD", "REVERT_HEAD", "MERGE_MSG"].map { "\($0): \(text(".git/\($0)") ?? "none")" }
        return files.sorted().map { "\($0): \(text($0) ?? "a folder")" } + index.map(String.init) + half + [text(".git/HEAD")!.hasPrefix("ref:") ? text(".git/HEAD")! : "detached"]
    }

    /// Every word the database holds for the owner.
    func said() throws -> String {
        try store.writer.read { db in
            try ActivityEvent.fetchAll(db).map(\.text) + OwnerNotice.fetchAll(db).map(\.body) + Ask.fetchAll(db).map(\.summary) + Message.fetchAll(db).map(\.text)
        }.joined(separator: "\n")
    }
    func alerts(open: Bool = true) throws -> [String] {
        try store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert && (!open || $0.status == .pendingOwner) }.map(\.summary)
    }
    /// The commits under `prefixes`, by ref.
    func refs(_ prefixes: String...) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try git("for-each-ref", arguments: ["--format=%(refname) %(objectname)"] + prefixes).split(separator: "\n").map {
            let word = $0.split(separator: " "); return (String(word[0]), String(word[1]))
        })
    }

    /// Those of `texts` that are lost to the owner: in no file of the root, not in its index, in no ref of the owner's, and in none of the
    /// engine's that the owner was told of. The reflog does not count.
    func lost(_ texts: [String]? = nil) throws -> [String] {
        // (The stash by its name: `--glob` takes what is below a name, not the name itself.)
        let words = try said(), told = try refs("refs/brahma/", "refs/stash").keys.filter { $0 == "refs/stash" || words.contains($0) }
        let reach = try git("rev-list", "--objects", "--branches", "--tags", arguments: told), index = try git("ls-files", "--stage")
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0 != ".git" && !$0.hasPrefix(".git/") }.compactMap(text)
        return try (texts ?? own).filter { text in
            let id = Self.blobId(text)
            return !files.contains(text) && !index.contains(id) && !reach.contains(id)
        }
    }
    /// What git calls a file with this text.
    static func blobId(_ text: String) -> String {
        Insecure.SHA1.hash(data: Data("blob \(text.utf8.count)\0\(text)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func git(_ first: String..., arguments: [String]) throws -> String {
        try GitFixture.plainGit(["-c", "core.hooksPath=/dev/null"] + first + arguments, in: root)
    }

    /// `main` is mended: nothing of the engine's in it, all else as in `from`, and it is the record.
    func expectMended(from: String, _ comment: Comment? = nil, at location: SourceLocation = #_sourceLocation) throws {
        let now = try main, names = try m.ws.engineNames(trackedBy: now)
        let rest = try git("ls-tree", from).split(separator: "\n").filter { !Self.isEngines($0.split(separator: "\t").last ?? "") }
        #expect(try names.isEmpty && company.mainCommit == now && git("ls-tree", now).split(separator: "\n") == rest, comment, sourceLocation: location)
        #expect(try git("rev-list", "--parents", "-n", "1", now) == "\(now) \(from)", comment, sourceLocation: location)
    }

    // MARK: The commands

    @discardableResult
    func takeOut(_ ref: String? = nil, told: (String) -> Void = { _ in }) throws -> MainTakeOut {
        try store.takeOutOfMain(companyId: m.company.id, ref: ref, now: m.now, owner: .test, told: told)
    }
    @discardableResult
    func adopt(_ commit: String?) throws -> String { try store.adoptMain(companyId: m.company.id, commit: commit, now: m.now, owner: .test) }
    /// What `body` is refused with; empty when it was not.
    func refusal(_ body: () throws -> Void) -> String { do { try body(); return "" } catch let e as WorkError { return e.message } catch { return "\(error)" } }
}
