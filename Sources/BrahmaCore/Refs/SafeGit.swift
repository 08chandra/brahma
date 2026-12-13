import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// Why `SafeGit` refused or failed. Every case is a refusal of this call, never a retry.
public enum SafeGitError: Error, Equatable, Sendable {
    /// Not `^[0-9a-f]{7,40}$`, or no commit by that id.
    case badRev
    /// The commit is not reachable from any of the refs the caller named.
    case unreachable
    /// The blob is larger than the cap for its kind (the size, from `cat-file -s`, checked before any read).
    case tooLarge(Int)
    /// Git ran past the timeout and was killed.
    case timedOut
    /// Git's output passed the cap.
    case outputTooLarge
    /// A ref name that is not an engine record's shape, or a share ref id with a slash, `..` or a leading `-`.
    case badRef
    /// A path with a component `SafeFS` refuses.
    case badPath
    /// Git failed (or `GitCommand` refused the repository): what it said.
    case git(String)
    /// A file could not be read through `SafeFS`, or the engine's own files failed.
    case io(String)
    /// A worktree diff with more changed paths than `maxDiffFiles` or more bytes than `maxDiffBytes`: refused whole, never
    /// partly shown (`bytes` is what had been summed when the cap was passed).
    case tooManyChanges(files: Int, bytes: Int)
    /// `expireAndPrune` found this many of the purged objects still in the repository afterwards: the purge is incomplete and
    /// the owner must be told. Never reported as success.
    case purgeIncomplete(remaining: Int)
}

extension SafeGitError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .badRev: return "not a commit id"
        case .unreachable: return "commit is not reachable from the named refs"
        case .tooLarge(let n): return "blob of \(n) bytes is over the cap"
        case .timedOut: return "git timed out"
        case .outputTooLarge: return "git output passed the cap"
        case .badRef: return "not a ref the engine records"
        case .badPath: return "not a valid path"
        case .git(let s), .io(let s): return s
        case .tooManyChanges(let files, let bytes): return "too many/too large changes to diff (\(files) files, \((bytes + (1 << 20) - 1) >> 20) MB)"
        case .purgeIncomplete(let remaining): return "purge incomplete: \(remaining) object(s) still in the repository"
        }
    }
}

/// The seam between `SafeGit` and a git process: `args` is the full command line after `git` and `env` the full environment,
/// both built by `GitCommand` (`commandLine`), so a fake records exactly what git would have been given.
public protocol GitProcessRunning: Sendable {
    /// Runs git. Throws `SafeGitError.timedOut` when the timeout killed it and `.outputTooLarge` when stdout passed `outputCap`.
    func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int) throws -> (status: Int32, stdout: Data, stderr: Data)
    /// As `run`, with the open directory git must be started in (`fchdir`, `-C .`, `GIT_WORK_TREE=.`): a worktree diff's
    /// processes. A fake that only records may leave this to the default, which forwards to `run`; anything that starts git
    /// must honour it (the live runner refuses an anchored command line it was not given the descriptor for).
    func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int, workTreeDescriptor: Int32?) throws -> (status: Int32, stdout: Data, stderr: Data)
}

extension GitProcessRunning {
    public func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int, workTreeDescriptor: Int32?) throws -> (status: Int32, stdout: Data, stderr: Data) {
        try run(args: args, env: env, stdin: stdin, timeout: timeout, outputCap: outputCap)
    }
}

/// Runs the command line through `GitCommand` (`runPrepared`: output to files under `tempRoot`, the timeout, the capture cap).
public struct LiveGitRunner: GitProcessRunning {
    /// Where git's captured output goes; the engine passes its data home's 0700 `tmp` (A-I1b). Nil: the process temp dir.
    public var tempRoot: URL?
    /// Tests only: handed the executable and argv of every git this runner starts (`GitCommand.spawnObserver`).
    var spawnObserver: (@Sendable (_ executable: String, _ argv: [String]) -> Void)?

    public init(tempRoot: URL? = nil) { self.tempRoot = tempRoot }

    public func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int) throws -> (status: Int32, stdout: Data, stderr: Data) {
        try run(args: args, env: env, stdin: stdin, timeout: timeout, outputCap: outputCap, workTreeDescriptor: nil)
    }

    public func run(args: [String], env: [String: String], stdin: Data?, timeout: Duration, outputCap: Int, workTreeDescriptor: Int32?) throws -> (status: Int32, stdout: Data, stderr: Data) {
        guard let gitDir = env["GIT_DIR"], let workTree = env["GIT_WORK_TREE"] else { throw SafeGitError.io("git environment without GIT_DIR") }
        // An anchored command line (`GIT_WORK_TREE=.`) without its descriptor would run in this process's directory: refused.
        guard (workTree == ".") == (workTreeDescriptor != nil) else { throw SafeGitError.io("anchored git command line without its work tree descriptor") }
        var git = GitCommand(gitDir: URL(fileURLWithPath: gitDir, isDirectory: true), workTree: URL(fileURLWithPath: workTree, isDirectory: true), commonDir: nil)
        git.timeoutSeconds = SafeGit.seconds(timeout)
        git.workTreeDescriptor = workTreeDescriptor
        git.spawnObserver = spawnObserver
        if let tempRoot { git.tempRoot = tempRoot }
        let out: GitCommand.Output
        do {
            out = try git.runPrepared(args: args, environment: env, maxOutput: outputCap, stdin: stdin.map { .data($0) } ?? .none)
        } catch let e as GitError {
            throw SafeGitError.git(e.description)
        }
        if out.timedOut { throw SafeGitError.timedOut }
        if out.cut { throw SafeGitError.outputTooLarge }
        return (out.status, out.stdout, Data(out.stderr.utf8))
    }
}

