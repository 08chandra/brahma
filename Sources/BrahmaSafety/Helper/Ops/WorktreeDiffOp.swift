import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The environment of every git a worktree op runs inside the helper (Plan S Task S10, spec §6.4.4 "How `worktreeDiff` works"):
/// the helper's own (`HelperEnv`), 3a's fixed git environment (`GitHardening.environment`: no global or system config, no
/// prompts, no optional locks), `GIT_DIR` the repository's common dir (never an item's admin dir, so no per-worktree config),
/// `GIT_WORK_TREE` the tree read, a FRESH index in the call dir (the agent's index is never read, so a forged stat cache
/// cannot hide a change), the call's own object directory with the repository's objects as an alternate (nothing is ever
/// written to the repository), and literal pathspecs. Shared with `worktreeCommit` (S10b).
public enum HelperGitEnv {
    public static func make(commonDir: String, workTree: String, callDir: String) -> [String: String] {
        HelperEnv.make(callDir: callDir)
            .merging(GitHardening.environment) { _, git in git }
            .merging([
                "GIT_DIR": commonDir,
                "GIT_WORK_TREE": workTree,
                "GIT_INDEX_FILE": callDir + "/index",
                "GIT_OBJECT_DIRECTORY": callDir + "/objects",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES": commonDir + "/objects",
                "GIT_LITERAL_PATHSPECS": "1",
            ]) { _, op in op }
    }

    /// Command-line config every worktree op's git carries after `GitHardening.flags`: no untracked cache, no global excludes
    /// or attributes, patches in git's default `a/`/`b/` form, paths unquoted.
    public static let config = ["-c", "core.untrackedCache=false", "-c", "core.excludesFile=/dev/null", "-c", "core.attributesFile=/dev/null",
                                "-c", "diff.noprefix=false", "-c", "diff.mnemonicPrefix=false", "-c", "core.quotePath=false",
                                "-c", "advice.addEmbeddedRepo=false",
                                // S10 fix round 1 (MUST 3): one plain index file, whatever the repository asks for.
                                "-c", "core.splitIndex=false", "-c", "index.sparse=false", "-c", "feature.manyFiles=false"]

    /// The query for the filter keys the repository's config holds (S10 fix round 1, MUST 3): their names only, NUL-ended.
    /// Exit 1 is "none".
    public static let filterKeysQuery = ["config", "-z", "--name-only", "--get-regexp", #"^filter\..*\.(clean|smudge|process|required)$"#]

    /// What an LFS refusal says (Ruling S10-R4).
    public static let lfsMessage = "this repository uses Git LFS, which live diffs don't support yet"

    /// The most filter drivers one repository may name before the op refuses.
    public static let maxFilters = 64

    /// The `-c` overrides that switch off every filter driver named in `keys` (`filter.<name>.<clean|smudge|process|required>`):
    /// no clean, smudge or process program, and not required (an empty program with `required` would fail the run). So no
    /// filter the repository configures runs, whichever attributes file (the worktree's, `info/attributes`) names it, and the
    /// helper's git compares the file's own bytes. Nil when a key is not a filter key, a name cannot be passed as `-c`
    /// (empty, holding `=`, a newline or NUL, or not UTF-8), or there are more than `maxFilters` names: the op then refuses.
    ///
    /// Git LFS: a repository set up with `git lfs install --local` names `filter.lfs.process` (required). Before S10 fix round 1
    /// its live diffs and status checks refused under Seatbelt (the helper may not start `git-lfs`). The filter is off, so an
    /// LFS-tracked file's bytes would compare against its committed pointer; Ruling S10-R4 refuses instead (`lfsUnsupported`:
    /// `filter.lfs.*` in the config, or `filter=lfs` on a diffed path), so an LFS file is never reported as modified.
    public static func filterOverrides(raw keys: [[UInt8]]) -> [String]? {
        let prefix = Array("filter.".utf8)
        // S10 fix round 2 (MUST): names are compared as bytes (git's own comparison), never as Swift strings, whose `==` is
        // canonical equivalence (an NFD decoy listed first would hide the NFC driver); a name that is not UTF-8 refuses (it
        // could not be handed to git as the same bytes).
        var names: [[UInt8]] = []
        for key in keys {
            guard key.starts(with: prefix) else { return nil }
            let rest = key.dropFirst(prefix.count)
            guard let dot = rest.lastIndex(of: UInt8(ascii: ".")) else { return nil }
            let name = Array(rest[..<dot])
            guard !name.isEmpty, !name.contains(UInt8(ascii: "=")), !name.contains(0x0A), !name.contains(0) else { return nil }
            if !names.contains(name) { names.append(name) }
        }
        guard names.count <= maxFilters else { return nil }
        var out: [String] = []
        for bytes in names {
            let n = String(decoding: bytes, as: UTF8.self)
            guard Array(n.utf8) == bytes else { return nil }   // not UTF-8: decoding replaced a byte
            out += ["-c", "filter.\(n).clean=", "-c", "filter.\(n).smudge=", "-c", "filter.\(n).process=", "-c", "filter.\(n).required=false"]
        }
        return out
    }

    /// `filterOverrides(raw:)` of keys given as text.
    public static func filterOverrides(_ keys: [String]) -> [String]? {
        filterOverrides(raw: keys.map { Array($0.utf8) })
    }

    /// The diff options of every patch: no external diff or textconv program, no colour, no renames, fixed prefixes.
    public static let diffOptions = ["--no-textconv", "--no-ext-diff", "--no-color", "--no-renames", "--src-prefix=a/", "--dst-prefix=b/"]
}

/// What one git run inside a worktree op came to.
public struct HelperGitRun: Sendable {
    public var status: Int32
    public var stdout: Data
    /// More than the cap arrived (the rest was dropped), or the run was stopped at its time.
    public var cut: Bool
    public var timedOut: Bool
    public init(status: Int32, stdout: Data, cut: Bool, timedOut: Bool) {
        self.status = status; self.stdout = stdout; self.cut = cut; self.timedOut = timedOut
    }
}

/// Runs the engine's git inside the helper: `(git, argv after argv[0], environment, stdin, stdout cap, timeout, call dir)`.
public typealias HelperGitRunner = @Sendable (_ git: String, _ arguments: [String], _ environment: [String: String], _ stdin: Data?,
                                              _ cap: Int, _ timeout: Duration, _ callDir: String) -> HelperGitRun

/// The pieces both worktree ops share: path checks, the git runner and the time budget.
enum WorktreeOpSupport {
    /// The helper's git runner: `Spawn.run` in its own group, its working directory the call dir (never an agent place).
    static let live: HelperGitRunner = { git, arguments, environment, stdin, cap, timeout, callDir in
        do {
            let out = try Spawn.run(git, arguments, cwd: URL(fileURLWithPath: callDir, isDirectory: true), env: environment,
                                    stdin: stdin.map { .data($0) } ?? .none, timeout: timeout, outputCap: cap)
            return HelperGitRun(status: out.status, stdout: out.stdout, cut: out.truncated || out.stdout.count > cap, timedOut: out.timedOut)
        } catch {
            return HelperGitRun(status: -1, stdout: Data(), cut: false, timedOut: false)
        }
    }

