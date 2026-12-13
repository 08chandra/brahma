import Foundation

/// The engine's half of `ChildEnvironment` (the allowlist, the engine's `CLAUDE_CODE_*` controls and the reserved names are in
/// BrahmaSafety): what reaches a child from the engine's own per-turn variables, the canary's probe variables, a gateway turn's
/// variables (Plan X1) and the company's injectable test keys.
extension ChildEnvironment {
    /// What a gateway turn's environment carries (Plan X1 spec §8.2.2): the gateway's base URL, the turn token as the API key, the
    /// model-class aliases and the switch that stops `claude`'s non-essential traffic. Admitted only from `make(gateway:)`, which
    /// only the Claude gateway compile fills; never from the owner's environment, `extra` or `engineClaudeVars`.
    public static let gatewayVariables: Set<String> = [
        "ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
        "ANTHROPIC_DEFAULT_HAIKU_MODEL", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
    ]
    /// What a gateway turn sets over the owner's values (Ruling 32): the claude proxy and the agent's isolated `CLAUDE_CONFIG_DIR`.
    public static let gatewayOverrides: Set<String> = [
        "HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy", "NO_PROXY", "no_proxy", "CLAUDE_CONFIG_DIR",
    ]
    /// The gateway names that only make sense with a well-formed turn token: without one, a base URL would carry the owner's
    /// login to it (X1-0 (h2)), so `make` drops them all.
    static let gatewayTokenBound: Set<String> = [
        "ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
        "ANTHROPIC_DEFAULT_HAIKU_MODEL",
    ]

    /// `secrets` (name → value) are test keys the engine hands to this child, and are applied after the drop step, which
    /// would otherwise remove them (their names contain KEY, TOKEN or SECRET). A name `SecretName.isInjectable` refuses is
    /// silently dropped, so a row written by other means can never set `GIT_SSH_COMMAND`, `LD_PRELOAD`, `PATH` and the
    /// like; the caller logs `droppedSecretNames(_:)`. No purpose inherits Claude auth (`CLAUDE_CODE_OAUTH_TOKEN`,
    /// `ANTHROPIC_*`) from the engine's environment (Plan X1 Task 4, spec §8.2.2). `holdClaudeUpdates` (Plan S Task S7c, B17):
    /// a caller starting `claude` under the owner's hold sets `DISABLE_AUTOUPDATER=1` (`ClaudeBuildHold.variable`), whatever
    /// the purpose (the extension checks start `claude` as `.general`); the owner's own value of it is never inherited either
    /// way. `gateway` is a gateway turn's variables (`admittedGateway`), filled only by the Claude gateway compile.
    public static func make(base: [String: String], extra: [String: String] = [:],
                            engineClaudeVars: [String: String] = [:], purpose: Purpose = .general,
                            secrets: [String: String] = [:], allowBuiltinAgentsSwitch: Bool = false,
                            holdClaudeUpdates: Bool = false, gateway: [String: String] = [:]) -> [String: String] {
        var env: [String: String] = [:]
        for (name, value) in base where (allowed.contains(name) || name.hasPrefix("LC_")) && !isSecretName(name) {
            env[name] = value
        }
        // Never the MCP server's per-turn token: it lives only in that server's env block (fix round 1, I2(d)). Never a
        // provider key name either (Plan X1 Ruling 61 m4): the whole `BRAHMA_KEY_` prefix is the gateway's, whatever the caller
        // put in `extra`, well-formed key name or not (Task 12 fix-in).
        for (name, value) in extra where name.hasPrefix("BRAHMA_") && name != "BRAHMA_DEV" && name != MCPConfig.tokenVariable
            && !PathBytes.hasPrefix(name, Provider.keyNamePrefix) && !Provider.isKeyName(name) {
            env[name] = value
        }
        if purpose == .claude {
            // The sandbox canary's probe variables (the planted places, the owner's home, the run's job label, the CLI, the
            // engine's git, and `CANARY_RULE_<n>` targets of generated probes: `CanaryProbes.variables`, `isVariable`): only the
            // canary's own request carries them (Plan S Task S7b).
            for (name, value) in extra where CanaryProbes.isVariable(name) { env[name] = value }
            for (name, value) in engineClaudeVars where Self.engineClaudeVars.contains(name) { env[name] = value }
            if allowBuiltinAgentsSwitch, engineClaudeVars[builtinAgentsSwitch] == "1" { env[builtinAgentsSwitch] = "1" }
            // Ruling 33: a gateway turn keeps none of the owner's override names, whichever of them `gateway` fills (Node reads
            // the lower-case proxy names first, so a partial fill must never leave one of the owner's behind).
            if !gateway.isEmpty { for name in gatewayOverrides { env[name] = nil } }
            env.merge(admittedGateway(gateway)) { $1 }
        }
        for (name, value) in secrets where SecretName.isInjectable(name) { env[name] = value }
        if holdClaudeUpdates { env[ClaudeBuildHold.variable] = "1" }
        return env
    }

    /// The part of `gateway` a turn takes (Ruling 32): `gatewayVariables` and `gatewayOverrides`, nothing else. A missing or
    /// malformed turn token (`TurnTokenFormat`) drops the token, the base URL and the model aliases; the claude proxy, the config
    /// dir and the traffic switch still apply, so the child can reach neither the gateway with the owner's login nor the network.
    /// A well-formed token without a base URL is dropped the same way (Ruling 33): it would go to the default endpoint.
    static func admittedGateway(_ gateway: [String: String]) -> [String: String] {
        let admitted = gateway.filter { gatewayVariables.contains($0.key) || gatewayOverrides.contains($0.key) }
        guard let token = admitted["ANTHROPIC_API_KEY"], TurnTokenFormat.isWellFormed(token),
              let base = admitted["ANTHROPIC_BASE_URL"], !base.isEmpty else {
            return admitted.filter { !gatewayTokenBound.contains($0.key) }
        }
        return admitted
    }

    /// The names `make` would drop from `secrets` (sorted), for the caller to log.
    public static func droppedSecretNames(_ secrets: [String: String]) -> [String] {
        secrets.keys.filter { !SecretName.isInjectable($0) }.sorted()
    }
}
