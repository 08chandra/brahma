import Foundation

/// The environment a child process (an agent turn or a check) gets: an allowlist, never the owner's full environment.
public enum ChildEnvironment {
    /// `check` is the engine-run verification command: the `general` allowlist (secrets never reach it). No purpose inherits Claude
    /// auth (`CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_*`) from the engine's environment (Plan X1 Task 4, spec §8.2.2).
    public enum Purpose: Sendable { case claude, general, check }

    public static let allowed: Set<String> = ["PATH", "HOME", "LANG", "TERM", "USER", "LOGNAME", "SHELL", "DEVELOPER_DIR", "TMPDIR",
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
        "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "CLAUDE_CONFIG_DIR",
    ]
    /// The Claude auth variables: reserved (a secret never takes their names), and never inherited by any child (Plan X1 Task 4).
    public static let claudeAuth: Set<String> = ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY"]

    /// The `CLAUDE_CODE_*` controls the engine sets per turn (design §4.1), admitted only from what the compiler put on the turn,
    /// never inherited from the owner's environment. One list for 3a (W1/W8) and 5-lite (F1). Never passed, inherited or not:
    /// `CLAUDE_CODE_EFFORT_LEVEL`, `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`, `CLAUDE_CODE_WORKFLOWS`, `MAX_THINKING_TOKENS`,
    /// `CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS`.
    public static let engineClaudeVars: Set<String> = [
        "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL_FORCE",
        "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH", "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS",
        "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS", "CLAUDE_CODE_DISABLE_FAST_MODE", "CLAUDE_CODE_DISABLE_WORKFLOWS",
        "CLAUDE_CODE_TMPDIR",
        "CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS", "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS",
        "CLAUDE_CODE_SHELL_PREFIX",
        // Plan S Task S7c (B17): the hold on claude updates (`ClaudeBuildHold.variable`), only from the compiler, never inherited.
        "DISABLE_AUTOUPDATER",
    ]

    public static func isSecretName(_ name: String) -> Bool {
        let u = name.uppercased()
        return u.contains("TOKEN") || u.contains("SECRET") || u.contains("KEY") || u.hasPrefix("AWS_") || u == "SSH_AUTH_SOCK"
    }

    /// Names a secret may never take: the engine's own variables, the basics every child needs, the Claude auth and gateway
    /// variables (every `CLAUDE_*` and `ANTHROPIC_*`) and the loader/interpreter hooks that run code in a child.
    public static func isReserved(_ name: String) -> Bool {
        allowed.contains(name) || claudeAuth.contains(name) || name.hasPrefix("LC_") || name.hasPrefix("BRAHMA_")
            || name.hasPrefix("CLAUDE_") || name.hasPrefix("ANTHROPIC_") || name.hasPrefix("DYLD_") || name.hasPrefix("LD_")
            || ["NODE_OPTIONS", "BASH_ENV", "ENV", "SHELLOPTS", "PS4", "IFS", "PYTHONSTARTUP", "PYTHONPATH", "RUBYOPT", "PERL5OPT"].contains(name)
    }

    /// The built-in agents switch (F7): dropped like every other unlisted variable, admitted only with `allowBuiltinAgentsSwitch`
    /// (the compiled profile's `builtinAgentsDisabled`, set only once F7-agents passed).
    public static let builtinAgentsSwitch = "CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS"
}