    /// A refusal of `code`.
    static func refused<R>(_ code: String, _ detail: String) -> (HelperResult<R>, [HelperOutFile]) {
        (.refused(HelperRefusal(code: code, detail: detail)), [])
    }

    /// The common dir and the tree, re-validated (spec §6.4.3: engine-computed absolute paths) and in place: each exactly
    /// itself when resolved (no link on the way) and a real directory. Otherwise the refusal.
    static func inPlace(commonDir: String, tree: String) -> HelperRefusal? {
        for (raw, what) in [(commonDir, "the git common dir"), (tree, "the worktree")] {
            if case .deny(let why) = HelperServer.path(raw, callDir: nil) { return HelperRefusal(code: HelperRefusal.badPath, detail: "\(what): \(why)") }
        }
        for (path, what) in [(commonDir, "the git common dir"), (tree, "the worktree")] {
            guard SandboxPath.resolve(path) == path, SandboxPath.kind(path) == .directory else {
                return HelperRefusal(code: HelperRefusal.notInPlace, detail: "\(what) is not a real directory at its place")
            }
        }
        return nil
    }

    /// Whether `s` is a full object id (40 or 64 lowercase hex digits).
    static func isFullSha(_ s: String) -> Bool {
        (s.utf8.count == 40 || s.utf8.count == 64) && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// The call's private object directory (`objects`, `objects/info`, `objects/pack`).
    static func makeObjects(callDir: String) -> Bool {
        for dir in ["objects", "objects/info", "objects/pack"] {
            if mkdir(callDir + "/" + dir, 0o700) != 0, errno != EEXIST { return false }
        }
        return true
    }

    /// Runs the git steps of one call within one time budget (`budget`, on awake time): each run gets what is left of it.
    final class Git: @unchecked Sendable {
        let git: String
        let environment: [String: String]
        let callDir: String
        let runner: HelperGitRunner
        let deadline: TimeInterval
        /// The filter overrides (`neutraliseFilters`), carried by every later run.
        private(set) var overrides: [String] = []

        init(git: String, environment: [String: String], callDir: String, runner: @escaping HelperGitRunner, budget: Duration) {
            self.git = git; self.environment = environment; self.callDir = callDir; self.runner = runner
            self.deadline = AwakeTime.uptime() + Spawn.seconds(budget)
        }

        /// The filter config as `neutraliseFilters` read it (its status and bytes), once read.
        private var filterConfig: (status: Int32, keys: Data)?

        /// The status of a run refused because the repository's filter config changed since the op read it.
        static let configChanged: Int32 = -2

        /// One git run (the hardening flags and the op config first); nil when the budget is spent. Once the filter config
        /// was read, it is read again right before every run (S10 fix round 2): a change since (a driver written while the op
        /// runs) refuses the run (`configChanged`), so no driver the overrides miss is ever in force. Seatbelt is the backstop.
        func run(_ arguments: [String], stdin: Data? = nil, cap: Int, environment: [String: String]? = nil) -> HelperGitRun? {
            if let filterConfig {
                // Without the overrides: `config --get-regexp` lists command-line config too.
                guard let again = once(HelperGitEnv.filterKeysQuery, stdin: nil, cap: 65_536, environment: nil, overriding: false) else { return nil }
                guard !again.timedOut, !again.cut, again.status == filterConfig.status, again.stdout == filterConfig.keys else {
                    return HelperGitRun(status: Self.configChanged, stdout: Data(), cut: false, timedOut: false)
                }
            }
            return once(arguments, stdin: stdin, cap: cap, environment: environment)
        }

        private func once(_ arguments: [String], stdin: Data?, cap: Int, environment: [String: String]?, overriding: Bool = true) -> HelperGitRun? {
            let left = deadline - AwakeTime.uptime()
            guard left > 0 else { return nil }
            // S10 round 2 minors: every git run in the C locale, whatever environment it was handed (names and paths are
            // compared as git's bytes; no locale changes what git prints).
            var env = environment ?? self.environment
            for name in ["LANG", "LC_CTYPE", "LC_MESSAGES", "LANGUAGE"] { env[name] = nil }
            env["LC_ALL"] = "C"
            return runner(git, GitHardening.flags + HelperGitEnv.config + (overriding ? overrides : []) + arguments, env, stdin, cap,
                          .milliseconds(Int(left * 1000)), callDir)
        }

        /// S10 fix round 1 (MUST 3): reads the filter drivers the repository's config names (reading config runs nothing) and
        /// switches each off for every later run (`HelperGitEnv.filterOverrides`). The refusal when git failed or a name
        /// cannot be switched off safely; nil when done.
        func neutraliseFilters() -> HelperRefusal? {
            guard let run = run(HelperGitEnv.filterKeysQuery, cap: 65_536) else {
                return HelperRefusal(code: HelperRefusal.timedOut, detail: "the call ran out of time reading the filter config")
            }
            // As bytes (S10 fix round 2): never decoded before the names are compared.
            let keys = run.status == 1 ? [] : run.stdout.split(separator: 0, omittingEmptySubsequences: true).map { Array($0) }
            guard !run.timedOut, !run.cut, [0, 1].contains(run.status), let o = HelperGitEnv.filterOverrides(raw: keys) else {
                return HelperRefusal(code: HelperRefusal.gitFailed, detail: "the repository's filter config could not be read or switched off")
            }
            // Ruling S10-R4: a repository set up for Git LFS (`git lfs install --local`) refuses, whatever changed.
            if keys.contains(where: { $0.starts(with: Array("filter.lfs.".utf8)) }) {
                return HelperRefusal(code: HelperRefusal.lfsUnsupported, detail: HelperGitEnv.lfsMessage)
            }
            overrides = o
            filterConfig = (run.status, run.stdout)
            return nil
        }

        /// Ruling S10-R4: the refusal when one of `paths` (changed tracked paths) has `filter=lfs` (`check-attr`, which reads the
        /// attributes files and runs nothing). Such a file's checked-out bytes compare against its committed pointer (no filter
        /// runs here, and git-lfs set up globally is never seen), so it would always look modified. Nil when none is.
        /// The engine's `info/attributes` (`* -filter`) outranks every other attributes file, so `check-attr` runs against an
        /// empty stand-in git dir in the call dir with an empty index: only the checkout's own `.gitattributes` files count.
        func lfsRefusal(_ paths: [String]) -> HelperRefusal? {
            guard !paths.isEmpty else { return nil }
            let stdin = Data(paths.map { $0 + "\u{0}" }.joined().utf8)
            // The stand-in lives in the call dir: the engine's own place under the data home, made 0700 by the engine for
            // this call only, which no agent can write (every agent sandbox denies the data home; the helper's policy allows
            // only this call dir). So nothing an agent planted can be a part of this git dir.
            let attrDir = callDir + "/attr-git"
            var made = true
            for dir in ["", "/objects", "/refs"] where mkdir(attrDir + dir, 0o700) != 0 && errno != EEXIST { made = false }
            if made {
                // `false`: already made by an earlier check of this call (fine).
                do { _ = try EngineFiles.createNoFollow(Data("ref: refs/heads/main\n".utf8), under: URL(fileURLWithPath: attrDir), "HEAD") } catch {
                    made = false
                }
            }
            guard made else { return HelperRefusal(code: HelperRefusal.gitFailed, detail: "the attributes check's git dir could not be made") }
            let env = environment.merging(["GIT_DIR": attrDir, "GIT_INDEX_FILE": callDir + "/attr-index-empty"]) { _, new in new }
            guard let run = run(["check-attr", "-z", "--stdin", "filter"], stdin: stdin, cap: 4 << 20, environment: env),
                  !run.timedOut, !run.cut, run.status == 0 else {
                return HelperRefusal(code: HelperRefusal.gitFailed, detail: "git check-attr failed")
            }
            switch WorktreeOpSupport.lfsFiltered(run.stdout) {
            case .some(true): return HelperRefusal(code: HelperRefusal.lfsUnsupported, detail: HelperGitEnv.lfsMessage)
            case .some(false): return nil
            case .none: return HelperRefusal(code: HelperRefusal.gitFailed, detail: "git check-attr's answer could not be read")
            }
        }
    }

    /// The NUL-separated records of `data`, as UTF-8 text.
    static func records(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
    }

    /// `records`, or nil when one is not UTF-8 (S10 round 2 minors: a path is never re-encoded lossily before git is asked
    /// about it again; the op refuses instead).
    static func strictRecords(_ data: Data) -> [String]? {
        var out: [String] = []
        for record in data.split(separator: 0, omittingEmptySubsequences: true) {
            let text = String(decoding: record, as: UTF8.self)
            guard text.utf8.elementsEqual(record) else { return nil }
            out.append(text)
        }
        return out
    }

    /// Whether `check-attr -z … filter` output names `lfs` for any path: `<path> NUL filter NUL <value> NUL` triples, empty
    /// fields kept (an empty `filter=` value is a field). Nil when the output is not whole triples (never read as "none").
    static func lfsFiltered(_ output: Data) -> Bool? {
        var fields = output.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.last?.isEmpty == true else { return output.isEmpty ? false : nil }
        fields.removeLast()   // the empty piece after the final NUL
        guard fields.count % 3 == 0 else { return nil }
        return stride(from: 2, to: fields.count, by: 3).contains { fields[$0].elementsEqual("lfs".utf8) }
    }

    /// Writes `data` to a new file at `path` (exclusively, never through a link).
    static func write(_ data: Data, to path: String) -> Bool {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { Spawn.writeAll(fd, $0) } == 0
    }

    /// An out file: `data` written under `<call>/out/<name>` and listed.
    static func outFile(_ data: Data, name: String, callDir: String) -> HelperOutFile? {
        guard write(data, to: "\(callDir)/out/\(name)") else { return nil }
        return HelperOutFile(name: name, size: data.count, sha256: SHA256.hex(data))
    }
}

/// `worktreeDiff`'s caps (spec §6.4.4; `HelperLimits.WorktreeDiff` holds the pinned values), with C5b's patch options: files
/// over `patchSkipOver` bytes at either end keep their hunks out of the patch, and `context` is the patch's `-U<n>`.
public struct WorktreeDiffCaps: Codable, Sendable, Equatable {
    public var maxFiles: Int
    public var maxUntracked: Int
    public var maxPatchLines: Int
    public var maxOutputBytes: Int
    public var maxIndexBytes: Int
    /// The changed files' bytes summed (their sizes now), past which the diff is refused (C1a's `maxDiffBytes`).
    public var maxChangedBytes: Int
    public var patchSkipOver: Int?
    public var context: Int?

