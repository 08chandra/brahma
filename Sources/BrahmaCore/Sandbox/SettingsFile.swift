import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The settings file's place (`SettingsFile` itself, the atomic 0600 writer, is in BrahmaSafety).
extension SettingsFile {
    public static func path(paths: BrahmaPaths, agentId: String) -> URL { paths.runDir.appending(path: "\(agentId).settings.json") }
}

/// `<home>/run/.sentinel`: a file only an unsandboxed process can read. The engine writes it when it starts; the shell prefix
/// refuses every command that can read it (the sandbox denies the whole data home), so a turn whose settings were silently
/// ignored runs no command at all.
public enum Sentinel {
    public static let content = "sentinel"

    public static func write(paths: BrahmaPaths) throws {
        try SettingsFile.writePrivate(Data(content.utf8), to: paths.sentinel)
    }
}

/// The agent's Bash prefix (`CLAUDE_CODE_SHELL_PREFIX`): Claude Code runs it with one argument, the full command string. It
/// refuses when the sentinel is readable (no sandbox), scrubs secret-looking variables (except the agent's injected test keys,
/// Task 4), points `HOME`, the XDG and git config, the package caches, the compilers' module cache and xcrun's lookups at the agent's own places, and execs
/// the shell.
public enum ShellPrefix {
    /// The owner's `$SHELL` when it is `/bin/zsh` or `/bin/bash`, else `/bin/zsh` (macOS) or `/bin/bash` (Linux).
    public static func shell(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let s = environment["SHELL"], PathBytes.equal(s, "/bin/zsh") || PathBytes.equal(s, "/bin/bash") { return s }
        #if os(macOS)
        return "/bin/zsh"
        #else
        return "/bin/bash"
        #endif
    }

    /// The tools the script runs, by absolute path: never found through the PATH it inherits (fix round 1, I1), where a
    /// relative entry could hold a `cat` an agent planted.
    public static let tools: (cat: String, env: String, sed: String) = {
        #if os(macOS)
        return ("/bin/cat", "/usr/bin/env", "/usr/bin/sed")
        #else
        return ("/bin/cat", "/usr/bin/env", "/bin/sed")
        #endif
    }()

    /// The engine's own company MCP server as the prefix starts it: the executable and, baked into the fixed argv, the database,
    /// company and agent it serves (fix round 2, A-N1), so a forged env block cannot choose them; `ownerHome` is its `HOME`.
    public struct MCPServer: Equatable, Sendable {
        public var executable: String
        public var database: String
        public var companyId: String
        public var agentId: String
        public var ownerHome: String
        /// `git` is the engine's resolved git (`ToolPaths.git`, Ruling S5-4), passed as `--git`: the server runs that one, re-checked,
        /// and never looks one up; nil (the engine has none) passes no `--git`, so the server's git refuses.
        public var git: String?

        public init(executable: String, database: String, companyId: String, agentId: String, ownerHome: String, git: String?) {
            self.executable = executable; self.database = database; self.companyId = companyId; self.agentId = agentId
            self.ownerHome = ownerHome; self.git = git
        }
    }

