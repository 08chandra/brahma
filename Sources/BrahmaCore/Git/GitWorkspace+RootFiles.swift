import CryptoKit
import Foundation
import BrahmaSafety

/// What the engine may take out of the root checkout after it saved it (`quarantineRoot`, `restoreMain`). The root is the
/// owner's: `git clean` never runs there, since what it calls untracked depends on the `.gitignore` of the moment. A reset puts
/// `main`'s `.gitignore` back, and a file that only the uncommitted one named was never saved.
extension GitWorkspace {
    /// The root checkout holds files the engine cannot save (`stage` refused them: unreadable, another hard link, a link leading
    /// outside, …). It is not reset while they are there.
    struct RootFilesRefused: Error, Equatable {
        var files: [UnsafeEngineFile]
    }

    /// The owner took the root checkout off `main` (to `ref`, nil: a detached `HEAD`) while the engine was at work. Nothing there was touched.
    struct RootLeftMain: Error, Equatable, CustomStringConvertible {
        var ref: String?
        var description: String { "the main checkout was switched to \(ref.map { Store.flat($0, max: 200) } ?? "a detached HEAD") meanwhile" }
    }

    /// Asked right before `main` moves and right before the root is reset: the owner's git goes on while the engine saves what is there.
    /// Nil while the root is on `main`.
    func rootLeftMain() throws -> RootLeftMain? {
        let ref = try checkedOutRef()
        return ref == Self.mainRef ? nil : RootLeftMain(ref: ref)
    }

    /// Each refused file with its reason, by its path in the checkout, at most `max` of them, on one line.
    func refusedNames(_ files: [UnsafeEngineFile], max: Int) -> String {
        let names = files.prefix(max).map { file in
            let name = PathBytes.dropping(file.path, dir: root.path) ?? file.path
            let reason = PathBytes.dropping(file.problem, suffix: "; left out of the commit") ?? file.problem
            return "\(Store.flat(name, max: 200)) (\(Store.flat(reason, max: 120)))"
        }
        return names.joined(separator: "; ") + (files.count > max ? "; and \(files.count - max) more" : "")
    }

    /// Refuses `command`, which would reset the root checkout or judge it clean, while files in it cannot be saved.
    func requireSavable(_ refused: [UnsafeEngineFile], command: String) throws {
        guard !refused.isEmpty else { return }
        throw GitError.failed(command: command, status: -1,
                              stderr: "the main checkout holds files Brahma cannot save: \(refusedNames(refused, max: 3))")
    }

    /// The untracked files in the root checkout that its ignore rules do not name, for a message: empty when git cannot say.
    func visibleFiles() -> [String] {
        var names: [String] = []
        bestEffort("listing the files that stay in the root checkout") {
            let out = try main.run(["ls-files", "-z", "--others", "--exclude-standard"], maxOutput: planBarrierOutputLimit)
            names = out.stdout.split(separator: 0, omittingEmptySubsequences: true).compactMap { entry in
                guard let first = entry.split(separator: UInt8(ascii: "/")).first, !Self.isEngineName(Array(first)) else { return nil }
                return Self.shown(Data(entry))
            }
        }
        return names
    }

    /// A file as a tree of the engine's records it: the mode (`100644`, `100755`, `120000`) and the blob of its exact bytes.
    struct SavedFile: Equatable, Sendable {
        var bytes: [UInt8]
        var mode: String
        var id: String
    }

    /// Every file of `tree` (a tree or a commit). Throws unless the whole listing was read.
    private func treeFiles(_ tree: String) throws -> [SavedFile] {
        let out = try main.run(["ls-tree", "-r", "-z", "--full-tree", tree], maxOutput: planBarrierOutputLimit)
        if out.timedOut || out.cut {
            throw GitError.failed(command: "ls-tree", status: -1, stderr: "cannot list the saved files (\(out.timedOut ? "timed out" : "listing too long"))")
        }
        return try out.stdout.split(separator: 0, omittingEmptySubsequences: true).map { entry in
            let fields = String(decoding: entry.prefix { $0 != UInt8(ascii: "\t") }, as: UTF8.self).split(separator: " ")
            guard let tab = entry.firstIndex(of: UInt8(ascii: "\t")), fields.count == 3 else {
                throw GitError.failed(command: "ls-tree", status: -1, stderr: "an unexpected line in the listing of the saved files")
            }
            return SavedFile(bytes: Array(entry[entry.index(after: tab)...]), mode: String(fields[0]), id: String(fields[2]))
        }
    }

