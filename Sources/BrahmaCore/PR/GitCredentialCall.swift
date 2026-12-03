import Foundation

/// One engine git call against GitHub that carries the engine-held token (Ruling X8-17): the push (`GitPush`) and the remote
/// `main` fetch (`GitFetch`) share it, so the token takes exactly one path to git.
///
/// Each call gets a 0700 call directory of its own under the engine's temp root (removed afterwards), holding an empty engine
/// `HOME` (no `~/.netrc`, no XDG config) and, for the networked step, a one-shot credential helper. `git` is the hardened
/// `GitCommand` for the repository with that call directory as its work tree (git never chdirs into agent-writable files) and
/// only the absolute `PATH` entries of the engine's environment as its base.
///
/// The credential: a helper, not `GIT_ASKPASS`, because git hands a helper the request's protocol and host, so it answers only
/// `https` + `github.com` (nothing else, even a redirect `http.followRedirects=false` already stops), and it is asked once for
/// both username and password where askpass is run per prompt with the prompt text in its argv. The helper holds no secret: it
/// reads the token once from descriptor 3, the read end of a pipe the engine filled and closed (`TokenHandle.withPipe`) and handed
/// to git alone (`LivePushRunner`), and prints it to git on its stdout. The token is never in argv, in any environment, on disk
/// or in a log.
struct GitCredentialCall {
    /// The credential helper reads the token at this descriptor.
    static let credentialDescriptor: Int32 = 3

    let tempRoot: URL
    let callDir: URL
    var git: GitCommand

    /// Makes the call directory and its home; `close()` removes them. `prefix` names the directory (`brahma-push`, `brahma-fetch`).
    init(gitCommonDir: URL, tempRoot: URL, engineEnvironment: [String: String], timeout: Duration, prefix: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let callDir = tempRoot.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: callDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let home = callDir.appending(path: "home", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            Self.remove(callDir, under: tempRoot)
            throw error
        }
        var git = GitCommand(gitDir: gitCommonDir, workTree: callDir, commonDir: nil)
        git.baseEnvironment = ["PATH": GitCommand.absoluteEntries(of: engineEnvironment["PATH"])]
        git.homeDirectory = home
        git.allowsHTTPSFetch = true
        git.timeoutSeconds = SafeGit.seconds(timeout)
        git.tempRoot = callDir
        // A company workspace may name its own advisory hooks directory (`CompanyHooks`); the forced `core.hooksPath=/dev/null`
        // overrides it. Any other hooks path refuses the repository.
        let root = gitCommonDir.deletingLastPathComponent()
        git.engineHooksPath = root.pathComponents.contains(".brahma") ? nil : root.appending(path: ".brahma/hooks").path
        self.tempRoot = tempRoot; self.callDir = callDir; self.git = git
    }

    func close() { Self.remove(callDir, under: tempRoot) }

    /// The file the helper makes when git tells it to `erase` the credential it gave (Ruling X8-36): git does that exactly when
    /// the server answered the credential with 401 (`credential_reject`), so it is the structured sign of a refused token, in
    /// place of reading git's words. It names nothing secret (the helper never reads what `erase` carries).
    static let rejectedMarker = "credential-rejected"

    /// Whether git told the one-shot helper to erase the credential during this call (`rejectedMarker` in the call directory).
    func credentialRejected() -> Bool {
        FileManager.default.fileExists(atPath: callDir.appending(path: Self.rejectedMarker).path)
    }

    /// The same call (directory, home, settings) for another git directory of the engine's (the fetch's temporary repository).
    func on(gitDir: URL) -> GitCredentialCall {
        var copy = self
        var git = GitCommand(gitDir: gitDir, workTree: callDir, commonDir: nil)
        git.baseEnvironment = self.git.baseEnvironment
        git.homeDirectory = self.git.homeDirectory
        git.allowsHTTPSFetch = self.git.allowsHTTPSFetch
        git.timeoutSeconds = self.git.timeoutSeconds
        git.tempRoot = self.git.tempRoot
        git.engineHooksPath = self.git.engineHooksPath
        copy.git = git
        return copy
    }

    /// The `-c` flags that hand git the one-shot helper (written now, in the call directory), and for a test's loopback server
    /// (`http://127.0.0.1:<port>` standing in for `https://github.com`) the URL rewrite and `protocol.http.allow`.
    func credentialFlags(loopback: String?) throws -> [String] {
        if let loopback { precondition(loopback.hasPrefix("http://127.0.0.1:"), "the loopback seam is for tests on 127.0.0.1") }
        let helper = callDir.appending(path: "credential-helper")
        try Self.writeHelper(helper, loopback: loopback)
        var args = ["-c", Self.helperConfig(helper), "-c", "credential.useHttpPath=false"]
        if let loopback { args += ["-c", "protocol.http.allow=always", "-c", "url.\(loopback)/.insteadOf=https://github.com/"] }
        return args
    }

    /// `git.commandLine(args)` (the repository's config checked by `GitCommand`'s allowlist first), or the refusal's text.
    func commandLine(_ args: [String]) throws -> PRDecision<(args: [String], environment: [String: String])> {
        do { return .allowed(try git.commandLine(args)) } catch let e as GitError { return .refused(Self.refusalText(e)) }
    }