    public init(maxFiles: Int = HelperLimits.WorktreeDiff.maxFiles, maxUntracked: Int = HelperLimits.WorktreeDiff.maxUntracked,
                maxPatchLines: Int = HelperLimits.WorktreeDiff.maxPatchLines, maxOutputBytes: Int = HelperLimits.WorktreeDiff.maxOutputBytes,
                maxIndexBytes: Int = HelperLimits.WorktreeDiff.maxIndexBytes, maxChangedBytes: Int = HelperLimits.WorktreeDiff.maxChangedBytes,
                patchSkipOver: Int? = nil, context: Int? = nil) {
        self.maxFiles = maxFiles; self.maxUntracked = maxUntracked; self.maxPatchLines = maxPatchLines
        self.maxOutputBytes = maxOutputBytes; self.maxIndexBytes = maxIndexBytes; self.maxChangedBytes = maxChangedBytes
        self.patchSkipOver = patchSkipOver; self.context = context
    }

    static let keys: Set<String> = ["maxFiles", "maxUntracked", "maxPatchLines", "maxOutputBytes", "maxIndexBytes", "maxChangedBytes",
                                    "patchSkipOver", "context"]

    /// Why the caps may not run, or nil: none above its pinned maximum, none below 1 (the patch options 0 or more).
    public var problem: String? {
        let L = HelperLimits.WorktreeDiff.self
        let bounded = [(maxFiles, L.maxFiles), (maxUntracked, L.maxUntracked), (maxPatchLines, L.maxPatchLines),
                       (maxOutputBytes, L.maxOutputBytes), (maxIndexBytes, L.maxIndexBytes), (maxChangedBytes, L.maxChangedBytes)]
        guard bounded.allSatisfy({ (1...$0.1).contains($0.0) }) else { return "a cap is outside its pinned range" }
        if let patchSkipOver, patchSkipOver < 0 { return "patchSkipOver is negative" }
        if let context, !(0...50).contains(context) { return "context is outside 0…50" }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: Self.keys, type: "worktree diff caps")
        maxFiles = try c.decode(Int.self, forKey: HelperKey("maxFiles"))
        maxUntracked = try c.decode(Int.self, forKey: HelperKey("maxUntracked"))
        maxPatchLines = try c.decode(Int.self, forKey: HelperKey("maxPatchLines"))
        maxOutputBytes = try c.decode(Int.self, forKey: HelperKey("maxOutputBytes"))
        maxIndexBytes = try c.decode(Int.self, forKey: HelperKey("maxIndexBytes"))
        maxChangedBytes = try c.decode(Int.self, forKey: HelperKey("maxChangedBytes"))
        patchSkipOver = try c.decodeNil(forKey: HelperKey("patchSkipOver")) ? nil : c.decode(Int.self, forKey: HelperKey("patchSkipOver"))
        context = try c.decodeNil(forKey: HelperKey("context")) ? nil : c.decode(Int.self, forKey: HelperKey("context"))
        if let problem { throw HelperStrict.corrupt(decoder, problem) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(maxFiles, forKey: HelperKey("maxFiles")); try c.encode(maxUntracked, forKey: HelperKey("maxUntracked"))
        try c.encode(maxPatchLines, forKey: HelperKey("maxPatchLines")); try c.encode(maxOutputBytes, forKey: HelperKey("maxOutputBytes"))
        try c.encode(maxIndexBytes, forKey: HelperKey("maxIndexBytes")); try c.encode(maxChangedBytes, forKey: HelperKey("maxChangedBytes"))
        if let patchSkipOver { try c.encode(patchSkipOver, forKey: HelperKey("patchSkipOver")) } else { try c.encodeNil(forKey: HelperKey("patchSkipOver")) }
        if let context { try c.encode(context, forKey: HelperKey("context")) } else { try c.encodeNil(forKey: HelperKey("context")) }
    }
}

/// `worktreeDiff`'s args (spec §6.4.4): the repository's git common dir and the item worktree, both engine places (resolved),
/// the base commit (a full sha the engine verified) and the caps. The git is the envelope's (`HelperRequest.git`, S8 M5):
/// no args type names one.
public struct WorktreeDiffArgs: Codable, Sendable, Equatable {
    public let commonDir: String
    public let worktree: String
    public let base: String
    public let caps: WorktreeDiffCaps