    /// The files the tree `saved` holds and `target` does not: all that may leave the root when it goes back to `target`. Read
    /// before anything moves. A name that folds to one of `target`'s (another case or form: on this volume the same file) is
    /// left out, as are the engine's own directories and nested repositories.
    func savedFiles(in saved: String, notIn target: String) throws -> [SavedFile] {
        let taken = Set(try treeFiles(target).map { Self.foldedName($0.bytes) })
        return try treeFiles(saved).filter { file in
            guard file.mode != "160000", let first = file.bytes.split(separator: UInt8(ascii: "/")).first else { return false }
            return !Self.isEngineName(Array(first)) && !taken.contains(Self.foldedName(file.bytes))
        }
    }

    /// Sets the index and the tracked files of the root checkout to `commit`, then takes out `leaving` (`savedFiles`). The caller
    /// holds main's lock and has checked the root (`requireCompanyRoot`) and saved what it held. The index goes first, by
    /// itself: writing the files deletes what the old index tracked and `commit` does not, unseen, and a file the owner added by
    /// force though it is ignored was never saved. So only `removeSaved` takes a file out, and it looks at each. What `commit`
    /// tracks in the engine's own folders (an older engine's `main`) is not written: it would come back on every reset.
    ///
    /// No command here moves a ref. `reset --hard <commit>` moves the branch that `HEAD` names at that moment: an owner who had just switched
    /// lost that branch's commits to the reflog, and one who had just committed on `main` that commit. A root that has left `main` by now is not
    /// touched, and where it stands is returned; one that leaves it a moment later keeps its branch.
    func resetRoot(to commit: String, leaving: [SavedFile]) throws -> RootLeftMain? {
        let tree = try treeWithoutEngineNames(commit)
        if let left = try rootLeftMain() { return left }
        try main.run(["read-tree", "--reset", tree])
        try endHalfDone()
        try main.run(["read-tree", "--reset", "-u", "--no-recurse-submodules", tree])
        removeSaved(leaving)
        return nil
    }

