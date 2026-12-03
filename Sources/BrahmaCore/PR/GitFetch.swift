import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// One fetch of the remote `main` (the engine-side stand-in for S's `HelperOp.gitFetch`, Plan X8 Task 6): the company's GitHub
/// repository's default branch into the engine-only ref `refs/brahma/remote/main` of the engine-owned repository.
public struct GitFetchRequest: Equatable, Sendable {
    /// The repository's common git dir (the company workspace's `.git`).
    public var gitCommonDir: URL
    /// Exactly `https://github.com/<owner>/<repo>.git`, from the channel record (never from the repository's config).
    public var url: String
    /// The repository's default branch (`RepoInfo.defaultBranch`, read fresh).
    public var branch: String

    public init(gitCommonDir: URL, url: String, branch: String) {
        self.gitCommonDir = gitCommonDir; self.url = url; self.branch = branch
    }
}

/// What a fetch came to.
public enum GitFetchOutcome: Equatable, Sendable {
    /// `refs/brahma/remote/main` now names `tip`.
    case fetched(tip: String)
    /// Refused before git started (an argument, the repository's config).
    case refused(String)
    /// Git failed, timed out or flooded its output. Sanitized git output; nothing to trust in the ref.
    case failed(String)
    /// The fetch grew past `GitFetch.maxGrowth` and was killed (the self-imposed size cap); nothing of it was kept.
    case overCap(String)
    /// Refused before git started: the repository's objects are past `GitFetch.maxRepositoryBytes` (Ruling X8-39).
    case repositoryFull(String)
}

/// The fetch child's environment (`GitCallEnvironment`): the hardened base plus config entries that switch off hooks, redirects
/// and submodule recursion, and fsck every object. Never the token (Ruling X8-17).
public enum GitFetchEnvironment {
    /// The `GIT_CONFIG_COUNT` entries, in order.
    public static let config: [(key: String, value: String)] = [
        ("core.hooksPath", "/dev/null"), ("http.followRedirects", "false"), ("fetch.recurseSubmodules", "false"),
        ("submodule.recurse", "false"), ("fetch.fsckObjects", "true"), ("transfer.fsckObjects", "true"),
    ]

    /// Every name the child's environment may hold, exactly: the hardened base and, for the fetch itself (Ruling X8-39), the
    /// quarantine object directory with the store as its alternate (paths; no secret).
    public static let names: Set<String> = GitCallEnvironment.names(for: config).union(quarantineNames)
    public static let quarantineNames: Set<String> = ["GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES"]

    static func make(_ base: [String: String], quarantine: URL? = nil, objects: URL? = nil) -> [String: String] {
        var env = GitCallEnvironment.make(base, config: config)
        if let quarantine, let objects {
            env["GIT_OBJECT_DIRECTORY"] = quarantine.path
            env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = objects.path
        }
        return env
    }
}

