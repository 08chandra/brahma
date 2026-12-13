import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `worktreeCommit`'s caps (Plan S Task S10b, spec §6.4.4): at most `maxPaths` changed paths, `maxChangedBytes` of changed
/// files' bytes, `maxRefusals` paths left out (more refuses the commit, as 3a's `maxUnsafeAdds`), a pack of `maxPackBytes`,
/// and `maxListingBytes` of any git listing.
public struct WorktreeCommitCaps: Codable, Sendable, Equatable {
    public var maxPaths: Int
    public var maxChangedBytes: Int
    public var maxRefusals: Int
    public var maxPackBytes: Int
    public var maxListingBytes: Int

    public init(maxPaths: Int = HelperLimits.WorktreeCommit.maxPaths, maxChangedBytes: Int = HelperLimits.WorktreeCommit.maxChangedBytes,
                maxRefusals: Int = HelperLimits.WorktreeCommit.maxRefusals, maxPackBytes: Int = HelperLimits.WorktreeCommit.maxPackBytes,
                maxListingBytes: Int = HelperLimits.WorktreeCommit.maxListingBytes) {
        self.maxPaths = maxPaths; self.maxChangedBytes = maxChangedBytes; self.maxRefusals = maxRefusals
        self.maxPackBytes = maxPackBytes; self.maxListingBytes = maxListingBytes
    }

    static let keys: Set<String> = ["maxPaths", "maxChangedBytes", "maxRefusals", "maxPackBytes", "maxListingBytes"]

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: Self.keys, type: "worktreeCommit caps")
        func int(_ k: String, _ most: Int) throws -> Int {
            let v = try c.decode(Int.self, forKey: HelperKey(k))
            guard (0...most).contains(v) else { throw HelperStrict.corrupt(decoder, "\(k) is outside 0...\(most)") }
            return v
        }
        let d = WorktreeCommitCaps()
        maxPaths = try int("maxPaths", d.maxPaths); maxChangedBytes = try int("maxChangedBytes", d.maxChangedBytes)
        maxRefusals = try int("maxRefusals", d.maxRefusals); maxPackBytes = try int("maxPackBytes", d.maxPackBytes)
        maxListingBytes = try int("maxListingBytes", d.maxListingBytes)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(maxPaths, forKey: HelperKey("maxPaths")); try c.encode(maxChangedBytes, forKey: HelperKey("maxChangedBytes"))
        try c.encode(maxRefusals, forKey: HelperKey("maxRefusals")); try c.encode(maxPackBytes, forKey: HelperKey("maxPackBytes"))
        try c.encode(maxListingBytes, forKey: HelperKey("maxListingBytes"))
    }
}

/// `worktreeCommit`'s args: the repository's git common dir and the checkout (engine places), the commit the work is stacked
/// on (`tip`, a full sha the engine read from its own ref), the message (the engine's), the spellings of the checkout's path
/// an absolute link target may start with (`roots`), and the caps. The git is the envelope's.
public struct WorktreeCommitArgs: Codable, Sendable, Equatable {
    public let commonDir: String
    public let worktree: String
    public let tip: String
    public let message: String
    public let roots: [String]
    public let caps: WorktreeCommitCaps