    /// What was half done in the root is over once its index is gone, as after `reset --hard`: with a `MERGE_HEAD` left there the owner's next
    /// commit would be a merge without the other side's work. What a merge had put aside goes to the stash list. The list of a longer
    /// cherry-pick or revert stays. Git is asked only when there is something: what the owner writes before the files are reset is saved nowhere,
    /// so nothing else may take time here.
    private func endHalfDone() throws {
        let states = ["MERGE_HEAD", "MERGE_MSG", "MERGE_MODE", "MERGE_AUTOSTASH", "AUTO_MERGE", "SQUASH_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
        guard states.contains(where: { SandboxPath.kind(gitDir.appending(path: $0).path) != .missing }) else { return }
        try main.run(["merge", "--quit"])
        bestEffort("ending a half-done cherry-pick or revert in the root checkout") {
            try main.run(["update-ref", "--no-deref", "--stdin"], stdin: .data(Data("delete CHERRY_PICK_HEAD\ndelete REVERT_HEAD\n".utf8)))
        }
        bestEffort("removing the message of a squash in the root checkout") {
            _ = try EngineFiles.removeNoFollow(gitDir.appending(path: "SQUASH_MSG"), under: root)
        }
    }

    // MARK: What only the root's index has

    /// What the owner staged in the root and that is in none of its files, as a commit, and the ref that keeps it.
    struct StagedWork: Equatable, Sendable {
        var commit: String
        var ref = ""
        /// The files in conflict. A tree holds one file of a name, so each side stands beside it: `<path>~base`, `~ours`, `~theirs`.
        var conflicts: [String] = []
    }

    /// Before a reset of the root. A snapshot of its files (`files`, a tree) does not look at its index, and the reset forgets that: what was
    /// staged and then changed or deleted would be in no file and no ref. Nil when the index is as `base` (a tree) or as the files, the
    /// engine's names left out. The commit stands on `tip`; one that is being merged is its second parent, because nothing else may name it.
    func stagedWork(on tip: String, base: String, files: String) throws -> StagedWork? {
        let listed = try main.run(["ls-files", "--stage", "-z"], maxOutput: planBarrierOutputLimit)
        let entries = listed.stdout.split(separator: 0, omittingEmptySubsequences: true).compactMap { entry -> (blob: String, side: String, path: [UInt8])? in
            let words = String(decoding: entry.prefix { $0 != UInt8(ascii: "\t") }, as: UTF8.self).split(separator: " ").map(String.init)
            guard words.count == 3, let tab = entry.firstIndex(of: UInt8(ascii: "\t")) else { return nil }
            return ("\(words[0]) \(words[1])", words[2], Array(entry[entry.index(after: tab)...]))
        }
        guard !listed.cut, entries.count == listed.stdout.split(separator: 0, omittingEmptySubsequences: true).count else {
            throw GitError.failed(command: "ls-files --stage", status: -1, stderr: "the index of the main checkout cannot be read whole")
        }
        var taken = Set(entries.map(\.path)), conflicts: [String] = [], lines = Data()
        for entry in entries where !Self.isInEngineFolder(entry.path) {
            var path = entry.path
            if entry.side != "0" {
                let name = Self.shown(Data(path))
                if conflicts.last != name { conflicts.append(name) }
                path += Array((["1": "~base", "2": "~ours"][entry.side] ?? "~theirs").utf8)
                while !taken.insert(path).inserted { path.append(UInt8(ascii: "~")) }
            }
            lines += Data("\(entry.blob) 0\t".utf8) + path + [0]
        }
        try BrahmaPaths.ensurePrivateDirectory(gitTemp)
        let index = gitTemp.appending(path: "brahma-staged-\(UUID().uuidString).index")
        defer { bestEffort("removing a private index") { _ = try EngineFiles.removeNoFollow(index, under: gitTemp) } }
        let own = main.withIndex(index)
        try own.run(["update-index", "-z", "--index-info"], stdin: .data(lines))
        let tree = try own.run(["write-tree"]).text, merging = try surely(headOf: "MERGE_HEAD")
        guard merging != nil || (tree != base && tree != files) else { return nil }
        let commit = try main.run(["commit-tree", tree, "-p", tip] + (merging.map { ["-p", $0] } ?? [])
                                  + ["-m", "What was staged in the main checkout"]).text
        try Self.validCommit(commit)
        return StagedWork(commit: commit, conflicts: conflicts)
    }

    /// Whether the root's index differs from `commit` outside the engine's folders. Neither the helper's status nor `rootSnapshot` says so when
    /// the files are as `commit` has them.
    func indexDiffers(from commit: String) throws -> Bool {
        let out = try main.run(["diff-index", "--cached", "--name-only", "-z", "--no-ext-diff", "--no-textconv", commit, "--"], maxOutput: planBarrierOutputLimit)
        return out.cut || out.stdout.split(separator: 0, omittingEmptySubsequences: true).contains { !Self.isInEngineFolder(Array($0)) }
    }

    /// Whether `path` (from the repository's top) is one of the engine's folders, or in one.
    private static func isInEngineFolder(_ path: [UInt8]) -> Bool {
        path.split(separator: UInt8(ascii: "/")).first.map { isEngineName(Array($0)) } == true
    }

    // MARK: The engine's own folders in an older engine's `main`

    /// `base` without the engine's folders, as a commit on top of it that is in no ref yet: made in a private index, no hook, nothing
    /// checked out. Nil when it has none.
    func commitWithoutEngineNames(_ base: String) throws -> String? {
        let names = try engineNames(trackedBy: base)
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(3).map { Store.flat($0, max: 40) }.joined(separator: " ")
        let commit = try main.run(["commit-tree", treeWithoutEngineNames(base), "-p", base, "-m", "Take \(shown) out"]).text
        try Self.validCommit(commit)
        return commit
    }

    /// Whether `new` is what `old` holds without the engine's folders, and `old` has some: then going from one to the other changes no file
    /// of the owner's.
    func isMend(_ new: String, of old: String) throws -> Bool {
        let tree = try treeWithoutEngineNames(old)
        return try tree != old && main.run(["rev-parse", "--verify", "--end-of-options", "\(new)^{tree}"]).text == tree
    }

    /// The owner's local branches (not `main`, not the items') that still track one of the engine's folders. A switch of the root to one writes
    /// that there again, and a link or file named `.brahma` in the place of the whole folder.
    func branchesWithEngineNames() throws -> [String] {
        var known: [Substring: Bool] = [:]
        return try main.run(["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads/"], maxOutput: planBarrierOutputLimit).text
            .split(separator: "\n").compactMap { line in
                let words = line.split(separator: " ", maxSplits: 1)
                guard words.count == 2, words[1] != Self.mainRef, let name = PathBytes.dropping(String(words[1]), prefix: "refs/heads/"),
                      !PathBytes.hasPrefix(name, "item/") else { return nil }
                if known[words[0]] == nil { known[words[0]] = try !engineNames(trackedBy: String(words[0])).isEmpty }
                return known[words[0]] == true ? name : nil
            }
    }

    /// `commit` itself when it tracks none of the engine's folders, else its tree without them.
    func treeWithoutEngineNames(_ commit: String) throws -> String {
        guard try !engineNames(trackedBy: commit).isEmpty else { return commit }
        try BrahmaPaths.ensurePrivateDirectory(gitTemp)
        let index = gitTemp.appending(path: "brahma-names-\(UUID().uuidString).index")
        defer { bestEffort("removing a private index") { _ = try EngineFiles.removeNoFollow(index, under: gitTemp) } }
        let staged = main.withIndex(index)
        try staged.run(["read-tree", commit])
        return try dropEngineNames(staged, readFrom: commit)
    }

    /// Before `main` goes on from `old` to `new`, every time: what `old` tracks in the engine's own folders and `new` does not
    /// leaves them, and the tree that git then goes from is returned: `old` without those folders (`old` itself when it tracks
    /// none, which is every `main` but an older engine's). So git neither looks nor writes there: a planted file that has been
    /// changed since does not block the way, and a folder that stands where `old` had a file or a link stays.
    ///
    /// The files go wherever the root stands, on a branch or detached: an owner who commits the mend on a branch there and adopts it still
    /// has the file, and it would stay. The root's index loses the names wherever it stands too (`rootFollows`: it is on `main`), those
    /// of the branch it is on with them: while a `.brahma` that is a link stands in the index, `git switch main`, which the engine asks for,
    /// takes the engine's new folder away with every agent's unsaved work in it.
    ///
    /// A file goes only while it is, byte for byte, what `old` has (its mode may differ), reached through no link. One that
    /// differs stays, and the owner is told its path; the hook that an older engine wrote there is neither removed nor told
    /// (`CompanyHooks.install` takes it out).
    ///
    /// Files first, then the index, then (the caller) the ref. While `main` still names them, every later follow finds them
    /// again, so an engine that dies in between, or a ref that cannot be moved, leaves nothing behind that is not looked for
    /// again; a missing one is no change to anybody (`rootSnapshot`, `quarantineRoot` and `isDirty` leave these folders out).
    /// With the ref first, `main` would be clean, nothing would name the files any more, and a planted one would stay for ever.
    func leaveEngineFolders(of old: String, for new: String, rootFollows: Bool) throws -> String {
        let names = try engineNames(trackedBy: old)
        guard !names.isEmpty else { return old }
        // All that is read is read before anything goes.
        let tree = try treeWithoutEngineNames(old), inIndex = try names + (rootFollows ? [] : engineNamesOfRootHead())
        try takeEngineFilesOut(of: old, for: new)
        try dropFromRootIndex(inIndex)
        return tree
    }

    /// Before the record of `main` goes from `recorded` to `new` while `main` itself is elsewhere (the owner mended it by hand, say):
    /// `recorded` is the last that names its files. One that is gone from the repository names nothing and stops nobody; a git
    /// that fails or is stopped throws, and the record must then stay.
    func takeRecordedEngineFilesOut(of recorded: String, for new: String) throws {
        try Self.validCommit(recorded)
        guard try surely(headOf: recorded) != nil, try !engineNames(trackedBy: recorded).isEmpty else { return }
        try takeEngineFilesOut(of: recorded, for: new)
    }

    /// The files' part of `leaveEngineFolders`.
    func takeEngineFilesOut(of old: String, for new: String) throws {
        let leaving = try engineFiles(of: old, notIn: new)
        guard !leaving.isEmpty else { return }
        try requireCompanyRoot(command: "take files out of Brahma's folder")
        let removed = removeSaved(leaving, anyMode: true)
        let left = leftInEngineFolders(leaving)
        tell(.removed, removed, old)
        tell(.changed, left, old)
    }

    /// Before `main` leaves a tip that is not the engine's (`what`: `restored` or `replaced`) for `new`: what that tip tracks in the engine's own folders leaves the
    /// root's index, wherever the root stands (a later `reset --hard` or `switch` of the owner's would delete it: `leaveEngineFolders`),
    /// and nothing is deleted. Anybody can have force-added files that were there before, the engine's own notes or homes, and they
    /// would be equal to the tip's. The owner is told the paths, while the tip still names them. Returns the names.
    @discardableResult
    func leaveForeignEngineFiles(of tip: String, for new: String, rootOnMain: Bool, _ what: EngineFolderFiles) throws -> [String] {
        let names = try engineNames(trackedBy: tip)
        guard !names.isEmpty else { return [] }
        let inIndex = try names + (rootOnMain ? [] : engineNamesOfRootHead())
        tell(what, leftInEngineFolders(try engineFiles(of: tip, notIn: new)), tip)
        try dropFromRootIndex(inIndex)
        return names
    }

    /// The engine's folders that the commit the root stands on tracks.
    private func engineNamesOfRootHead() throws -> [String] { try surely(headOf: "HEAD").map { try engineNames(trackedBy: $0) } ?? [] }

    /// `paths` are relative to the root.
    private func tell(_ what: EngineFolderFiles, _ paths: [String], _ commit: String) {
        guard !paths.isEmpty else { return }
        onEngineFolderFiles?(what, Self.whatRunsFirst(paths).map { root.appending(path: $0).path }, commit)
    }

    /// `paths` with what looks like a hook before everything else, since a long list is cut: `.brahma` or `.brahma/hooks` itself (a
    /// file or a link in the folder's place), the hooks git knows, what else is in that folder, the rest. By folded names. Git ran
    /// what is there under an older engine, and would again under one.
    static func whatRunsFirst(_ paths: [String]) -> [String] {
        func rank(_ path: String) -> Int {
            let parts = path.utf8.split(separator: UInt8(ascii: "/")).map { foldedOnAnyVolume(Array($0)) }
            guard parts.first == ".brahma" else { return 3 }
            guard parts.count > 1 else { return 0 }
            guard parts[1] == "hooks" else { return 3 }
            return parts.count == 2 ? 0 : parts.count == 3 && gitHooks.contains(parts[2]) ? 1 : 2
        }
        let ranked = paths.map { (rank($0), $0) }
        return (0...3).flatMap { n in ranked.filter { $0.0 == n }.map(\.1) }
    }

    /// The names git runs from a hooks folder (githooks(5)).
    private static let gitHooks: Set<String> = [
        "applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit", "prepare-commit-msg", "commit-msg", "post-commit",
        "pre-rebase", "post-checkout", "post-merge", "pre-push", "pre-receive", "update", "proc-receive", "post-receive", "post-update",
        "reference-transaction", "push-to-checkout", "pre-auto-gc", "post-rewrite", "sendemail-validate", "fsmonitor-watchman", "p4-changelist",
        "p4-prepare-changelist", "p4-post-changelist", "p4-pre-submit", "post-index-change",
    ]

    private func dropFromRootIndex(_ names: [String]) throws {
        try main.run(["rm", "-r", "-f", "--cached", "--ignore-unmatch", "--quiet", "--"] + names)
    }

    /// The files of `old` in the engine's own folders that `new` does not have as they are, the engine's own hook left out.
    private func engineFiles(of old: String, notIn new: String) throws -> [SavedFile] {
        func engineFiles(_ commit: String) throws -> [SavedFile] {
            try treeFiles(commit).filter { $0.bytes.split(separator: UInt8(ascii: "/")).prefix(1).contains { Self.isEngineName(Array($0)) } }
        }
        let kept = Dictionary(try engineFiles(new).map { (Self.foldedOnAnyVolume($0.bytes), $0.id) }, uniquingKeysWith: { first, _ in first })
        let hook = Data(CompanyHooks.preCommit.utf8)
        return try engineFiles(old).filter { file in
            let name = Self.foldedOnAnyVolume(file.bytes)
            return kept[name] != file.id && !(name == Self.ownHook && file.id == Self.blobId(hook, like: file.id))
        }
    }

    /// The hook that an older engine wrote (`CompanyHooks.olderFolder`), as `foldedOnAnyVolume` gives it.
    private static let ownHook = foldedOnAnyVolume(Array("\(CompanyHooks.olderFolder)/pre-commit".utf8))

    /// The paths (relative to the root) of `files` at which something still stands that is neither a folder nor the engine's own hook.
    private func leftInEngineFolders(_ files: [SavedFile]) -> [String] {
        let hook = Data(CompanyHooks.preCommit.utf8)
        var left: [String] = []
        for file in files where file.mode != "160000" {
            let name = String(decoding: file.bytes, as: UTF8.self), shown = root.appending(path: name).path
            let parts = file.bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map(Array.init)
            var own = false, stands = true
            bestEffort("looking at what is left in the engine's folder") {
                let top = try EngineFiles.openWalked(workspace: root, "")
                switch EngineFiles.staged(in: top, relative: parts, shown: shown) {
                case .missing, .directory: stands = false
                case .file(let fd, _, _):
                    close(fd)
                    own = try Self.foldedOnAnyVolume(file.bytes) == Self.ownHook
                        && EngineFiles.readStaged(in: top, relative: parts, limit: hook.count + 1, shown: shown) == hook
                case .link, .unreachable, .refused: break
                }
            }
            if stands && !own { left.append(name) }
        }
        return left
    }

    /// The id git gives a blob of `data`, in the hash that `id` is in.
    private static func blobId(_ data: Data, like id: String) -> String {
        let whole = Data("blob \(data.count)\u{0}".utf8) + data
        func hex(_ digest: some CryptoKit.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        return id.count == 64 ? hex(SHA256.hash(data: whole)) : hex(Insecure.SHA1.hash(data: whole))
    }

    /// Removes each of `files` from the root checkout if it is still exactly what was saved; anything else stays (the next look
    /// at the root finds it and saves it). Never throws: the saved commit and its ask stand whatever is left here. Each file is
    /// read through descriptors (`EngineFiles.staged`) and unlinked relative to the directory it was found in, which is reached
    /// without following a link; a directory is never removed, so empty ones may stay. `anyMode`: whether it is executable does
    /// not matter. Returns the paths removed, relative to the root.
    @discardableResult
    private func removeSaved(_ files: [SavedFile], anyMode: Bool = false) -> [String] {
        guard !files.isEmpty else { return [] }
        testHook?("saved")
        var places: [String: [String: SavedFile]] = [:]
        for file in files {
            let cut = file.bytes.lastIndex(of: UInt8(ascii: "/"))
            let parent = cut.map { Array(file.bytes[..<$0]) } ?? []
            let name = cut.map { Array(file.bytes[($0 + 1)...]) } ?? file.bytes
            // A name that is not UTF-8 cannot be on an APFS volume; were one found elsewhere, it stays.
            guard let place = String(bytes: parent, encoding: .utf8), let entry = String(bytes: name, encoding: .utf8) else { continue }
            places[place, default: [:]][entry] = file
        }
        var removed: [String] = []
        bestEffort("opening the root checkout to remove the saved files") {
            let top = try EngineFiles.openWalked(workspace: root, "")
            for (place, entries) in places {
                bestEffort("removing saved files from the root checkout") {
                    removed += try EngineFiles.removeFilesNoFollow(under: root, place, maxDepth: 1, maxEntries: .max, enter: { _ in false },
                                                            shouldRemove: { name, st in
                        guard let file = entries[name] else { return false }
                        return file.id.count == 64 ? Self.isStill(file, anyMode: anyMode, in: top, found: st, hashing: SHA256())
                            : Self.isStill(file, anyMode: anyMode, in: top, found: st, hashing: Insecure.SHA1())
                    }).map { place.isEmpty ? $0 : "\(place)/\($0)" }
                }
            }
        }
        return removed.sorted()
    }

    /// Whether `file` is, in the open root `top`, still the bytes and mode that were saved, and the entry `found` there. The hash
    /// is git's own object id (SHA-1 in most repositories): it is compared with the id git gave the saved blob.
    private static func isStill(_ file: SavedFile, anyMode: Bool, in top: EngineFiles.OpenDirectory, found: stat,
                                hashing start: some HashFunction) -> Bool {
        var hash = start
        let parts = file.bytes.split(separator: UInt8(ascii: "/")).map(Array.init)
        switch EngineFiles.staged(in: top, relative: parts, shown: String(decoding: file.bytes, as: UTF8.self)) {
        case .link(let target):
            guard file.mode == "120000" else { return false }
            hash.update(data: Data("blob \(target.count)\u{0}".utf8))
            hash.update(data: Data(target))
        case .file(let fd, let size, let executable):
            defer { close(fd) }
            var opened = stat()
            guard anyMode ? file.mode != "120000" : file.mode == (executable ? "100755" : "100644"), fstat(fd, &opened) == 0,
                  opened.st_dev == found.st_dev, opened.st_ino == found.st_ino else { return false }
            hash.update(data: Data("blob \(size)\u{0}".utf8))
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            var left = size
            while left > 0 {
                let got = Foundation.read(fd, &buffer, Int(min(Int64(buffer.count), left)))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                hash.update(data: Data(buffer[0..<got]))
                left -= Int64(got)
            }
        case .missing, .unreachable, .directory, .refused:
            return false
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.id
    }
}
