import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S10: live worktree diffs and status checks run in the helper (`worktreeDiff`, `worktreeStatus`) with a fresh index
/// and private objects; the in-engine walker is gone. These re-point the C1a/C1b/C2a behaviour tests to `Store.worktreeDiff` over
/// the in-process transport (`WorktreeTestHelper`), and add the S10 cases.
///
/// B5 delta (git's semantics replace the old walker's):
/// - a nested repository is listed as git lists it, `nested` (a gitlink), not `nested/`;
/// - ignore rules are git's own (`ls-files -o --exclude-standard`), so the differential against git is now an identity;
/// - `blobShas` is gone (spec §6.4.4: no consumer).
@Suite(.scratch, .serialized) struct WorktreeDiffHelperTests {
    static let key = "ENG-1"

    static func diff(_ f: ChangesFixture, against base: String? = nil) async throws -> SafeGit.WorktreeDiff {
        try await f.store.worktreeDiff(companyId: f.c.id, key: key, against: base ?? f.base, caller: .owner)
    }

    static func git(_ f: ChangesFixture, _ args: [String]) throws -> String { try f.fx.git.git(args, in: f.wt) }

    /// Git's untracked, not ignored paths in the item worktree (no global excludes).
    static func untracked(_ f: ChangesFixture) throws -> [String] {
        try git(f, ["-c", "core.excludesFile=/dev/null", "ls-files", "-z", "--others", "--exclude-standard"])
            .split(separator: "\u{0}").map(String.init).sorted()
    }

