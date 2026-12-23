import Foundation
import BrahmaSafety

// The files beside an item's checkout that the engine writes and the item's turn writes too: the checkout's index, the branch and the
// branch's log. git writes them by path. The engine writes them itself instead, under the lock files git takes, through descriptors that
// follow no link (`EngineFiles`), so what it writes lands at these names in this repository and nowhere else, whatever is put there and
// whenever. Its git reads them, and builds an index in a file of the engine's own. (The refs are files: `RepoConfigGuard` refuses every
// other storage.)
extension GitWorkspace {
    private static let itemRefs = ".git/refs/heads/item", itemLogs = ".git/logs/refs/heads/item"
    private static func itemAdmin(_ key: String) -> String { ".git/worktrees/\(key)" }

    /// Which of the item's index and logs is something git never makes there (a link, another hard link, a folder for a file or a file
    /// for a folder), and what. Found by `resolve`: reported, removed (`heal`) and refused, like a repointed worktree.
    func oddItemFiles(key: String) -> [(path: String, problem: String)] {
        let admin = Self.itemAdmin(key)
        var odd: [(path: String, problem: String)] = []
        for (folder, name) in [(admin, "index"), ("\(admin)/logs", "HEAD"), (Self.itemLogs, key)] {
            switch SandboxPath.judgedKind(root.appending(path: folder).path) {
            case .missing: continue
            case .directory:
                do {
                    guard case .unsafe(let file) = try EngineFiles.entry(workspace: root, dir: folder, name: name) else { continue }
                    odd.append(("\(folder)/\(name)", file.problem))
                } catch { odd.append(("\(folder)/\(name)", (error as? UnsafeEngineFile)?.problem ?? "\(error)")) }
            // What such a folder leads to is not looked at. (The record itself is not the turn's to replace: `linkProblems` tells.)
            default: if folder != admin { odd.append((folder, "is not a real directory")) }
            }
        }
        return odd
    }

    // MARK: One process of the engine at a time

    /// Exclusion for what the engine writes among the item's git files, across processes, in the engine's own folder. The git at work
    /// for it holds the lock as well (`held`, `GitCommand.holds`): when its process is stopped and it goes on, the next one waits for it.
    /// Taken after every other lock. (A key has no dot.)
    func withItemFiles<T>(key: String, _ body: (_ held: Int32) throws -> T) throws -> T {
        try withOpenLockFile(name: "\(key).git", what: "the git files of \(key)", body)
    }

    /// What is in each git lock file the engine takes. One with it, found under `withItemFiles`, is of a process that was stopped.
    private static let ownLock = Data("brahma\n".utf8)
    private func isOwnLock(on name: String, in dir: String) -> Bool {
        EngineFiles.readNoFollow(root.appending(path: "\(dir)/\(name).lock"), under: root, limit: 64) == Self.ownLock
    }

    /// Runs `body` while the engine holds git's lock on the file `name` of `dir` (`<name>.lock`), asked for as often as
    /// git is asked again. A link or odd file in the way of `body` is reported and refused as every git failure is.
    private func withGitLock<T>(key: String, on name: String, in dir: String, _ body: (_ held: Int32) throws -> T) throws -> T {
        let lock = "\(name).lock"
        func failure(_ why: String) -> GitError { .failed(command: "lock \(dir)/\(name)", status: -1, stderr: why) }
        return try withItemFiles(key: key) { held in
            do {
                var attempt = 0
                while try !EngineFiles.create(Self.ownLock, workspace: root, dir: dir, name: lock) {
                    attempt += 1
                    guard attempt <= Self.lockRetries else { throw failure("\(dir)/\(lock) exists: another git is at work there, or was stopped") }
                    if isOwnLock(on: name, in: dir) {
                        try EngineFiles.remove(workspace: root, dir: dir, name: lock)
                        continue
                    }
                    gitRetryProbe?(attempt)
                    Thread.sleep(forTimeInterval: Self.lockRetryDelay)
                }
                defer { bestEffort("letting go of an item's git lock") { try EngineFiles.remove(workspace: root, dir: dir, name: lock) } }
                return try body(held)
            } catch let problem as UnsafeEngineFile {
                onUnsafeEngineFile?(problem)
                throw failure("\(problem)")
            }
        }
    }

    /// Whether a git lock of the engine's own is on the item's branch or index: a process was stopped there, or is at work.
    func hasOwnLocks(key: String) -> Bool { isOwnLock(on: key, in: Self.itemRefs) || isOwnLock(on: "index", in: Self.itemAdmin(key)) }

