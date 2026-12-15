import Foundation
import BrahmaSafety
import BrahmaFoundation

/// What one turn's gateway token entitles it to (Plan X1 Task 7, Ruling 14): the turn it belongs to, and which request models
/// the gateway will serve for it and where they go.
public struct TurnGrant: Sendable, Equatable {
    /// Where an alias is served: a provider and that provider's model id (Ruling 14). Nested because `BrahmaCore` already has a
    /// `RoutedTarget` (Show routing); R's module split can lift it to `BrahmaModel.RoutedTarget` unchanged.
    public struct RoutedTarget: Sendable, Equatable, Hashable, Codable {
        public var provider: String
        public var model: String

        public init(provider: String, model: String) {
            self.provider = provider; self.model = model
        }
    }

    public var turnId: String
    public var companyId: String
    public var agentId: String
    public var itemId: String?
    /// The decision class's provider (Ruling 14); each alias names its own target.
    public var provider: String
    /// Request model (e.g. `brahma-standard`) → the provider and upstream model that serve it.
    public var aliases: [String: RoutedTarget]
    /// Anthropic billing: the Claude model ids accepted as sent (passed through unchanged).
    public var passThroughFamilies: Set<String>
    /// Models that must not receive `tools`.
    public var textOnlyModels: Set<String>
    /// Provider-side tool types (e.g. `web_search_20260209`) this turn may declare (Ruling 45). Empty unless Task 14 grants
    /// one; cleared for good when the turn is tainted (`TurnTokenRegistry.markTainted`). Every other server tool is refused.
    public var serverTools: Set<String>
    /// Plan X1 Task 13: an engine-minted capability-probe grant (`agentId` `"engine"`). The engine has no turn row for a probe,
    /// so its charges are recorded with no turn (`GatewayCharge.turnId` nil) under the company's caps; `turnId` is then the
    /// probe's own label, for the registry and the log only.
    public var probe: Bool

    public init(turnId: String, companyId: String, agentId: String, itemId: String? = nil, provider: String,
                aliases: [String: RoutedTarget] = [:], passThroughFamilies: Set<String> = [], textOnlyModels: Set<String> = [],
                serverTools: Set<String> = [], probe: Bool = false) {
        self.turnId = turnId; self.companyId = companyId; self.agentId = agentId; self.itemId = itemId; self.provider = provider
        self.aliases = aliases; self.passThroughFamilies = passThroughFamilies; self.textOnlyModels = textOnlyModels
        self.serverTools = serverTools; self.probe = probe
    }
}