    public init(commonDir: String, worktree: String, base: String, caps: WorktreeDiffCaps) {
        self.commonDir = commonDir; self.worktree = worktree; self.base = base; self.caps = caps
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["commonDir", "worktree", "base", "caps"], type: "worktreeDiff request")
        commonDir = try HelperStrict.string(c, "commonDir", max: HelperLimits.pathBytes)
        worktree = try HelperStrict.string(c, "worktree", max: HelperLimits.pathBytes)
        base = try HelperStrict.string(c, "base", max: 64)
        caps = try c.decode(WorktreeDiffCaps.self, forKey: HelperKey("caps"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(commonDir, forKey: HelperKey("commonDir")); try c.encode(worktree, forKey: HelperKey("worktree"))
        try c.encode(base, forKey: HelperKey("base")); try c.encode(caps, forKey: HelperKey("caps"))
    }
}

/// One changed path of a worktree diff: `status` is `A`, `M`, `D` or `T`; `added`/`removed` nil for a binary file; `bytes`
/// its size now (0 when deleted; a link's target length); `mtime` its modification time now (seconds since 1970, from
/// `lstat` in the helper; nil when deleted); `skipped` when its hunks were left out of the patch (`patchSkipOver`).
public struct ChangedPath: Codable, Sendable, Equatable {
    public let path: String
    public let status: String
    public let added: Int?
    public let removed: Int?
    public let bytes: Int
    public let mtime: Double?
    public let skipped: Bool

