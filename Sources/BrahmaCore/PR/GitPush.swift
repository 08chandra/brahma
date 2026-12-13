import Foundation

/// One push (the engine-side stand-in for S's `HelperOp.gitPush`, Ruling 2): the verified commit of the engine-owned repository
/// to one `brahma/` branch of one GitHub repository.
public struct GitPushRequest: Equatable, Sendable {
    /// The repository's common git dir (the company workspace's `.git`).
    public var gitCommonDir: URL
    /// 40 lowercase hex.
    public var sha: String
    /// `refs/heads/brahma/...`.
    public var ref: String
    /// Exactly `https://github.com/<owner>/<repo>.git`, from the channel record (never from the repository's config).
    public var url: String
    /// Ruling X8-31′: a resubmit to the engine's own PR branch replaces the commit Brahma last pushed and recorded there, and
    /// only that one: `--force-with-lease=<ref>:<lease>` (40 hex). GitHub refuses it (`[rejected] (stale info)`) when anyone
    /// else pushed to the branch since — their commits are never overwritten. Nil (a first push, or any branch Brahma did not
    /// open a PR on): a plain push, never forced. No other force exists: no bare `--force`, no `+` refspec.
    public var lease: String?

    public init(gitCommonDir: URL, sha: String, ref: String, url: String, lease: String? = nil) {
        self.gitCommonDir = gitCommonDir; self.sha = sha; self.ref = ref; self.url = url; self.lease = lease
    }

    /// `--force-with-lease=<ref>:<lease>`, the one force the engine ever sends.
    var leaseArgument: String? { lease.map { "--force-with-lease=\(ref):\($0)" } }
}

/// What a push came to.
public enum GitPushOutcome: Equatable, Sendable {
    /// GitHub took it: the branch's head is `remoteHead` (the pushed commit).
    case pushed(remoteHead: String)
    /// Refused before git started (an argument, the repository's config, a commit it does not have).
    case refused(String)
    /// GitHub refused the ref (Ruling X8-36: the `--porcelain` flag `!`, structured): the branch moved (non-fast-forward, a
    /// lease found stale — `staleLease`), a protection or a hook declined. `summary` is git's word for it. Nothing changed
    /// upstream, and another try with the same commit fails the same way.
    case rejected(summary: String, staleLease: Bool)
    /// GitHub turned the push's credential down (Ruling X8-36): git told the one-shot helper to erase the token it gave (its
    /// `credential_reject` on a 401, `GitCredentialCall.credentialRejected`), or reported the status itself
    /// (`credentialStatusMarkers`). Another try with the same token fails the same way. Sanitized git output.
    case credentialRefused(String)
    /// Git failed otherwise (exit status, output): nothing changed upstream. Sanitized git output.
    case failed(String)
    /// It may or may not have reached GitHub (a timeout, a connection lost after sending): reconciled by reading the branch,
    /// never retried blind.
    case unknown(String)
}

/// What one git process did.
public struct GitPushProcessResult: Equatable, Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool
    /// The size watch stopped it: the watched directory grew past its limit (`GitSizeWatch`).
    public var oversize: Bool
    /// The size watch stopped it: git's captured output passed `GitSizeWatch.maxOutputBytes`.
    public var flooded: Bool

    public init(status: Int32, stdout: Data, stderr: Data, timedOut: Bool, oversize: Bool = false, flooded: Bool = false) {
        self.status = status; self.stdout = stdout; self.stderr = stderr; self.timedOut = timedOut
        self.oversize = oversize; self.flooded = flooded
    }
}

/// A bound a git call sets on itself (the live runner does not honour `GitCommand.sizeWatch`): while git runs, the bytes under
/// `directory` (links not followed) may grow by at most `limit` over what was there when it started, and its captured output may
/// reach `maxOutputBytes`; past either the runner kills git's process group.
public struct GitSizeWatch: Equatable, Sendable {
    public var directory: URL
    public var limit: Int64
    public static let maxOutputBytes: Int64 = 1 << 20
    public static let interval: Duration = .milliseconds(250)

    public init(directory: URL, limit: Int64) { self.directory = directory; self.limit = limit }
}

/// The seam between `GitPush` and a git process: `args` (after `git`) and `env` exactly as `GitCommand.commandLine` built them
/// plus `GitPushEnvironment`; `credential`, when given, reaches the child only as the read end of a pipe at descriptor 3
/// (`LivePushRunner`), never in argv or the environment. A test fake records the call.
///
/// `GitProcessRunning` has no way to hand a child a descriptor, hence this sibling protocol; the command line still comes from
/// `GitCommand.commandLine()` and nothing in `GitCommand` changed.
public protocol GitPushRunning: Sendable {
    func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
             outputCap: Int) throws -> GitPushProcessResult
    /// As `run`, bounded by `sizeWatch` (the remote `main` fetch, `GitFetch`).
    func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
             outputCap: Int, sizeWatch: GitSizeWatch?) throws -> GitPushProcessResult
}