/// The one way Collab code runs git over agent-named inputs: shas verified by shape and reachability from engine-recorded
/// refs, sizes checked before reads, every call through 3a's hardened `GitCommand` with `GIT_DIR=<ws>/.git` (the common dir,
/// never an item's admin dir, so no per-worktree config is read), `GIT_LITERAL_PATHSPECS=1`, `--end-of-options` before every
/// rev and `--` before every path. Only `refs/brahma/shares/*` is ever written.
public struct SafeGit: Sendable {
    public static let maxTextBytes = 2_097_152
    public static let maxBinaryBytes = 52_428_800
    public static let maxDiffLines = 5000
    /// `worktreeDiff` caps: more changed paths, or more bytes in them, refuses the whole diff (`ChangesLimits`: at most 2000
    /// paths listed; 200 MiB of file bytes to hash).
    public static let maxDiffFiles = 2000
    public static let maxDiffBytes = 200 << 20
    public static let timeout: Duration = .seconds(10)
    public static let outputCap = 8_388_608
    static let extraEnvironment = ["GIT_LITERAL_PATHSPECS": "1"]
    static let extraConfig = ["-c", "core.untrackedCache=false", "-c", "core.excludesFile=/dev/null", "-c", "diff.noprefix=false", "-c", "diff.mnemonicPrefix=false", "-c", "core.quotePath=false"]
    static let sharesPrefix = "refs/brahma/shares/"
    /// Final wave B6 (item 18): the `-U<n>` a caller may ask for (`diff`, `worktreeDiff`).
    public static let contextRange = 0...50
    static let noDiffPrograms = ["--no-textconv", "--no-ext-diff", "--no-color", "--no-renames", "--src-prefix=a/", "--dst-prefix=b/"]

    public struct TreeEntry: Equatable, Sendable {
        public var path: String
        public var mode: String
        public var sha: String
        /// Nil for a submodule entry.
        public var size: Int?
    }

    public struct DiffText: Sendable {
        /// Per path: lines added and removed; nil for a binary file.
        public var stat: [(path: String, added: Int?, removed: Int?)]
        public var patch: String
        /// The patch was cut at `maxDiffLines` (a patch past git's output cap is refused: `.outputTooLarge`, or in a worktree
        /// diff `.tooManyChanges`).
        public var truncated: Bool
        /// Plan C Task C5b: changed paths whose hunks were left out of `patch` because the file is over the caller's size cap
        /// (`patchSkipOver`); they are still in `stat`.
        public var skipped: [String] = []
    }

    public struct WorktreeDiff: Sendable {
        /// `status` is `A`, `M`, `D` or `T`; `added`/`removed` nil for a binary file; `bytes` the file's size now (0 when
        /// deleted); `mtime` its modification time now (nil when deleted), from `lstat` in the helper (C5b `lastEdit`).
        /// Plan S Task S10 dropped `blobShas` (spec §6.4.4: no consumer).
        public var files: [(path: String, status: String, added: Int?, removed: Int?, bytes: Int, mtime: Date?)]
        public var patch: String
        public var truncated: Bool
        /// Plan C Task C5b: changed paths whose hunks were left out of `patch` for size (`patchSkipOver`), listed in `files`.
        public var skipped: [String] = []

        public init(files: [(path: String, status: String, added: Int?, removed: Int?, bytes: Int, mtime: Date?)], patch: String,
                    truncated: Bool, skipped: [String] = []) {
            self.files = files; self.patch = patch; self.truncated = truncated; self.skipped = skipped
        }
    }

    /// The most bytes of literal pathspecs one patch call is given (a restricted patch past it is made whole instead).
    static let maxPathspecBytes = 200_000

    public let workspace: URL
    let runner: any GitProcessRunning
    /// Per git process.
    let callTimeout: Duration

    public init(workspace: URL, runner: any GitProcessRunning = LiveGitRunner(), timeout: Duration = SafeGit.timeout) {
        self.workspace = workspace
        self.runner = runner
        self.callTimeout = timeout
    }

    // MARK: Revs and refs