    /// Whether `lock` (a path in the git dir) is the engine's own lock on the index of an item's checkout.
    func isOwnIndexLock(_ lock: String) -> Bool {
        let parts = PathBytes.components(lock)
        return parts.count == 3 && parts[0] == "worktrees" && parts[2] == "index.lock" && isOwnLock(on: "index", in: Self.itemAdmin(parts[1]))
    }

    /// Takes away the git locks a stopped process of the engine left on the item, before a turn meets them. The index then follows the
    /// branch, as that process would have had it.
    func clearOwnLocks(key: String) throws {
        if isOwnLock(on: key, in: Self.itemRefs) { try withGitLock(key: key, on: key, in: Self.itemRefs) { _ in } }
        if isOwnLock(on: "index", in: Self.itemAdmin(key)) {
            let git = try context(for: worktreePath(key: key))
            try rewriteItemIndex(key: key) { try git.withIndex($0, holds: $1).run(["read-tree", branchRef(key: key)]) }
        }
    }

    // MARK: A checkout that is being made

    /// Beside the item's lock, in the engine's own folder: there from before the item's checkout is begun until all of it is in place.
    private func unfinishedMark(_ key: String) -> URL { lockDirectory.appending(path: "\(key).unfinished") }

    /// The item's checkout is being made, or the process that made it was stopped on the way: then it is no checkout, whatever is there,
    /// and nobody has worked in it.
    func isUnfinished(key: String) -> Bool { SandboxPath.judgedKind(unfinishedMark(key).path) == .file }

    func markUnfinished(key: String) throws {
        let mark = unfinishedMark(key)
        guard try EngineFiles.createNoFollow(Data(), under: lockDirectory, mark.lastPathComponent) || isUnfinished(key: key) else {
            throw GitError.failed(command: "worktree add \(key)", status: -1, stderr: "\(mark.path) cannot be written")
        }
    }

    func markFinished(key: String) throws {
        if case .blocked(let problem) = try EngineFiles.removeNoFollow(unfinishedMark(key), under: lockDirectory) { throw problem }
    }

    // MARK: The branch

    /// Moves `refs/heads/item/<KEY>` from `old` (nil: there is no such branch) to `commit`, as `git update-ref --no-deref` does: a
    /// compare-and-swap under the ref's lock, a symbolic ref replaced and never followed, and a line in the branch's log. False, and
    /// nothing moved, when the branch is not at `old`. `always`: whatever is there (`old` is for the log alone).
    func moveItemRef(key: String, from old: String?, to commit: String, message: String, always: Bool = false) throws -> Bool {
        try Self.validKey(key); try Self.validCommit(commit)
        let ref = branchRef(key: key)
        // The full id of a commit that is here: git checks no more what is written.
        guard let new = try surely(headOf: commit) else {
            throw GitError.failed(command: "update-ref \(ref)", status: -1, stderr: "\(commit) is not a commit of this repository")
        }
        return try withGitLock(key: key, on: key, in: Self.itemRefs) { _ in
            if always {
                // Put back.
            } else if old == nil {
                try removeEmptyFolder(key: key)
                // A file that names no commit is an error here, never "no such branch".
                guard try ownTip(main, ref) == nil, case .missing = try EngineFiles.entry(workspace: root, dir: Self.itemRefs, name: key) else { return false }
            } else {
                guard try surely(headOf: ref) == old else { return false }
            }
            try EngineFiles.replace(Data("\(new)\n".utf8), workspace: root, dir: Self.itemRefs, name: key)
            // The move stands whatever becomes of its line.
            bestEffort("an item branch's log") { try logItemMove(key: key, from: old, to: new, message: message) }
            return true
        }
    }

    /// An empty folder at the name of a branch is no branch: it goes, as git has it.
    private func removeEmptyFolder(key: String) throws {
        let refs = try EngineFiles.openWalked(workspace: root, Self.itemRefs)
        guard refs.kind(of: key) == .directory, try refs.child(key).names().isEmpty else { return }
        try refs.remove(key)
        onWorktreeTamper?(key, "\(Self.itemRefs)/\(key) is a folder")
    }