extension GitPushRunning {
    /// A runner that cannot watch size refuses a call that asks it to (fail closed); without a watch it is `run`.
    public func run(args: [String], env: [String: String], credential: TokenHandle?, workingDirectory: URL, timeout: Duration,
                    outputCap: Int, sizeWatch: GitSizeWatch?) throws -> GitPushProcessResult {
        guard sizeWatch == nil else {
            throw GitError.failed(command: "git", status: -1, stderr: "this git runner cannot bound the size of what git writes")
        }
        return try run(args: args, env: env, credential: credential, workingDirectory: workingDirectory, timeout: timeout, outputCap: outputCap)
    }
}

/// The push child's environment (`GitCallEnvironment`): the hardened base plus config entries that switch off hooks, redirects
/// and submodule pushes. Never the token (Ruling X8-17).
public enum GitPushEnvironment {
    /// The `GIT_CONFIG_COUNT` entries, in order.
    public static let config: [(key: String, value: String)] = [
        ("core.hooksPath", "/dev/null"), ("http.followRedirects", "false"), ("push.recurseSubmodules", "no"),
    ]

    /// Every name the child's environment holds, exactly.
    public static let names: Set<String> = GitCallEnvironment.names(for: config)

    /// `commandLine`'s environment with the config entries added; any name outside `names` is dropped.
    static func make(_ base: [String: String]) -> [String: String] { GitCallEnvironment.make(base, config: config) }
}

/// The push op (Ruling 2 and X8-17). `run` checks every argument, refuses a repository whose config names a remote, a URL
/// rewrite, a helper or any program (`GitCommand`'s config allowlist), probes that the commit is there, then runs
/// `git push --no-tags --porcelain --no-verify --recurse-submodules=no <url> <sha>:<ref>` with `GitCommand`'s forced `-c`
/// flags (hooks off, every protocol but https off), `GitPushEnvironment`, an empty engine `HOME`, and a one-shot credential
/// helper.
///
/// The credential (X8-17): `GitCredentialCall`'s one-shot helper reading the token from descriptor 3 — never in argv, in any
/// environment, on disk or in a log.
///
/// Network: the URL is checked to be exactly `https://github.com/<o>/<r>.git` and redirects are off; binding the child to an
/// egress proxy that admits only github.com (spec §9.4: "network to github.com only") is S's or X4's follow-up: the engine's git
/// runs unsandboxed on this tree.
public struct GitPush: Sendable {
    public static let timeout: Duration = .seconds(120)
    public static let outputCap = 1 << 20
    /// The longest git error shown or stored.
    public static let maxShownError = 300
    static let probeTimeout: Duration = .seconds(30)

    let runner: any GitPushRunning
    /// Where the per-push call directory is made (the engine's 0700 temp dir under its data home).
    let tempRoot: URL
    /// Only `PATH` is taken from it (absolute entries). Test seam; the engine's own environment otherwise.
    var engineEnvironment: [String: String] = ProcessInfo.processInfo.environment
    /// Tests only: `http://127.0.0.1:<port>` standing in for `https://github.com` (a `-c url.<it>/.insteadOf=` override and
    /// `protocol.http.allow`), so the real push runs against a loopback server. Never set by the engine.
    var loopbackRemote: String? = nil

    public init(runner: any GitPushRunning = LivePushRunner(), tempRoot: URL) {
        self.runner = runner; self.tempRoot = tempRoot
    }

    /// The argument checks: the repository the URL names, or why the request is refused. Nothing runs before this passes.
    public static func validate(_ r: GitPushRequest) -> PRDecision<GitHubRepoRef> {
        guard r.sha.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else {
            return .refused("the pushed commit must be a full 40-character sha (no +, no delete)")
        }
        let branch = PathBytes.dropping(r.ref, prefix: "refs/heads/") ?? ""
        guard PathBytes.hasPrefix(branch, PRBranch.prefix), branch.utf8.count > PRBranch.prefix.utf8.count, PRBranch.isValidBranchName(branch),
              r.ref.utf8.count <= PRBranch.maxRefBytes else {
            return .refused("the engine pushes only to refs/heads/\(PRBranch.prefix)*, one valid branch")
        }
        guard let repo = GitHubRepoRef.parse(pushURL: r.url) else {
            return .refused("the push URL must be exactly https://github.com/<owner>/<repo>.git")
        }
        if let lease = r.lease, lease.range(of: "^[0-9a-f]{40}$", options: .regularExpression) == nil {
            return .refused("the lease must be the full 40-character sha Brahma last pushed to the branch")
        }
        return .allowed(repo)
    }