    /// `s` as a full commit id, when it is a sha (7–40 lowercase hex), names a commit and is reachable from at least one of
    /// `refs` (engine records: `main`, `item/<KEY>`, `refs/brahma/shares/<id>`).
    public func verifyRev(_ s: String, reachableFrom refs: [String]) throws -> String {
        try Self.checkRevShape(s)
        let qualified = try refs.map(Self.qualifiedRef)
        let r = try run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(s)^{commit}"], allowFailure: true)
        guard r.status == 0, let sha = Self.fullSha(r.stdout) else { throw SafeGitError.badRev }
        for ref in qualified {
            if try run(["merge-base", "--is-ancestor", "--end-of-options", sha, ref], allowFailure: true).status == 0 { return sha }
        }
        throw SafeGitError.unreachable
    }

    /// The commit at `branch` (`main`, `item/<KEY>`, or a fully qualified ref).
    public func head(_ branch: String) throws -> String {
        let ref = try Self.qualifiedRef(branch)
        let r = try run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"], allowFailure: true)
        guard r.status == 0, let sha = Self.fullSha(r.stdout) else { throw SafeGitError.git("\(ref) is not a branch of this repository") }
        return sha
    }

    /// Whether `branch` (`main`, `item/<KEY>`, or a fully qualified ref) exists. A git failure throws: it is not "no such
    /// branch".
    public func branchExists(_ branch: String) throws -> Bool {
        let r = try run(["show-ref", "--verify", "--quiet", try Self.qualifiedRef(branch)], allowFailure: true)
        switch r.status {
        case 0: return true
        case 1: return false
        default: throw SafeGitError.git("git show-ref failed (\(r.status))")
        }
    }

    public func mergeBase(_ a: String, _ b: String) throws -> String {
        let r = try run(["merge-base", "--end-of-options", try Self.revArg(a), try Self.revArg(b)], allowFailure: true)
        guard r.status == 0, let sha = Self.fullSha(r.stdout) else { throw SafeGitError.git("no merge base of \(a) and \(b)") }
        return sha
    }

    public func isAncestor(_ a: String, of b: String) throws -> Bool {
        let r = try run(["merge-base", "--is-ancestor", "--end-of-options", try Self.revArg(a), try Self.revArg(b)], allowFailure: true)
        switch r.status {
        case 0: return true
        case 1: return false
        default: throw SafeGitError.git(Self.text(r.stderr))
        }
    }

    // MARK: Objects

    public func blobSize(rev: String, path: String) throws -> Int {
        let r = try run(["cat-file", "-s", "--end-of-options", try Self.object(rev, path)], allowFailure: true)
        guard r.status == 0, let size = Int(Self.text(r.stdout)) else { throw SafeGitError.git("\(path) is not a blob of \(rev)") }
        return size
    }

    /// The blob's bytes, after its size is checked against `maxTextBytes` (or `maxBinaryBytes`).
    public func catFile(rev: String, path: String, binary: Bool) throws -> Data {
        let size = try blobSize(rev: rev, path: path)
        let cap = binary ? Self.maxBinaryBytes : Self.maxTextBytes
        guard size <= cap else { throw SafeGitError.tooLarge(size) }
        let data = try output(["cat-file", "-p", "--end-of-options", try Self.object(rev, path)], outputCap: max(Self.outputCap, cap + 1))
        guard data.count <= cap else { throw SafeGitError.tooLarge(data.count) }
        return data
    }

    /// The bytes of the blob `sha` (a full object id), after its type (`blob`) and size (≤ `maxTextBytes`, or ≤ `maxBinaryBytes`)
    /// are checked: a pinned worktree file, read by the id its share ref holds.
    public func catBlob(_ sha: String, binary: Bool) throws -> Data {
        try Self.checkRevShape(sha)
        guard sha.utf8.count == 40 || sha.utf8.count == 64 else { throw SafeGitError.badRev }
        let type = try run(["cat-file", "-t", "--end-of-options", sha], allowFailure: true)
        guard type.status == 0, Self.text(type.stdout) == "blob" else { throw SafeGitError.git("\(sha.prefix(7)) is not a blob") }
        let sized = try run(["cat-file", "-s", "--end-of-options", sha], allowFailure: true)
        guard sized.status == 0, let size = Int(Self.text(sized.stdout)) else { throw SafeGitError.git("\(sha.prefix(7)) has no size") }
        let cap = binary ? Self.maxBinaryBytes : Self.maxTextBytes
        guard size <= cap else { throw SafeGitError.tooLarge(size) }
        let data = try output(["cat-file", "-p", "--end-of-options", sha], outputCap: max(Self.outputCap, cap + 1))
        guard data.count <= cap else { throw SafeGitError.tooLarge(data.count) }
        return data
    }

    /// The object `refs/brahma/shares/<messageRefId>` points at (any type: a commit or a pinned blob).
    public func shareTarget(_ messageRefId: String) throws -> String {
        let r = try run(["rev-parse", "--verify", "--quiet", "--end-of-options", try Self.shareRef(messageRefId)], allowFailure: true)
        guard r.status == 0, let sha = Self.fullSha(r.stdout) else { throw SafeGitError.badRef }
        return sha
    }