    public init(path: String, status: String, added: Int?, removed: Int?, bytes: Int, mtime: Double?, skipped: Bool = false) {
        self.path = path; self.status = status; self.added = added; self.removed = removed; self.bytes = bytes; self.mtime = mtime
        self.skipped = skipped
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["path", "status", "added", "removed", "bytes", "mtime", "skipped"], type: "changed path")
        path = try HelperStrict.string(c, "path", max: HelperLimits.WorktreeDiff.pathBytes)
        status = try HelperStrict.string(c, "status", max: 1)
        added = try c.decodeNil(forKey: HelperKey("added")) ? nil : c.decode(Int.self, forKey: HelperKey("added"))
        removed = try c.decodeNil(forKey: HelperKey("removed")) ? nil : c.decode(Int.self, forKey: HelperKey("removed"))
        bytes = try c.decode(Int.self, forKey: HelperKey("bytes"))
        mtime = try c.decodeNil(forKey: HelperKey("mtime")) ? nil : c.decode(Double.self, forKey: HelperKey("mtime"))
        skipped = try c.decode(Bool.self, forKey: HelperKey("skipped"))
        guard ["A", "M", "D", "T"].contains(status), !path.isEmpty, bytes >= 0, (added ?? 0) >= 0, (removed ?? 0) >= 0 else {
            throw HelperStrict.corrupt(decoder, "a changed path needs a path, a status of A, M, D or T and no negative count")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(path, forKey: HelperKey("path")); try c.encode(status, forKey: HelperKey("status"))
        if let added { try c.encode(added, forKey: HelperKey("added")) } else { try c.encodeNil(forKey: HelperKey("added")) }
        if let removed { try c.encode(removed, forKey: HelperKey("removed")) } else { try c.encodeNil(forKey: HelperKey("removed")) }
        try c.encode(bytes, forKey: HelperKey("bytes"))
        if let mtime { try c.encode(mtime, forKey: HelperKey("mtime")) } else { try c.encodeNil(forKey: HelperKey("mtime")) }
        try c.encode(skipped, forKey: HelperKey("skipped"))
    }
}

/// `worktreeDiff`'s result. The changed paths are the out file `filesFile` (a JSON array of `ChangedPath`, sorted by path
/// bytes; up to 2000 paths can be more than a response may carry), the patch the out file `patchFile` (none when it is
/// empty); `count` is how many paths `filesFile` lists; `truncated` when the patch was cut at `maxPatchLines`.
public struct WorktreeDiffResult: Codable, Sendable, Equatable {
    public let count: Int
    public let filesFile: HelperOutFile
    public let patchFile: HelperOutFile?
    public let truncated: Bool