/// The fetch op (Ruling 2 and X8-17), the hardened fetch of `RepoImport` (`hardenedFetchFlags`, `hardenedFetchOptions`: fsck,
/// no tags, no `FETCH_HEAD`, no submodule recursion, no gc) by URL and refspec — no remote is ever configured — with
/// `GitCommand`'s forced `-c` flags (hooks off, attributes from the empty tree, every protocol but https off),
/// `http.followRedirects=false`, `GitFetchEnvironment`, an empty engine `HOME`, and `GitCredentialCall`'s one-shot fd-3 helper
/// for the token (never in argv, an environment, a file or a log). The refspec writes only the engine ref
/// `refs/brahma/remote/main` (through `refs/brahma/remote/fetching`); nothing is checked out, so a fetched `.gitattributes` or
/// `.gitmodules` is inert. Ruling X8-39: the objects land in a per-fetch quarantine (`GIT_OBJECT_DIRECTORY`, the store as its
/// alternate, every pack kept as a pack) and move into the store only after the fetch succeeded within its caps; any failure
/// removes the quarantine and any temporary pack git left; past `maxRepositoryBytes` no fetch starts.
///
/// Bounds it sets itself (the live runner ignores `GitCommand.sizeWatch`): `timeout` (300 s, awake time), and a size watch on
/// the quarantine (`maxGrowth`, the import's own 2 GB cap): past it the fetch is killed and nothing is kept or advanced.
/// The commit cap (≤ `RemoteMain.maxCommits` new commits) is `RemoteMain`'s.
public struct GitFetch: Sendable {
    public static let timeout: Duration = .seconds(300)
    /// The most bytes one fetch may add to the repository: `RepoImport.maxBytes`, the limit an import is held to.
    public static let maxGrowth: Int64 = RepoImport.maxBytes
    public static let outputCap = 1 << 20
    public static let maxShownError = 300
    /// The engine ref the remote `main` is fetched into (`refs/brahma/` is the engine's namespace): it moves only after a fetch
    /// succeeded within its caps and its objects were kept.
    public static let remoteRef = "refs/brahma/remote/main"
    /// Where git writes the fetched tip first (its objects still in the quarantine).
    static let stagingRef = "refs/brahma/remote/fetching"
    /// Ruling X8-39: the per-fetch quarantine object directory under `objects/` (`GIT_OBJECT_DIRECTORY`, the store as its
    /// alternate), removed whatever happens.
    static let quarantinePrefix = "incoming-brahma-"
    /// Ruling X8-39: the most bytes of objects the engine's repository may hold before it fetches no more (the owner is told
    /// once, by `RemoteMain`): twice the import's cap, room for a repository that grew past its import.
    public static let maxRepositoryBytes: Int64 = 2 * RepoImport.maxBytes
    static let localTimeout: Duration = .seconds(60)

    let runner: any GitPushRunning
    let tempRoot: URL
    /// Only `PATH` is taken from it (absolute entries). Test seam; the engine's own environment otherwise.
    var engineEnvironment: [String: String] = ProcessInfo.processInfo.environment
    /// Tests only: `http://127.0.0.1:<port>` standing in for `https://github.com` (see `GitPush.loopbackRemote`).
    var loopbackRemote: String? = nil
    /// Tests only: a smaller size cap.
    var maxGrowth: Int64 = GitFetch.maxGrowth
    /// Tests only: a smaller absolute cap.
    var maxRepositoryBytes: Int64 = GitFetch.maxRepositoryBytes

    public init(runner: any GitPushRunning = LivePushRunner(), tempRoot: URL) {
        self.runner = runner; self.tempRoot = tempRoot
    }

    /// The argument checks: the repository the URL names, or why the request is refused. Nothing runs before this passes.
    public static func validate(_ r: GitFetchRequest) -> PRDecision<GitHubRepoRef> {
        guard PRBranch.isValidBranchName(r.branch), r.branch != "HEAD", r.branch.utf8.count <= 200 else {
            return .refused("the default branch must be one valid branch name")
        }
        guard let repo = GitHubRepoRef.parse(pushURL: r.url) else {
            return .refused("the fetch URL must be exactly https://github.com/<owner>/<repo>.git")
        }
        return .allowed(repo)
    }

