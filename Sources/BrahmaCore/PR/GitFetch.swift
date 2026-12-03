import Foundation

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
    /// The fetch grew the repository past `GitFetch.maxGrowth` and was killed (the self-imposed size cap).
    case overCap(String)
}

/// The fetch child's environment (`GitCallEnvironment`): the hardened base plus config entries that switch off hooks, redirects
/// and submodule recursion, and fsck every object. Never the token (Ruling X8-17).
public enum GitFetchEnvironment {
    /// The `GIT_CONFIG_COUNT` entries, in order.
    public static let config: [(key: String, value: String)] = [
        ("core.hooksPath", "/dev/null"), ("http.followRedirects", "false"), ("fetch.recurseSubmodules", "false"),
        ("submodule.recurse", "false"), ("fetch.fsckObjects", "true"), ("transfer.fsckObjects", "true"),
    ]

    /// Every name the child's environment holds, exactly.
    public static let names: Set<String> = GitCallEnvironment.names(for: config)

    static func make(_ base: [String: String]) -> [String: String] { GitCallEnvironment.make(base, config: config) }
}

/// The fetch op (Ruling 2 and X8-17), the hardened fetch of `RepoImport` (`hardenedFetchFlags`, `hardenedFetchOptions`: fsck,
/// no tags, no `FETCH_HEAD`, no submodule recursion, no gc) by URL and refspec — no remote is ever configured — with
/// `GitCommand`'s forced `-c` flags (hooks off, attributes from the empty tree, every protocol but https off),
/// `http.followRedirects=false`, `GitFetchEnvironment`, an empty engine `HOME`, and `GitCredentialCall`'s one-shot fd-3 helper
/// for the token (never in argv, an environment, a file or a log). The refspec writes only the engine ref
/// `refs/brahma/remote/main`; nothing is checked out, so a fetched `.gitattributes` or `.gitmodules` is inert.
///
/// Bounds it sets itself (the live runner ignores `GitCommand.sizeWatch`): `timeout` (300 s, awake time), and a size watch on
/// the repository's `objects` (`maxGrowth`, the import's own 2 GB cap): past it the fetch is killed and nothing is advanced.
/// The commit cap (≤ `RemoteMain.maxCommits` new commits) is `RemoteMain`'s.
public struct GitFetch: Sendable {
    public static let timeout: Duration = .seconds(300)
    /// The most bytes one fetch may add to the repository: `RepoImport.maxBytes`, the limit an import is held to.
    public static let maxGrowth: Int64 = RepoImport.maxBytes
    public static let outputCap = 1 << 20
    public static let maxShownError = 300
    /// The engine ref the remote `main` is fetched into (`refs/brahma/` is the engine's namespace).
    public static let remoteRef = "refs/brahma/remote/main"
    static let revParseTimeout: Duration = .seconds(30)

    let runner: any GitPushRunning
    let tempRoot: URL
    /// Only `PATH` is taken from it (absolute entries). Test seam; the engine's own environment otherwise.
    var engineEnvironment: [String: String] = ProcessInfo.processInfo.environment
    /// Tests only: `http://127.0.0.1:<port>` standing in for `https://github.com` (see `GitPush.loopbackRemote`).
    var loopbackRemote: String? = nil
    /// Tests only: a smaller size cap.
    var maxGrowth: Int64 = GitFetch.maxGrowth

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
        let call = try GitCredentialCall(gitCommonDir: r.gitCommonDir, tempRoot: tempRoot, engineEnvironment: engineEnvironment,
                                         timeout: Self.timeout, prefix: "brahma-fetch")
        defer { call.close() }
        let args = try call.credentialFlags(loopback: loopbackRemote) + RepoImport.hardenedFetchFlags
            + ["-c", "http.followRedirects=false", "fetch"] + RepoImport.hardenedFetchOptions
            + [r.url, "+refs/heads/\(r.branch):\(Self.remoteRef)"]
        let fetch = try call.commandLine(args)
        guard let line = fetch.value else { return .refused(fetch.refusal ?? "refused") }
        // What the engine ref named before: put back when the fetch is over the cap.
        let before = try revParse(call)
        if case .failed(let why) = before { return .failed(why) }
        let watch = GitSizeWatch(directory: r.gitCommonDir.appending(path: "objects", directoryHint: .isDirectory), limit: maxGrowth)
        let result = try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment), credential: token,
                                    workingDirectory: call.callDir, timeout: Self.timeout, outputCap: Self.outputCap, sizeWatch: watch)
        let stderr = GitCredentialCall.shown(result.stderr, token: token, max: Self.maxShownError)
        if result.oversize {
            let restore = try call.commandLine(["update-ref"] + (before.value.map { [Self.remoteRef, $0] } ?? ["-d", Self.remoteRef]))
            if let restoreLine = restore.value {
                _ = try runner.run(args: restoreLine.args, env: GitFetchEnvironment.make(restoreLine.environment), credential: nil,
                                   workingDirectory: call.callDir, timeout: Self.revParseTimeout, outputCap: 4096)
            }
            return .overCap("the fetch of the remote main grew the repository past \(maxGrowth) bytes and was stopped")
        }
        if result.flooded { return .failed("git's output passed \(GitSizeWatch.maxOutputBytes) bytes and the fetch was stopped") }
        if result.timedOut { return .failed("git fetch timed out after \(Int(SafeGit.seconds(Self.timeout))) s") }
        guard result.status == 0 else { return .failed(stderr.isEmpty ? "git fetch failed (\(result.status))" : stderr) }

        // The tip, read back with no credential.
        guard case .known(let sha?) = try revParse(call) else { return .failed("the fetched remote main names no commit") }
        return .fetched(tip: sha)
    }

    /// What `remoteRef` names, read with no credential: `.known(nil)` when there is no such ref.
    enum RefRead: Equatable { case known(String?), failed(String)
        var value: String? { if case .known(let v) = self { return v }; return nil }
    }

    private func revParse(_ call: GitCredentialCall) throws -> RefRead {
        let read = try call.commandLine(["rev-parse", "--verify", "--quiet", "\(Self.remoteRef)^{commit}"])
        guard let line = read.value else { return .failed(read.refusal ?? "refused") }
        let out = try runner.run(args: line.args, env: GitFetchEnvironment.make(line.environment), credential: nil,
                                 workingDirectory: call.callDir, timeout: Self.revParseTimeout, outputCap: 4096)
        let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if out.timedOut { return .failed("reading \(Self.remoteRef) timed out") }
        if out.status == 0 { return RemoteCommit.isSHA(text) ? .known(text) : .failed("\(Self.remoteRef) names no commit") }
        // `--verify --quiet`: exit 1 and no output for a ref that does not exist.
        return out.status == 1 && text.isEmpty ? .known(nil) : .failed("\(Self.remoteRef) could not be read")
    }
}