    /// The blobs of the tree at `rev` (recursively), or only those at or under `path` (a literal pathspec).
    public func lsTree(rev: String, path: String? = nil, cap: Int) throws -> (entries: [TreeEntry], truncated: Bool) {
        var args = ["ls-tree", "-r", "-l", "-z", "--end-of-options", try Self.sha(rev)]
        if let path { args += ["--", try Self.checkPath(path)] }
        let out = try output(args)
        var entries: [TreeEntry] = []
        for record in out.split(separator: 0, omittingEmptySubsequences: true) {
            guard let tab = record.firstIndex(of: 9) else { continue }
            let meta = String(decoding: record[record.startIndex..<tab], as: UTF8.self).split(whereSeparator: { $0 == " " })
            let path = String(decoding: record[record.index(after: tab)...], as: UTF8.self)
            guard meta.count == 4 else { continue }
            entries.append(TreeEntry(path: path, mode: String(meta[0]), sha: String(meta[2]), size: Int(meta[3])))
            if entries.count > cap { return (Array(entries.prefix(cap)), true) }
        }
        return (entries, false)
    }

    /// The patch and numstat between two commits, `--no-textconv --no-ext-diff`, cut at `maxDiffLines`. Plan C Task C5b:
    /// with `patchSkipOver`, a changed file larger than that at either end (sizes by one `cat-file --batch-check` per end)
    /// is listed in `stat` and `skipped` but keeps its hunks out of the patch, so it never eats the line budget.
    /// Final wave B6 (item 18, folds): `context` is the patch's unchanged lines around each change (`-U<n>`, clamped to
    /// `contextRange`); nil is git's default of 3.
    public func diff(base: String, head: String, path: String?, patchSkipOver: Int? = nil, context: Int? = nil) throws -> DiffText {
        let revs = ["--end-of-options", try Self.sha(base), try Self.sha(head), "--"] + (try path.map { [try Self.checkPath($0)] } ?? [])
        guard let cap = patchSkipOver, path == nil else { return try diffText(["diff"] + Self.noDiffPrograms, revs, context: context) }
        let names = try output(["diff", "--name-only", "-z"] + Self.noDiffPrograms + revs)
            .split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        let before = try blobSizes(rev: base, paths: names), after = try blobSizes(rev: head, paths: names)
        let skipping = Set(names.filter { max(before[$0] ?? 0, after[$0] ?? 0) > cap })
        return try diffText(["diff"] + Self.noDiffPrograms, revs, skipping: skipping, context: context)
    }

    /// The blob sizes of `paths` at `rev` (one `cat-file --batch-check`); a path that is not a blob there, or whose name
    /// `SafeFS` refuses, has no entry.
    public func blobSizes(rev: String, paths: [String]) throws -> [String: Int] {
        let sha = try Self.sha(rev)
        let usable = paths.filter { !$0.contains("\n") && (try? Self.checkPath($0)) != nil }
        guard !usable.isEmpty else { return [:] }
        var stdin = Data()
        for p in usable { stdin.append(contentsOf: "\(sha):\(p)\n".utf8) }
        let out = try output(["cat-file", "--batch-check=%(objectsize)"], stdin: stdin)
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        var sizes: [String: Int] = [:]
        for (p, line) in zip(usable, lines) { if let n = Int(line) { sizes[p] = n } }
        return sizes
    }

    public func show(commit: String) throws -> (subject: String, author: String, diff: DiffText) {
        let sha = try Self.sha(commit)
        let header = Self.text(try output(["log", "-1", "--format=%s%x00%an", "--no-textconv", "--no-ext-diff", "--end-of-options", sha, "--"]))
            .split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
        let diff = try diffText(["show", "--format="] + Self.noDiffPrograms, ["--end-of-options", sha, "--"])
        return (header.first ?? "", header.count > 1 ? header[1] : "", diff)
    }

    /// The commits in `from..to`, newest first.
    public func revList(_ from: String, _ to: String) throws -> [String] {
        Self.lines(try output(["rev-list", "--end-of-options", "\(try Self.sha(from))..\(try Self.sha(to))"]))
    }

    /// Plan C Task C4b: the commits in `from..to` reachable from none of `excluding` (all shas), newest first. `firstParent`
    /// (fix round 2, Ruling 59): only `to`'s first-parent chain (`--first-parent`), so a merge commit's second-parent ancestry
    /// is never listed.
    public func revList(_ from: String, _ to: String, excluding: [String], firstParent: Bool = false) throws -> [String] {
        var args = ["rev-list"] + (firstParent ? ["--first-parent"] : []) + ["--end-of-options", "\(try Self.sha(from))..\(try Self.sha(to))"]
        for sha in excluding { args.append("^" + (try Self.sha(sha))) }
        return Self.lines(try output(args))
    }