    public init(count: Int, filesFile: HelperOutFile, patchFile: HelperOutFile?, truncated: Bool) {
        self.count = count; self.filesFile = filesFile; self.patchFile = patchFile; self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["count", "filesFile", "patchFile", "truncated"], type: "worktreeDiff result")
        count = try c.decode(Int.self, forKey: HelperKey("count"))
        filesFile = try c.decode(HelperOutFile.self, forKey: HelperKey("filesFile"))
        patchFile = try c.decodeNil(forKey: HelperKey("patchFile")) ? nil : c.decode(HelperOutFile.self, forKey: HelperKey("patchFile"))
        truncated = try c.decode(Bool.self, forKey: HelperKey("truncated"))
        guard (0...HelperLimits.WorktreeDiff.maxFiles).contains(count) else { throw HelperStrict.corrupt(decoder, "more changed paths than the cap") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(count, forKey: HelperKey("count")); try c.encode(filesFile, forKey: HelperKey("filesFile"))
        if let patchFile { try c.encode(patchFile, forKey: HelperKey("patchFile")) } else { try c.encodeNil(forKey: HelperKey("patchFile")) }
        try c.encode(truncated, forKey: HelperKey("truncated"))
    }
}

/// The `worktreeDiff` op (Plan S Task S10, spec §6.4.4 "How `worktreeDiff` works", measured design): the engine's git over
/// the item worktree, with a fresh index and the call's own object directory (`HelperGitEnv`):
/// 1. `read-tree <base>`;
/// 2. `update-index -q --refresh` (git hashes the worktree; the agent's index is never read);
/// 3. `ls-files -o --exclude-standard -z`, counted against `maxUntracked` and the output cap;
/// 4. `add --intent-to-add --all` (the index stays within `maxIndexBytes`);
/// 5. the changed paths (`diff --name-status`, `--numstat`), at most `maxFiles` of them, their sizes summed against
///    `maxChangedBytes`, each `lstat`ed for its size and time; then the patch (`diff -p`), cut at `maxPatchLines`.
/// Git does all ignore and attribute parsing; it may follow anything, but Seatbelt lets it read only the holder's reach.
/// Every git process gets what is left of one 9 s budget (the op's wall is 10 s).
public enum WorktreeDiffOp {
    /// The file the changed paths are written to, and the patch's.
    public static let filesName = "files.json"
    public static let patchName = "patch"
    /// The git budget of one call (the op's wall, `HelperLimits.forOp`, is 10 s).
    static let budget: Duration = .seconds(9)