    public init(commonDir: String, worktree: String, tip: String, message: String, roots: [String], caps: WorktreeCommitCaps = WorktreeCommitCaps()) {
        self.commonDir = commonDir; self.worktree = worktree; self.tip = tip; self.message = message; self.roots = roots; self.caps = caps
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["commonDir", "worktree", "tip", "message", "roots", "caps"], type: "worktreeCommit request")
        commonDir = try HelperStrict.string(c, "commonDir", max: HelperLimits.pathBytes)
        worktree = try HelperStrict.string(c, "worktree", max: HelperLimits.pathBytes)
        tip = try HelperStrict.string(c, "tip", max: 64)
        message = try HelperStrict.string(c, "message", max: 65_536)
        roots = try c.decode([String].self, forKey: HelperKey("roots"))
        guard roots.count <= 8, roots.allSatisfy({ PathBytes.isAbsolute($0) && $0.utf8.count <= HelperLimits.pathBytes }) else {
            throw HelperStrict.corrupt(decoder, "roots are at most 8 absolute paths")
        }
        caps = try c.decode(WorktreeCommitCaps.self, forKey: HelperKey("caps"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(commonDir, forKey: HelperKey("commonDir")); try c.encode(worktree, forKey: HelperKey("worktree"))
        try c.encode(tip, forKey: HelperKey("tip")); try c.encode(message, forKey: HelperKey("message"))
        try c.encode(roots, forKey: HelperKey("roots")); try c.encode(caps, forKey: HelperKey("caps"))
    }
}

/// A path left out of the commit, and why (relative to the checkout).
public struct WorktreeCommitProblem: Codable, Sendable, Equatable {
    public let path: String
    public let problem: String

    public init(path: String, problem: String) { self.path = path; self.problem = problem }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["path", "problem"], type: "worktreeCommit problem")
        path = try HelperStrict.string(c, "path", max: HelperLimits.pathBytes)
        problem = try HelperStrict.string(c, "problem", max: 1024)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(path, forKey: HelperKey("path")); try c.encode(problem, forKey: HelperKey("problem"))
    }
}

/// `worktreeCommit`'s result: the commit and its tree (both "" when there was nothing to commit), the paths left out (at most
/// `WorktreeCommitOp.listedProblems`; `problemCount` is how many there were), and, for a commit, the out file
/// `commit.pack` (the commit and every object it brings that `tip` does not have).
public struct WorktreeCommitResult: Codable, Sendable, Equatable {
    public let commit: String
    public let tree: String
    public let problems: [WorktreeCommitProblem]
    public let problemCount: Int

    public var nothingToCommit: Bool { commit.isEmpty }

    public init(commit: String, tree: String, problems: [WorktreeCommitProblem], problemCount: Int) {
        self.commit = commit; self.tree = tree; self.problems = problems; self.problemCount = problemCount
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["commit", "tree", "problems", "problemCount"], type: "worktreeCommit result")
        commit = try HelperStrict.string(c, "commit", max: 64)
        tree = try HelperStrict.string(c, "tree", max: 64)
        problems = try c.decode([WorktreeCommitProblem].self, forKey: HelperKey("problems"))
        problemCount = try c.decode(Int.self, forKey: HelperKey("problemCount"))
        guard problems.count <= WorktreeCommitOp.listedProblems, problemCount >= problems.count else {
            throw HelperStrict.corrupt(decoder, "a worktreeCommit result lists at most \(WorktreeCommitOp.listedProblems) problems")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(commit, forKey: HelperKey("commit")); try c.encode(tree, forKey: HelperKey("tree"))
        try c.encode(problems, forKey: HelperKey("problems")); try c.encode(problemCount, forKey: HelperKey("problemCount"))
    }
}

