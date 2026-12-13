import Foundation

/// Plan O (spec §6.1.1): what `MCPServer` serves. `CompanyTools` (an agent's tools, unchanged) and `OwnerTools` (the owner's
/// client, read and propose) conform. The lifecycle hooks have no-op defaults, so a provider that ignores them behaves exactly
/// as before.
public protocol MCPToolProviding {
    /// `serverInfo.name` in the `initialize` result.
    var serverName: String { get }
    func specs() -> [ToolSpec]
    /// Plan S Task S14a: built only by the renderer (`ToolOutput`).
    func call(name: String, arguments: [String: JSONValue]) throws -> ToolOutput
    /// The client's `initialize` params arrived; the provider may remember its capabilities.
    func clientInitializing(params: [String: JSONValue])
    /// A client notification (`notifications/initialized`, `notifications/roots/list_changed`, …): the requests (method and
    /// params) the server sends the client in answer.
    func clientNotified(method: String, params: [String: JSONValue]) -> [(method: String, params: JSONValue)]
    /// A response from the client to a request the server sent (by `method`).
    func clientResponded(to method: String, result: JSONValue?, error: JSONValue?)
}

extension MCPToolProviding {
    public func clientInitializing(params: [String: JSONValue]) {}
    public func clientNotified(method: String, params: [String: JSONValue]) -> [(method: String, params: JSONValue)] { [] }
    public func clientResponded(to method: String, result: JSONValue?, error: JSONValue?) {}
}

extension CompanyTools: MCPToolProviding {
    public var serverName: String { "brahma" }
}