    /// Every file under `dir`, with its bytes (the repository's state, to compare before and after).
    static func snapshot(_ dir: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        guard let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return out }
        for case let url as URL in walk {
            if let data = try? Data(contentsOf: url) { out[url.path] = data }
        }
        return out
    }

    /// The op's own answer (for a failure's message: the store maps every refusal to one text).
    static func opResult(_ f: ChangesFixture, base: String) -> String {
        guard let call = try? tempDir().appending(path: "diag", directoryHint: .isDirectory),
              (try? FileManager.default.createDirectory(at: call, withIntermediateDirectories: true)) != nil else { return "-" }
        let args = WorktreeDiffArgs(commonDir: SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), worktree: SandboxPath.resolve(f.wt.path),
                                    base: base, caps: WorktreeDiffCaps())
        return "\(WorktreeDiffOp.run(args, git: WorktreeTestHelper.engineGit, callDir: SandboxPath.resolve(call.path)).0)"
    }

    @Test func diffAgainstBaseAndUncommitted() async throws {
        let f = try ChangesFixture()
        let d = try await Self.diff(f)
        // The base (the fixture's `main`) holds `Sources/App.swift`; the item added `src/b.ts` and edited `src/a.ts`.
        #expect(d.files.map { "\($0.status) \($0.path)" } == ["M Sources/App.swift", "M src/a.ts", "A src/b.ts"], "\(d.files)")
        let app = try #require(d.files.first { $0.path == "Sources/App.swift" })
        #expect(app.bytes == 10 && app.mtime != nil && app.added != nil)
        #expect(d.patch.contains("+five"), "\(d.patch)")
        #expect(d.patch.contains("+TWO"))
        #expect(d.truncated == false)
        // Against the item's own head: only what is not committed.
        let since = try await Self.diff(f, against: f.r2)
        #expect(since.files.map(\.path) == ["Sources/App.swift", "src/a.ts"], "\(since.files)")
        #expect(!since.patch.contains("+TWO") && since.patch.contains("+five"))
    }

    @Test func deletionsBinaryAndLinksAsGitStoresThem() async throws {
        let f = try ChangesFixture(edits: false)
        try FileManager.default.removeItem(at: f.wt.appending(path: "src/a.ts"))
        try Data([0, 1, 98, 105, 110, 2]).write(to: f.wt.appending(path: "new/untracked.bin", directoryHint: .notDirectory).creatingParent())
        try FileManager.default.createSymbolicLink(at: f.wt.appending(path: "leak"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let d = try await Self.diff(f, against: f.r2)
        let byPath = Dictionary(uniqueKeysWithValues: d.files.map { ($0.path, $0) })
        #expect(byPath["src/a.ts"]?.status == "D" && byPath["src/a.ts"]?.bytes == 0)
        #expect(byPath["new/untracked.bin"]?.status == "A" && byPath["new/untracked.bin"]?.added == nil, "binary: no line counts")
        let leak = try #require(byPath["leak"])
        #expect(leak.status == "A" && leak.bytes == "/etc/hosts".utf8.count)
        #expect(d.patch.contains("+/etc/hosts") && !d.patch.contains("localhost"), "the link was followed")
        // Against git's own status (read-only: the agent's index is not touched by `status --porcelain` with no lock).
        let status = try Self.git(f, ["--no-optional-locks", "status", "--porcelain", "--untracked-files=all"])
            .split(separator: "\n").map { String($0.split(separator: " ").last!) }.sorted()
        #expect(d.files.map(\.path).sorted() == status)
    }

    @Test func honoursIgnoreRulesAsGitDoes() async throws {
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write("build/keep.txt", "tracked\n", in: f.wt)
        try f.fx.git.write(".gitignore", "build/\n", in: f.wt)
        try Self.git(f, ["add", "-f", "build/keep.txt", ".gitignore"])
        try Self.git(f, ["commit", "-q", "-m", "tracked under an ignored dir"])
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        try f.fx.git.write(".gitignore", "build/\n*.log\n!keep.log\n\\#lit\nsp\\ \ntrail   \nx/**/y*z/\n", in: f.wt)
        try f.fx.git.write("build/keep.txt", "changed\n", in: f.wt)
        for path in ["build/out.bin", "build/deep/more.bin", "a.log", "keep.log", "src/sub.log", "keep.txt", "#lit", "sp ", "trail",
                     "x/q/yAz/f", "x/y/z/f", "invalid/.git/HEAD", "invalid/inner.txt", "plainfile/.git", "plainfile/inner.txt"] {
            try f.fx.git.write(path, "x", in: f.wt)
        }
        try Self.git(f, ["init", "-q", "nested"])
        try f.fx.git.write("nested/inner.txt", "x", in: f.wt)
        let d: SafeGit.WorktreeDiff
        do { d = try await Self.diff(f, against: head) } catch {
            Issue.record("\(error): \(Self.opResult(f, base: head))")
            return
        }
        let added = d.files.filter { $0.status == "A" }.map(\.path).sorted()
        // git lists the nested repository as the directory `nested/`; the helper's diff names it as a gitlink (B5 delta).
        let git = try Self.untracked(f).map { $0 == "nested/" ? "nested" : $0 }
        #expect(added == git, "helper \(added) vs git \(git)")
        #expect(added.contains("keep.log") && added.contains("keep.txt") && added.contains("x/y/z/f") && added.contains("nested"))
        #expect(!added.contains("a.log") && !added.contains("build/out.bin") && !added.contains("x/q/yAz/f"))
        #expect(d.files.filter { $0.status == "M" }.map(\.path) == [".gitignore", "build/keep.txt"], "\(d.files)")
        #expect(!d.files.contains { $0.path.contains(".git/") || $0.path.hasSuffix("/.git") })
        // Ignored, the nested repository is not listed either.
        try f.fx.git.write(".gitignore", "nested/\n", in: f.wt)
        let hidden = try await Self.diff(f, against: head)
        #expect(!hidden.files.contains { $0.path.hasPrefix("nested") })
    }

    /// S10: the agent's index is never read. `--assume-unchanged` (the agent's stat cache saying a modified file is clean) hides
    /// the change from git in the worktree; the helper's fresh index still shows it.
    @Test func forgedAgentIndexCannotHideAChange() async throws {
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write("src/a.ts", "forged\n", in: f.wt)
        try Self.git(f, ["update-index", "--assume-unchanged", "src/a.ts"])
        #expect(try Self.git(f, ["status", "--porcelain"]).isEmpty, "the forged index hides the change from git")
        let d = try await Self.diff(f, against: f.r2)
        #expect(d.files.map { "\($0.status) \($0.path)" } == ["M src/a.ts"])
        #expect(d.patch.contains("+forged"))
    }

    /// S10: nothing is written into the repository: no object, no index, no ref (the call's index and objects live in the call).
    @Test func nothingWrittenToRepository() async throws {
        let f = try ChangesFixture()
        try f.fx.git.write("brand/new.txt", "NEW-\(UUID().uuidString)\n", in: f.wt)
        let gitDir = f.fx.git.root.appending(path: ".git", directoryHint: .isDirectory)
        let before = Self.snapshot(gitDir)
        let d = try await Self.diff(f)
        #expect(d.files.contains { $0.path == "brand/new.txt" })
        let after = Self.snapshot(gitDir)
        #expect(Set(after.keys) == Set(before.keys), "files appeared or went: \(Set(after.keys).symmetricDifference(before.keys))")
        #expect(after == before, "a file under .git changed")
    }

    /// S10: the worktree swapped for a link to a place outside the reach is refused as not in place, and nothing of it leaks.
    /// (In process: the engine's own check refuses first; the helper's `inPlace` is checked directly below.)
    @Test func swappedRootNeverLeaksOutsideReach() async throws {
        let f = try ChangesFixture(edits: false)
        let other = try tempDir().appending(path: "protected", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "leak".write(to: other.appending(path: "SECRET-NAME.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: f.wt, to: f.wt.appendingPathExtension("moved"))
        try FileManager.default.createSymbolicLink(at: f.wt, withDestinationURL: other)
        var text = ""
        do { _ = try await Self.diff(f, against: f.r2); Issue.record("not refused") } catch { text = "\(error)" }
        #expect(text.contains("not in place") && !text.contains("SECRET-NAME") && !text.contains(other.path), "\(text)")
        // The op itself: a worktree that is not where it was named.
        let common = SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path)
        #expect(WorktreeOpSupport.inPlace(commonDir: common, tree: f.wt.path)?.code == HelperRefusal.notInPlace)
    }

    /// S10 (B4): a failing helper is never an empty diff.
    @Test func failingTransportIsNeverEmptyDiff() async throws {
        let f = try ChangesFixture()
        f.store.useHelper(.unavailable("test: no helper"))
        do {
            let d = try await Self.diff(f)
            Issue.record("a diff came back: \(d.files)")
        } catch let error as SafeGitError {
            guard case .io = error else { Issue.record("\(error)"); return }
        }
        #expect(throws: SafeGitError.self) { try f.store.worktreeDiffBlocking(companyId: f.c.id, key: Self.key, against: f.base, caller: .owner) }
    }

    @Test func capsRefuseTooManyChanges() throws {
        let f = try ChangesFixture()
        let call = try tempDir().appending(path: "call", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: call, withIntermediateDirectories: true)
        let common = SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path)
        let wt = SandboxPath.resolve(f.wt.path)
        var caps = WorktreeDiffCaps()
        caps.maxFiles = 1
        let (result, files) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: wt, base: f.base, caps: caps),
                                                 git: WorktreeTestHelper.engineGit, callDir: call.path)
        guard case .refused(let r) = result else { Issue.record("not refused: \(result)"); return }
        #expect(r.code == HelperRefusal.tooManyChanges && files.isEmpty)
        #expect(Store.worktreeError(.refused(r), key: Self.key) == .tooManyChanges(files: 3, bytes: 0), "\(r.detail)")
        #expect(SafeGitError.tooManyChanges(files: 2001, bytes: 0).description == "too many/too large changes to diff (2001 files, 0 MB)")
        // Byte cap.
        caps = WorktreeDiffCaps()
        caps.maxChangedBytes = 4
        let (bytes, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: wt, base: f.base, caps: caps),
                                            git: WorktreeTestHelper.engineGit, callDir: call.path)
        guard case .refused(let b) = bytes else { Issue.record("not refused: \(bytes)"); return }
        #expect(b.code == HelperRefusal.tooManyChanges)
        // A base that is not a full commit id never reaches git.
        let (short, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: wt, base: "main", caps: WorktreeDiffCaps()),
                                            git: WorktreeTestHelper.engineGit, callDir: call.path)
        guard case .refused(let s) = short else { Issue.record("not refused"); return }
        #expect(s.code == HelperRefusal.badRequest)
    }

    /// Repository config naming programs: a clean/smudge filter and a long-running `process` filter (both `required`), a
    /// textconv, an external diff and fsmonitor; the attributes come from the worktree's `.gitattributes` and from the common
    /// dir's `info/attributes` (which outranks it). Each program would leave `marker`, and the filter and textconv rewrite
    /// `two` in what they read.
    static func plantPrograms(_ git: GitFixture, worktree: URL) throws -> URL {
        let marker = try tempDir().appending(path: "ran")
        let touch = "touch '\(marker.path)'"
        for (k, v) in [("filter.evil.clean", "\(touch); sed s/two/FILTERED/"), ("filter.evil.smudge", "\(touch); cat"),
                       ("filter.evil.required", "true"), ("filter.proc.process", touch), ("filter.proc.required", "true"),
                       ("diff.evil.textconv", "\(touch); sed s/two/TEXTCONV/ <"), ("diff.evil.command", touch), ("core.fsmonitor", touch)] {
            try git.git(["config", k, v])
        }
        try git.write(".gitattributes", "*.ts filter=evil diff=evil\n*.md filter=proc diff=evil\n", in: worktree)
        let info = git.root.appending(path: ".git/info", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try Data("*.txt filter=evil diff=evil\n".utf8).write(to: info.appending(path: "attributes"))
        try git.write("notes.md", "two\n", in: worktree)
        try git.write("notes.txt", "two\n", in: worktree)
        return marker
    }

    /// S10 fix round 1 (MUST 3): the repository's config naming programs never runs them in the helper's diff or status, and
    /// the diff still succeeds, unaffected by them (git's own bytes, not a filter's or a textconv's). The engine's own git
    /// already refuses such a repository (`onUnsafeRepository`), so this drives the ops directly: the helper's layer, for
    /// config written after the engine looked.
    @Test func repositoryProgramsNeverRun() throws {
        let f = try ChangesFixture(edits: false)
        let head = try Self.git(f, ["rev-parse", "HEAD"])   // before the config: the engine's git refuses the repository after
        let marker = try Self.plantPrograms(f.fx.git, worktree: f.wt)
        try f.fx.git.write("src/a.ts", "two\n", in: f.wt)
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        func callDir() throws -> String {
            let call = try tempDir().appending(path: "call-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
            return SandboxPath.resolve(call.path)
        }
        let call = try callDir()
        let (result, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                             git: WorktreeTestHelper.engineGit, callDir: call)
        guard case .ok(let r) = result, let patchFile = r.patchFile else { Issue.record("the diff failed: \(result)"); return }
        let listing = String(decoding: try Data(contentsOf: URL(fileURLWithPath: call + "/out/" + r.filesFile.name)), as: UTF8.self)
        let patch = String(decoding: try Data(contentsOf: URL(fileURLWithPath: call + "/out/" + patchFile.name)), as: UTF8.self)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a repository-named program ran")
        for path in ["src/a.ts", "notes.md", "notes.txt", ".gitattributes"] { #expect(listing.contains(path), "\(path): \(listing)") }
        #expect(patch.contains("+two") && !patch.contains("FILTERED") && !patch.contains("TEXTCONV"), "\(patch)")
        let (status, _) = WorktreeStatusOp.run(WorktreeStatusArgs(commonDir: common, worktree: tree, head: head, excludeEngineDir: true),
                                               git: WorktreeTestHelper.engineGit, callDir: try callDir())
        guard case .ok(let st) = status else { Issue.record("the status failed: \(status)"); return }
        #expect(st.dirty)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a repository-named program ran in the status check")
    }

    /// MUST 3's live variant: the same repository through the built helper under Seatbelt (gated like the other live helper
    /// tests): the diff succeeds and no program ran.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"), .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func repositoryProgramsNeverRunUnderSeatbelt() async throws {
        let dataHome = try Scratch.homeDir().resolvedForSandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let fx = try GitFixture()
        let wt = try fx.ws.addWorktree(key: Self.key)
        let base = try fx.git(["rev-parse", "HEAD"], in: wt)
        let marker = try Self.plantPrograms(fx, worktree: wt)
        try fx.write("src/a.ts", "two\n", in: wt)
        let root = URL(fileURLWithPath: SandboxPath.resolve(fx.root.path), isDirectory: true)
        let verdict = HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome])
        // The engine's git, resolved as the engine resolves it (the helper refuses a call without it).
        guard case .success(let tools) = ToolPaths.resolve(path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", forbiddenRoots: [],
                                                         xcrunFind: ToolPaths.systemXcrunFind) else { Issue.record("no engine git"); return }
        let client = HelperClient.live(binary: verdict, tools: tools, home: dataHome, baseline: {
            var b = SeatbeltRunnerTests.baseline(engineHomes: [dataHome])
            b.companyWorkspaces = [root]
            return b
        }, groups: nil, gate: { _ in .allow((), because: "test") })
        let common = try GitWorkspace(root: root).helperCommonDir()
        let place = try Place.verify(URL(fileURLWithPath: SandboxPath.resolve(wt.path), isDirectory: true), kind: .directory, under: root)
        let args = WorktreeDiffArgs(commonDir: common.place.resolvedPath, worktree: place.resolvedPath, base: base, caps: WorktreeDiffCaps())
        let reply: HelperReply<WorktreeDiffResult> = try await client.run(.worktreeDiff, args: args, principals: HelperLiveTests.engineSet,
                                                                           places: HelperTargets(targets: [place], engine: [common]), network: .none)
        let d = try Store.worktreeDiff(reply, key: Self.key)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a repository-named program ran")
        #expect(d.files.map(\.path).contains("src/a.ts"), "\(d.files.map(\.path))")
        #expect(d.patch.contains("+two") && !d.patch.contains("FILTERED") && !d.patch.contains("TEXTCONV"), "\(d.patch)")
    }

    /// S10 fix round 1, Ruling S10-R3 (accepted for owner callers only): an item no agent holds or owns has its live diff and
    /// status read as the engine for the owner; an agent caller (its reviewer, say) is refused, never served under the engine.
    @Test func unheldItemIsTheOwnersOnly() async throws {
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write("src/a.ts", "unheld edit\n", in: f.wt)
        try await f.store.writer.write { db in
            try db.execute(sql: "DELETE FROM workLease WHERE itemId = ?", arguments: [f.item.id])
            try db.execute(sql: "UPDATE workItem SET ownerId = NULL WHERE id = ?", arguments: [f.item.id])
        }
        guard case .unheld = PrincipalResolver(store: f.store, ceiling: nil).worktreeSubjects(companyId: f.c.id, key: Self.key) else {
            Issue.record("the item is not unheld"); return
        }
        let owners = try await f.store.worktreeDiff(companyId: f.c.id, key: Self.key, against: f.r2, caller: .owner)
        #expect(owners.files.map(\.path).contains("src/a.ts"))
        let reviewer = Reader.agent(f.fx.qa2.id)
        await #expect(throws: SafeGitError.self) { try await f.store.worktreeDiff(companyId: f.c.id, key: Self.key, against: f.r2, caller: reviewer) }
        #expect(throws: SafeGitError.self) { try f.store.worktreeDiffBlocking(companyId: f.c.id, key: Self.key, against: f.r2, caller: reviewer) }
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        #expect(try f.store.worktreeIsDirtyBlocking(companyId: f.c.id, subject: .item(key: Self.key), head: head, caller: .owner) == true)
        #expect(throws: GitError.self) {
            try f.store.worktreeIsDirtyBlocking(companyId: f.c.id, subject: .item(key: Self.key), head: head, caller: reviewer)
        }
        // The reviewer reads the item's live diff by the live worktree rule, but the ref is unavailable to it here.
        #expect(throws: (any Error).self) {
            try f.store.changesRaw(companyId: f.c.id, key: Self.key, compare: .main, caller: reviewer)
        }
    }

    /// S10b: a checkout whose item row is gone (the sweep's orphan) is the engine's for the owner, so the sweep can commit it
    /// before removing it; an agent caller still gets nothing.
    @Test func goneItemIsTheOwnersOnly() async throws {
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write("src/a.ts", "orphan edit\n", in: f.wt)
        try await f.store.writer.write { db in
            try db.execute(sql: "DELETE FROM workLease WHERE itemId = ?", arguments: [f.item.id])
            try db.execute(sql: "DELETE FROM workItem WHERE id = ?", arguments: [f.item.id])
        }
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        #expect(try f.store.worktreeIsDirtyBlocking(companyId: f.c.id, subject: .item(key: Self.key), head: head, caller: .owner) == true)
        #expect(throws: (any Error).self) {
            try f.store.worktreeIsDirtyBlocking(companyId: f.c.id, subject: .item(key: Self.key), head: head, caller: .agent(f.fx.qa2.id))
        }
    }

    /// MUST 3: every configured filter driver is switched off (no program, not required); a name that cannot be passed as
    /// `-c` safely, a key that is not a filter key, or too many drivers refuse instead.
    @Test func filterOverridesSwitchEveryDriverOff() {
        #expect(HelperGitEnv.filterOverrides([]) == [])
        #expect(HelperGitEnv.filterOverrides(["filter.lfs.process", "filter.lfs.required", "filter.a.b.clean"]) == [
            "-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false",
            "-c", "filter.a.b.clean=", "-c", "filter.a.b.smudge=", "-c", "filter.a.b.process=", "-c", "filter.a.b.required=false"])
        #expect(HelperGitEnv.filterOverrides(["filter.x=y.clean"]) == nil)
        #expect(HelperGitEnv.filterOverrides(["filter..clean"]) == nil)
        #expect(HelperGitEnv.filterOverrides(["core.fsmonitor"]) == nil)
        #expect(HelperGitEnv.filterOverrides((0...HelperGitEnv.maxFilters).map { "filter.f\($0).clean" }) == nil)
    }

    /// Ruling S10-R4: a modified Git LFS file (attributes `filter=lfs`) refuses the live diff and the status check with a plain
    /// message, and is never shown as modified (its bytes would only compare against its pointer). A change to any other file
    /// of the same repository still diffs.
    @Test func lfsFilesRefuseLiveDiffs() async throws {
        let f = try ChangesFixture(edits: false)
        let noFilter = ["-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false"]
        try f.fx.git.write(".gitattributes", "*.bin filter=lfs diff=lfs merge=lfs -text\n", in: f.wt)
        try f.fx.git.write("big.bin", "version https://git-lfs.github.com/spec/v1\noid sha256:\(String(repeating: "a", count: 64))\nsize 15\n", in: f.wt)
        try f.fx.git.git(noFilter + ["add", ".gitattributes", "big.bin"], in: f.wt)
        try f.fx.git.git(noFilter + ["commit", "-q", "-m", "lfs"], in: f.wt)
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        // Another file changed: the diff goes on.
        try f.fx.git.write("src/a.ts", "plain\n", in: f.wt)
        let plain = try await f.store.worktreeDiff(companyId: f.c.id, key: Self.key, against: head, caller: .owner)
        #expect(plain.files.map(\.path) == ["src/a.ts"])
        // The LFS file's content checked out (as git-lfs's smudge leaves it): refused, never "modified".
        try f.fx.git.write("big.bin", "the real bytes\n", in: f.wt)
        do {
            let d = try await f.store.worktreeDiff(companyId: f.c.id, key: Self.key, against: head, caller: .owner)
            Issue.record("an LFS file was diffed: \(d.files.map(\.path))")
        } catch SafeGitError.io(let why) {
            #expect(why == HelperGitEnv.lfsMessage)
        }
        let git = f.store.gitWorkspace(root: f.fx.git.root, companyId: f.c.id)
        do {
            let dirty = try git.isDirty(in: f.wt)
            Issue.record("an LFS file was status-checked: \(dirty)")
        } catch let GitError.failed(_, _, stderr) {
            #expect(stderr == HelperGitEnv.lfsMessage)
        }
    }

    // MARK: S10 fix round 2

    /// A fresh call dir with its `out/`.
    static func callDir() throws -> String {
        let call = try tempDir().appending(path: "call-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        return SandboxPath.resolve(call.path)
    }

    /// Appends raw bytes to the repository's own config (names git accepts but `git config` cannot be handed as a String).
    static func appendConfig(_ git: GitFixture, _ bytes: [UInt8]) throws {
        let config = git.root.appending(path: ".git/config")
        let handle = try FileHandle(forWritingTo: config)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(bytes))
    }

    /// MUST (S10 fix round 2): filter names are compared and passed as bytes. A name in its decomposed (NFD) spelling listed
    /// before the same name composed (NFC) is a different driver to git, and both are switched off (Swift's `String ==`
    /// would take them for one); a name that is not UTF-8 refuses (it cannot be passed as `-c` faithfully).
    @Test func filterOverrideNamesAreBytes() {
        let nfd = Array("filter.e\u{301}vil.clean".utf8), nfc = Array("filter.\u{e9}vil.clean".utf8)
        #expect(nfd != nfc)
        let both = HelperGitEnv.filterOverrides(raw: [nfd, nfc])
        #expect(both?.contains("filter.e\u{301}vil.clean=") == true && both?.contains("filter.\u{e9}vil.clean=") == true, "\(String(describing: both))")
        #expect(both?.count == 16)
        #expect(HelperGitEnv.filterOverrides(raw: [Array("filter.".utf8) + [0xFF, 0x41] + Array(".clean".utf8)]) == nil)
    }

    /// MUST (S10 fix round 2), end to end: the NFD decoy configured first, the real (NFC) driver named by the attributes:
    /// no program runs and the diff is git's own bytes. A driver whose name is not UTF-8 refuses the diff, and its program
    /// never runs.
    @Test func filterNameDecoysNeverRunAProgram() throws {
        let f = try ChangesFixture(edits: false)
        let marker = try tempDir().appending(path: "ran")
        let touch = "touch '\(marker.path)'"
        let (nfd, nfc) = ("e\u{301}vil", "\u{e9}vil")
        try Self.appendConfig(f.fx.git, Array("[filter \"\(nfd)\"]\n\tclean = cat\n[filter \"\(nfc)\"]\n\tclean = \(touch); sed s/two/FILTERED/\n\trequired = true\n".utf8))
        // The common dir's `info/attributes` (it outranks the engine's `* -filter` line, as `plantPrograms` does).
        let info = f.fx.git.root.appending(path: ".git/info", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try Data("*.ts filter=\(nfc)\n".utf8).write(to: info.appending(path: "attributes"))
        try f.fx.git.write("src/a.ts", "two\n", in: f.wt)
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        let call = try Self.callDir()
        let (result, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                             git: WorktreeTestHelper.engineGit, callDir: call)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the composed driver's program ran")
        guard case .ok(let r) = result, let patchFile = r.patchFile else { Issue.record("the diff failed: \(result)"); return }
        let patch = String(decoding: try Data(contentsOf: URL(fileURLWithPath: call + "/out/" + patchFile.name)), as: UTF8.self)
        #expect(patch.contains("+two") && !patch.contains("FILTERED"), "\(patch)")
        // A name that is not UTF-8: refused, nothing run.
        try Self.appendConfig(f.fx.git, Array("[filter \"".utf8) + [0xFF] + Array("x\"]\n\tclean = \(touch)\n\trequired = true\n".utf8))
        try Data(Array("*.md filter=".utf8) + [0xFF] + Array("x\n".utf8)).write(to: info.appending(path: "attributes"))
        try f.fx.git.write("notes.md", "two\n", in: f.wt)
        let (bad, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                          git: WorktreeTestHelper.engineGit, callDir: try Self.callDir())
        guard case .refused(let refusal) = bad else { Issue.record("a non-UTF-8 filter name was not refused: \(bad)"); return }
        #expect(refusal.code == HelperRefusal.gitFailed)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the non-UTF-8 driver's program ran")
    }

    /// Minor (S10 fix round 2): a filter driver the repository's config gains after the op read it (the agent writes it while
    /// the op runs) is never run: the config is read again before every git run, and a change refuses the op.
    @Test func filterConfigWrittenMidOpNeverRuns() throws {
        let f = try ChangesFixture(edits: false)
        let marker = try tempDir().appending(path: "ran")
        let info = f.fx.git.root.appending(path: ".git/info", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try Data("*.ts filter=late\n".utf8).write(to: info.appending(path: "attributes"))
        try f.fx.git.write("src/a.ts", "two\n", in: f.wt)
        let gitFixture = f.fx.git
        let planted = Flag()
        let runner: HelperGitRunner = { git, arguments, environment, stdin, cap, timeout, callDir in
            let run = WorktreeOpSupport.live(git, arguments, environment, stdin, cap, timeout, callDir)
            // Right after the op's first read of the filter config: a driver appears.
            if !planted.value, arguments.contains("--get-regexp") {
                planted.set(true)
                try? WorktreeDiffHelperTests.appendConfig(gitFixture, Array("[filter \"late\"]\n\tclean = touch '\(marker.path)'; cat\n\trequired = true\n".utf8))
            }
            return run
        }
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        let (result, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                             git: WorktreeTestHelper.engineGit, callDir: try Self.callDir(), runner: runner)
        #expect(planted.value)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a driver written after the config was read ran")
        guard case .refused(let r) = result else { Issue.record("not refused: \(result)"); return }
        #expect(r.code == HelperRefusal.gitFailed, "\(r)")
    }

    /// S10 round 2 minors (1): `check-attr`'s triples keep empty fields: an empty `filter=` value before an LFS path must not
    /// shift the LFS value out of place (fail open); output that is not whole triples refuses.
    @Test func lfsCheckKeepsEmptyFields() async throws {
        #expect(WorktreeOpSupport.lfsFiltered(Data("a.x\u{0}filter\u{0}\u{0}m.bin\u{0}filter\u{0}lfs\u{0}".utf8)) == true)
        #expect(WorktreeOpSupport.lfsFiltered(Data("a.x\u{0}filter\u{0}\u{0}".utf8)) == false)
        #expect(WorktreeOpSupport.lfsFiltered(Data()) == false)
        #expect(WorktreeOpSupport.lfsFiltered(Data("a.x\u{0}filter\u{0}".utf8)) == nil)
        #expect(WorktreeOpSupport.lfsFiltered(Data("a.x\u{0}filter\u{0}lfs".utf8)) == nil)
        // End to end: an empty-valued driver on one added path, LFS on the next.
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write(".gitattributes", "*.x filter=\n*.bin filter=lfs\n", in: f.wt)
        try f.fx.git.write("a.x", "x\n", in: f.wt)
        try f.fx.git.write("m.bin", "bytes\n", in: f.wt)
        await #expect(throws: SafeGitError.io(HelperGitEnv.lfsMessage)) { try await Self.diff(f, against: f.r2) }
    }

    /// S10 round 2 minors (2): a path that is not UTF-8 is never re-encoded lossily (APFS stores only UTF-8 names, so this
    /// pins the parser): the strict records refuse it.
    @Test func nonUTF8PathsRefuse() {
        #expect(WorktreeOpSupport.strictRecords(Data("a\u{0}b\u{0}".utf8)) == ["a", "b"])
        #expect(WorktreeOpSupport.strictRecords(Data([0x61, 0, 0xFF, 0x62, 0])) == nil)
    }

    /// S10 round 2 minors (3): every git run of a worktree op is in the C locale (no `LANG`/`LC_*` but `LC_ALL=C`), and a
    /// filter name that is not UTF-8 still refuses: no locale makes it look like another name.
    @Test func everyGitRunIsInTheCLocale() throws {
        let f = try ChangesFixture(edits: false)
        try Self.appendConfig(f.fx.git, Array("[filter \"".utf8) + [0xC3, 0x28] + Array("\"]\n\tclean = cat\n".utf8))
        let envs = Envs()
        let runner: HelperGitRunner = { git, arguments, environment, stdin, cap, timeout, callDir in
            envs.add(environment)
            return WorktreeOpSupport.live(git, arguments, environment, stdin, cap, timeout, callDir)
        }
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        let (result, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                             git: WorktreeTestHelper.engineGit, callDir: try Self.callDir(), runner: runner)
        guard case .refused(let r) = result else { Issue.record("a non-UTF-8 filter name was not refused: \(result)"); return }
        #expect(r.code == HelperRefusal.gitFailed)
        #expect(!envs.all.isEmpty)
        for env in envs.all {
            #expect(env["LC_ALL"] == "C" && env["LANG"] == nil && env["LC_CTYPE"] == nil, "\(env)")
        }
    }

    final class Envs: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String: String]] = []
        func add(_ e: [String: String]) { lock.withLock { list.append(e) } }
        var all: [[String: String]] { lock.withLock { list } }
    }

    /// S10 round 2 minors (4): a status listing cut at its cap can't be LFS-checked whole: the check refuses (callers treat
    /// that as dirty), never "dirty" past an unchecked LFS file.
    @Test func cutStatusListingRefuses() throws {
        let f = try ChangesFixture(edits: false)
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        let runner: HelperGitRunner = { git, arguments, environment, stdin, cap, timeout, callDir in
            var run = WorktreeOpSupport.live(git, arguments, environment, stdin, cap, timeout, callDir)
            if arguments.contains("diff-index") { run.cut = true }
            return run
        }
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        let (status, _) = WorktreeStatusOp.run(WorktreeStatusArgs(commonDir: common, worktree: tree, head: head, excludeEngineDir: true),
                                               git: WorktreeTestHelper.engineGit, callDir: try Self.callDir(), runner: runner)
        guard case .refused(let r) = status else { Issue.record("a cut listing was not refused: \(status)"); return }
        #expect(r.code == HelperRefusal.gitFailed)
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set(_ v: Bool) { lock.withLock { on = v } }
        var value: Bool { lock.withLock { on } }
    }

    /// Minor (S10 fix round 2): a partial clone's promisor remote whose `uploadpack` names a program, and whose config allows
    /// the file protocol, never runs it on a missing blob under the hardening every engine and helper git carries
    /// (`GIT_NO_LAZY_FETCH=1`, `-c protocol.file.allow=never`): the read fails instead.
    @Test func lazyFetchNeverRunsAPromisorProgram() throws {
        #expect(GitHardening.environment["GIT_NO_LAZY_FETCH"] == "1")
        #expect(GitHardening.flags.contains("protocol.file.allow=never"))
        let dir = try tempDir()
        let git = WorktreeTestHelper.engineGit
        let env = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        @discardableResult
        func plain(_ args: [String], in cwd: URL) throws -> String {
            let out = try Spawn.run(git, args, cwd: cwd, env: env, timeout: .seconds(30), outputCap: 1 << 20)
            #expect(out.status == 0, "git \(args): \(String(decoding: out.stderr, as: UTF8.self))")
            return String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let src = dir.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try plain(["init", "-q"], in: src)
        try plain(["config", "uploadpack.allowFilter", "true"], in: src)
        try Data("hi\n".utf8).write(to: src.appending(path: "a"))
        try plain(["add", "a"], in: src)
        try plain(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"], in: src)
        try plain(["clone", "-q", "--filter=blob:none", "--no-checkout", "file://\(src.path)", "part"], in: dir)
        let part = dir.appending(path: "part", directoryHint: .isDirectory)
        let marker = dir.appending(path: "ran")
        try plain(["config", "remote.origin.uploadpack", "touch '\(marker.path)'; git-upload-pack"], in: part)
        try plain(["config", "protocol.file.allow", "always"], in: part)
        let blob = try plain(["rev-parse", "HEAD:a"], in: part)
        let hardened = try Spawn.run(git, GitHardening.flags + ["cat-file", "-p", blob], cwd: part,
                                     env: env.merging(GitHardening.environment) { _, h in h }, timeout: .seconds(30), outputCap: 1 << 20)
        #expect(hardened.status != 0, "the missing blob was fetched")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the promisor remote's program ran")
    }

    /// S10 fix round 1 (MUST 1): an empty directory, or one holding only ignored files, is not a change (as `git status`
    /// says); a directory holding an untracked file is.
    @Test func emptyAndIgnoredOnlyDirectoriesAreClean() throws {
        let f = try ChangesFixture(edits: false)
        let git = f.store.gitWorkspace(root: f.fx.git.root, companyId: f.c.id)
        #expect(try git.isDirty(in: f.wt) == false)
        try FileManager.default.createDirectory(at: f.wt.appending(path: "empty/deeper", directoryHint: .isDirectory), withIntermediateDirectories: true)
        let info = f.fx.git.root.appending(path: ".git/info", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try Data("*.log\n".utf8).write(to: info.appending(path: "exclude"))
        try f.fx.git.write("logs/run.log", "x\n", in: f.wt)
        #expect(try Self.git(f, ["-c", "core.excludesFile=/dev/null", "status", "--porcelain"]).isEmpty)
        #expect(try git.isDirty(in: f.wt) == false, "an empty or ignored-only directory made the checkout dirty")
        try f.fx.git.write("logs/kept.txt", "x\n", in: f.wt)
        #expect(try git.isDirty(in: f.wt) == true)
    }

    @Test func isDirtyThroughHelper() throws {
        let f = try ChangesFixture(edits: false)
        let git = f.store.gitWorkspace(root: f.fx.git.root, companyId: f.c.id)
        #expect(try git.isDirty(in: f.wt) == false)
        try f.fx.git.write(".brahma/scratch.txt", "engine-only\n", in: f.wt)
        #expect(try git.isDirty(in: f.wt) == false, "a .brahma-only change is not dirty")
        try f.fx.git.write("src/a.ts", "edited\n", in: f.wt)
        #expect(try git.isDirty(in: f.wt) == true)
        // The company's root checkout, through the owner's reach.
        #expect(try git.isDirty(in: f.fx.git.root) == false)
        try f.fx.git.write("ROOT-EDIT.txt", "x\n")
        #expect(try git.isDirty(in: f.fx.git.root) == true)
    }

    /// S10: a failed check is never "clean": `isDirty` throws, so `?? true` callers (Orchestrator) treat it as dirty and the
    /// `== false` ones (plan barrier) refuse.
    @Test func isDirtyFailureIsDirty() throws {
        let f = try ChangesFixture(edits: false)
        f.store.useHelper(.unavailable("test: no helper"))
        let git = f.store.gitWorkspace(root: f.fx.git.root, companyId: f.c.id)
        #expect(throws: (any Error).self) { try git.isDirty(in: f.wt) }
        #expect(((try? git.isDirty(in: f.wt)) ?? true) == true)
        #expect((try? git.isDirty(in: f.wt)) != false)
    }

    /// Ruling S10-R4: a repository whose config sets up Git LFS (`filter.lfs.*`, as `git lfs install --local` does) refuses
    /// the live diff and the status check with the LFS text, whatever changed: an LFS file is never reported as modified.
    /// The engine's own git refuses such config (`onUnsafeRepository`), so this drives the ops directly (config written after
    /// the engine looked).
    @Test func lfsConfigRefusesDiffAndStatus() throws {
        let f = try ChangesFixture(edits: false)
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        try f.fx.git.git(["config", "filter.lfs.process", "git-lfs filter-process"])
        try f.fx.git.git(["config", "filter.lfs.required", "true"])
        try f.fx.git.write("src/a.ts", "plain edit\n", in: f.wt)
        let (common, tree) = (SandboxPath.resolve(f.fx.git.root.appending(path: ".git").path), SandboxPath.resolve(f.wt.path))
        func callDir() throws -> String {
            let call = try tempDir().appending(path: "call-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
            return SandboxPath.resolve(call.path)
        }
        let (diff, _) = WorktreeDiffOp.run(WorktreeDiffArgs(commonDir: common, worktree: tree, base: f.r2, caps: WorktreeDiffCaps()),
                                           git: WorktreeTestHelper.engineGit, callDir: try callDir())
        guard case .refused(let r) = diff else { Issue.record("an LFS repository's diff was not refused: \(diff)"); return }
        #expect(r.code == HelperRefusal.lfsUnsupported && r.detail == HelperGitEnv.lfsMessage)
        let (status, _) = WorktreeStatusOp.run(WorktreeStatusArgs(commonDir: common, worktree: tree, head: head, excludeEngineDir: true),
                                               git: WorktreeTestHelper.engineGit, callDir: try callDir())
        guard case .refused(let s) = status else { Issue.record("an LFS repository's status was not refused: \(status)"); return }
        #expect(s.code == HelperRefusal.lfsUnsupported)
    }

    /// Ruling S10-R4: with no LFS config, any diffed path the attributes mark `filter=lfs` refuses the diff with the LFS text,
    /// not only a modified one: an added LFS file (its bytes are not what git-lfs would commit) and a deleted one (only its
    /// pointer would show as removed). Never a listing that shows it.
    @Test func lfsAttributesOnAddedOrDeletedPathsRefuse() async throws {
        let f = try ChangesFixture(edits: false)
        try f.fx.git.write(".gitattributes", "*.bin filter=lfs diff=lfs merge=lfs -text\n", in: f.wt)
        try f.fx.git.write("model.bin", "version https://git-lfs.github.com/spec/v1\noid sha256:\(String(repeating: "b", count: 64))\nsize 9\n", in: f.wt)
        await #expect(throws: SafeGitError.io(HelperGitEnv.lfsMessage)) { try await Self.diff(f, against: f.r2) }
        let noFilter = ["-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false"]
        _ = try f.fx.git.git(noFilter + ["add", ".gitattributes", "model.bin"], in: f.wt)
        _ = try f.fx.git.git(noFilter + ["commit", "-q", "-m", "lfs"], in: f.wt)
        let head = try Self.git(f, ["rev-parse", "HEAD"])
        #expect(try await Self.diff(f, against: head).files.isEmpty)
        try FileManager.default.removeItem(at: f.wt.appending(path: "model.bin"))
        await #expect(throws: SafeGitError.io(HelperGitEnv.lfsMessage)) { try await Self.diff(f, against: head) }
    }

    @Test func adaptiveIntervalClamps() {
        #expect(ChangesLimits.adaptiveInterval(measured: .milliseconds(100)) == .seconds(2))
        #expect(ChangesLimits.adaptiveInterval(measured: .seconds(1)) == .seconds(4))
        #expect(ChangesLimits.adaptiveInterval(measured: .seconds(5)) == .seconds(10))
    }
}

private extension URL {
    /// This URL, its parent directory created.
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