/// The `worktreeCommit` op (Plan S Task S10b, spec §6.4.4 "How `worktreeCommit` works"): 3a's engine-fed staging, moved into
/// the helper, with a FRESH index and the call's own object directory (`HelperGitEnv`: the agent's index is never read,
/// nothing is written to the repository):
/// - `read-tree <tip>`, `update-index -q --refresh`, then the candidates: `ls-files --others --modified --deleted
///   --exclude-standard` (the engine's directories never, by folded name or by identity; a top-level `.git` refused);
/// - each reached through descriptors only (`EngineFiles.staged`) and judged as 3a judged it: a regular file passing
///   `copyProblem` (one link, this user's) is fed from its own descriptor; a link is stored when `linkProblem` is nil; a nested
///   repository is a gitlink of its `HEAD` (read through descriptors, nothing run in it); a gone path is a deletion; anything
///   else is left out and listed. More than `maxRefusals` refusals (counted before any blob is written) refuses the commit;
/// - the bytes go to `fast-import` (blobs into the call's objects), the entries to `update-index -z --index-info`;
/// - `write-tree`; the same tree as `tip`'s is "nothing to commit"; otherwise `commit-tree <tree> -p <tip>` (the message on
///   stdin, the engine's identity from `GitHardening.flags`) and `rev-list --objects <commit> --not <tip> | pack-objects` into
///   `out/commit.pack`.
/// The engine imports the pack with `index-pack --strict` and verifies the commit before it moves any ref.
public enum WorktreeCommitOp {
    public static let packName = "commit.pack"
    /// The most problems a result lists (the response stays far below `HelperLimits.responseBytes`).
    public static let listedProblems = 100
    static let budget: Duration = .seconds(55)
    /// The engine's own top-level directories (`GitWorkspace.excludedEntries`).
    static let engineNames: Set<String> = [foldedName(Array(".brahma".utf8)), foldedName(Array(".brahma-tmp".utf8))]
    /// Tests only: called after the candidates are listed, before any is opened (the in-process transport).
    nonisolated(unsafe) static var afterListing: (@Sendable (_ worktree: String) -> Void)?

