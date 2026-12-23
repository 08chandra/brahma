import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Something in the way of an engine file under `<workspace>/.brahma/`: a link, or not a regular file or directory. Agents can
/// write `.brahma/`, so the engine never writes or reads through what it finds there.
/// Plan S Task S15 (spec §6.9 item 4): `kind` says what is in the way, so a caller maps the refusal by kind, never by the
/// English of `problem` (which is for people).
public struct UnsafeEngineFile: Error, Equatable, CustomStringConvertible, Sendable {
    /// What is in the way: a symbolic link; not a regular file or directory (a FIFO, a device, the wrong one of the two);
    /// a file with another hard link; a file of another user; something too large; anything else (missing, cannot be
    /// opened, read, listed, created, moved meanwhile).
    /// `changedDuringOpen` (S15 review): the name no longer names the opened file (renamed, removed or replaced meanwhile).
    public enum UnsafeKind: String, CaseIterable, Sendable {
        case link, notRegular, multiplyLinked, notOwned, tooLarge, changedDuringOpen, io
    }

    /// A problem with its kind, as `EngineFiles.copyIssue` finds it on an open descriptor.
    public struct Issue: Equatable, Sendable {
        public let kind: UnsafeKind
        public let problem: String
        public init(_ kind: UnsafeKind, _ problem: String) { self.kind = kind; self.problem = problem }
    }

    public let path: String
    public let problem: String
    public let kind: UnsafeKind

    public init(path: String, problem: String, kind: UnsafeKind = .io) { self.path = path; self.problem = problem; self.kind = kind }

    public init(path: String, _ issue: Issue) { self.init(path: path, problem: issue.problem, kind: issue.kind) }

    public var description: String { "\(path) \(problem)" }
}

/// The one way the engine writes and reads its own files under `<workspace>/.brahma/` (notes, progress files, hand-offs,
/// conflict briefs, plan directories, check snapshots, the item and check checkouts' places). Every directory on the way is a
/// real directory inside the resolved workspace, opened one part at a time relative to the one before with `O_NOFOLLOW` (and
/// created with `mkdirat` when missing), never through a link; files are opened relative to that directory with
/// `O_NOFOLLOW`. A new file is created with `O_EXCL`; a rewrite goes to a temporary file that is renamed over the target, so a
/// link planted at the target is replaced, never followed. Reads are capped, and return only a file that passes
/// `copyProblem` on its open descriptor (regular, a single link, this user's: S7), so the engine never copies the bytes of
/// an owner file an agent hard-linked into a place it can write. Removal works on descriptors only
/// (`removeEntry`): no path is ever rebuilt, so nothing outside the workspace can be removed through a swapped link.
public enum EngineFiles {
    public static let defaultReadLimit = 1 << 20

    /// What sits at a name in an engine directory.
    public enum Entry: Equatable, Sendable {
        case missing
        case regular
        case unsafe(UnsafeEngineFile)
    }

    // MARK: Sizes

    /// A tree `treeBytes` could not measure: `path` is a directory still there that could not be listed.
    public struct Unmeasurable: Error, Equatable, Sendable {
        public let path: String
        public init(path: String) { self.path = path }
    }