    // MARK: Pieces

    /// The one-shot helper. It answers only `get` for the expected protocol and host, reads the token once from descriptor 3
    /// (shell builtins only: the value is never in any argv), closes the descriptor and prints the credential to git. Told to
    /// `erase` (git's `credential_reject`: the server answered the token with 401) it makes `rejectedMarker` beside itself,
    /// reading nothing (Ruling X8-36); any other action is ignored.
    static func writeHelper(_ url: URL, loopback: String?) throws {
        var protocolName = "https", host = "github.com"
        if let loopback, let rest = loopback.split(separator: "/", omittingEmptySubsequences: true).dropFirst().first {
            protocolName = "http"
            host = String(rest)
        }
        let script = """
            #!/bin/sh
            # Brahma's one-shot GitHub credential (Ruling X8-17). It holds no secret: it reads the token once from descriptor \(credentialDescriptor).
            [ "$1" = erase ] && : > "${0%/*}/\(rejectedMarker)"
            [ "$1" = get ] || exit 0
            p=; h=
            while IFS= read -r l && [ -n "$l" ]; do
              case "$l" in protocol=*) p=${l#protocol=} ;; host=*) h=${l#host=} ;; esac
            done
            [ "$p" = '\(protocolName)' ] && [ "$h" = '\(host)' ] || exit 0
            IFS= read -r t <&\(credentialDescriptor) || [ -n "$t" ] || exit 0
            exec \(credentialDescriptor)<&-
            printf 'username=x-access-token\\npassword=%s\\n' "$t"

            """
        guard FileManager.default.createFile(atPath: url.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw GitError.failed(command: "credential", status: -1, stderr: "cannot write the credential helper")
        }
    }

    /// `credential.helper=!'<path>'`: git runs a `!` helper as a shell snippet (`<snippet> get`), so the path is single-quoted
    /// (each `'` as `'\''`) and survives the spaces of the default data home (`~/Library/Application Support/Brahma`). A bare
    /// absolute path would be split by that shell.
    static func helperConfig(_ helper: URL) -> String {
        "credential.helper=!'" + helper.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func refusalText(_ e: GitError) -> String {
        if case .failed(_, _, let stderr) = e, e.isRepositoryRefusal { return Store.flat(stderr, max: 400) }
        return Store.flat(e.description, max: 400)
    }

    /// Git's output as shown or stored: at most 64 KiB read, the token redacted, then `SafeGit`'s rule (ASCII-folded, path-like
    /// words dropped) and `max` characters.
    static func shown(_ data: Data, token: TokenHandle, max: Int) -> String {
        let text = token.redact(String(decoding: data.prefix(64 << 10), as: UTF8.self))
        let noEscapes = text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        return String(SafeGit.sanitizedStderr(Data(noEscapes.utf8)).prefix(max))
    }

    static func remove(_ dir: URL, under root: URL) {
        do { _ = try EngineFiles.removeNoFollow(dir, under: root) } catch {
            FileHandle.standardError.write(Data("brahma: could not remove a git call directory: \(error)\n".utf8))
        }
    }
}

/// The environment of an engine git call that may carry the token: `GitCommand`'s pinned one built over a base holding only
/// `PATH` (so nothing of the engine's own environment — a `GIT_CONFIG_*`, a trace switch, a proxy, a token — reaches git), plus
/// `GIT_CONFIG_COUNT` entries. Never the token (Ruling X8-17): a same-uid `ps -E` reads any child's environment.
enum GitCallEnvironment {
    /// Every name the child's environment holds with `config`, exactly.
    static func names(for config: [(key: String, value: String)]) -> Set<String> {
        var n: Set<String> = ["PATH", "HOME", "XDG_CONFIG_HOME", "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_CONFIG_GLOBAL",
                              "GIT_CONFIG_NOSYSTEM", "GIT_ATTR_NOSYSTEM", "GIT_NO_REPLACE_OBJECTS", "GIT_GRAFT_FILE",
                              "GIT_TERMINAL_PROMPT", "GIT_ASKPASS", "SSH_ASKPASS", "GIT_OPTIONAL_LOCKS", "GIT_CONFIG_COUNT"]
        for i in config.indices { n.insert("GIT_CONFIG_KEY_\(i)"); n.insert("GIT_CONFIG_VALUE_\(i)") }
        return n
    }

    /// `commandLine`'s environment with the config entries added; any name outside `names(for: config)` is dropped.
    static func make(_ base: [String: String], config: [(key: String, value: String)]) -> [String: String] {
        var env = base
        env["GIT_CONFIG_COUNT"] = String(config.count)
        for (i, entry) in config.enumerated() {
            env["GIT_CONFIG_KEY_\(i)"] = entry.key
            env["GIT_CONFIG_VALUE_\(i)"] = entry.value
        }
        // Pinned whatever `GitCommand` does: no prompt, no askpass, no global or system config.
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/false"
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        let allowed = names(for: config)
        return env.filter { allowed.contains($0.key) }
    }
}