    /// Plan C Task C4b fix round 3 (Ruling 59): whether `start` is on `end`'s first-parent chain (both shas). Walks
    /// `rev-list --first-parent --parents end ^start` (at most `max` commits): the walk stops at the first commit reachable
    /// from `start`, and that commit is `start` itself exactly when `start` is on the chain, so the last listed commit's first
    /// parent is `start`. `start == end` is on it. A walk that reaches `max` answers false (callers fail closed).
    public func isOnFirstParentChain(_ start: String, of end: String, max: Int = 10_000) throws -> Bool {
        let (s, e) = (try Self.sha(start), try Self.sha(end))
        if s == e { return true }
        let lines = Self.lines(try output(["rev-list", "--first-parent", "--parents", "-n", String(Swift.max(1, max) + 1),
                                           "--end-of-options", e, "^" + s]))
        guard !lines.isEmpty, lines.count <= max, let last = lines.last else { return false }
        let fields = last.split(separator: " ").map(String.init)
        guard fields.count >= 2 else { return false }
        return fields[1] == s
    }

    /// The commits of `range` (`a..b`, or one rev) touching `path`, newest first.
    /// Plan C Task C4b fix round 1: `max` bounds the listing (`-n`), so a lookup of the newest commit reads one.
    public func logShas(range: String, path: String, max: Int? = nil) throws -> [String] {
        let rangeArg = try range.components(separatedBy: "..").map(Self.sha).joined(separator: "..")
        var args = ["log", "--format=%H", "--no-textconv", "--no-ext-diff"]
        if let max { args += ["-n", String(Swift.max(1, max))] }
        return Self.lines(try output(args + ["--end-of-options", rangeArg, "--", try Self.checkPath(path)]))
    }

    /// The commits reachable from `tip` (a sha; nil: every ref and every worktree's `HEAD`, `--all`) and not from `base` (a
    /// sha; nil: none left out), newest first. Past the output cap: `.outputTooLarge`.
    public func commits(from tip: String?, excluding base: String?) throws -> [String] {
        var args = ["rev-list"]
        if tip == nil { args.append("--all") }
        args.append("--end-of-options")
        if let tip { args.append(try Self.sha(tip)) }
        if let base { args.append("^" + (try Self.sha(base))) }
        return Self.lines(try output(args))
    }