    public func run(_ r: GitFetchRequest, token: TokenHandle) throws -> GitFetchOutcome {
        if let why = Self.validate(r).refusal { return .refused(why) }
        // Ruling X8-41: the store must be real directories all the way down before anything is written into it.
        if let why = Self.storeProblem(r.gitCommonDir) { return .refused(why) }
        let objects = r.gitCommonDir.appending(path: "objects", directoryHint: .isDirectory)
        // Ruling X8-39: past the absolute cap no fetch starts at all.
        if EngineFiles.treeBytes(objects, stopAbove: maxRepositoryBytes) > maxRepositoryBytes {
            return .repositoryFull("the engine's repository holds more than \(maxRepositoryBytes) bytes of objects; Brahma fetches no more")
        }
        let call = try GitCredentialCall(gitCommonDir: r.gitCommonDir, tempRoot: tempRoot, engineEnvironment: engineEnvironment,
                                         timeout: Self.timeout, prefix: "brahma-fetch")
        defer { call.close() }
        // Ruling X8-39: the objects arrive in a quarantine of their own, kept only once the fetch succeeded within its caps.
        let quarantineName = "\(Self.quarantinePrefix)\(UUID().uuidString)"
        let quarantine = objects.appending(path: quarantineName, directoryHint: .isDirectory)
        var kept = false
        defer { if !kept { Self.discard(quarantineName, gitCommonDir: r.gitCommonDir) } }
        do {
            try EngineFiles.directory(workspace: r.gitCommonDir, "objects/\(quarantineName)", mode: 0o700)
            try EngineFiles.directory(workspace: r.gitCommonDir, "objects/\(quarantineName)/pack", mode: 0o700)
        } catch let e as UnsafeEngineFile { return .refused("the engine's repository is not safe to fetch into: \(e.problem)") }

        let args = try call.credentialFlags(loopback: loopbackRemote) + RepoImport.hardenedFetchFlags
            + ["-c", "http.followRedirects=false", "-c", "fetch.unpackLimit=1", "-c", "transfer.unpackLimit=1", "fetch"]
            + RepoImport.hardenedFetchOptions + [r.url, "+refs/heads/\(r.branch):\(Self.stagingRef)"]
        let fetch = try call.commandLine(args)
        guard let line = fetch.value else { return .refused(fetch.refusal ?? "refused") }
        let watch = GitSizeWatch(directory: quarantine, limit: maxGrowth)
        let result = try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment, quarantine: quarantine, objects: objects),
                                    credential: token, workingDirectory: call.callDir, timeout: Self.timeout, outputCap: Self.outputCap,
                                    sizeWatch: watch)
        let stderr = GitCredentialCall.shown(result.stderr, token: token, max: Self.maxShownError)
        let failure: GitFetchOutcome?
        if result.oversize {
            failure = .overCap("the fetch of the remote main grew past \(maxGrowth) bytes and was stopped")
        } else if result.flooded {
            failure = .failed("git's output passed \(GitSizeWatch.maxOutputBytes) bytes and the fetch was stopped")
        } else if result.timedOut {
            failure = .failed("git fetch timed out after \(Int(SafeGit.seconds(Self.timeout))) s")
        } else if result.status != 0 {
            failure = .failed(stderr.isEmpty ? "git fetch failed (\(result.status))" : stderr)
        } else {
            failure = nil
        }
        if let failure {
            _ = try git(call, ["update-ref", "-d", Self.stagingRef])
            return failure
        }
        // Kept: the quarantine's packs move into the store, then the staging ref's tip becomes `remoteRef`.
        let tipRead = try git(call, ["rev-parse", "--verify", "--quiet", "\(Self.stagingRef)^{commit}"], quarantine: quarantine, objects: objects)
        let tip = tipRead.map { String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard tipRead?.status == 0, RemoteCommit.isSHA(tip) else {
            _ = try git(call, ["update-ref", "-d", Self.stagingRef])
            return .failed("the fetched remote main names no commit")
        }
        do { try Self.migrate(quarantineName, gitCommonDir: r.gitCommonDir) } catch let e as UnsafeEngineFile {
            _ = try git(call, ["update-ref", "-d", Self.stagingRef])
            return .refused("the engine's repository is not safe to fetch into: \(e.path) \(e.problem)")
        }
        kept = true
        Self.discard(quarantineName, gitCommonDir: r.gitCommonDir)
        guard let moved = try git(call, ["update-ref", Self.remoteRef, tip]), moved.status == 0 else {
            return .failed("\(Self.remoteRef) could not be updated")
        }
        _ = try git(call, ["update-ref", "-d", Self.stagingRef])
        return .fetched(tip: tip)
    }

    /// One local git call of the fetch (no credential, no network); nil when the repository's config is refused.
    private func git(_ call: GitCredentialCall, _ args: [String], quarantine: URL? = nil, objects: URL? = nil) throws -> GitPushProcessResult? {
        guard let line = try call.commandLine(args).value else { return nil }
        return try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment, quarantine: quarantine, objects: objects),
                              credential: nil, workingDirectory: call.callDir, timeout: Self.localTimeout, outputCap: 4096)
    }

    /// Ruling X8-41: why the store cannot be fetched into, or nil: `objects/`, `objects/pack`, `objects/info` and every
    /// two-hex loose-object directory must be a real directory (never a link git or a move would follow out of the repository).
    static func storeProblem(_ gitCommonDir: URL) -> String? {
        let objects = gitCommonDir.appending(path: "objects", directoryHint: .isDirectory)
        var st = stat()
        guard lstat(objects.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return "objects is not a real directory" }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: objects.path) } catch { return "objects cannot be listed" }
        for name in names where name == "pack" || name == "info" || (name.count == 2 && name.allSatisfy(\.isHexDigit)) {
            guard lstat(objects.appending(path: name).path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
                return "objects/\(name) is not a real directory"
            }
        }
        return nil
    }

    /// Moves the quarantine's objects into the store, by descriptor (Ruling X8-41): every directory on the way opened with
    /// `O_NOFOLLOW` (created with `mkdirat` when missing, `EngineFiles.openDirectory`), every regular file renamed with
    /// `renameatx_np(…, RENAME_EXCL)` — an object already there is the same object (content-addressed) and is left; anything
    /// that is not a real directory or file throws `UnsafeEngineFile`. Loose objects first, then each pack's `.pack` and `.rev`
    /// before its `.idx` (git finds a pack by its index, so it never sees an index without its pack).
    static func migrate(_ quarantineName: String, gitCommonDir: URL) throws {
        let fm = FileManager.default
        let source = "objects/\(quarantineName)"
        func move(from srcRelative: String, to dstRelative: String, names: [String]) throws {
            let src = try EngineFiles.openDirectory(workspace: gitCommonDir, srcRelative)
            defer { close(src) }
            let dst = try EngineFiles.openDirectory(workspace: gitCommonDir, dstRelative)
            defer { close(dst) }
            for name in names {
                var st = stat()
                guard fstatat(src, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG else {
                    throw UnsafeEngineFile(path: "\(srcRelative)/\(name)", problem: "is not a regular file")
                }
                if renameatx_np(src, name, dst, name, UInt32(RENAME_EXCL)) != 0 {
                    guard errno == EEXIST else {
                        throw UnsafeEngineFile(path: "\(dstRelative)/\(name)", problem: "cannot be moved in (\(String(cString: strerror(errno))))")
                    }
                }
            }
        }
        let quarantine = gitCommonDir.appending(path: source, directoryHint: .isDirectory)
        for dir in try fm.contentsOfDirectory(atPath: quarantine.path) where dir.count == 2 && dir.allSatisfy(\.isHexDigit) {
            try move(from: "\(source)/\(dir)", to: "objects/\(dir)",
                     names: try fm.contentsOfDirectory(atPath: quarantine.appending(path: dir).path))
        }
        let packs = try fm.contentsOfDirectory(atPath: quarantine.appending(path: "pack").path).filter { $0.hasPrefix("pack-") }
        for suffix in [".pack", ".rev", ".idx"] {
            try move(from: "\(source)/pack", to: "objects/pack", names: packs.filter { $0.hasSuffix(suffix) })
        }
    }

    /// Removes the quarantine, and (the backstop) any temporary pack, index or quarantine git or an earlier fetch left in the
    /// store; every removal walks from the repository without following a link.
    static func discard(_ quarantineName: String, gitCommonDir: URL) {
        let objects = gitCommonDir.appending(path: "objects", directoryHint: .isDirectory)
        GitCredentialCall.remove(objects.appending(path: quarantineName), under: gitCommonDir)
        guard storeProblem(gitCommonDir) == nil else { return }
        let fm = FileManager.default
        for (dir, prefixes) in [(objects, ["incoming-", quarantinePrefix]), (objects.appending(path: "pack"), ["tmp_pack_", "tmp_idx_", "tmp_rev_"])] {
            let names: [String]
            do { names = try fm.contentsOfDirectory(atPath: dir.path) } catch { continue }
            for name in names where prefixes.contains(where: name.hasPrefix) {
                GitCredentialCall.remove(dir.appending(path: name), under: gitCommonDir)
            }
        }
    }
}