    /// A top-level name as compared (3a S11.2): case-folded and composed, so `.BRAHMA` or a decomposed spelling is `.brahma`.
    static func foldedName(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self).folding(options: [.caseInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    static func run(_ args: WorktreeCommitArgs, git: String, callDir: String,
                    runner: @escaping HelperGitRunner = WorktreeOpSupport.live) -> (HelperResult<WorktreeCommitResult>, [HelperOutFile]) {
        typealias S = WorktreeOpSupport
        typealias Out = (HelperResult<WorktreeCommitResult>, [HelperOutFile])
        guard S.isFullSha(args.tip) else { return S.refused(HelperRefusal.badRequest, "the tip is not a full commit id") }
        guard !args.message.isEmpty, !args.message.utf8.contains(0) else { return S.refused(HelperRefusal.badRequest, "the message is empty or holds a NUL") }
        if let refusal = S.inPlace(commonDir: args.commonDir, tree: args.worktree) { return (.refused(refusal), []) }
        guard S.makeObjects(callDir: callDir) else { return S.refused(HelperRefusal.gitFailed, "the call's object directory could not be made") }
        let caps = args.caps
        let g = S.Git(git: git, environment: HelperGitEnv.make(commonDir: args.commonDir, workTree: args.worktree, callDir: callDir),
                      callDir: callDir, runner: runner, budget: budget)
        if let refusal = g.neutraliseFilters() { return (.refused(refusal), []) }
        func failed(_ step: String, _ run: HelperGitRun?) -> Out {
            guard let run, !run.timedOut else { return S.refused(HelperRefusal.timedOut, "the commit ran out of time at \(step)") }
            if run.cut { return S.refused(HelperRefusal.tooLarge, "git \(step) said more than the commit's caps allow") }
            return S.refused(HelperRefusal.gitFailed, "git \(step) failed (\(run.status))")
        }
        func ok(_ run: HelperGitRun?, _ statuses: Set<Int32> = [0]) -> Bool {
            guard let run else { return false }
            return statuses.contains(run.status) && !run.timedOut && !run.cut
        }
        let read = g.run(["read-tree", "--end-of-options", args.tip], cap: 4096)
        guard ok(read) else { return failed("read-tree", read) }
        let refresh = g.run(["update-index", "-q", "--refresh"], cap: caps.maxListingBytes)
        guard ok(refresh, [0, 1]) else { return failed("update-index --refresh", refresh) }
        let listing = g.run(["ls-files", "-z", "--others", "--modified", "--deleted", "--exclude-standard"], cap: caps.maxListingBytes)
        guard ok(listing) else { return failed("ls-files", listing) }
        // The tracked gitlinks (3a NB2): a nested repository whose HEAD moved lists as `sub` and is updated, never deleted.
        let indexed = g.run(["ls-files", "-s", "-z"], cap: caps.maxListingBytes)
        guard let indexed, ok(indexed) else { return failed("ls-files -s", indexed) }
        var recordedGitlinks: [Data: String] = [:]
        for entry in indexed.stdout.split(separator: 0, omittingEmptySubsequences: true) where entry.starts(with: Data("160000 ".utf8)) {
            guard let tab = entry.firstIndex(of: UInt8(ascii: "\t")) else { continue }
            let fields = String(decoding: entry[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3 else { continue }
            recordedGitlinks[Data(entry[entry.index(after: tab)...])] = String(fields[1])
        }
        afterListing?(args.worktree)

        let top: EngineFiles.OpenDirectory
        do { top = try EngineFiles.openWalked(workspace: URL(fileURLWithPath: args.worktree, isDirectory: true), "") } catch {
            return S.refused(HelperRefusal.notInPlace, "the worktree cannot be opened: \(HelperStrict.oneLine("\(error)"))")
        }
        let roots = Set(args.roots + [top.real, args.worktree])
        let engineIdentities = [".brahma", ".brahma-tmp"].compactMap { EngineFiles.identity(in: top, name: Array($0.utf8)) }
        struct Candidate { var bytes: [UInt8]; var parts: [[UInt8]]; var isDirectory: Bool; var shown: String }
        var candidates: [Candidate] = []
        var problems: [WorktreeCommitProblem] = []
        var seen = Set<Data>()
        for raw in (listing?.stdout ?? Data()).split(separator: 0, omittingEmptySubsequences: true) where seen.insert(Data(raw)).inserted {
            let isDirectory = raw.last == UInt8(ascii: "/")
            let bytes = Array(isDirectory ? raw.dropLast() : raw[...])
            let parts = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true).map(Array.init)
            guard let first = parts.first else { continue }
            if engineNames.contains(foldedName(first)) { continue }
            if let identity = EngineFiles.identity(in: top, name: first), engineIdentities.contains(where: { $0 == identity }) { continue }
            let shown = String(decoding: bytes, as: UTF8.self)
            if foldedName(first) == ".git" {
                problems.append(WorktreeCommitProblem(path: shown, problem: "has a reserved name; left out of the commit"))
                continue
            }
            candidates.append(Candidate(bytes: bytes, parts: parts, isDirectory: isDirectory, shown: shown))
        }
        guard candidates.count <= caps.maxPaths else {
            return S.refused(HelperRefusal.tooManyChanges, "more than \(caps.maxPaths) changed paths")
        }

        enum Verdict {
            case remove
            case file(fd: Int32, size: Int64, executable: Bool)
            case link(target: [UInt8])
            case gitlink(id: String)
            case keptGitlink(id: String, problem: WorktreeCommitProblem)
            case refuse(WorktreeCommitProblem)
        }
        func refusal(_ shown: String, _ problem: String) -> Verdict {
            .refuse(WorktreeCommitProblem(path: shown, problem: "\(problem); left out of the commit"))
        }
        func gitlinkVerdict(_ c: Candidate, recorded: String?) -> Verdict {
            do { return .gitlink(id: try gitlinkHead(top, c.parts, shown: c.shown)) } catch {
                let why = (error as? UnsafeEngineFile)?.problem ?? "\(error)"
                if let recorded {
                    return .keptGitlink(id: recorded, problem: WorktreeCommitProblem(
                        path: c.shown, problem: "is a nested repository whose HEAD cannot be read (\(why)); its recorded commit is kept"))
                }
                return refusal(c.shown, "is a nested repository whose HEAD cannot be read: \(why)")
            }
        }
        func verdict(_ c: Candidate) -> Verdict {
            if c.isDirectory { return gitlinkVerdict(c, recorded: nil) }   // a new nested repository lists as `dir/`
            switch EngineFiles.staged(in: top, relative: c.parts, shown: c.shown) {
            case .missing, .unreachable: return .remove                     // gone, or its way blocked (3a NB4)
            case .directory:
                let recorded = recordedGitlinks[Data(c.bytes)]
                if recorded != nil || EngineFiles.wayKind(in: top, relative: c.parts + [Array(".git".utf8)]) == .real {
                    return gitlinkVerdict(c, recorded: recorded)
                }
                return .remove                                               // a directory in its place; its files list on their own
            case .file(let fd, let size, let executable): return .file(fd: fd, size: size, executable: executable)
            case .link(let target):
                if let problem = linkProblem(target: target, from: c.parts.dropLast(), top: top, roots: roots) {
                    return refusal(c.shown, "is a symbolic link that \(problem)")
                }
                return .link(target: target)
            case .refused(let problem): return refusal(c.shown, problem.problem)
            }
        }
        func result(commit: String, tree: String) -> WorktreeCommitResult {
            WorktreeCommitResult(commit: commit, tree: tree, problems: Array(problems.prefix(listedProblems)), problemCount: problems.count)
        }
        func tooManyRefusals() -> Out {
            S.refused(HelperRefusal.tooManyChanges, "more than \(caps.maxRefusals) files that cannot be committed safely: "
                      + problems.prefix(5).map { "\($0.path) \($0.problem)" }.joined(separator: "; "))
        }

        // The refusal count first, before any blob is written (3a fix round 7); each candidate is judged again when fed.
        var counted = problems.count
        for c in candidates where counted <= caps.maxRefusals {
            switch verdict(c) {
            case .file(let fd, _, _): close(fd)
            case .refuse, .keptGitlink: counted += 1
            case .remove, .link, .gitlink: break
            }
        }
        if counted > caps.maxRefusals {
            for c in candidates where problems.count <= listedProblems {
                switch verdict(c) {
                case .file(let fd, _, _): close(fd)
                case .refuse(let p), .keptGitlink(_, let p): problems.append(p)
                case .remove, .link, .gitlink: break
                }
            }
            return tooManyRefusals()
        }

        // The feed: one file at a time (opened, checked, read, closed), into one fast-import stream.
        struct Entry { var mode: String; var mark: Int?; var id: String?; var path: [UInt8] }
        var entries: [Entry] = []
        var stream = Data()
        var marks = 0
        var changedBytes = 0
        func blob(_ bytes: Data) -> Int {
            marks += 1
            stream.append(contentsOf: "blob\nmark :\(marks)\ndata \(bytes.count)\n".utf8)
            stream.append(bytes)
            stream.append(0x0A)
            return marks
        }
        for c in candidates {
            switch verdict(c) {
            case .remove: entries.append(Entry(mode: "0", path: c.bytes))
            case .gitlink(let id): entries.append(Entry(mode: "160000", id: id, path: c.bytes))
            case .keptGitlink(let id, let problem):
                entries.append(Entry(mode: "160000", id: id, path: c.bytes))
                problems.append(problem)
            case .file(let fd, let size, let executable):
                defer { close(fd) }
                changedBytes += Int(size)
                guard changedBytes <= caps.maxChangedBytes else {
                    return S.refused(HelperRefusal.tooManyChanges, "the changed files hold more than \(caps.maxChangedBytes) bytes")
                }
                guard let bytes = readExactly(fd, Int(size)) else {
                    return S.refused(HelperRefusal.gitFailed, "\(HelperStrict.oneLine(c.shown, max: 200)) changed while it was being committed")
                }
                entries.append(Entry(mode: executable ? "100755" : "100644", mark: blob(bytes), path: c.bytes))
            case .link(let target): entries.append(Entry(mode: "120000", mark: blob(Data(target)), path: c.bytes))
            case .refuse(let problem): problems.append(problem)
            }
        }
        guard problems.count <= caps.maxRefusals else { return tooManyRefusals() }

        var ids: [Int: String] = [:]
        if marks > 0 {
            stream.append(contentsOf: "done\n".utf8)
            let marksPath = callDir + "/marks"
            let imported = g.run(["fast-import", "--quiet", "--done", "--export-marks=\(marksPath)"], stdin: stream, cap: 65_536)
            guard ok(imported) else { return failed("fast-import", imported) }
            guard let exported = EngineFiles.readNoFollow(URL(fileURLWithPath: marksPath), under: URL(fileURLWithPath: callDir, isDirectory: true),
                                                          limit: caps.maxListingBytes) else {
                return S.refused(HelperRefusal.gitFailed, "the marks file cannot be read")
            }
            for line in String(decoding: exported, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(separator: " ")
                guard fields.count == 2, fields[0].hasPrefix(":"), let mark = Int(fields[0].dropFirst()), S.isFullSha(String(fields[1])) else { continue }
                ids[mark] = String(fields[1])
            }
            guard ids.count == marks else { return S.refused(HelperRefusal.gitFailed, "\(marks - ids.count) blobs were not written") }
        }
        if !entries.isEmpty {
            let zeroLength = ids.values.first?.count ?? entries.compactMap(\.id).first?.count ?? args.tip.count
            let zero = String(repeating: "0", count: zeroLength)
            var info = Data()
            for entry in entries {
                guard let first = entry.path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true).first,
                      !engineNames.contains(foldedName(Array(first))), foldedName(Array(first)) != ".git" else {
                    return S.refused(HelperRefusal.gitFailed, "an index entry names a reserved directory")
                }
                let id = entry.mode == "0" ? zero : (entry.id ?? entry.mark.flatMap { ids[$0] } ?? zero)
                info.append(contentsOf: "\(entry.mode) \(id)\t".utf8)
                info.append(contentsOf: entry.path)
                info.append(0)
            }
            let updated = g.run(["update-index", "-z", "--index-info"], stdin: info, cap: 65_536)
            guard ok(updated) else { return failed("update-index --index-info", updated) }
        }
        let written = g.run(["write-tree"], cap: 4096)
        guard let written, ok(written) else { return failed("write-tree", written) }
        let tree = String(decoding: written.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let tipTree = g.run(["rev-parse", "--verify", "--end-of-options", "\(args.tip)^{tree}"], cap: 4096)
        guard let tipTree, ok(tipTree) else { return failed("rev-parse", tipTree) }
        guard S.isFullSha(tree) else { return S.refused(HelperRefusal.gitFailed, "write-tree gave no tree id") }
        if tree == String(decoding: tipTree.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
            return (.ok(result(commit: "", tree: "")), [])
        }
        let message = args.message.hasSuffix("\n") ? args.message : args.message + "\n"
        let made = g.run(["commit-tree", tree, "-p", args.tip], stdin: Data(message.utf8), cap: 4096)
        guard let made, ok(made) else { return failed("commit-tree", made) }
        let commit = String(decoding: made.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard S.isFullSha(commit) else { return S.refused(HelperRefusal.gitFailed, "commit-tree gave no commit id") }
        let objects = g.run(["rev-list", "--objects", commit, "--not", args.tip], cap: caps.maxListingBytes)
        guard let objects, ok(objects) else { return failed("rev-list", objects) }
        let pack = g.run(["pack-objects", "--stdout", "-q"], stdin: objects.stdout, cap: caps.maxPackBytes)
        guard let pack, ok(pack) else { return failed("pack-objects", pack) }
        guard let file = S.outFile(pack.stdout, name: packName, callDir: callDir) else {
            return S.refused(HelperRefusal.gitFailed, "the pack could not be written")
        }
        return (.ok(result(commit: commit, tree: tree)), [file])
    }

    /// Exactly `count` bytes from `fd` (nil when it ends sooner or holds more: the file changed while it was read).
    static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        let failed = data.withUnsafeMutableBytes { buffer -> Bool in
            while got < count {
                let n = read(fd, buffer.baseAddress! + got, count - got)
                if n < 0 { if errno == EINTR { continue }; return true }
                if n == 0 { return true }
                got += n
            }
            return false
        }
        guard !failed else { return nil }
        var extra: UInt8 = 0
        return read(fd, &extra, 1) == 0 ? data : nil
    }

    /// Why a symbolic link at `from` (its directory parts) with `target` is not stored, or nil when it is (3a S11.1 / NB3): no
    /// empty target, no NUL, no `..` part; an absolute target, `.` parts dropped, must be one of `roots` or under one; every
    /// directory the target passes through inside the checkout must be a real directory, never a link.
    static func linkProblem(target: [UInt8], from: ArraySlice<[UInt8]>, top: EngineFiles.OpenDirectory, roots: Set<String>) -> String? {
        guard !target.isEmpty, !target.contains(0) else { return "has an empty or odd target" }
        let parts = target.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true).filter { $0 != [0x2e] }.map(Array.init)
        if parts.contains([0x2e, 0x2e]) { return "has a `..` part in its target" }
        var way: [[UInt8]]
        if target.first == UInt8(ascii: "/") {
            guard String(bytes: target, encoding: .utf8) != nil else { return "has a target that is not UTF-8" }
            let normalized = "/" + parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
            // By bytes: the part of `normalized` below the first root it is or lies under (`root + "/"` as before).
            func below(_ root: String) -> String? { PathBytes.equal(normalized, root) ? "" : PathBytes.dropping(normalized, prefix: root + "/") }
            guard let rest = roots.lazy.compactMap(below).first else { return "points outside the checkout" }
            way = PathBytes.byteComponents(rest)
        } else {
            if parts.isEmpty { return nil }
            way = Array(from) + parts
        }
        guard !way.isEmpty else { return nil }
        way.removeLast()
        return EngineFiles.wayKind(in: top, relative: way) == .blocked ? "passes through a symbolic link" : nil
    }

    /// The commit a nested repository's `HEAD` names, read through descriptors (`.git/HEAD`, the loose ref, else
    /// `packed-refs`); nothing runs in it. Throws `UnsafeEngineFile` when it cannot be read or resolved.
    static func gitlinkHead(_ top: EngineFiles.OpenDirectory, _ parts: [[UInt8]], shown: String) throws -> String {
        let gitParts = parts + [Array(".git".utf8)]
        func read(_ more: [String], _ what: String) throws -> String {
            let path = gitParts + more.map { Array($0.utf8) }
            guard let data = try EngineFiles.readStaged(in: top, relative: path, limit: 1 << 20, shown: "\(shown)/.git/\(more.joined(separator: "/"))") else {
                throw UnsafeEngineFile(path: shown, problem: "\(what) is missing")
            }
            return String(decoding: data, as: UTF8.self)
        }
        func commit(_ text: String) -> String? {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.count == 40 || t.count == 64) && t.allSatisfy(\.isHexDigit) ? t : nil
        }
        let head = try read(["HEAD"], "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = commit(head) { return id }
        guard let ref = PathBytes.dropping(head, prefix: "ref: ") else {
            throw UnsafeEngineFile(path: shown, problem: "HEAD is neither a commit nor a ref")
        }
        let refParts = PathBytes.components(ref)
        guard !refParts.isEmpty, refParts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              ref.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "/_.-".unicodeScalars.contains($0) }) else {
            throw UnsafeEngineFile(path: shown, problem: "HEAD names an odd ref")
        }
        func maybe(_ more: [String], _ what: String) -> String? {
            do { return try read(more, what) } catch { return nil }
        }
        if let loose = maybe(refParts, ref), let id = commit(loose) { return id }
        if let packed = maybe(["packed-refs"], "packed-refs") {
            for line in packed.split(separator: "\n") {
                if let sha = PathBytes.dropping(line, suffix: " " + ref), let id = commit(sha) { return id }
            }
        }
        throw UnsafeEngineFile(path: shown, problem: "\(ref) cannot be resolved")
    }
}