    /// Branch name (`item/<KEY>`) → its commit, for every branch under `refs/heads/<prefix>` (`prefix` a ref-name prefix
    /// ending in `/`), compared by bytes: `item/\u{301}K` is listed. A caller cuts the prefix off by bytes too
    /// (`PathBytes.dropping`): a Character `dropFirst(5)` turns that name into `K`, another item's key.
    public func branchHeads(prefix: String) throws -> [String: String] {
        guard PathBytes.hasTrailingSlash(prefix) else { throw SafeGitError.badRef }
        let qualified = try Self.qualifiedRef(String(prefix.dropLast()))
        guard PathBytes.hasPrefix(qualified, "refs/heads/") else { throw SafeGitError.badRef }
        var heads: [String: String] = [:]
        // The pattern matches `<qualified>/…` (and `<qualified>` itself, left out below).
        for line in Self.lines(try output(["for-each-ref", "--format=%(objectname) %(refname)", qualified])) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let sha = Self.fullSha(Data(parts[0].utf8)), let name = PathBytes.dropping(parts[1], prefix: "refs/heads/") else {
                throw SafeGitError.git("git for-each-ref gave an unexpected line")
            }
            // By bytes: a Character `hasPrefix("item/")` left out `item/\u{301}K`, a branch git lists under the prefix.
            if PathBytes.hasPrefix(name, prefix) { heads[name] = sha }
        }
        return heads
    }

    /// Plan C Task C4a: the tree of commit `commit` (a sha), for the file index's cache key.
    public func treeSha(commit: String) throws -> String {
        let r = try run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(try Self.sha(commit))^{tree}"], allowFailure: true)
        guard r.status == 0, let sha = Self.fullSha(r.stdout) else { throw SafeGitError.badRev }
        return sha
    }

    /// One commit as the search index keeps it (Plan C Task C4a). `email`, `name` and `subject` are agent-controlled text.
    public struct LogEntry: Equatable, Sendable {
        public var sha: String
        public var time: Int
        public var email: String
        public var name: String
        public var subject: String
    }

    /// Plan C Task C4a: at most `max` commits reachable from `tip` and not from `base` (both shas), newest first, with their
    /// author and subject. Fields are NUL-separated (`-z`), so no subject or name can forge a record; a record whose id is not a
    /// sha ends the listing.
    public func commitLog(tip: String, excluding base: String?, max: Int) throws -> [LogEntry] {
        var args = ["log", "-z", "--format=%H%x00%ct%x00%ae%x00%an%x00%s", "-n", String(Swift.max(1, max)), "--no-textconv", "--no-ext-diff",
                    "--end-of-options", try Self.sha(tip)]
        if let base { args.append("^" + (try Self.sha(base))) }
        args.append("--")
        let fields = try output(args).split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var entries: [LogEntry] = []
        var i = 0
        while i + 4 < fields.count {
            let sha = fields[i].trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.fullSha(Data(sha.utf8)) != nil, let time = Int(fields[i + 1]) else { break }
            entries.append(LogEntry(sha: sha, time: time, email: fields[i + 2], name: fields[i + 3], subject: fields[i + 4]))
            i += 5
        }
        return entries
    }

    /// Path → unix time of the most recent of the last `commits` commits from `rev` that touched it.
    public func recentPaths(rev: String, commits: Int) throws -> [String: Int] {
        let out = Self.text(try output(["log", "--format=%x01%ct", "--name-only", "--no-textconv", "--no-ext-diff", "--no-renames",
                                        "-n", String(max(1, commits)), "--end-of-options", try Self.sha(rev), "--"]))
        var result: [String: Int] = [:]
        var time = 0
        for line in out.split(separator: "\n") {
            if line.hasPrefix("\u{01}") { time = Int(line.dropFirst()) ?? 0; continue }
            let path = String(line)
            if !path.isEmpty, result[path] == nil { result[path] = time }
        }
        return result
    }

    /// Writes the bytes `SafeFS` checked as a blob (`hash-object -w --stdin --no-filters`) and returns its id.
    public func hashObject(from file: SafeFile) throws -> String {
        let data: Data
        do { data = try file.readAll() } catch { throw SafeGitError.io("\(error)") }
        return try hashObject(data: data)
    }

    /// Writes exactly `data` (bytes the caller already read from a `SafeFS` descriptor and checked) as a blob and returns its id.
    public func hashObject(data: Data) throws -> String {
        guard let sha = Self.fullSha(try output(["hash-object", "-w", "--stdin", "--no-filters"], stdin: data)) else {
            throw SafeGitError.git("hash-object gave no id")
        }
        return sha
    }

    // MARK: Share refs (the only writes)

    /// Points `refs/brahma/shares/<id>` at `sha`, which must be a full object id: a commit the caller has `verifyRev`ed, or a
    /// blob it wrote with `hashObject` (a pinned worktree file). An abbreviation is `.badRev`.
    public func updateShareRef(_ messageRefId: String, to sha: String) throws {
        try Self.checkRevShape(sha)
        guard sha.utf8.count == 40 || sha.utf8.count == 64 else { throw SafeGitError.badRev }
        try output(["update-ref", "--end-of-options", try Self.shareRef(messageRefId), sha])
    }

    /// The ids of every `refs/brahma/shares/<id>` of this repository (engine-shaped names only; anything else is skipped).
    public func shareRefIds() throws -> [String] {
        Self.lines(try output(["for-each-ref", "--format=%(refname)", Self.sharesPrefix]))
            .compactMap { PathBytes.dropping($0, prefix: Self.sharesPrefix) }
            .filter { (try? Self.shareRef($0)) != nil }
    }

    public func deleteShareRef(_ messageRefId: String) throws {
        try output(["update-ref", "-d", "--end-of-options", try Self.shareRef(messageRefId)])
    }

    /// Purges `purged` (full object ids the engine knows a deleted or moved share pinned): the reflogs of the share refs
    /// only (`refs/brahma/shares/*`, listed with `for-each-ref`; `reflog expire --expire=now --expire-unreachable=now
    /// <those refs>` — a deleted share ref's reflog went with it; C2b fix round 1, C1a ruling I4: no other branch's or
    /// worktree's reflog is touched), then every unreachable loose object (`prune --expire=now`), then `repack -a -d` so a
    /// copy already in a pack dies too. Fail-closed: afterwards one `cat-file --batch-check` asks for every id, and any object
    /// still present (reachable from a branch, a branch's or a worktree's reflog, an index, another share) is
    /// `.purgeIncomplete(remaining:)`; success is never reported while a purged object survives.
    ///
    /// Its only caller is the owner's purge, which must hold the engine's git lock and must refuse while any turn of the
    /// company is running: pruning while an agent writes the object store can orphan a commit that agent is making.
    public func expireAndPrune(purged: [String]) throws {
        for oid in purged { try Self.checkRevShape(oid); guard oid.utf8.count == 40 || oid.utf8.count == 64 else { throw SafeGitError.badRev } }
        let shares = Self.lines(try output(["for-each-ref", "--format=%(refname)", Self.sharesPrefix]))
            .filter { PathBytes.hasPrefix($0, Self.sharesPrefix) }
        var logged: [String] = []
        for ref in shares {
            _ = try Self.shareRef(PathBytes.dropping(ref, prefix: Self.sharesPrefix) ?? ref)   // engine-shaped names only
            // Only a share ref that has a reflog (`core.logAllRefUpdates=always`) can be expired.
            if try run(["reflog", "exists", ref], allowFailure: true).status == 0 { logged.append(ref) }
        }
        if !logged.isEmpty {
            try output(["reflog", "expire", "--expire=now", "--expire-unreachable=now"] + logged)
        }
        try output(["prune", "--expire=now"])
        try output(["repack", "-a", "-d", "-q"])
        guard !purged.isEmpty else { return }
        let report = Self.lines(try output(["cat-file", "--batch-check"], stdin: Data((purged.joined(separator: "\n") + "\n").utf8)))
        let remaining = purged.count - report.filter { $0.hasSuffix(" missing") }.count
        if remaining > 0 { throw SafeGitError.purgeIncomplete(remaining: remaining) }
    }

    // MARK: Worktree diffs

    // Plan S Task S10: the uncommitted diff of an item worktree is the helper's (`Store.worktreeDiff`, `WorktreeDiffOp`): git
    // over the worktree with a fresh index, under Seatbelt with its holder's reach. The in-engine walker, its gitignore
    // copies, anchor and budget are gone (spec §7.4); only committed objects are read here.

    /// Git's blob id of the file's bytes (`blob <size>\0` + bytes), computed in the engine from the held descriptor in 64 KiB
    /// chunks (SHA-1, or SHA-256 for such a repository); nothing but one chunk is in memory.
    static func blobId(of file: SafeFile, sha256: Bool) throws -> String {
        let header = Data("blob \(file.size)\u{0}".utf8)
        if sha256 {
            var hash = SHA256.Hasher()
            hash.update(header)
            try file.forEachChunk { chunk in hash.update(chunk) }
            return SHA256.hex(digest: hash.finalize())
        }
        var hash = SHA1()
        hash.update(header)
        try file.forEachChunk { chunk in hash.update(chunk) }
        return SHA1.hex(digest: hash.finalize())
    }

    // MARK: Running

    /// `skipping` (C5b): changed paths left out of the patch (not of the numstat) by naming every other changed path as a
    /// literal pathspec (`GIT_LITERAL_PATHSPECS=1`); only when `tail` ends at `--` (no path given), every kept path passes
    /// `checkPath`, and the pathspecs fit `maxPathspecBytes` — else the whole patch is taken as usual and nothing is skipped.
    private func diffText(_ command: [String], _ tail: [String], skipping: Set<String> = [], context: Int? = nil) throws -> DiffText {
        let numstat = try output(command + ["--numstat", "-z"] + tail)
        var stat: [(path: String, added: Int?, removed: Int?)] = []
        for record in numstat.split(separator: 0, omittingEmptySubsequences: true) {
            let fields = String(decoding: record, as: UTF8.self).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            stat.append((String(fields[2]), Int(fields[0]), Int(fields[1])))
        }
        var patchTail = tail
        var skipped: [String] = []
        if !skipping.isEmpty, tail.last == "--" {
            skipped = stat.map(\.path).filter { skipping.contains($0) }
            if !skipped.isEmpty {
                let kept = stat.map(\.path).filter { !skipping.contains($0) }
                if kept.isEmpty { return DiffText(stat: stat, patch: "", truncated: false, skipped: skipped) }
                let checked = kept.compactMap { try? Self.checkPath($0) }
                if checked.count == kept.count, checked.reduce(0, { $0 + $1.utf8.count + 1 }) <= Self.maxPathspecBytes {
                    patchTail += checked
                } else {
                    skipped = []
                }
            }
        }
        // Final wave B6 (item 18): the context lines of the patch alone (numstat counts are the same at any context).
        let unified = context.map { ["-U\(min(max($0, Self.contextRange.lowerBound), Self.contextRange.upperBound))"] } ?? []
        let patch = Self.text(try output(command + ["-p"] + unified + patchTail))
        let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > Self.maxDiffLines {
            return DiffText(stat: stat, patch: lines.prefix(Self.maxDiffLines).joined(separator: "\n") + "\n", truncated: true, skipped: skipped)
        }
        return DiffText(stat: stat, patch: patch, truncated: false, skipped: skipped)
    }

    /// Stdout of a successful call; a non-zero status is `.git`.
    @discardableResult
    private func output(_ args: [String], stdin: Data? = nil, outputCap: Int = SafeGit.outputCap) throws -> Data {
        let r = try run(args, stdin: stdin, outputCap: outputCap, allowFailure: false)
        return r.stdout
    }

    /// One git call: the command line and environment come from `GitCommand` (the repository scanned, the forced `-c` flags,
    /// the pinned environment, plus `extraEnvironment`/`extraConfig`), then the runner runs it.
    /// The work tree is the workspace; never an agent's worktree (Plan S Task S10: worktree diffs are the helper's).
    private func run(_ args: [String], stdin: Data? = nil, outputCap: Int = SafeGit.outputCap,
                     allowFailure: Bool) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let timeout = callTimeout
        var git = GitCommand(gitDir: workspace.appending(path: ".git", directoryHint: .isDirectory), workTree: workspace, commonDir: nil)
        // C7b: the config allowlist admits the engine's own hooks directory of this workspace, exactly as `GitWorkspace` does
        // (the forced `core.hooksPath=/dev/null` still applies to every call, so no hook ever runs).
        git.engineHooksPath = GitWorkspace.engineHooksPath(root: workspace)
        git.extraEnvironment = Self.extraEnvironment
        git.extraConfig = Self.extraConfig
        git.timeoutSeconds = Self.seconds(timeout)
        let line: (args: [String], environment: [String: String])
        do { line = try git.commandLine(args) } catch let e as GitError { throw SafeGitError.git(e.description) }
        let out = try runner.run(args: line.args, env: line.environment, stdin: stdin, timeout: timeout, outputCap: outputCap, workTreeDescriptor: nil)
        guard out.stdout.count <= outputCap else { throw SafeGitError.outputTooLarge }
        if out.status != 0, !allowFailure {
            // ASCII-folded, capped and stripped of path-like tokens before it is shown.
            let detail = Self.sanitizedStderr(out.stderr)
            throw SafeGitError.git("git \(args.first ?? "") failed (\(out.status))" + (detail.isEmpty ? "" : ": \(detail)"))
        }
        return out
    }

    // MARK: Shapes

    static func seconds(_ d: Duration) -> TimeInterval {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    static func checkRevShape(_ s: String) throws {
        guard (7...40).contains(s.utf8.count), s.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            throw SafeGitError.badRev
        }
    }

    /// `s` when it is a sha; `.badRev` otherwise. Every `rev:` parameter (an agent-named commit the caller verified).
    static func sha(_ s: String) throws -> String {
        try checkRevShape(s)
        return s
    }

    /// A sha (checked), or an engine-recorded ref name (qualified): `head`, `mergeBase` and `isAncestor` only.
    static func revArg(_ s: String) throws -> String {
        if (try? checkRevShape(s)) != nil { return s }
        return try qualifiedRef(s)
    }

    /// `main` → `refs/heads/main`, `item/K` → `refs/heads/item/K`; `refs/...` as given. Only ref-name characters, no `..`,
    /// no component empty or starting with `-` or `.`, nothing ending in `.lock`.
    static func qualifiedRef(_ name: String) throws -> String {
        guard !name.isEmpty, !name.contains(".."), !PathBytes.hasTrailingSlash(name), !name.hasSuffix(".lock"),
              name.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2E, 0x2D, 0x5F, 0x2F].contains($0) }),
              PathBytes.components(name, omittingEmpty: false).allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasPrefix(".") })
        else { throw SafeGitError.badRef }
        return PathBytes.hasPrefix(name, "refs/") ? name : "refs/heads/\(name)"
    }

    /// `refs/brahma/shares/<id>`: the id a single component, `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`, no `..`, not `.lock`.
    static func shareRef(_ id: String) throws -> String {
        guard (1...128).contains(id.utf8.count), !id.contains(".."), !id.hasSuffix(".lock"),
              let first = id.utf8.first, (0x30...0x39).contains(first) || (0x41...0x5A).contains(first) || (0x61...0x7A).contains(first),
              id.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2E, 0x2D, 0x5F].contains($0) })
        else { throw SafeGitError.badRef }
        return sharesPrefix + id
    }

    static func checkPath(_ path: String) throws -> String {
        do { return try SafeFS.components(path).joined(separator: "/") } catch { throw SafeGitError.badPath }
    }

    /// `<sha>:<path>`, the object name of a blob (rev checked as a sha, path as `SafeFS` checks it).
    static func object(_ rev: String, _ path: String) throws -> String {
        try checkRevShape(rev)
        return "\(rev):\(try checkPath(path))"
    }

    static func fullSha(_ data: Data) -> String? {
        let s = text(data)
        return isFullSha(s) ? s : nil
    }

    /// Whether `s` is a full object id as git prints one: exactly 40 (SHA-1) or 64 (SHA-256) lowercase hex digits. Final wave
    /// B4, item 10: every recorded turn start head must be one (an abbreviated or symbolic start records nothing).
    public static func isFullSha(_ s: String) -> Bool {
        (s.utf8.count == 40 || s.utf8.count == 64) && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Git's stderr fit for an error: printable ASCII only (anything else `?`), no token holding a `/` (a path), at most 300.
    static func sanitizedStderr(_ data: Data) -> String {
        let words = text(data).split(whereSeparator: { $0.isWhitespace }).filter { !PathBytes.hasSlash($0) }
        let folded = words.joined(separator: " ").unicodeScalars.map { (0x20...0x7E).contains($0.value) ? Character($0) : "?" }
        return String(folded.prefix(300))
    }

    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

    static func lines(_ data: Data) -> [String] { text(data).split(separator: "\n").map(String.init).filter { !$0.isEmpty } }
}