    /// The script: the brief's body, with these changes (live probes, Step 1; fix round 1):
    /// - Claude Code starts stdio MCP servers through the prefix too, outside the sandbox. A process carrying the per-turn
    ///   `BRAHMA_TURN_TOKEN` (only the company server's env block has it; never claude's own environment) is either the engine's
    ///   own server, started by the FIXED argv `<exe> mcp --db <db> --company <c> --agent <a> --git <git>` under `env -i` with a fixed
    ///   allowlist (PATH, the owner's HOME, the engine's BRAHMA_AGENT_ID/HOME/WORKSPACES, and from the block only the token, a
    ///   `file` secret store, the review item and the audit flag, which the credential checks), or refused (126). The line Claude
    ///   hands over is only compared, never evaluated. Without `mcpServer` every token-carrying line is refused.
    /// - `cat`, `env` and `sed` by absolute path (`tools`).
    /// - `GIT_CONFIG_KEY_<digits>` (the git settings Claude Code injects next to `GIT_CONFIG_COUNT`) survive the scrub; nothing
    ///   else that holds `KEY` does.
    /// Every substituted value is single- or double-quoted, so one holding `'`, `"`, `\`, `$`, a backquote, a control character
    /// or `%00` is refused (`SandboxError.unsafePathCharacter`); a keep name that is not a variable name is dropped (it is then
    /// scrubbed like any other). No bracket range is used in a `case` (locale-independent); `sed`'s runs with `LC_ALL=C`.
    public static func script(layout: SandboxLayout, paths: BrahmaPaths, shell: String, keepNames: [String],
                              mcpServer: MCPServer? = nil) throws -> String {
        // The agent's places as the turn's scope names them: built under the resolved workspace.
        let ws = layout.workspace.resolvedForSandbox
        let home = ws.appending(path: layout.homeRelative).path
        let cache = ws.appending(path: "\(layout.homeRelative)/cache").path
        let sentinel = paths.sentinel.path
        let serverPaths = mcpServer.map { m in
            [m.executable, m.database, m.ownerHome, paths.home.path, paths.workspaces.path] + [m.git].compactMap { $0 }
        } ?? []
        for value in [home, cache, sentinel, shell] + serverPaths
        where SandboxPath.isUnsafe(value) || !PathBytes.isAbsolute(value) || value.contains("$") || value.contains("`") {
            throw SandboxError.unsafePathCharacter(value)
        }
        if let mcpServer {
            for id in [mcpServer.companyId, mcpServer.agentId]
            where id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil {
                throw SandboxError.unsafePathCharacter(id)
            }
        }
        let keep = keepNames.filter { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil }
        let serverCase = mcpServer.map { m in
            let exe = m.executable
            let git = m.git.map { " --git '\($0)'" } ?? ""
            let forms = ["\"\(exe) mcp\"", "\"\(exe) mcp \"*", "\"'\(exe)' mcp\"", "\"'\(exe)' mcp \"*", "\"'\(exe)' 'mcp'\"",
                         "\"'\(exe)' 'mcp' \"*"].joined(separator: "|")
            return """
                  case "$1" in \(forms))
                    set -- /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME='\(m.ownerHome)' BRAHMA_AGENT_ID='\(m.agentId)' BRAHMA_HOME='\(paths.home.path)' BRAHMA_WORKSPACES='\(paths.workspaces.path)' "BRAHMA_TURN_TOKEN=$BRAHMA_TURN_TOKEN"
                    if [ "${BRAHMA_SECRET_STORE:-}" = file ]; then set -- "$@" BRAHMA_SECRET_STORE=file; fi
                    if [ -n "${BRAHMA_MCP_REVIEW_ITEM:-}" ]; then set -- "$@" "BRAHMA_MCP_REVIEW_ITEM=$BRAHMA_MCP_REVIEW_ITEM"; fi
                    if [ "${BRAHMA_MCP_AUDIT:-}" = 1 ]; then set -- "$@" BRAHMA_MCP_AUDIT=1; fi
                    exec "$@" '\(exe)' mcp --db '\(m.database)' --company '\(m.companyId)' --agent '\(m.agentId)'\(git);;
                  esac

                """
        } ?? ""
        return """
            #!/bin/sh
            if [ -n "${BRAHMA_TURN_TOKEN:-}" ]; then
            \(serverCase)  echo "brahma: refused" >&2; exit 126
            fi
            if \(tools.cat) '\(sentinel)' >/dev/null 2>&1; then echo "brahma: sandbox is not active; command refused" >&2; exit 126; fi
            \(gatewayProxyDrop)keep=' \(keep.joined(separator: " ")) '
            for n in $(\(tools.env) | LC_ALL=C \(tools.sed) -n 's/^\\([A-Za-z_][A-Za-z0-9_]*\\)=.*/\\1/p'); do
              case "$keep" in *" $n "*) continue;; esac
              case "${n#GIT_CONFIG_KEY_}" in "$n"|'') ;; *[!0123456789]*) ;; *) continue;; esac
              case "$n" in CLAUDE_CODE_OAUTH_TOKEN|\(claudeOnly.joined(separator: "|"))|ANTHROPIC_*|SSH_AUTH_SOCK|AWS_*|*TOKEN*|*SECRET*|*KEY*|*token*|*secret*|*key*) unset "$n";; esac
            done
            export HOME='\(home)' XDG_CONFIG_HOME='\(home)/.config' XDG_CACHE_HOME='\(cache)/xdg'
            export GIT_CONFIG_GLOBAL='\(home)/.gitconfig' GIT_CONFIG_NOSYSTEM=1
            export npm_config_cache='\(cache)/npm' PIP_CACHE_DIR='\(cache)/pip' CARGO_HOME='\(cache)/cargo' GOMODCACHE='\(cache)/go/mod' GOPATH='\(home)/go'
            export CLANG_MODULE_CACHE_PATH='\(cache)/clang-modules' \(ToolPaths.xcrunCacheName)='\(cache)/\(ToolPaths.xcrunCacheName)'
            exec '\(shell)' -c "$1"

            """
    }

