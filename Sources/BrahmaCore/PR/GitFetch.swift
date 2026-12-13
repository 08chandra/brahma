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
    /// The fetched tip; its objects are in the store, no shared ref names it yet (Ruling 42: `RemoteMain` moves `remoteRef`
    /// after judging).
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

    /// Every name the child's environment holds, exactly (Ruling 40: the quarantine is the temporary repository's own objects
    /// directory with the store in its `objects/info/alternates`, so no object-directory variable is needed).
    public static let names: Set<String> = GitCallEnvironment.names(for: config)

    static func make(_ base: [String: String]) -> [String: String] { GitCallEnvironment.make(base, config: config) }
}

/// The fetch op (Ruling 2 and X8-17), the hardened fetch of `RepoImport` (`hardenedFetchFlags`, `hardenedFetchOptions`: fsck,
/// no tags, no `FETCH_HEAD`, no submodule recursion, no gc) by URL and refspec — no remote is ever configured — with
/// `GitCommand`'s forced `-c` flags (hooks off, attributes from the empty tree, every protocol but https off),
/// `http.followRedirects=false`, `GitFetchEnvironment`, an empty engine `HOME`, and `GitCredentialCall`'s one-shot fd-3 helper
/// for the token (never in argv, an environment, a file or a log). Nothing is checked out, so a fetched `.gitattributes` or
/// `.gitmodules` is inert.
///
/// Where it writes (Rulings X8-39, 40): git fetches into a temporary bare repository of its own — `<git dir>/brahma-incoming-
/// <uuid>`, an engine-only place on the same volume (the git dir's root is not among any turn's writable paths:
/// `SandboxScope` grants `.git/objects`, `.git/worktrees/<key>` and the item's own refs, never `.git` itself), created through
/// `EngineFiles` and held open by descriptor — whose objects directory is the quarantine (the store its alternate, every pack
/// kept as a pack) and whose refs hold the fetched tip. Nothing of it reaches the repository's shared objects until the fetch
/// succeeded within its caps and the quarantine is verified to be the directory it made (same device and inode); then its
/// packs move into the store by descriptor. No shared ref moves here (Ruling 42): `RemoteMain` moves `refs/brahma/remote/main`
/// after judging. Any failure removes the temporary repository; past `maxRepositoryBytes` no fetch starts.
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
    /// The engine ref that names the judged remote `main` (`refs/brahma/` is the engine's namespace): `RemoteMain` moves it,
    /// compare-and-set, only after a fetch succeeded within its caps, its objects were kept, every new commit was judged and any
    /// mark written (Ruling 42). `GitFetch` itself never touches it.
    public static let remoteRef = "refs/brahma/remote/main"
    /// Where git writes the fetched tip, inside the temporary repository only (never the shared refs).
    static let stagingRef = "refs/brahma/remote/fetching"
    /// Ruling 40: the temporary bare repository of one fetch, `<git dir>/<prefix><uuid>`, removed whatever happens.
    static let quarantinePrefix = "brahma-incoming-"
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

    /// One fetch of one company at a time (the caller serializes: `RemoteMain` runs one per company).
    public func run(_ r: GitFetchRequest, token: TokenHandle) throws -> GitFetchOutcome {
        if let why = Self.validate(r).refusal { return .refused(why) }
        // Ruling X8-41: the store must be real directories all the way down before anything is written into it.
        if let why = Self.storeProblem(r.gitCommonDir) { return .refused(why) }
        let objects = r.gitCommonDir.appending(path: "objects", directoryHint: .isDirectory)
        // Ruling 40 (M2): the store's path goes into an alternates file, one path per line.
        guard !objects.path.contains("\n"), !objects.path.contains(":"), !objects.path.hasPrefix("\"") else {
            return .refused("the engine's repository path cannot be named as an alternate object store")
        }
        // Ruling X8-39: past the absolute cap no fetch starts at all (Ruling 40, M5: a directory that cannot be read is over it).
        guard let held = Self.objectsBytes(objects, stopAbove: maxRepositoryBytes), held <= maxRepositoryBytes else {
            return .repositoryFull("the engine's repository holds more than \(maxRepositoryBytes) bytes of objects; Brahma fetches no more")
        }
        // A temporary repository an earlier fetch left (a crash): this engine's own names only.
        Self.sweep(r.gitCommonDir)
        let call = try GitCredentialCall(gitCommonDir: r.gitCommonDir, tempRoot: tempRoot, engineEnvironment: engineEnvironment,
                                         timeout: Self.timeout, prefix: "brahma-fetch")
        defer { call.close() }
        // The repository's own config is checked by `GitCommand`'s allowlist (a remote, a URL rewrite, a helper, a proxy refuses
        // the repository) before anything is made or run: the fetch itself runs in the temporary repository, whose config is
        // the engine's, and the objects it keeps go into this store.
        if let why = try call.commandLine(["rev-parse", "--git-dir"]).refusal { return .refused(why) }
        // The temporary repository: engine-only, held by descriptor from its creation.
        let name = "\(Self.quarantinePrefix)\(UUID().uuidString)"
        let temp = r.gitCommonDir.appending(path: name, directoryHint: .isDirectory)
        let fd: Int32
        do {
            try EngineFiles.directory(workspace: r.gitCommonDir, name, mode: 0o700)
            fd = try EngineFiles.openDirectory(workspace: r.gitCommonDir, name)
        } catch let e as UnsafeEngineFile { return .refused("the engine's repository is not safe to fetch into: \(e.problem)") }
        defer { close(fd); Self.discard(name, gitCommonDir: r.gitCommonDir) }
        var made = stat()
        guard fstat(fd, &made) == 0 else { return .failed("the fetch's temporary repository cannot be read") }
        do {
            for dir in ["objects/pack", "objects/info", "refs/heads", "refs/tags"] {
                try EngineFiles.directory(workspace: r.gitCommonDir, "\(name)/\(dir)", mode: 0o700)
            }
            guard try EngineFiles.create(Data("ref: refs/heads/main\n".utf8), workspace: r.gitCommonDir, dir: name, name: "HEAD", mode: 0o600),
                  try EngineFiles.create(Data((objects.path + "\n").utf8), workspace: r.gitCommonDir, dir: "\(name)/objects/info",
                                         name: "alternates", mode: 0o600) else {
                return .failed("the fetch's temporary repository could not be made")
            }
        } catch let e as UnsafeEngineFile { return .refused("the engine's repository is not safe to fetch into: \(e.problem)") }

        let fetchCall = call.on(gitDir: temp)
        let args = try fetchCall.credentialFlags(loopback: loopbackRemote) + RepoImport.hardenedFetchFlags
            + ["-c", "http.followRedirects=false", "-c", "fetch.unpackLimit=1", "-c", "transfer.unpackLimit=1", "fetch"]
            + RepoImport.hardenedFetchOptions + [r.url, "+refs/heads/\(r.branch):\(Self.stagingRef)"]
        let fetch = try fetchCall.commandLine(args)
        guard let line = fetch.value else { return .refused(fetch.refusal ?? "refused") }
        let result = try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment), credential: token,
                                    workingDirectory: call.callDir, timeout: Self.timeout, outputCap: Self.outputCap,
                                    sizeWatch: GitSizeWatch(directory: temp, limit: maxGrowth))
        // Ruling 40: the temporary repository is still the directory made above, before anything is measured or kept.
        var now = stat()
        guard lstat(temp.path, &now) == 0, now.st_mode & S_IFMT == S_IFDIR, now.st_dev == made.st_dev, now.st_ino == made.st_ino else {
            return .refused("the fetch's temporary repository was replaced while git ran; nothing was kept")
        }
        let stderr = GitCredentialCall.shown(result.stderr, token: token, max: Self.maxShownError)
        let grown: Int64
        do { grown = try EngineFiles.treeBytes(temp, stopAbove: maxGrowth) } catch {
            return .failed("the fetch's temporary repository could not be measured (\(error)); nothing was kept")
        }
        if result.oversize || grown > maxGrowth {
            return .overCap("the fetch of the remote main grew past \(maxGrowth) bytes and was stopped")
        }
        if result.flooded { return .failed("git's output passed \(GitSizeWatch.maxOutputBytes) bytes and the fetch was stopped") }
        if result.timedOut { return .failed("git fetch timed out after \(Int(SafeGit.seconds(Self.timeout))) s") }
        guard result.status == 0 else { return .failed(stderr.isEmpty ? "git fetch failed (\(result.status))" : stderr) }

        // The fetched tip, from the temporary repository.
        let tipRead = try git(fetchCall, ["rev-parse", "--verify", "--quiet", "\(Self.stagingRef)^{commit}"])
        let tip = tipRead.map { String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard tipRead?.status == 0, RemoteCommit.isSHA(tip) else { return .failed("the fetched remote main names no commit") }
        // Kept: the packs move into the store. Ruling 42: no shared ref moves here — `RemoteMain` moves `remoteRef` (compare-and-
        // set) only after it judged every new commit and wrote any mark, so an item turn's `git log --all` never reaches
        // unjudged content; every hold leaves the ref where it was.
        do { try Self.migrate(name, gitCommonDir: r.gitCommonDir) } catch let e as UnsafeEngineFile {
            return .refused("the engine's repository is not safe to fetch into: \(e.path) \(e.problem)")
        }
        return .fetched(tip: tip)
    }

    /// One local git call of the fetch (no credential, no network); nil when the repository's config is refused.
    private func git(_ call: GitCredentialCall, _ args: [String]) throws -> GitPushProcessResult? {
        guard let line = try call.commandLine(args).value else { return nil }
        return try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment), credential: nil,
                              workingDirectory: call.callDir, timeout: Self.localTimeout, outputCap: 4096)
    }

    /// The bytes under `objects` (links not followed), or nil when a directory under it cannot be read (Ruling 40, M5: then it
    /// counts as over any cap). Stops counting past `stopAbove`.
    static func objectsBytes(_ objects: URL, stopAbove: Int64) -> Int64? {
        var total: Int64 = 0
        var pending = [objects.path]
        let fm = FileManager.default
        while let dir = pending.popLast() {
            let names: [String]
            do { names = try fm.contentsOfDirectory(atPath: dir) } catch { return nil }
            for name in names {
                let path = dir + "/" + name
                var st = stat()
                guard lstat(path, &st) == 0 else { return nil }
                if st.st_mode & S_IFMT == S_IFDIR { pending.append(path) } else { total += Int64(st.st_size) }
                if total > stopAbove { return total }
            }
        }
        return total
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
        let source = "\(quarantineName)/objects"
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

    /// Removes one fetch's temporary repository (and the temporary packs git left in it), walking from the git dir without
    /// following a link.
    static func discard(_ name: String, gitCommonDir: URL) {
        GitCredentialCall.remove(gitCommonDir.appending(path: name), under: gitCommonDir)
    }

    /// Ruling 40 (M1): removes the temporary repositories an earlier fetch of this engine's left (a crash) — its own names only,
    /// and only those older than `timeout` by their directory's modification time (fix round 1: a fetch of another company's
    /// repository sharing this git dir, or one this process still runs, is younger than that: no live fetch outlasts `timeout`).
    static func sweep(_ gitCommonDir: URL, now: Date = Date()) {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: gitCommonDir.path) } catch { return }
        for name in names where PathBytes.hasPrefix(name, quarantinePrefix) {
            var st = stat()
            guard lstat(gitCommonDir.appending(path: name).path, &st) == 0 else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            guard now.timeIntervalSince(modified) > SafeGit.seconds(timeout) else { continue }
            discard(name, gitCommonDir: gitCommonDir)
        }
    }
}