    private func logItemMove(key: String, from old: String?, to new: String, message: String) throws {
        let now = Date(), minutes = TimeZone.current.secondsFromGMT(for: now) / 60
        let zone = (minutes < 0 ? "-" : "+") + String(format: "%02d%02d", abs(minutes) / 60, abs(minutes) % 60)
        let words = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let line = Data(("\(old ?? String(repeating: "0", count: new.count)) \(new) Brahma <engine@brahma.local> "
            + "\(Int(now.timeIntervalSince1970)) \(zone)\t\(words)\n").utf8)
        if try EngineFiles.create(line, workspace: root, dir: Self.itemLogs, name: key) { return }
        guard let fd = try EngineFiles.openFileNoFollow(under: root, "\(Self.itemLogs)/\(key)", flags: O_WRONLY | O_APPEND) else { return }
        defer { close(fd) }
        let failed = line.withUnsafeBytes { Spawn.writeAll(fd, $0) }
        guard failed == 0 else { throw GitError.failed(command: "log \(branchRef(key: key))", status: -1, stderr: String(cString: strerror(failed))) }
    }

    // MARK: The index

    /// Under the lock of the checkout's index: `body`, whose git writes `index`, a file of the engine's own (new in its temp folder, gone
    /// afterwards), and holds `held` (`withItemFiles`), then that index put in the place of the checkout's. `fromOwn`: it starts as a copy
    /// of the checkout's.
    func rewriteItemIndex(key: String, fromOwn: Bool = false, _ body: (_ index: URL, _ held: Int32) throws -> Void) throws {
        let admin = Self.itemAdmin(key), temp = gitTemp.lastPathComponent, mine = "brahma-item-\(UUID().uuidString).index"
        try BrahmaPaths.ensurePrivateDirectory(gitTemp)
        defer { bestEffort("removing a private index") { _ = try EngineFiles.removeNoFollow(gitTemp.appending(path: mine), under: gitTemp) } }
        try withGitLock(key: key, on: "index", in: admin) { held in
            // One that keeps a part of itself in another file (a split index, which no config the engine admits asks for) is not used.
            if fromOwn, let own = try readIndex("\(admin)/index", under: root), !Self.isSplitIndex(own.data) {
                try writeIndex(own, dir: temp, name: mine, under: exportHome)
            }
            try body(gitTemp.appending(path: mine), held)
            guard let made = try readIndex("\(temp)/\(mine)", under: exportHome) else {
                throw GitError.failed(command: "read-tree", status: -1, stderr: "git wrote no index for \(key)")
            }
            if let odd = try writeIndex(made, dir: admin, name: "index", under: root) { onWorktreeTamper?(key, "\(admin)/index \(odd.problem)") }
        }
    }

    /// Whether an index has the extension `link`, which begins with the other file's checksum. Extensions (a name of 4 bytes, the length,
    /// as many bytes) fill an index from its last entry to its own checksum: from a true one, length by length, that is reached. From a
    /// path that ends in "link" it is not.
    static func isSplitIndex(_ index: Data) -> Bool {
        let bytes = [UInt8](index), checksums = [20, 32]
        func next(_ at: Int) -> Int { at + 8 + bytes[at + 4..<at + 8].reduce(0) { $0 << 8 | Int($1) } }
        for start in bytes.indices.dropLast(8) where bytes[start] == UInt8(ascii: "l") && bytes[start..<start + 4].elementsEqual("link".utf8) {
            var at = next(start)
            guard at >= start + 8 + checksums[0] else { continue }
            // (git knows fewer than ten.)
            for _ in 0..<32 {
                if checksums.contains(bytes.count - at) { return true }
                guard at + 8 <= bytes.count else { break }
                at = next(at)
            }
        }
        return false
    }

    /// An index and the times of its file: by them git knows which files may have changed since without showing it.
    private typealias IndexFile = (data: Data, times: [timespec])

    private func readIndex(_ relative: String, under base: URL) throws -> IndexFile? {
        guard let fd = try EngineFiles.openFileNoFollow(under: base, relative, flags: O_RDONLY) else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        let data = try file.read(upToCount: Self.indexFileLimit + 1) ?? Data()
        guard fstat(fd, &st) == 0, data.count <= Self.indexFileLimit else {
            throw UnsafeEngineFile(path: base.appending(path: relative).path, problem: "is larger than \(Self.indexFileLimit) bytes", kind: .tooLarge)
        }
        return (data, [st.st_atimespec, st.st_mtimespec])
    }

    /// What was odd at the name, if anything: it is gone, and was not followed.
    @discardableResult
    private func writeIndex(_ index: IndexFile, dir: String, name: String, under base: URL) throws -> UnsafeEngineFile? {
        let odd = try EngineFiles.replace(index.data, workspace: base, dir: dir, name: name)
        if let fd = try EngineFiles.openFileNoFollow(under: base, "\(dir)/\(name)", flags: O_RDONLY) {
            _ = futimens(fd, index.times)
            close(fd)
        }
        return odd
    }
}