    /// The bytes of every entry under `root` (`lstat` sizes; a link counts as itself and is never followed, nothing is opened
    /// or read), summed until the total passes `stopAbove`. A directory that vanishes counts as what was seen of it; one that
    /// is still there but cannot be listed throws `Unmeasurable` naming it (fail closed, spec §6.7; S4 fix round 1, M2: its own
    /// refusal, never "over the size cap"). For the import's size cap (Plan L Task 14): the engine's own fresh repository,
    /// while git fills it.
    public static func treeBytes(_ root: URL, stopAbove: Int64 = .max) throws -> Int64 {
        var total: Int64 = 0
        var pending = [root.path]
        while let dir = pending.popLast() {
            var st = stat()
            guard lstat(dir, &st) == 0 else { continue }
            total += Int64(st.st_size)
            guard st.st_mode & S_IFMT == S_IFDIR else { continue }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: dir) } catch {
                // Gone meanwhile (git renames its temporary directories): what was seen. Still a directory: unmeasurable.
                guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
                throw Unmeasurable(path: dir)
            }
            for name in names {
                let path = dir + "/" + name
                guard lstat(path, &st) == 0 else { continue }
                if st.st_mode & S_IFMT == S_IFDIR { pending.append(path) } else { total += Int64(st.st_size) }
                if total > stopAbove { return total }
            }
        }
        return total
    }

    // MARK: Directories

    /// `<workspace>/<relative>` (such as `.brahma/notes`) as a real directory; missing parts are created. Throws
    /// `UnsafeEngineFile` when a part is a link or not a directory. Returns the path as the caller names it (not resolved).
    @discardableResult
    public static func directory(workspace: URL, _ relative: String) throws -> URL {
        let fd = try openDirectory(workspace: workspace, relative)
        close(fd)
        return logical(workspace, relative)
    }

    /// As `directory(workspace:_:)`, then sets the directory's own mode (through its descriptor, never a path) to `mode`.
    /// Parts created on the way keep the default mode.
    @discardableResult
    public static func directory(workspace: URL, _ relative: String, mode: mode_t) throws -> URL {
        let fd = try openDirectory(workspace: workspace, relative)
        defer { close(fd) }
        guard fchmod(fd, mode) == 0 else {
            throw UnsafeEngineFile(path: logical(workspace, relative).path, problem: "cannot be given mode \(String(mode, radix: 8)) (\(String(cString: strerror(errno))))")
        }
        return logical(workspace, relative)
    }

    // MARK: Files

    /// What is at `name` in the directory (which is created when missing): `.regular` only for a file that passes
    /// `copyProblem` (a single link, this user's); anything else is `.unsafe`, to be replaced, never read.
    public static func entry(workspace: URL, dir relative: String, name: String) throws -> Entry {
        let fd = try openDirectory(workspace: workspace, relative)
        defer { close(fd) }
        return try entry(fd: fd, name: name, shown: logical(workspace, relative).appending(path: name).path)
    }

    /// What keeps the bytes of an opened file from being handed to anything the engine writes (a rewrite, a copy, a prompt):
    /// nil only for a regular file with a single link that this user owns. Anything else is treated like a link and never
    /// copied: a second hard link may be an owner secret an agent linked into a place it can write (S7, confused deputy), and
    /// a file of another user is not the engine's to pass on.
    public static func copyProblem(_ st: stat) -> String? { copyIssue(st)?.problem }

    /// `copyIssue` of a file just opened at `name` in `dfd`, plus (S15, found by `PathFuzzTests`) that the name is still that
    /// file's only link: otherwise an agent could hard-link an owner file into its place, let the engine open it, and remove
    /// its own link before the `fstat`, leaving a single-link descriptor to the owner's bytes. With the name re-checked as
    /// the inode's only link, the owner's own link (which an agent cannot remove) always shows.
    public static func copyIssue(_ st: stat, openedAt dfd: Int32, name: String) -> UnsafeEngineFile.Issue? {
        copyIssue(st, openedAt: dfd, nameBytes: Array(name.utf8))
    }

    /// As `copyIssue(_:openedAt:name:)` for a name kept as its raw bytes (S15 review: never re-decoded, so a name that is
    /// not UTF-8 is re-checked as itself).
    public static func copyIssue(_ st: stat, openedAt dfd: Int32, nameBytes: [UInt8]) -> UnsafeEngineFile.Issue? {
        if let issue = copyIssue(st) { return issue }
        var now = stat()
        guard withCName(nameBytes, { fstatat(dfd, $0, &now, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            return .init(.changedDuringOpen, "was moved while it was opened")
        }
        return relinkIssue(opened: st, now: now)
    }

    /// The opened file `st` against what its name holds `now`: another file (moved meanwhile), or another link to it.
    private static func relinkIssue(opened st: stat, now: stat) -> UnsafeEngineFile.Issue? {
        guard now.st_dev == st.st_dev, now.st_ino == st.st_ino else { return .init(.changedDuringOpen, "was moved while it was opened") }
        guard now.st_nlink == 1 else { return .init(.multiplyLinked, "was linked again while it was opened") }
        return nil
    }

    /// `copyProblem` with its kind (S15).
    public static func copyIssue(_ st: stat) -> UnsafeEngineFile.Issue? {
        guard st.st_mode & S_IFMT == S_IFREG else { return .init(.notRegular, "is not a regular file") }
        guard st.st_nlink == 1 else { return .init(.multiplyLinked, "has another hard link") }
        guard st.st_uid == getuid() else { return .init(.notOwned, "is owned by another user (uid \(st.st_uid))") }
        return nil
    }

    /// At most `limit` bytes of `name`; nil when it does not exist. Throws `UnsafeEngineFile` when it is a link, or fails
    /// `copyProblem` (not a regular file, another hard link, another owner) on the opened descriptor, or a read fails part-way
    /// (never a truncated result).
    /// `problem` is a further check on the opened descriptor after `copyProblem` (a stricter one, such as the canary probe
    /// file's exact mode); what it finds is refused as `.io`.
    public static func read(workspace: URL, dir relative: String, name: String, limit: Int = defaultReadLimit,
                            problem: (stat) -> String? = { _ in nil }) throws -> Data? {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        let shown = logical(workspace, relative).appending(path: name).path
        try checkName(name, shown)
        let fd = openat(dfd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link) }
            throw UnsafeEngineFile(path: shown, problem: "cannot be opened (\(String(cString: strerror(err))))")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw UnsafeEngineFile(path: shown, problem: "cannot be read") }
        if let issue = copyIssue(st, openedAt: dfd, name: name) { throw UnsafeEngineFile(path: shown, issue) }
        if let found = problem(st) { throw UnsafeEngineFile(path: shown, problem: found) }
        return try readAll(fd: fd, limit: limit, shown: shown)
    }

    /// Creates `name` with `data`; false when the name is taken (by anything, a link included, which is never followed).
    public static func create(_ data: Data, workspace: URL, dir relative: String, name: String, mode: mode_t = 0o644) throws -> Bool {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        let shown = logical(workspace, relative).appending(path: name).path
        return try create(data, dfd: dfd, name: name, shown: shown, mode: mode)
    }

    /// Creates `<base>.<ext>`, else `<base>-2.<ext>`, `<base>-3.<ext>` …, and returns its path and every link or odd file found
    /// on the names it skipped (the engine alerts on those; they are left alone).
    public static func createUnique(_ data: Data, workspace: URL, dir relative: String, base: String,
                                    ext: String) throws -> (url: URL, skipped: [UnsafeEngineFile]) {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        let dirURL = logical(workspace, relative)
        var skipped: [UnsafeEngineFile] = []
        for n in 1...1000 {
            let name = n == 1 ? "\(base).\(ext)" : "\(base)-\(n).\(ext)"
            let shown = dirURL.appending(path: name).path
            if try create(data, dfd: dfd, name: name, shown: shown) { return (dirURL.appending(path: name), skipped) }
            if case .unsafe(let problem) = try entry(fd: dfd, name: name, shown: shown) { skipped.append(problem) }
        }
        throw UnsafeEngineFile(path: dirURL.appending(path: "\(base).\(ext)").path, problem: "has no free name left")
    }

    /// Writes `data` to `name` atomically (a temporary file renamed over it). Returns the problem when what it replaced was a
    /// link or not a regular file: that thing is gone and was never followed. Throws when the target is a directory.
    @discardableResult
    public static func replace(_ data: Data, workspace: URL, dir relative: String, name: String,
                               mode: mode_t = 0o644) throws -> UnsafeEngineFile? {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        let shown = logical(workspace, relative).appending(path: name).path
        let before = try entry(fd: dfd, name: name, shown: shown)
        let temp = ".\(name).tmp-\(UUID().uuidString)"
        guard try create(data, dfd: dfd, name: temp, shown: shown, mode: mode) else {
            throw UnsafeEngineFile(path: shown, problem: "cannot be written (its temporary file exists)")
        }
        guard renameat(dfd, temp, dfd, name) == 0 else {
            let err = errno
            unlinkat(dfd, temp, 0)
            if err == EISDIR || err == ENOTEMPTY || err == EEXIST {
                throw UnsafeEngineFile(path: shown, problem: "is a directory, not a file", kind: .notRegular)
            }
            throw UnsafeEngineFile(path: shown, problem: "cannot be written (\(String(cString: strerror(err))))")
        }
        if case .unsafe(let problem) = before { return problem }
        return nil
    }

    /// Removes `name` (a file, a link or a whole directory, never what a link points at) from the directory. Everything is
    /// done relative to descriptors (`removeEntry`): no path is rebuilt, so a part swapped for a link meanwhile is never
    /// followed.
    public static func remove(workspace: URL, dir relative: String, name: String) throws {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        try removeEntry(dfd: dfd, name: name, shown: logical(workspace, relative).appending(path: name).path)
    }

    // MARK: Removal by descriptor under a root

    /// What `removeNoFollow` came to.
    public enum Removal: Equatable, Sendable {
        /// The entry was there and is gone (a link: the link itself).
        case removed
        /// Nothing was there (or a directory on the way does not exist).
        case missing
        /// A part on the way is a link or not a directory: nothing was removed through it.
        case blocked(UnsafeEngineFile)
    }

    /// Removes what is at `url` (a file, a link or a whole directory; never what a link points at), which must lie under
    /// `root`. `root` is resolved (the owner may have put it behind a link) and never created; every directory between it and
    /// `url` is opened relative to the one before with `O_NOFOLLOW`, and the entry itself is removed relative to its parent's
    /// descriptor (`removeEntry`). No path is rebuilt, so nothing outside can be removed through a part swapped for a link.
    /// Throws `UnsafeEngineFile` when the entry is there and cannot be removed, or `url` is not under `root`.
    @discardableResult
    public static func removeNoFollow(_ url: URL, under root: URL) throws -> Removal {
        guard let parts = partsUnder(root, url) else { throw UnsafeEngineFile(path: url.path, problem: "is not under \(lexicalPath(root))") }
        return try removeNoFollow(parts: parts, under: root, shown: url.path)
    }

    /// Moves what is at `url` (a file, a link or a whole directory; never what a link points at), which must lie under `root`,
    /// into `<root>/<trash>` as `name`, by descriptor (`renameat` between the two opened directories): nothing is followed,
    /// nothing is lost. The trash directory is created (0700) without following a link.
    @discardableResult
    public static func moveNoFollow(_ url: URL, under root: URL, toDirectory trash: String, name: String) throws -> Removal {
        guard let parts = partsUnder(root, url) else { throw UnsafeEngineFile(path: url.path, problem: "is not under \(lexicalPath(root))") }
        guard let last = parts.last, isValidName(last), let entryName = String(bytes: last, encoding: .utf8) else {
            throw UnsafeEngineFile(path: url.path, problem: "is not a valid file name")
        }
        let dfd: Int32
        switch try openWay(root: root, parts.dropLast()[...], shown: url.path) {
        case .missing: return .missing
        case .blocked(let problem, _): return .blocked(problem)
        case .open(let fd): dfd = fd
        }
        defer { close(dfd) }
        try checkInside(dfd, root: root, shown: url.path)
        let tfd = try openDirectory(workspace: root, trash)
        defer { close(tfd) }
        _ = fchmod(tfd, 0o700)
        try checkName(name, url.path)
        guard renameat(dfd, entryName, tfd, name) == 0 else {
            if errno == ENOENT { return .missing }
            throw UnsafeEngineFile(path: url.path, problem: "cannot be moved aside (\(String(cString: strerror(errno))))")
        }
        return .removed
    }

    /// `removeNoFollow(_:under:)` for a path given as raw bytes relative to `root` (a name git reports need not be UTF-8).
    @discardableResult
    public static func removeNoFollow(relative: [UInt8], under root: URL) throws -> Removal {
        let parts = PathBytes.byteComponents(bytes: relative)
        let shown = root.path + "/" + String(decoding: relative, as: UTF8.self)
        return try removeNoFollow(parts: parts, under: root, shown: shown)
    }

    /// `removeNoFollow(_:under:)` for what a turn that has ended left at `relative`, when `stale` approves of its `lstat` (`.missing`
    /// otherwise), and also when this user is kept from removing it (`unlock`).
    package static func removeLeft(_ relative: String, under root: URL, if stale: (stat) -> Bool) throws -> Removal {
        try removeNoFollow(parts: PathBytes.byteComponents(relative), under: root, shown: "\(root.path)/\(relative)", unlocking: true, when: stale)
    }

    private static func removeNoFollow(parts: [[UInt8]], under root: URL, shown: String, unlocking: Bool = false,
                                       when wanted: (stat) -> Bool = { _ in true }) throws -> Removal {
        guard let name = parts.last else { throw UnsafeEngineFile(path: shown, problem: "is not a valid file name") }
        let dfd: Int32
        switch try openWay(root: root, parts.dropLast(), shown: shown) {
        case .missing: return .missing
        case .blocked(let problem, _): return .blocked(problem)
        case .open(let fd): dfd = fd
        }
        defer { close(dfd) }
        guard isValidName(name) else { throw UnsafeEngineFile(path: shown, problem: "is not a valid file name") }
        try checkInside(dfd, root: root, shown: shown)
        var st = stat()
        func present() -> Bool { withCName(name) { fstatat(dfd, $0, &st, AT_SYMLINK_NOFOLLOW) } == 0 }
        if unlocking, !present(), errno != ENOENT { unlock(dfd, String(decoding: name, as: UTF8.self)) }
        guard present() else {
            if errno == ENOENT { return .missing }
            throw UnsafeEngineFile(path: shown, problem: "cannot be inspected")
        }
        guard wanted(st) else { return .missing }
        // Plan S step 0 fix round 1: a whole directory goes only from a root that is no source tree (a checkout Brahma does
        // not manage, a `Package.swift`, or inside such a checkout), judged by the opened root's own path (F_GETPATH of its
        // descriptor). A root that cannot be opened or placed refuses (re-review minor 4: fail closed).
        if st.st_mode & S_IFMT == S_IFDIR {
            let rfd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard rfd >= 0 else { throw UnsafeEngineFile(path: shown, problem: "is not removed: its root cannot be opened") }
            let real = path(of: rfd)
            close(rfd)
            guard let real else { throw UnsafeEngineFile(path: shown, problem: "is not removed: its root's place cannot be read") }
            if let why = SourceTree.removalRefusal(root: real) { throw UnsafeEngineFile(path: shown, problem: "is not removed: \(why)") }
        }
        if let text = String(bytes: name, encoding: .utf8), Array(text.utf8) == name {
            try removeEntry(dfd: dfd, name: text, shown: shown, unlocking: unlocking)
        } else {
            // A name that is not UTF-8 is only ever a file or a link here (`unlinkat` never removes a directory).
            guard withCName(name, { unlinkat(dfd, $0, 0) }) == 0 || errno == ENOENT else {
                throw UnsafeEngineFile(path: shown, problem: "cannot be removed (\(String(cString: strerror(errno))))")
            }
        }
        return .removed
    }

    /// `blocked` carries the `openat` errno: only ENOTDIR and ELOOP (a file or a link on the way) mean the path is out of
    /// reach; anything else (EACCES, EMFILE, EIO, ...) is a refusal (NB4).
    private enum Way { case open(Int32), missing, blocked(UnsafeEngineFile, errno: Int32) }

    /// `root` resolved and opened, then each of `parts` opened relative to the one before with `O_NOFOLLOW` (never created).
    private static func openWay(root: URL, _ parts: ArraySlice<[UInt8]>, shown: String) throws -> Way {
        guard let real = resolved(root.path) else { return .missing }
        var fd = open(real, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            return err == ENOENT ? .missing : .blocked(UnsafeEngineFile(path: root.path, problem: "cannot be opened as a directory"), errno: err)
        }
        var reached = root.path
        for part in parts {
            reached += "/" + String(decoding: part, as: UTF8.self)
            guard isValidName(part) else {
                close(fd)
                throw UnsafeEngineFile(path: reached, problem: "is not a valid directory name")
            }
            let next = withCName(part) { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
            if next < 0 {
                let err = errno
                let issue = withCName(part) { openProblem(dfd: fd, String(cString: $0), errno: err) }
                close(fd)
                return err == ENOENT ? .missing : .blocked(UnsafeEngineFile(path: reached, issue), errno: err)
            }
            close(fd)
            fd = next
        }
        return .open(fd)
    }

    /// Safety audit: the directory a removal or move acts in (`dfd`, reached by `openWay`) is, by the kernel's path, the
    /// resolved `root` or below it, so the entry it names is strictly below `root`.
    private static func checkInside(_ dfd: Int32, root: URL, shown: String) throws {
        // By UTF-8 bytes (`PathBytes.isInside`): a Character `hasPrefix` sees `/\u{301}` as no `/`, so a name directly under
        // the root that starts with a combining mark was refused.
        guard let real = resolved(root.path), let opened = path(of: dfd), PathBytes.isInside(opened.lowercased(), real.lowercased()) else {
            throw UnsafeEngineFile(path: shown, problem: "is not inside \(root.path) by the kernel's path")
        }
    }

    private static func isValidName(_ name: [UInt8]) -> Bool { PathBytes.isValidName(name) }

    private static func withCName<T>(_ name: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
        (name + [0]).withUnsafeBytes { body($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
    }

    /// Walks the real directory `relative` under `root` (resolved; every part opened with `O_NOFOLLOW`, never created) and
    /// removes each entry that is not a directory and that `shouldRemove` (given its path relative to that directory and its
    /// `lstat`) approves, with `unlinkat` relative to the descriptor of the directory it was found in. A directory is walked
    /// into only through `openat(O_NOFOLLOW | O_DIRECTORY)` of its name in its parent's descriptor, so one swapped for a link
    /// meanwhile is skipped, never followed; `enter` (given its relative path) may skip one. At most `maxDepth` levels and
    /// `maxEntries` entries in all are looked at. With `unlocking`, also what this user is kept from removing (`unlock`). Returns the
    /// relative paths removed (nothing when `relative` is missing or a part of the way to it is a link).
    public static func removeFilesNoFollow(under root: URL, _ relative: String, maxDepth: Int, maxEntries: Int, unlocking: Bool = false,
                                    enter: (String) -> Bool, shouldRemove: (String, stat) -> Bool) throws -> [String] {
        let parts = PathBytes.byteComponents(relative)
        guard case .open(let top) = try openWay(root: root, parts[...], shown: root.appending(path: relative).path) else { return [] }
        var removed: [String] = []
        var budget = maxEntries
        func walk(_ fd: Int32, _ prefix: String, depth: Int) {
            guard depth < maxDepth, budget > 0 else { return }
            // Removal only (stale locks): a directory that cannot be listed keeps its files, and nothing is decided on it.
            var names: [String] = []
            bestEffort("listing a directory for files to remove") { names = try entryNames(fd: fd, shown: prefix, limit: budget) }
            budget -= names.count
            for name in names.sorted() {
                let rel = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if unlocking, status(fd, name) == nil { unlock(fd, name) }
                guard let st = status(fd, name) else { continue }
                if st.st_mode & S_IFMT == S_IFDIR {
                    guard enter(rel) else { continue }
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard child >= 0 else { continue }
                    walk(child, rel, depth: depth + 1)
                    close(child)
                    continue
                }
                guard shouldRemove(rel, st) else { continue }
                if unlocking { unlock(fd, name) }
                // Relative to this directory's descriptor; never a directory (no `AT_REMOVEDIR`).
                if unlinkat(fd, name, 0) == 0 { removed.append(rel) }
            }
        }
        walk(top, "", depth: 0)
        close(top)
        return removed
    }

    /// At most `limit` bytes of the file at `url`, which must lie under `root` and pass `copyProblem` (regular, a single link,
    /// this user's). `root` is resolved (the owner may have put it behind a link); every part of `url` under it is opened
    /// without following a link. Nil otherwise, and on a read error part-way.
    public static func readNoFollow(_ url: URL, under root: URL, limit: Int = defaultReadLimit) -> Data? {
        // Split on the byte `/` with every part checked, and the base opened as remove and move open it (`openWay`: `root.path`
        // resolved): a split on Character keeps `../\u{301}y` or `link/\u{301}y` as one name that `openat` would resolve.
        guard let parts = partsUnder(root, url), let name = parts.last, parts.allSatisfy(isValidName) else { return nil }
        let way: Way
        do { way = try openWay(root: root, parts.dropLast(), shown: url.path) } catch { return nil }   // an invalid part: refused
        guard case .open(let dfd) = way else { return nil }
        defer { close(dfd) }
        let fd = withCName(name) { openat(dfd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, copyIssue(st, openedAt: dfd, nameBytes: name) == nil else { return nil }
        do {
            return try readAll(fd: fd, limit: limit, shown: url.path)
        } catch {
            // A read error part-way: nil, as every refusal above (never the part that was read).
            return nil
        }
    }

    /// The file `<root>/<relative>` opened with `flags` (plus `O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`) relative to a descriptor
    /// walk from `root` (resolved; every directory on the way opened with `O_NOFOLLOW`, never created), for an engine file
    /// that a sandboxed process can reach (a preview's log). Nil when the file or a directory on the way does not exist.
    /// Throws `UnsafeEngineFile` when a part of the way is a link or not a directory, the file is a link, or it fails
    /// `copyProblem` (not regular, another hard link, another owner). The caller closes the descriptor.
    public static func openFileNoFollow(under root: URL, _ relative: String, flags: Int32) throws -> Int32? {
        let parts = PathBytes.byteComponents(relative)
        guard let name = parts.last, isValidName(name) else {
            throw UnsafeEngineFile(path: root.appending(path: relative).path, problem: "is not a valid file name")
        }
        let dfd: Int32
        switch try openWay(root: root, parts.dropLast(), shown: root.appending(path: relative).path) {
        case .missing: return nil
        case .blocked(let problem, _): throw problem
        case .open(let fd): dfd = fd
        }
        defer { close(dfd) }
        let shown = root.appending(path: relative).path
        let fd = withCName(name) { openat(dfd, $0, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link) }
            throw UnsafeEngineFile(path: shown, problem: "cannot be opened (\(String(cString: strerror(err))))")
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else { close(fd); throw UnsafeEngineFile(path: shown, problem: "cannot be inspected") }
        if let issue = copyIssue(st, openedAt: dfd, nameBytes: name) { close(fd); throw UnsafeEngineFile(path: shown, issue) }
        return fd
    }

    /// `data` as the new file `<root>/<relative>` (mode `mode`), created exclusively (`O_EXCL | O_NOFOLLOW`) in a directory
    /// reached by the no-follow walk from `root` (resolved), which creates NOTHING on the way (unlike `create`, which makes
    /// missing engine directories): for the token the sandbox canary plants inside the owner's own credential directories
    /// (Plan S Task S7b fix round 1, controller ruling S7b-c1 (3)+(4)), where a real file is never overwritten and a missing
    /// directory is never made. False when a name is already there (whatever it is: it is left alone) or a directory on the
    /// way is missing; throws `UnsafeEngineFile` when a part of the way is a link or not a directory, or the file cannot be
    /// written (it is then removed again).
    public static func createNoFollow(_ data: Data, under root: URL, _ relative: String, mode: mode_t = 0o600) throws -> Bool {
        let parts = PathBytes.byteComponents(relative)
        let shown = root.appending(path: relative).path
        guard let name = parts.last, isValidName(name) else { throw UnsafeEngineFile(path: shown, problem: "is not a valid file name") }
        guard let dfd = try openedWay(root: root, parts.dropLast(), shown: shown) else { return false }
        defer { close(dfd) }
        return try create(data, dfd: dfd, name: String(decoding: name, as: UTF8.self), shown: shown, mode: mode)
    }

    /// The directory at the end of the no-follow walk from `root` through `parts`, opened; nil when a part is missing (a part
    /// that is a link, not a directory, or otherwise out of reach throws its `UnsafeEngineFile`). The caller closes it.
    private static func openedWay(root: URL, _ parts: ArraySlice<[UInt8]>, shown: String) throws -> Int32? {
        switch try openWay(root: root, parts, shown: shown) {
        case .missing: return nil
        case .blocked(let problem, _): throw problem
        case .open(let fd): return fd
        }
    }

    /// Whether the engine itself, unsandboxed, can open what is at `path` (resolved) for reading: a directory through the
    /// no-follow walk, a regular file through `openFileNoFollow`. False when it is missing, a link or another kind, when it
    /// cannot be opened (TCC, permissions) or when it fails `copyProblem`. Nothing is read. The sandbox canary's applicability
    /// rule (S7b fix round 1, I3): a target the engine cannot open gets no probe, since a sandboxed open would fail for the
    /// wrong reason.
    public static func canOpenForReading(_ path: String) -> Bool {
        let resolved = SandboxPath.resolve(path)
        let url = URL(fileURLWithPath: resolved, isDirectory: false)
        let name = url.lastPathComponent
        guard PathBytes.isAbsolute(resolved), !name.isEmpty, !PathBytes.equal(name, "/") else { return false }
        let parent = url.deletingLastPathComponent()
        do {
            switch SandboxPath.kind(resolved) {
            case .directory:
                guard let fd = try openedWay(root: parent, [Array(name.utf8)][...], shown: resolved) else { return false }
                close(fd)
                return true
            case .file:
                guard let fd = try openFileNoFollow(under: parent, name, flags: O_RDONLY) else { return false }
                close(fd)
                return true
            case .missing, .link, .other:
                return false
            }
        } catch {
            return false
        }
    }

    // MARK: Open directories (engine checkouts)

    /// An engine directory opened by the safe walk and held open, so a caller that must hand its path to another program
    /// (git, tar) can check it is still where the walk found it before and after that program runs.
    public final class OpenDirectory: @unchecked Sendable {
        public let fd: Int32
        /// The kernel's path for it when it was opened.
        public let real: String
        /// The path as the caller names it.
        public let shown: URL

        init(fd: Int32, real: String, shown: URL) { self.fd = fd; self.real = real; self.shown = shown }
        deinit { close(fd) }

        /// True while the directory is still at the path it was opened at (no part of the way to it was moved or swapped):
        /// the kernel's path for the descriptor is unchanged, and the path the caller names (`shown`, the last part not
        /// followed) is this same directory by (device, inode), so a program handed that path reaches this directory.
        public var isInPlace: Bool {
            guard EngineFiles.path(of: fd) == real else { return false }
            var held = stat(), named = stat()
            guard fstat(fd, &held) == 0, lstat(shown.path, &named) == 0 else { return false }
            return held.st_dev == named.st_dev && held.st_ino == named.st_ino
        }

        /// What is at `name` in it, never following a link.
        public func kind(of name: String) -> Kind {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? .missing : .other }
            switch st.st_mode & S_IFMT {
            case S_IFDIR: return .directory
            case S_IFLNK: return .link
            default: return .other
            }
        }

        public enum Kind: Equatable, Sendable { case missing, directory, link, other }

        /// The `fstatat(AT_SYMLINK_NOFOLLOW)` of `name` in it (never following a link); nil when it is not there or the name is
        /// not a valid entry name.
        public func status(of name: String) -> stat? {
            guard EngineFiles.isValidName(name) else { return nil }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            return st
        }

        /// The target bytes of the symbolic link `name` in it (`readlinkat`, never followed); nil when it is not a link.
        public func linkTarget(of name: String) -> [UInt8]? {
            guard EngineFiles.isValidName(name) else { return nil }
            var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
            let n = readlinkat(fd, name, &buffer, buffer.count - 1)
            guard n > 0 else { return nil }
            return Array(buffer[0..<Int(n)])
        }

        /// Creates the directory `name` in it (which must not exist) and opens it.
        public func makeDirectory(_ name: String, mode: mode_t = 0o755) throws -> OpenDirectory {
            let shownChild = shown.appending(path: name, directoryHint: .isDirectory)
            try EngineFiles.checkName(name, shownChild.path)
            guard mkdirat(fd, name, mode) == 0 else {
                throw UnsafeEngineFile(path: shownChild.path, problem: "cannot be created (\(String(cString: strerror(errno))))")
            }
            return try child(name)
        }

        /// The real directory `name` in it, opened without following a link.
        public func child(_ name: String) throws -> OpenDirectory {
            let shownChild = shown.appending(path: name, directoryHint: .isDirectory)
            try EngineFiles.checkName(name, shownChild.path)
            let child = try EngineFiles.openChild(fd, name, shown: shownChild)
            guard let path = EngineFiles.path(of: child), path.lowercased() == (real + "/" + name).lowercased() else {
                close(child)
                throw UnsafeEngineFile(path: shownChild.path, problem: "moved while it was opened")
            }
            return OpenDirectory(fd: child, real: path, shown: shownChild)
        }

        /// The `(device, inode)` of the directory itself, from its open descriptor.
        public func identity() throws -> (dev: dev_t, ino: ino_t) {
            var st = stat()
            guard fstat(fd, &st) == 0 else { throw UnsafeEngineFile(path: shown.path, problem: "cannot be inspected") }
            return (st.st_dev, st.st_ino)
        }

        /// The entry `name` directly in it, opened for reading without following a link (`O_RDONLY | O_NOFOLLOW`), with the
        /// `fstat` of that open descriptor, for a caller that judges the descriptor itself and refuses by its own rules
        /// (`SafeFS`: regular, one link, the workspace's device, a size cap). Nothing is read here. Throws `UnsafeEngineFile`
        /// when the name is a link, does not exist or cannot be opened or inspected. The caller closes `fd`.
        public func openEntry(_ name: String) throws -> (fd: Int32, st: stat) {
            let shownEntry = shown.appending(path: name).path
            try EngineFiles.checkName(name, shownEntry)
            let fd = openat(self.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                let err = errno
                if err == ELOOP { throw UnsafeEngineFile(path: shownEntry, problem: "is a symbolic link", kind: .link) }
                if err == ENOENT { throw UnsafeEngineFile(path: shownEntry, problem: "does not exist") }
                throw UnsafeEngineFile(path: shownEntry, problem: "cannot be opened (\(String(cString: strerror(err))))")
            }
            var st = stat()
            guard fstat(fd, &st) == 0 else { close(fd); throw UnsafeEngineFile(path: shownEntry, problem: "cannot be inspected") }
            return (fd, st)
        }

        /// The names in it (without `.` and `..`).
        public func names() throws -> [String] { try EngineFiles.entryNames(fd: fd, shown: shown.path) }

        /// The names in it, stopping right after `limit` names or right after the name that takes their summed UTF-8 bytes
        /// past `byteLimit` (a caller bounding a walk sees the overflow and refuses).
        public func names(limit: Int, byteLimit: Int) throws -> [String] {
            guard let names = DirectoryListing.names(fd: fd, limit: limit, byteLimit: byteLimit) else {
                throw UnsafeEngineFile(path: shown.path, problem: "cannot be listed")
            }
            return names
        }

        /// Removes `name` from it (`EngineFiles.removeEntry`).
        public func remove(_ name: String) throws {
            try EngineFiles.removeEntry(dfd: fd, name: name, shown: shown.appending(path: name).path)
        }
    }

    /// `<workspace>/<relative>` opened as a real directory (created when missing), as `directory(workspace:_:)` walks it.
    public static func openWalked(workspace: URL, _ relative: String) throws -> OpenDirectory {
        let fd = try openDirectory(workspace: workspace, relative)
        guard let real = path(of: fd) else {
            close(fd)
            throw UnsafeEngineFile(path: logical(workspace, relative).path, problem: "cannot be opened as a real directory")
        }
        return OpenDirectory(fd: fd, real: real, shown: logical(workspace, relative))
    }

    // MARK: Staging (engine-fed commits)

    /// What the engine found at a path of a checkout it is about to commit (`GitWorkspace.stage`), reached through
    /// descriptors only: every directory on the way opened `O_NOFOLLOW` relative to the one before, the name itself opened
    /// `O_NOFOLLOW`, and the verdict taken from `fstat` of that open descriptor, never from a look at the path. Whatever the
    /// agent swaps in afterwards, the bytes git gets are the bytes of the file that was checked.
    public enum Staged: Sendable {
        /// Nothing there (or a directory on the way is gone).
        case missing
        /// A regular file that passes `copyProblem`, open for reading; the caller closes `fd`. `executable` is the owner's x bit.
        case file(fd: Int32, size: Int64, executable: Bool)
        /// A symbolic link and its target, as `readlinkat` gives it.
        case link(target: [UInt8])
        /// A directory.
        case directory
        /// The way to it is blocked: a directory on the way is now a file or a link (ENOTDIR, ELOOP, and only those). Nothing
        /// was read; for a commit the path is simply gone (NB4). Any other error on the way is `refused`.
        case unreachable(UnsafeEngineFile)
        /// Anything else, with the reason: a file failing `copyProblem` (another hard link, another owner, not regular), a
        /// name that cannot be opened.
        case refused(UnsafeEngineFile)
    }

    /// Opens `parts` (a path relative to `top`, raw bytes, no `.`/`..`) as `Staged`.
    public static func staged(in top: OpenDirectory, relative parts: [[UInt8]], shown: String) -> Staged {
        guard let name = parts.last, parts.allSatisfy(isValidName) else {
            return .refused(UnsafeEngineFile(path: shown, problem: "is not a valid path"))
        }
        let way = walkWay(from: top.fd, parts.dropLast(), shown: shown)
        let dfd: Int32
        switch way {
        case .missing: return .missing
        case .blocked(let problem, let err):
            // Only a file or a link where a directory was makes the path gone (NB4); a directory the engine cannot open
            // (EACCES after `chmod 000`, EMFILE, EIO, ...) is refused, so its tracked files are kept and the owner told.
            return err == ENOTDIR || err == ELOOP ? .unreachable(problem) : .refused(problem)
        case .open(let fd): dfd = fd
        }
        defer { if dfd != top.fd { close(dfd) } }
        let fd = withCName(name) { openat(dfd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        if fd < 0 {
            let err = errno
            if err == ENOENT { return .missing }
            if err == ELOOP {
                var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
                let n = withCName(name) { readlinkat(dfd, $0, &buffer, buffer.count - 1) }
                guard n > 0 else { return .refused(UnsafeEngineFile(path: shown, problem: "is a symbolic link that cannot be read", kind: .link)) }
                return .link(target: Array(buffer[0..<Int(n)]))
            }
            return .refused(UnsafeEngineFile(path: shown, problem: "cannot be opened (\(String(cString: strerror(err))))"))
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            close(fd)
            return .refused(UnsafeEngineFile(path: shown, problem: "cannot be inspected"))
        }
        if st.st_mode & S_IFMT == S_IFDIR { close(fd); return .directory }
        if let issue = copyIssue(st, openedAt: dfd, nameBytes: name) {
            close(fd); return .refused(UnsafeEngineFile(path: shown, issue))
        }
        return .file(fd: fd, size: Int64(st.st_size), executable: st.st_mode & S_IXUSR != 0)
    }

    /// At most `limit` bytes of the regular file at `parts` under `top`, reached as `staged` reaches it and read from its own
    /// descriptor only when it passes `copyProblem`; nil when it does not exist. Throws `UnsafeEngineFile` for every other shape.
    public static func readStaged(in top: OpenDirectory, relative parts: [[UInt8]], limit: Int, shown: String) throws -> Data? {
        switch staged(in: top, relative: parts, shown: shown) {
        case .missing: return nil
        case .file(let fd, _, _):
            defer { close(fd) }
            return try readAll(fd: fd, limit: limit, shown: shown)
        case .link: throw UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link)
        case .directory: throw UnsafeEngineFile(path: shown, problem: "is a directory, not a file", kind: .notRegular)
        case .unreachable(let problem), .refused(let problem): throw problem
        }
    }

    // MARK: Anchored roots (S15-R2 round 3)

    /// `url` opened ONCE as a real directory (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW`; the parts above it are the caller's
    /// choice and may be links, the directory itself may not), for a caller that then reads, writes and renames under it
    /// only relative to this descriptor (`readStaged`, `openFile(in:relative:flags:)`, `replaceFile`, `renameFile`): a root
    /// swapped for a link after it was opened is never followed, and the root is never re-resolved per file.
    public static func openAnchored(_ url: URL) throws -> OpenDirectory {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            var st = stat()
            if err == ELOOP || (lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK) {
                throw UnsafeEngineFile(path: url.path, problem: "is a symbolic link, not a real directory", kind: .link)
            }
            throw UnsafeEngineFile(path: url.path, problem: "cannot be opened as a directory (\(String(cString: strerror(err))))",
                                   kind: err == ENOTDIR ? .notRegular : .io)
        }
        guard let real = path(of: fd) else {
            close(fd)
            throw UnsafeEngineFile(path: url.path, problem: "cannot be opened as a real directory")
        }
        return OpenDirectory(fd: fd, real: real, shown: url)
    }

    /// Splits a relative path into raw parts; throws for an empty, `.` or `..` part.
    static func parts(_ relative: String, shown: String) throws -> [[UInt8]] {
        let parts = PathBytes.byteComponents(relative)
        guard !parts.isEmpty, parts.allSatisfy(isValidName) else { throw UnsafeEngineFile(path: shown, problem: "is not a valid path") }
        return parts
    }

    /// The regular file `relative` under the anchored `top` opened with `flags` (plus `O_NOFOLLOW | O_NONBLOCK |
    /// O_CLOEXEC`), every directory on the way opened `O_NOFOLLOW | O_DIRECTORY` from `top`'s descriptor, with the `fstat`
    /// of the open descriptor; nil when it does not exist. Throws `UnsafeEngineFile` for a link on the way or at the name,
    /// and for every `copyIssue` (not regular, another link, another owner, the name no longer its only link).
    public static func openFile(in top: OpenDirectory, relative: String, flags: Int32) throws -> (fd: Int32, st: stat)? {
        let shown = top.shown.appending(path: relative).path
        let parts = try parts(relative, shown: shown)
        let dfd: Int32
        switch walkWay(from: top.fd, parts.dropLast(), shown: shown) {
        case .missing: return nil
        case .blocked(let problem, _): throw problem
        case .open(let fd): dfd = fd
        }
        defer { if dfd != top.fd { close(dfd) } }
        let name = parts[parts.count - 1]
        let fd = withCName(name) { openat(dfd, $0, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link) }
            throw UnsafeEngineFile(path: shown, problem: "cannot be opened (\(String(cString: strerror(err))))")
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else { close(fd); throw UnsafeEngineFile(path: shown, problem: "cannot be inspected") }
        if let issue = copyIssue(st, openedAt: dfd, nameBytes: name) { close(fd); throw UnsafeEngineFile(path: shown, issue) }
        return (fd, st)
    }

    /// `data` as the file `relative` under the anchored `top` (mode `mode`): written to a fresh name beside it (`O_CREAT |
    /// O_EXCL | O_NOFOLLOW`, fsynced), then `renameat` over the name, all relative to descriptors from `top`. A name that is
    /// there and is not a plain regular file of this user (a link, a directory, another hard link) is refused, and a link
    /// planted after that look is replaced by the rename, never followed.
    public static func replaceFile(in top: OpenDirectory, relative: String, data: Data, mode: mode_t = 0o644) throws {
        let shown = top.shown.appending(path: relative).path
        let parts = try parts(relative, shown: shown)
        let dfd: Int32
        switch walkWay(from: top.fd, parts.dropLast(), shown: shown) {
        case .missing: throw UnsafeEngineFile(path: shown, problem: "has a directory on the way that does not exist")
        case .blocked(let problem, _): throw problem
        case .open(let fd): dfd = fd
        }
        defer { if dfd != top.fd { close(dfd) } }
        let name = parts[parts.count - 1]
        var st = stat()
        if withCName(name, { fstatat(dfd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 {
            if st.st_mode & S_IFMT == S_IFLNK { throw UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link) }
            if let issue = copyIssue(st) { throw UnsafeEngineFile(path: shown, issue) }
        }
        let temp = ".\(String(decoding: name, as: UTF8.self)).\(UUID().uuidString).tmp"
        guard try create(data, dfd: dfd, name: temp, shown: shown, mode: mode, exactMode: true) else {
            throw UnsafeEngineFile(path: shown, problem: "cannot be written (its temporary name is taken)")
        }
        let renamed = withCName(name) { renameat(dfd, temp, dfd, $0) } == 0
        guard renamed else {
            let err = errno
            unlinkat(dfd, temp, 0)
            throw UnsafeEngineFile(path: shown, problem: "cannot be replaced (\(String(cString: strerror(err))))")
        }
    }

    /// Renames the entry `from` to `to` (which must not exist), both under the anchored `top`, with `renameat` between
    /// descriptors walked from `top` (no link followed on either way; the entry itself is moved, never followed).
    public static func renameFile(in top: OpenDirectory, from: String, to: String) throws {
        let shownFrom = top.shown.appending(path: from).path, shownTo = top.shown.appending(path: to).path
        let fromParts = try parts(from, shown: shownFrom), toParts = try parts(to, shown: shownTo)
        func way(_ parts: [[UInt8]], _ shown: String) throws -> Int32 {
            switch walkWay(from: top.fd, parts.dropLast(), shown: shown) {
            case .missing: throw UnsafeEngineFile(path: shown, problem: "has a directory on the way that does not exist")
            case .blocked(let problem, _): throw problem
            case .open(let fd): return fd
            }
        }
        let src = try way(fromParts, shownFrom)
        defer { if src != top.fd { close(src) } }
        let dst = try way(toParts, shownTo)
        defer { if dst != top.fd { close(dst) } }
        let a = fromParts[fromParts.count - 1], b = toParts[toParts.count - 1]
        #if canImport(Darwin)
        let ok = withCName(a) { pa in withCName(b) { pb in renameatx_np(src, pa, dst, pb, UInt32(RENAME_EXCL)) } } == 0
        #else
        // TODO(untested off Darwin; Linux is not a target): renameat2(RENAME_NOREPLACE = 1), the kernel refusing an existing
        // `to` atomically.
        let ok = withCName(a) { pa in withCName(b) { pb in renameat2(src, pa, dst, pb, 1) } } == 0
        #endif
        guard ok else {
            let err = errno
            throw UnsafeEngineFile(path: shownTo, problem: err == EEXIST ? "already exists" : "cannot be renamed (\(String(cString: strerror(err))))")
        }
    }

    /// What is at `relative` under the anchored `top`, reached by descriptors only (S15-R2 round 3, the plan barrier's
    /// capture): every directory on the way opened `O_NOFOLLOW | O_DIRECTORY`, the entry looked at with
    /// `fstatat(AT_SYMLINK_NOFOLLOW)`. A directory comes back open (`OpenDirectory.child`), a link with its `readlinkat`
    /// target, a regular file open for reading when its descriptor passes every `copyIssue`; one that is another hard link
    /// or another user's is `unread` (never opened for its bytes), with its `lstat` so a caller can still tell a change.
    public enum Look {
        case missing
        case directory(OpenDirectory, stat)
        case file(fd: Int32, st: stat)
        case link(target: [UInt8], st: stat)
        case unread(UnsafeEngineFile, stat)
        case other(stat)
    }

    /// See `Look`. Throws `UnsafeEngineFile` when a directory on the way is a link or not a directory, when the entry cannot
    /// be inspected or opened, or when it changed between the look and the open (fail closed).
    public static func look(in top: OpenDirectory, relative: String) throws -> Look {
        let shown = top.shown.appending(path: relative).path
        let parts = try parts(relative, shown: shown)
        let dfd: Int32
        switch walkWay(from: top.fd, parts.dropLast(), shown: shown) {
        case .missing: return .missing
        case .blocked(let problem, _): throw problem
        case .open(let fd): dfd = fd
        }
        defer { if dfd != top.fd { close(dfd) } }
        let name = parts[parts.count - 1]
        var st = stat()
        guard withCName(name, { fstatat(dfd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            if errno == ENOENT { return .missing }
            throw UnsafeEngineFile(path: shown, problem: "cannot be inspected (\(String(cString: strerror(errno))))")
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            let fd = withCName(name) { openat(dfd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
            guard fd >= 0 else {
                let err = errno
                throw UnsafeEngineFile(path: shown, withCName(name) { openProblem(dfd: dfd, String(cString: $0), errno: err) })
            }
            guard let real = path(of: fd) else { close(fd); throw UnsafeEngineFile(path: shown, problem: "cannot be opened as a real directory") }
            return .directory(OpenDirectory(fd: fd, real: real, shown: top.shown.appending(path: relative, directoryHint: .isDirectory)), st)
        case S_IFLNK:
            var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
            let n = withCName(name) { readlinkat(dfd, $0, &buffer, buffer.count - 1) }
            guard n >= 0 else { throw UnsafeEngineFile(path: shown, problem: "is a symbolic link that cannot be read", kind: .link) }
            return .link(target: Array(buffer[0..<Int(n)]), st: st)
        case S_IFREG:
            if let issue = copyIssue(st), issue.kind == .multiplyLinked || issue.kind == .notOwned {
                return .unread(UnsafeEngineFile(path: shown, issue), st)
            }
            let fd = withCName(name) { openat(dfd, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
            guard fd >= 0 else { throw UnsafeEngineFile(path: shown, problem: "cannot be opened (\(String(cString: strerror(errno))))") }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == st.st_dev, opened.st_ino == st.st_ino else {
                close(fd); throw UnsafeEngineFile(path: shown, problem: "was moved while it was opened", kind: .changedDuringOpen)
            }
            if let issue = copyIssue(opened, openedAt: dfd, nameBytes: name) {
                close(fd)
                if issue.kind == .multiplyLinked || issue.kind == .notOwned { return .unread(UnsafeEngineFile(path: shown, issue), opened) }
                throw UnsafeEngineFile(path: shown, issue)
            }
            return .file(fd: fd, st: opened)
        default:
            return .other(st)
        }
    }

    /// Whether anything (of any kind, never followed) is at `relative` under the anchored `top`.
    public static func exists(in top: OpenDirectory, relative: String) -> Bool {
        let parts: [[UInt8]]
        do { parts = try self.parts(relative, shown: relative) } catch { return false }
        guard case .open(let dfd) = walkWay(from: top.fd, parts.dropLast(), shown: relative) else { return false }
        defer { if dfd != top.fd { close(dfd) } }
        var st = stat()
        return withCName(parts[parts.count - 1]) { fstatat(dfd, $0, &st, AT_SYMLINK_NOFOLLOW) } == 0
    }

    /// macOS's fixed system links (Ruling S15-R5): the only links an owner-given path may go through, taken by putting
    /// their `/private` target in first.
    static let systemLinks = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"]

    /// Ruling S15-R5: an owner-given folder (ext try, ext lint, a folder or bare-skill import, a plan barrier's git dir)
    /// opened by a descriptor walk from `/`, every part `openat(O_NOFOLLOW | O_DIRECTORY)` from the one before. Only macOS's
    /// fixed system links (`systemLinks`) are taken, by their prefix; any other link anywhere in the path refuses ("the
    /// path goes through a link (<part>); give the real path"). Fail closed by construction: no workspace list, alias or
    /// containment check is consulted, so none can be missing or wrong.
    public static func openRealPath(_ url: URL) throws -> OpenDirectory {
        var path = url.standardizedFileURL.path
        for (link, target) in systemLinks {
            if PathBytes.equal(path, link) { path = target } else if let rest = PathBytes.dropping(path, dir: link) { path = target + "/" + rest }
        }
        let parts = PathBytes.byteComponents(path)
        guard parts.allSatisfy(isValidName) else { throw UnsafeEngineFile(path: url.path, problem: "is not a valid path") }
        // Part by part through `walkWay` (`openat(O_NOFOLLOW | O_DIRECTORY)` from the one before), from `/` itself.
        let top = try openAnchored(URL(fileURLWithPath: "/", isDirectory: true))
        var fd = dup(top.fd)
        guard fd >= 0 else { throw UnsafeEngineFile(path: url.path, problem: "cannot open /") }
        for part in parts {
            let name = String(decoding: part, as: UTF8.self)
            switch walkWay(from: fd, [part][...], shown: url.path) {
            case .open(let next):
                close(fd)
                fd = next
            case .missing:
                close(fd)
                throw UnsafeEngineFile(path: url.path, problem: "does not exist (at \(name))")
            case .blocked(let problem, let err):
                close(fd)
                if err == ELOOP || problem.kind == .link {
                    throw UnsafeEngineFile(path: url.path, problem: "the path goes through a link (\(name)); give the real path", kind: .link)
                }
                throw problem
            }
        }
        guard let real = self.path(of: fd) else {
            close(fd); throw UnsafeEngineFile(path: url.path, problem: "cannot be opened as a real directory")
        }
        return OpenDirectory(fd: fd, real: real, shown: url)
    }

    /// What the directory way `parts` under `top` is, walked with `O_NOFOLLOW | O_DIRECTORY` part by part.
    public enum WayKind: Equatable, Sendable { case real, missing, blocked }

    public static func wayKind(in top: OpenDirectory, relative parts: [[UInt8]]) -> WayKind {
        guard parts.allSatisfy(isValidName) else { return .blocked }
        switch walkWay(from: top.fd, parts[...], shown: top.shown.path) {
        case .missing: return .missing
        case .blocked: return .blocked
        case .open(let fd): if fd != top.fd { close(fd) }; return .real
        }
    }

    /// The (device, inode) of `name` directly in `top`, never following a link; nil when it is not there.
    public static func identity(in top: OpenDirectory, name: [UInt8]) -> (dev: dev_t, ino: ino_t)? {
        guard isValidName(name) else { return nil }
        var st = stat()
        guard withCName(name, { fstatat(top.fd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else { return nil }
        return (st.st_dev, st.st_ino)
    }

    /// Each of `parts` opened `O_NOFOLLOW | O_DIRECTORY` relative to the one before, starting from `from` (which is handed
    /// back untouched when there is nothing to walk; the caller never closes it).
    private static func walkWay(from: Int32, _ parts: ArraySlice<[UInt8]>, shown: String) -> Way {
        var fd = from
        for part in parts {
            let next = withCName(part) { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
            if next < 0 {
                let err = errno
                let problem = withCName(part) { openProblem(dfd: fd, String(cString: $0), errno: err) }
                if fd != from { close(fd) }
                if err == ENOENT { return .missing }
                return .blocked(UnsafeEngineFile(path: shown, problem: "has \(String(decoding: part, as: UTF8.self)) on the way that \(problem.problem)",
                                                 kind: problem.kind), errno: err)
            }
            if fd != from { close(fd) }
            fd = next
        }
        return .open(fd)
    }

    /// `url`'s path with `.` and `..` parts resolved by its text alone. Not `standardizedFileURL`: Foundation drops a
    /// leading `/private` from a path that exists and keeps it on one that does not, so an existing root under
    /// `/private/var` (a workspace stored canonical, ruling S15-R6) and a missing entry under it would stop sharing a prefix.
    static func lexicalPath(_ url: URL) -> String {
        var out: [[UInt8]] = []
        for part in PathBytes.byteComponents(url.path) {
            if part == [0x2e] { continue }
            if part == [0x2e, 0x2e] { if !out.isEmpty { out.removeLast() }; continue }
            out.append(part)
        }
        return "/" + out.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
    }

    /// The parts of `url` under `root` (both by text, `lexicalPath`, compared as bytes), or nil unless `url` lies strictly
    /// below `root`: at least one part, never `root` itself, never above or beside it. A root of `/` has nothing under it.
    static func partsUnder(_ root: URL, _ url: URL) -> [[UInt8]]? {
        let base = Array(lexicalPath(root).utf8), target = Array(lexicalPath(url).utf8)
        guard base != [0x2f], target.count > base.count + 1, target.starts(with: base + [0x2f]) else { return nil }
        let parts = PathBytes.byteComponents(bytes: target[(base.count + 1)...])
        return parts.isEmpty ? nil : parts
    }

    /// Tests only: called with the directory's path and the name of each directory entry about to be removed.
    nonisolated(unsafe) static var removalProbe: ((_ parent: String, _ name: String) -> Void)?

    // MARK: Internals

    private static func logical(_ workspace: URL, _ relative: String) -> URL {
        workspace.appending(path: relative, directoryHint: .isDirectory)
    }

    private static func checkName(_ name: String, _ shown: String) throws {
        guard isValidName(name) else { throw UnsafeEngineFile(path: shown, problem: "is not a valid file name") }
    }

    /// A single entry name: not empty, `.` or `..`, without `/` or NUL (what `checkName` accepts).
    fileprivate static func isValidName(_ name: String) -> Bool { PathBytes.isValidName(name) }

    /// The directory, opened: the workspace resolved (it may sit behind a link the owner chose), then every part under it
    /// opened relative to the one before with `O_NOFOLLOW` (created with `mkdirat` when missing), so no link is ever
    /// followed on the way. The opened directory must still be where the walk put it, inside the resolved workspace.
    public static func openDirectory(workspace: URL, _ relative: String) throws -> Int32 {
        let fm = FileManager.default
        if !fm.fileExists(atPath: workspace.path) { try fm.createDirectory(at: workspace, withIntermediateDirectories: true) }
        guard let root = resolved(workspace.path) else {
            throw UnsafeEngineFile(path: workspace.path, problem: "cannot be resolved")
        }
        var fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw UnsafeEngineFile(path: workspace.path, problem: "cannot be opened as a directory") }
        var expected = root
        var shown = workspace
        for bytes in PathBytes.byteComponents(relative) {
            let part = String(decoding: bytes, as: UTF8.self)
            shown = shown.appending(path: part, directoryHint: .isDirectory)
            guard isValidName(bytes) else {
                close(fd)
                throw UnsafeEngineFile(path: shown.path, problem: "is not a valid directory name")
            }
            var next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if next < 0, errno == ENOENT {
                if mkdirat(fd, part, 0o755) != 0, errno != EEXIST {
                    let err = errno
                    close(fd)
                    throw UnsafeEngineFile(path: shown.path, problem: "cannot be created (\(String(cString: strerror(err))))")
                }
                next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            }
            if next < 0 {
                let issue = openProblem(dfd: fd, part, errno: errno)
                close(fd)
                throw UnsafeEngineFile(path: shown.path, issue)
            }
            close(fd)
            fd = next
            expected += "/" + part
        }
        // A part moved while it was walked is caught here: the directory must still be where the walk put it.
        guard let opened = path(of: fd), PathBytes.isInside(opened, root),
              opened.lowercased() == expected.lowercased() else {
            close(fd)
            throw UnsafeEngineFile(path: shown.path, problem: "moved outside the workspace while it was opened")
        }
        return fd
    }

    /// `name` in `dfd` opened as a real directory, never through a link.
    private static func openChild(_ dfd: Int32, _ name: String, shown: URL) throws -> Int32 {
        let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw UnsafeEngineFile(path: shown.path, openProblem(dfd: dfd, name, errno: errno)) }
        return fd
    }

    private static func openProblem(dfd: Int32, _ name: String, errno err: Int32) -> UnsafeEngineFile.Issue {
        var st = stat()
        if err == ELOOP || (fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && st.st_mode & S_IFMT == S_IFLNK) {
            return .init(.link, "is a symbolic link, not a real directory")
        }
        if err == ENOTDIR { return .init(.notRegular, "is not a directory") }
        if err == ENOENT { return .init(.io, "does not exist") }
        return .init(.io, "cannot be opened as a real directory (\(String(cString: strerror(err))))")
    }

    /// Removes `name` from the directory open at `dfd`, never following a link and never rebuilding a path. A directory is
    /// first renamed to a fresh name in the same directory (so nothing can be put back under its old name while it is
    /// emptied), then opened with `O_NOFOLLOW` and emptied entry by entry relative to its own descriptor, then removed with
    /// `AT_REMOVEDIR`. A link (anywhere in the tree) is unlinked; what it points at is never touched.
    /// With `unlocking`, each entry is first given back to this user (`unlock`).
    public static func removeEntry(dfd: Int32, name: String, shown: String, unlocking: Bool = false) throws {
        try checkName(name, shown)
        if unlocking { unlock(dfd, name) }
        removalProbe?(path(of: dfd) ?? "", name)
        var st = stat()
        guard fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw UnsafeEngineFile(path: shown, problem: "cannot be inspected")
        }
        guard st.st_mode & S_IFMT == S_IFDIR else {
            if unlinkat(dfd, name, 0) != 0, errno != ENOENT {
                throw UnsafeEngineFile(path: shown, problem: "cannot be removed (\(String(cString: strerror(errno))))")
            }
            return
        }
        let temp = "\(removingPrefix)\(UUID().uuidString)"
        guard renameat(dfd, name, dfd, temp) == 0 else {
            if errno == ENOENT { return }
            throw UnsafeEngineFile(path: shown, problem: "cannot be removed (\(String(cString: strerror(errno))))")
        }
        try removeTree(dfd: dfd, name: temp, shown: shown, depth: 0, unlocking: unlocking)
    }

    private static let maxRemovalDepth = 512

    // MARK: What keeps this user from its own entries

    /// Takes from the entry `name` of `dfd` what keeps this user, its owner, from removing it or from using a directory: the flags
    /// that make it immutable or append-only, its access list, and a directory's missing `rwx` for its owner. By name relative to
    /// the descriptor, since such an entry need not open, and never through a link (a link loses its own). A file with another
    /// name keeps its access list, which may be that of a file elsewhere (its flags are no such file's: one that has them gets no
    /// other name). Best effort: the caller's next step tells.
    private static func unlock(_ dfd: Int32, _ name: String) {
        #if canImport(Darwin)
        func set(_ attribute: Int32, _ value: [UInt32]) {
            var list = attrlist(), value = value
            list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            list.commonattr = attrgroup_t(bitPattern: attribute)
            _ = setattrlistat(dfd, name, &list, &value, value.count * 4, UInt32(FSOPT_NOFOLLOW))
        }
        // An entry whose flags cannot be read counts as locked.
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND), flags = status(dfd, name)?.st_flags ?? locked
        if flags & locked != 0 { set(ATTR_CMN_FLAGS, [flags & ~locked]) }
        if let st = status(dfd, name), st.st_mode & S_IFMT != S_IFDIR, st.st_nlink > 1 { return }
        // No access list, as `<sys/kauth.h>` spells it: where the value begins and its length, then `KAUTH_FILESEC_MAGIC`, two
        // empty ids, `KAUTH_FILESEC_NOACL` for the number of entries, and no flags.
        set(ATTR_CMN_EXTENDED_SECURITY, [8, 44, 0x012C_C16D] + Array(repeating: 0, count: 8) + [.max, 0])
        #endif
        if let st = status(dfd, name), st.st_mode & S_IFMT == S_IFDIR, st.st_mode & 0o700 != 0o700 {
            _ = fchmodat(dfd, name, (st.st_mode & 0o7777) | 0o700, AT_SYMLINK_NOFOLLOW)
        }
    }

    /// The `lstat` of `name` in `dfd`; nil when there is none to be had.
    private static func status(_ dfd: Int32, _ name: String) -> stat? {
        var st = stat()
        return fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    /// Whether this user may look at, list and enter the directory `name` of `dfd`, add to it and remove from it (nothing there: true).
    private static func isOpen(_ dfd: Int32, _ name: String) -> Bool {
        #if canImport(Darwin)
        let all = _READ_OK | _WRITE_OK | _EXECUTE_OK | _APPEND_OK | _RMFILE_OK
        #else
        let all = R_OK | W_OK | X_OK
        #endif
        return status(dfd, name) != nil && faccessat(dfd, name, all, AT_EACCESS) == 0 || errno == ENOENT
    }

    /// Gives this user back each directory of `relative` under `root`, and with `inside` each one in the last, that it cannot list,
    /// enter, add to or remove from (`unlock`); their paths. Nothing is made and no link followed. Throws at one that stays
    /// closed, and at a link or something that is no directory on the way.
    package static func reopen(under root: URL, _ relative: String, inside: Bool = false) throws -> [String] {
        let parts = PathBytes.byteComponents(relative)
        var reopened: [String] = []
        /// False when the directory `name` of `dfd`, at `path` under `root`, stays closed. (A link is for `openedWay` to refuse.)
        func openUp(_ dfd: Int32, _ name: String, _ path: String) -> Bool {
            if let st = status(dfd, name), st.st_mode & S_IFMT == S_IFLNK { return true }
            if isOpen(dfd, name) { return true }
            unlock(dfd, name)
            guard isOpen(dfd, name) else { return false }
            reopened.append(path)
            return true
        }
        func closed(_ path: String) -> UnsafeEngineFile { UnsafeEngineFile(path: "\(root.path)/\(path)", problem: "stays closed to its owner") }
        for i in parts.indices {
            let path = parts[...i].map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
            guard let dfd = try openedWay(root: root, parts[..<i], shown: path) else { return reopened }
            defer { close(dfd) }
            guard openUp(dfd, String(decoding: parts[i], as: UTF8.self), path) else { throw closed(path) }
        }
        guard let last = try openedWay(root: root, parts[...], shown: relative) else { return reopened }
        defer { close(last) }
        var stays: [String] = []
        for name in try inside ? entryNames(fd: last, shown: relative) : [] {
            if let st = status(last, name), st.st_mode & S_IFMT != S_IFDIR { continue }
            if !openUp(last, name, "\(relative)/\(name)") { stays.append("\(relative)/\(name)") }
        }
        if let first = stays.first { throw closed(first) }
        return reopened
    }

    /// The names in the directory `relative` under `root` (none when it is not there), no link followed on the way.
    package static func names(under root: URL, _ relative: String) throws -> [String] {
        guard let fd = try openedWay(root: root, PathBytes.byteComponents(relative)[...], shown: relative) else { return [] }
        defer { close(fd) }
        return try entryNames(fd: fd, shown: relative)
    }

    // MARK: Clearing what must not stay readable

    /// What `clear` came to.
    public enum Clearance: Equatable, Sendable {
        /// Nothing is left (or nothing was there).
        case removed
        /// Something could not be removed, but every regular file left in it is empty.
        case emptied
        /// Something with content is left, or could not be inspected: why.
        case failed(String)
    }

    /// The prefix `removeEntry` gives a directory it is removing: a leftover with it is the remains of a removal that failed.
    package static let removingPrefix = ".brahma-removing-"

    /// Removes `name` (when given) from `<workspace>/<relative>` and every leftover of an earlier removal there
    /// (`.brahma-removing-*`). When a removal fails part-way (an agent made a directory unwritable, say), what is left is made
    /// inert and the removal is tried again: through descriptors only, never following a link, each directory of this user
    /// gets its owner's `rwx` back (`fchmodat(AT_SYMLINK_NOFOLLOW)` in its parent, then `fchmod` on the opened directory), and
    /// each regular file with a single link that this user owns is truncated to zero bytes (opened `O_NOFOLLOW`, checked to
    /// be the same file). A file with another hard link or of another user is never written (it may be an owner file): only
    /// its name is removed. Throws `UnsafeEngineFile` when the directory itself cannot be opened safely.
    public static func clear(workspace: URL, dir relative: String, name: String?) throws -> Clearance {
        let dfd = try openDirectory(workspace: workspace, relative)
        defer { close(dfd) }
        let base = logical(workspace, relative)
        if let name {
            try checkName(name, base.appending(path: name).path)
            // A failure here is handled below: what is left (under `name` or a `.brahma-removing-*` name) is cleared, and
            // `residue` decides the clearance.
            bestEffort("removing an entry before clearing it") { try removeEntry(dfd: dfd, name: name, shown: base.appending(path: name).path) }
        }
        var targets: [String] = []
        if let name, exists(dfd, name) { targets.append(name) }
        targets += try entryNames(fd: dfd, shown: base.path).filter { PathBytes.hasPrefix($0, removingPrefix) }.sorted()
        var worst = Clearance.removed
        for target in targets {
            let shown = base.appending(path: target).path
            // A failed removal is made inert and tried again; `residue` (not the error) says what, if anything, stays readable.
            var gone = false
            bestEffort("removing a leftover") {
                try removeTree(dfd: dfd, name: target, shown: shown, depth: 0)
                gone = !exists(dfd, target)
            }
            if gone { continue }
            makeInert(dfd: dfd, name: target, depth: 0)
            bestEffort("removing a leftover made inert") {
                try removeTree(dfd: dfd, name: target, shown: shown, depth: 0)
                gone = !exists(dfd, target)
            }
            if gone { continue }
            if let why = residue(dfd: dfd, name: target, shown: shown, depth: 0) {
                worst = .failed(why)
            } else if worst == .removed {
                worst = .emptied
            }
        }
        return worst
    }

    private static func exists(_ dfd: Int32, _ name: String) -> Bool {
        var st = stat()
        return fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// Makes `name` in `dfd` removable and empty: see `clear`. Best effort: what it cannot do, `residue` reports.
    private static func makeInert(dfd: Int32, name: String, depth: Int) {
        guard depth < maxRemovalDepth else { return }
        var st = stat()
        guard fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_uid == getuid() else { return }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            if st.st_mode & 0o700 != 0o700 { _ = fchmodat(dfd, name, (st.st_mode & 0o7777) | 0o700, AT_SYMLINK_NOFOLLOW) }
            let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == st.st_dev, opened.st_ino == st.st_ino else { return }
            if opened.st_mode & 0o700 != 0o700 { _ = fchmod(fd, (opened.st_mode & 0o7777) | 0o700) }
            let names: [String]
            do { names = try entryNames(fd: fd, shown: "") } catch { return }   // `residue` reports it
            for child in names { makeInert(dfd: fd, name: child, depth: depth + 1) }
        case S_IFREG:
            guard st.st_nlink == 1, st.st_size > 0 else { return }
            if st.st_mode & 0o200 == 0 { _ = fchmodat(dfd, name, (st.st_mode & 0o7777) | 0o200, AT_SYMLINK_NOFOLLOW) }
            let fd = openat(dfd, name, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG, opened.st_dev == st.st_dev,
                  opened.st_ino == st.st_ino, opened.st_nlink == 1, opened.st_uid == getuid() else { return }
            _ = ftruncate(fd, 0)
        default:
            return
        }
    }

    /// Why what is left of `name` may still be readable (a regular file with bytes, something that cannot be inspected or
    /// listed), or nil when nothing with content is left.
    private static func residue(dfd: Int32, name: String, shown: String, depth: Int) -> String? {
        var st = stat()
        guard fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? nil : "\(shown) cannot be inspected" }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return st.st_size > 0 ? "\(shown) still holds \(st.st_size) bytes" : nil
        case S_IFDIR:
            guard depth < maxRemovalDepth else { return "\(shown) is nested too deeply" }
            let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return "\(shown) cannot be opened" }
            defer { close(fd) }
            let names: [String]
            do { names = try entryNames(fd: fd, shown: shown) } catch { return "\(shown) cannot be listed" }
            for child in names {
                if let why = residue(dfd: fd, name: child, shown: shown + "/" + child, depth: depth + 1) { return why }
            }
            return nil
        default: return nil
        }
    }

    /// Removes `name` from `dfd`: a real directory is emptied through its own descriptor and then removed; anything else
    /// (a link included) is unlinked.
    private static func removeTree(dfd: Int32, name: String, shown: String, depth: Int, unlocking: Bool = false) throws {
        guard depth < maxRemovalDepth else { throw UnsafeEngineFile(path: shown, problem: "is nested too deeply to remove") }
        if unlocking { unlock(dfd, name) }
        func failure(_ err: Int32) -> UnsafeEngineFile {
            UnsafeEngineFile(path: shown, problem: "cannot be removed (\(String(cString: strerror(err))))")
        }
        for _ in 0..<8 {
            let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                let err = errno
                if err == ENOENT { return }
                guard err == ELOOP || err == ENOTDIR else { throw failure(err) }
                // A link or a file: unlinked, never followed. (It may have become a directory again meanwhile: go round.)
                if unlinkat(dfd, name, 0) == 0 || errno == ENOENT { return }
                if errno == EPERM || errno == EISDIR { continue }
                throw failure(errno)
            }
            do {
                defer { close(fd) }
                try emptyDirectory(fd: fd, shown: shown, depth: depth, unlocking: unlocking)
            }
            if unlinkat(dfd, name, AT_REMOVEDIR) == 0 || errno == ENOENT { return }
            // Something was added meanwhile, or the name now holds something else: go round.
            if errno == ENOTEMPTY || errno == EEXIST || errno == ENOTDIR { continue }
            throw failure(errno)
        }
        throw UnsafeEngineFile(path: shown, problem: "kept changing while it was removed")
    }

    private static func emptyDirectory(fd: Int32, shown: String, depth: Int, unlocking: Bool) throws {
        for _ in 0..<8 {
            let names = try entryNames(fd: fd, shown: shown)
            if names.isEmpty { return }
            for child in names {
                removalProbe?(path(of: fd) ?? "", child)
                try removeTree(dfd: fd, name: child, shown: shown, depth: depth + 1, unlocking: unlocking)
            }
        }
    }

    /// The names in the directory open at `fd` (without `.` and `..`), at most `limit` of them, read through a fresh
    /// descriptor of it.
    private static func entryNames(fd: Int32, shown: String, limit: Int = .max) throws -> [String] {
        guard let names = DirectoryListing.names(fd: fd, limit: limit) else {
            throw UnsafeEngineFile(path: shown, problem: "cannot be listed")
        }
        return names
    }

    private static func resolved(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// The path the kernel has for an open descriptor.
    public static func path(of fd: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return resolved("/proc/self/fd/\(fd)")
        #endif
    }

    private static func entry(fd: Int32, name: String, shown: String) throws -> Entry {
        try checkName(name, shown)
        var st = stat()
        guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return .missing }
            throw UnsafeEngineFile(path: shown, problem: "cannot be inspected")
        }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return copyIssue(st).map { .unsafe(UnsafeEngineFile(path: shown, $0)) } ?? .regular
        case S_IFLNK: return .unsafe(UnsafeEngineFile(path: shown, problem: "is a symbolic link", kind: .link))
        case S_IFDIR: return .unsafe(UnsafeEngineFile(path: shown, problem: "is a directory, not a file", kind: .notRegular))
        default: return .unsafe(UnsafeEngineFile(path: shown, problem: "is not a regular file", kind: .notRegular))
        }
    }

    /// `exactMode` (S15-R2 round 4, `replaceFile`): the new file is `fchmod`ed to `mode`, not left to the umask.
    private static func create(_ data: Data, dfd: Int32, name: String, shown: String, mode: mode_t = 0o644,
                               exactMode: Bool = false) throws -> Bool {
        try checkName(name, shown)
        let fd = openat(dfd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        if fd < 0 {
            let err = errno
            if err == EEXIST || err == ELOOP { return false }
            throw UnsafeEngineFile(path: shown, problem: "cannot be created (\(String(cString: strerror(err))))")
        }
        var ok = !exactMode || fchmod(fd, mode) == 0
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Foundation.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { if n < 0 && errno == EINTR { continue }; ok = false; break }
                offset += n
            }
        }
        if ok, fsync(fd) != 0 { ok = false }
        close(fd)
        guard ok else {
            unlinkat(dfd, name, 0)
            throw UnsafeEngineFile(path: shown, problem: "cannot be written")
        }
        return true
    }

    private static func readAll(fd: Int32, limit: Int, shown: String) throws -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while out.count < limit {
            let n = Foundation.read(fd, &buffer, min(buffer.count, limit - out.count))
            if n < 0 { if errno == EINTR { continue }; throw UnsafeEngineFile(path: shown, problem: "cannot be read") }
            if n == 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }
}