    static func run(_ args: WorktreeDiffArgs, git: String, callDir: String,
                    runner: @escaping HelperGitRunner = WorktreeOpSupport.live) -> (HelperResult<WorktreeDiffResult>, [HelperOutFile]) {
        typealias S = WorktreeOpSupport
        if let problem = args.caps.problem { return S.refused(HelperRefusal.badRequest, problem) }
        guard S.isFullSha(args.base) else { return S.refused(HelperRefusal.badRequest, "the base is not a full commit id") }
        if let refusal = S.inPlace(commonDir: args.commonDir, tree: args.worktree) { return (.refused(refusal), []) }
        guard S.makeObjects(callDir: callDir) else { return S.refused(HelperRefusal.gitFailed, "the call's object directory could not be made") }
        let caps = args.caps
        let g = S.Git(git: git, environment: HelperGitEnv.make(commonDir: args.commonDir, workTree: args.worktree, callDir: callDir),
                      callDir: callDir, runner: runner, budget: budget)
        if let refusal = g.neutraliseFilters() { return (.refused(refusal), []) }
        func failed(_ step: String, _ run: HelperGitRun?) -> (HelperResult<WorktreeDiffResult>, [HelperOutFile]) {
            guard let run else { return S.refused(HelperRefusal.timedOut, "the diff ran out of time at \(step)") }
            if run.timedOut { return S.refused(HelperRefusal.timedOut, "the diff ran out of time at \(step)") }
            return S.refused(HelperRefusal.gitFailed, "git \(step) failed (\(run.status))")
        }
        func tooMany(_ files: Int, _ bytes: Int) -> (HelperResult<WorktreeDiffResult>, [HelperOutFile]) {
            S.refused(HelperRefusal.tooManyChanges, "\(files) \(bytes)")
        }
        // 1–2: the base into a fresh index, then the worktree's stat data.
        let read = g.run(["read-tree", "--end-of-options", args.base], cap: 4096)
        guard let read, read.status == 0, !read.timedOut else { return failed("read-tree", read) }
        let refresh = g.run(["update-index", "-q", "--refresh"], cap: caps.maxOutputBytes)
        guard let refresh, [0, 1].contains(refresh.status), !refresh.timedOut else { return failed("update-index", refresh) }
        // 3: what git lists untracked, counted before anything is added.
        let listed = g.run(["ls-files", "-o", "--exclude-standard", "-z"], cap: caps.maxOutputBytes)
        guard let untracked = listed, untracked.status == 0, !untracked.timedOut else { return failed("ls-files", listed) }
        let untrackedCount = untracked.stdout.reduce(0) { $1 == 0 ? $0 + 1 : $0 }
        if untracked.cut || untrackedCount > caps.maxUntracked { return tooMany(untrackedCount, untracked.stdout.count) }
        // 4: every untracked file as intent-to-add, so the diff shows it. A nested repository (listed as `dir/`) is never
        // added (git cannot hash one with no commit): it is listed as an added path of its own, `dir`, with no counts.
        var added: [String] = [], nested: [String] = []
        guard let untrackedPaths = S.strictRecords(untracked.stdout) else { return S.refused(HelperRefusal.gitFailed, "an untracked path's name is not UTF-8") }
        for path in untrackedPaths {
            if let dir = PathBytes.dropping(path, suffix: "/") { nested.append(dir) } else { added.append(path) }
        }
        if !added.isEmpty {
            let spec = Data(added.map { $0 + "\u{0}" }.joined().utf8)
            let add = g.run(["add", "--intent-to-add", "--pathspec-from-file=-", "--pathspec-file-nul"], stdin: spec, cap: caps.maxOutputBytes)
            guard let add, add.status == 0, !add.timedOut else { return failed("add", add) }
        }
        var indexInfo = stat()
        if lstat(callDir + "/index", &indexInfo) == 0, Int(indexInfo.st_size) > caps.maxIndexBytes { return tooMany(untrackedCount, Int(indexInfo.st_size)) }
        // 5: what changed against the base.
        let tail = ["--end-of-options", args.base, "--"]
        let named = g.run(["diff", "--name-status", "-z"] + HelperGitEnv.diffOptions + tail, cap: caps.maxOutputBytes)
        guard let names = named, names.status == 0, !names.timedOut else { return failed("diff --name-status", named) }
        guard let nameRecords = S.strictRecords(names.stdout) else { return S.refused(HelperRefusal.gitFailed, "a changed path's name is not UTF-8") }
        if names.cut || nameRecords.count / 2 > caps.maxFiles { return tooMany(nameRecords.count / 2, 0) }
        var statuses: [(path: String, status: String)] = []
        var i = 0
        while i + 1 < nameRecords.count {
            let status = String(nameRecords[i].prefix(1))
            statuses.append((nameRecords[i + 1], ["A", "M", "D", "T"].contains(status) ? status : "M"))
            i += 2
        }
        for path in nested where !statuses.contains(where: { $0.path == path }) { statuses.append((path, "A")) }
        if statuses.count > caps.maxFiles { return tooMany(statuses.count, 0) }
        // Ruling S10-R4: any diffed LFS file refuses the diff: a modified one would compare its content with its pointer, an
        // added one is not what git-lfs would commit, and a deleted one would show only its pointer as removed.
        if let refusal = g.lfsRefusal(statuses.map(\.path)) { return (.refused(refusal), []) }
        let counted = g.run(["diff", "--numstat", "-z"] + HelperGitEnv.diffOptions + tail, cap: caps.maxOutputBytes)
        guard let numstat = counted, numstat.status == 0, !numstat.timedOut else { return failed("diff --numstat", counted) }
        if numstat.cut { return tooMany(statuses.count, 0) }
        var counts: [String: (Int?, Int?)] = [:]
        for record in S.records(numstat.stdout) {
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            counts[String(fields[2])] = (Int(fields[0]), Int(fields[1]))
        }
        // Each changed path's size and time now (never following a link); their sum within the cap.
        var total = 0
        var now: [String: (bytes: Int, mtime: Double?)] = [:]
        for entry in statuses {
            var st = stat()
            guard entry.status != "D", lstat(args.worktree + "/" + entry.path, &st) == 0 else { now[entry.path] = (0, nil); continue }
            #if canImport(Darwin)
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
            #else
            let mtime = Double(st.st_mtim.tv_sec) + Double(st.st_mtim.tv_nsec) / 1e9
            #endif
            let bytes = (st.st_mode & S_IFMT) == S_IFDIR ? 0 : Int(st.st_size)
            total += bytes
            now[entry.path] = (bytes, mtime)
        }
        if total > caps.maxChangedBytes { return tooMany(statuses.count, total) }
        // C5b: files over `patchSkipOver` at either end keep their hunks out of the patch (the base's sizes from `ls-tree`).
        var skipping: Set<String> = []
        if let over = caps.patchSkipOver, !statuses.isEmpty {
            for entry in statuses where (now[entry.path]?.bytes ?? 0) > over { skipping.insert(entry.path) }
            let listedTree = g.run(["ls-tree", "-r", "-l", "-z", "--end-of-options", args.base], cap: caps.maxOutputBytes)
            guard let tree = listedTree, tree.status == 0, !tree.timedOut else { return failed("ls-tree", listedTree) }
            if tree.cut { return tooMany(statuses.count, total) }
            let changed = Set(statuses.map(\.path))
            for record in S.records(tree.stdout) {
                guard let tab = record.firstIndex(of: "\t") else { continue }
                let path = String(record[record.index(after: tab)...])
                let meta = record[..<tab].split(separator: " ", omittingEmptySubsequences: true)
                if changed.contains(path), meta.count == 4, let size = Int(meta[3]), size > over { skipping.insert(path) }
            }
        }
        var patchTail = tail
        var skipped = Set<String>()
        if !skipping.isEmpty {
            let kept = statuses.map(\.path).filter { !skipping.contains($0) }
            if kept.reduce(0, { $0 + $1.utf8.count + 1 }) <= HelperLimits.WorktreeDiff.maxPathspecBytes {
                skipped = skipping
                patchTail += kept
            }
        }
        var patchText = ""
        var truncated = false
        let keptCount = statuses.count - skipped.count
        if keptCount > 0 {
            let unified = caps.context.map { ["-U\($0)"] } ?? []
            let patched = g.run(["diff", "-p"] + unified + HelperGitEnv.diffOptions + patchTail, cap: caps.maxOutputBytes)
            guard let patch = patched, patch.status == 0, !patch.timedOut else { return failed("diff -p", patched) }
            if patch.cut { return tooMany(statuses.count, total) }
            let text = String(decoding: patch.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count > caps.maxPatchLines {
                patchText = lines.prefix(caps.maxPatchLines).joined(separator: "\n") + "\n"
                truncated = true
            } else {
                patchText = text
            }
        }
        let files = statuses.map { entry in
            ChangedPath(path: entry.path, status: entry.status, added: counts[entry.path]?.0, removed: counts[entry.path]?.1,
                        bytes: now[entry.path]?.bytes ?? 0, mtime: now[entry.path]?.mtime, skipped: skipped.contains(entry.path))
        }.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let listing: Data
        do { listing = try encoder.encode(files) } catch { return S.refused(HelperRefusal.gitFailed, "the changed paths could not be encoded") }
        guard let filesFile = S.outFile(listing, name: filesName, callDir: callDir) else {
            return S.refused(HelperRefusal.gitFailed, "the changed paths could not be written")
        }
        var out = [filesFile]
        var patchFile: HelperOutFile?
        if !patchText.isEmpty {
            guard let written = S.outFile(Data(patchText.utf8), name: patchName, callDir: callDir) else {
                return S.refused(HelperRefusal.gitFailed, "the patch could not be written")
            }
            patchFile = written
            out.append(written)
        }
        return (.ok(WorktreeDiffResult(count: files.count, filesFile: filesFile, patchFile: patchFile, truncated: truncated)), out)
    }
}