    /// Names that steer the turn's own `claude` (a gateway turn's, or the sandbox check's) and that no command of the turn gets, so
    /// what a command finds is the same in every turn.
    static let claudeOnly = ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "CLAUDE_SECURESTORAGE_CONFIG_DIR"]

    /// Plan X1 Task 12 (Ruling 64): a gateway turn's `claude` runs with the four proxy variables naming its claude proxy and
    /// `NO_PROXY` the loopback names (`ClaudeGatewayCompile`). Agent Bash keeps its own network path: when the turn's marker
    /// (`BRAHMA_CLAUDE_PROXY`) is set, each proxy variable still holding the claude proxy (and each `NO_PROXY` still ending in
    /// the names Brahma put there) gets the owner's value back from `BRAHMA_BASE_<name>`, or is unset when the owner set none; a
    /// value Claude Code's sandbox put there for the command is left alone. Then the marker and the carriers go. Every
    /// `ANTHROPIC_*` (the turn token, the gateway's base URL and model names) is unset by the scrub after it. A turn of the sandbox
    /// check behind the owner's proxy is undone here too (`CanaryAnswers.apply`).
    static var gatewayProxyDrop: String {
        let marker = ClaudeGatewayCompile.claudeProxyMarker
        let base = ClaudeGatewayCompile.baseProxyPrefix
        func restore(_ name: String, when value: String) -> String {
            "  case \"${\(name):-}\" in \(value)) if [ -n \"${\(base)\(name)+x}\" ]; then \(name)=\"$\(base)\(name)\"; "
                + "export \(name); else unset \(name); fi;; esac\n"
        }
        let names = ClaudeGatewayCompile.proxyNames + ClaudeGatewayCompile.noProxyNames
        let lines = ClaudeGatewayCompile.proxyNames.map { restore($0, when: "\"$\(marker)\"") }
            + ClaudeGatewayCompile.noProxyNames.map { restore($0, when: "*'\(ClaudeGatewayCompile.noProxy)'") }
        return "if [ -n \"${\(marker):-}\" ]; then\n" + lines.joined()
            + "  unset \(marker) \(names.map { base + $0 }.joined(separator: " "))\nfi\n"
    }

    /// The minimal prefix a Workspace or Full gateway turn's Bash runs through (Ruling 64(1)): those profiles have no
    /// sandboxed prefix, and their Bash would otherwise inherit the claude proxy and the turn token. It restores the owner's
    /// proxy values (`gatewayProxyDrop`), unsets every `ANTHROPIC_*`, and execs the shell on the command. Nothing else: Bash on
    /// these profiles is the owner's, as on a subscription turn. The text holds no owner or turn value (only fixed names and
    /// the shell's path), so no value can inject code; `GatewayShellPrefix` writes it fresh per turn in the engine's run area
    /// (X1-40).
    public static func gatewayScript(shell: String) throws -> String {
        guard PathBytes.isAbsolute(shell), !SandboxPath.isUnsafe(shell), !shell.contains("$"), !shell.contains("`") else {
            throw SandboxError.unsafePathCharacter(shell)
        }
        return """
            #!/bin/sh
            \(gatewayProxyDrop)for n in $(\(tools.env) | LC_ALL=C \(tools.sed) -n 's/^\\(ANTHROPIC_[A-Za-z0-9_]*\\)=.*/\\1/p'); do unset "$n"; done
            exec '\(shell)' -c "$1"

            """
    }

    /// Writes `.brahma/bin/shell-<h>.sh` (0755) through `EngineFiles` (no link on the way is followed; a link at the file is
    /// replaced), only when its content differs. Blocking. Returns its path (as the layout names it).
    @discardableResult
    public static func write(layout: SandboxLayout, paths: BrahmaPaths, shell: String, keepNames: [String],
                             mcpServer: MCPServer? = nil) throws -> URL {
        try SandboxLayout.validate(handle: layout.handle)
        // Claude Code splits `CLAUDE_CODE_SHELL_PREFIX` at whitespace (M7): the prefix's own path holds none.
        let prefixPath = layout.workspace.resolvedForSandbox.appending(path: layout.shellPrefixRelative).path
        for path in [prefixPath, layout.shellPrefix.path] where path.contains(where: \.isWhitespace) {
            throw SandboxError.unsafePathCharacter(path)
        }
        let text = try script(layout: layout, paths: paths, shell: shell, keepNames: keepNames, mcpServer: mcpServer)
        let data = Data(text.utf8)
        let name = layout.shellPrefix.lastPathComponent
        let existing = try? EngineFiles.read(workspace: layout.workspace, dir: layout.binDirRelative, name: name, limit: 64 * 1024)
        if existing != data || !isExecutable(layout.shellPrefix) {
            // Created 0755 (less whatever the owner's umask removes; the owner's own execute bit always stays).
            try EngineFiles.replace(data, workspace: layout.workspace, dir: layout.binDirRelative, name: name, mode: 0o755)
        }
        return layout.shellPrefix
    }

    /// A regular file (not a link) its owner may run.
    private static func isExecutable(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG && st.st_mode & 0o100 != 0
    }
}
