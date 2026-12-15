import BrahmaSafety

/// Plan R Task 1b (Group 1): the variables every turn's processes carry, below `BrahmaPaths` (BrahmaFoundation), so the paths
/// can tell an owner command from a turn without the engine's guards. Single-sourced here; `OwnerShellGuard.turnVariables`,
/// `OwnerShellGuard.isTurnEnvironment`, `TurnContainment.markerVariable` and `MCPConfig.tokenVariable` forward to it.
package enum TurnEnvironment {
    /// The agent a turn runs as.
    package static let agentVariable = "BRAHMA_AGENT_ID"
    /// The variable every process of the turn inherits (unless it clears it): `BRAHMA_TURN_MARK=<random>`.
    package static let markerVariable = "BRAHMA_TURN_MARK"
    /// The turn's token for the company MCP server.
    package static let tokenVariable = "BRAHMA_TURN_TOKEN"
    /// Every variable of a turn, in the order a refusal names the first one found.
    package static let variables = [agentVariable, markerVariable, tokenVariable]

    /// Whether `environment` carries any variable of a turn.
    package static func isTurn(_ environment: [String: String]) -> Bool {
        variables.contains { environment[$0] != nil }
    }
}