    public func run(_ r: GitPushRequest, token: TokenHandle) throws -> GitPushOutcome {
        if let why = Self.validate(r).refusal { return .refused(why) }
        let call = try GitCredentialCall(gitCommonDir: r.gitCommonDir, tempRoot: tempRoot, engineEnvironment: engineEnvironment,
                                         timeout: Self.timeout, prefix: "brahma-push")
        defer { call.close() }

        // The commit must be in the repository (a read-only probe, no credential).
        let probe = try call.commandLine(["cat-file", "-e", "\(r.sha)^{commit}"])
        guard let probeLine = probe.value else { return .refused(probe.refusal ?? "refused") }
        let present = try runner.run(args: probeLine.args, env: GitPushEnvironment.make(probeLine.environment), credential: nil,
                                     workingDirectory: call.callDir, timeout: Self.probeTimeout, outputCap: 4096)
        guard present.status == 0, !present.timedOut else { return .refused("commit \(r.sha.prefix(7)) is not in the engine's repository") }

        let args = try call.credentialFlags(loopback: loopbackRemote)
            + ["push", "--no-tags", "--porcelain", "--no-verify", "--recurse-submodules=no"] + (r.leaseArgument.map { [$0] } ?? [])
            + [r.url, "\(r.sha):\(r.ref)"]
        let pushed = try call.commandLine(args)
        guard let line = pushed.value else { return .refused(pushed.refusal ?? "refused") }
        let result = try runner.run(args: line.args, env: GitPushEnvironment.make(line.environment), credential: token,
                                    workingDirectory: call.callDir, timeout: Self.timeout, outputCap: Self.outputCap)
        return Self.outcome(result, sha: r.sha, ref: r.ref, token: token, leased: r.lease != nil, credentialRejected: call.credentialRejected())
    }

    // MARK: Pieces

    /// Markers of a connection lost after git may have sent the pack: the outcome is unknown.
    static let ambiguous = ["hung up unexpectedly", "rpc failed", "unexpected disconnect", "connection reset", "operation timed out",
                            "early eof", "broken pipe", "transfer closed", "http/2 stream", "ssl_read", "recv failure"]

    /// Ruling X8-36, the one text match left for the credential: git's own report of the HTTP status when GitHub refuses the
    /// token with a 403 (`The requested URL returned error: 403`; a 401 answered without `WWW-Authenticate` reads the same way).
    /// Git exits 128 for these as for any failure and tells the helper to erase the token only on a 401 challenge, so there is
    /// no other signal. Never GitHub's free text (`remote: Permission to …`).
    static let credentialStatusMarkers = ["returned error: 401", "returned error: 403"]

    /// Ruling X8-36, the one text match left for the lease: `--porcelain` flags the rejected ref (`!`), and only its summary
    /// says why — `(stale info)` is git's word for a lease the branch no longer holds (someone else pushed).
    static let staleLeaseMarker = "stale info"

    static func outcome(_ result: GitPushProcessResult, sha: String, ref: String, token: TokenHandle, leased: Bool = false,
                        credentialRejected: Bool = false) -> GitPushOutcome {
        let stderr = shown(result.stderr, token: token)
        if result.timedOut { return .unknown("git push timed out after \(Int(SafeGit.seconds(timeout))) s") }
        let lines = String(decoding: result.stdout.prefix(outputCap), as: UTF8.self).split(separator: "\n")
        // `--porcelain`: `<flag>\t<from>:<to>\t<summary>`; ` ` fast-forward, `*` new, `=` up to date, `!` rejected, `+` forced
        // (taken only with the lease: the branch held exactly the commit Brahma last pushed).
        let mine = lines.first { line in
            let fields = line.split(separator: "\t")
            return fields.count >= 2 && PathBytes.hasSuffix(fields[1], ":" + ref)
        }
        if let flag = mine?.first, [" ", "*", "="].contains(flag) || (leased && flag == "+") {
            // Git reported the ref taken but exited non-zero: what GitHub holds is read back, never assumed either way.
            return result.status == 0 ? .pushed(remoteHead: sha) : .unknown("git push reported \(ref) but exited \(result.status)")
        }
        if let mine, mine.first == "!" {
            let summary = mine.split(separator: "\t").dropFirst(2).first.map(String.init) ?? "rejected"
            return .rejected(summary: shown(Data(summary.utf8), token: token), staleLease: leased && summary.contains(staleLeaseMarker))
        }
        if result.status == 0 { return .unknown("git push reported no result for \(ref)") }
        let lower = String(decoding: result.stderr.prefix(64 << 10), as: UTF8.self).lowercased()
        if credentialRejected || credentialStatusMarkers.contains(where: lower.contains) {
            return .credentialRefused(stderr.isEmpty ? "GitHub refused the push's credential" : stderr)
        }
        if ambiguous.contains(where: lower.contains) { return .unknown(stderr.isEmpty ? "the connection was lost" : stderr) }
        return .failed(stderr.isEmpty ? "git push failed (\(result.status))" : stderr)
    }

    /// Git's output as shown or stored (`GitCredentialCall.shown`, `maxShownError` characters).
    static func shown(_ data: Data, token: TokenHandle) -> String { GitCredentialCall.shown(data, token: token, max: maxShownError) }
}
