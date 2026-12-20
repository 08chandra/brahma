import Foundation

/// Minimal MCP server over newline-delimited JSON-RPC. stdout carries JSON-RPC lines only.
public final class MCPServer {
    /// Plan O: any provider (`CompanyTools` for an agent, `OwnerTools` for the owner's client).
    private let tools: any MCPToolProviding
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    /// Runs before every tool call (`brahma mcp` reloads secrets here: `Store.prepareForToolCall`); a throw refuses the call
    /// with the error's text as the tool error.
    private let beforeCall: @Sendable () throws -> Void

    public init(tools: any MCPToolProviding, beforeCall: @escaping @Sendable () throws -> Void = {}) {
        self.tools = tools; self.beforeCall = beforeCall
    }

    /// Requests this server sent the client, by id, awaiting the client's response (Plan O: `roots/list`).
    private var outstanding: [String: String] = [:]
    private var nextRequestId = 1

    /// One JSON-RPC response line, or nil for notifications (and blank lines).
    public func handle(line: String) -> String? {
        handleAll(line: line).first
    }

    /// Every line to write for one input line: the response (if any), then any requests the provider sends the client.
    public func handleAll(line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // Not decoded, so its id is not known either.
        if JSONDepth.refusal(trimmed) != nil {
            return [respond(id: .null, error: (-32600, "Invalid Request: it nests deeper than \(JSONDepth.limit) levels or holds a zero byte"))]
        }
        guard let message = try? JSONValue.foreign(Data(trimmed.utf8)),
              let request = message.objectValue else {
            return [respond(id: .null, error: (-32700, "Parse error"))]
        }
        let params = request["params"]?.objectValue ?? [:]
        // No id means notification: never answered, but the provider may send requests of its own (Plan O: `roots/list`).
        guard let id = request["id"] else {
            guard let method = request["method"]?.stringValue else { return [] }
            return tools.clientNotified(method: method, params: params).map { send($0.method, $0.params) }
        }
        guard let method = request["method"]?.stringValue else {
            // A response to a request this server sent.
            if let key = idKey(id), let sent = outstanding.removeValue(forKey: key) {
                tools.clientResponded(to: sent, result: request["result"], error: request["error"])
                return []
            }
            return [respond(id: id, error: (-32600, "Invalid Request"))]
        }
        switch method {
        case "initialize":
            // A reply to a request sent before this initialize belongs to the old session: it is dropped, never handed to
            // the provider (Plan O: a stale `roots/list` reply can't complete the new session's roots check).
            outstanding.removeAll()
            tools.clientInitializing(params: params)
            let version = params["protocolVersion"]?.stringValue ?? "2025-06-18"
            return [respond(id: id, result: .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string(tools.serverName), "version": .string("0.1.0")]),
            ]))]
        case "ping":
            return [respond(id: id, result: .object([:]))]
        case "tools/list":
            let specs = tools.specs().compactMap { spec -> JSONValue? in
                guard let data = try? encoder.encode(spec) else { return nil }
                return try? JSONDecoder().decode(JSONValue.self, from: data)
            }
            return [respond(id: id, result: .object(["tools": .array(specs)]))]
        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return [respond(id: id, error: (-32602, "Invalid params: missing tool name"))]
            }
            let args = params["arguments"]?.objectValue ?? [:]
            let text: String, isError: Bool
            do { try beforeCall(); text = try tools.call(name: name, arguments: args).text; isError = false }
            catch let e as ToolError { text = e.message; isError = true }
            // S14 fix round 1 (S14-R13 item 6): any other error (a database error, a failed `beforeCall`) is the renderer's
            // flattened engine text too, never its raw description.
            catch { text = ToolError(unexpected: error).message; isError = true }
            return [respond(id: id, result: .object([
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                "isError": .bool(isError),
            ]))]
        default:
            return [respond(id: id, error: (-32601, "Method not found: \(method)"))]
        }
    }

    /// A request to the client, remembered until its response arrives.
    private func send(_ method: String, _ params: JSONValue) -> String {
        let id = "brahma-\(nextRequestId)"
        nextRequestId += 1
        outstanding[id] = method
        return encode(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method), "params": params])
    }

    private func idKey(_ id: JSONValue) -> String? {
        switch id {
        case .string(let s): s
        case .number(let n): "\(n)"
        default: nil
        }
    }

    /// Reads lines until EOF, writing each response immediately.
    public func serve(input: FileHandle, output: FileHandle) {
        var buffer = Data()
        func emit(_ line: String) -> Bool {
            for response in handleAll(line: line) {
                do { try output.write(contentsOf: Data((response + "\n").utf8)) } catch { return false }
            }
            return true
        }
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if !emit(String(decoding: lineData, as: UTF8.self)) { return }
            }
        }
        if !buffer.isEmpty { _ = emit(String(decoding: buffer, as: UTF8.self)) }
    }

    private func respond(id: JSONValue, result: JSONValue) -> String {
        encode(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }

    private func respond(id: JSONValue, error: (Int, String)) -> String {
        encode(["jsonrpc": .string("2.0"), "id": id,
                "error": .object(["code": .number(Double(error.0)), "message": .string(error.1)])])
    }

    private func encode(_ v: [String: JSONValue]) -> String {
        let data = (try? encoder.encode(JSONValue.object(v))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
