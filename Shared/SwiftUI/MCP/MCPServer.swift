import Foundation

/// Answers Model Context Protocol requests for the app's tools.
///
/// The tools are for the app's own LLM loops only, which skip JSON-RPC and use `tools` and
/// `callTool(_:arguments:)` directly. Outside MCP clients are deliberately not served: no
/// transport is connected and none should be added (see "MCP tools" in README.md).
///
/// `handle(_:)` answers MCP's JSON-RPC messages and is independent of transport. It is kept so
/// the tools stay checked against the protocol, and is called only by the tests.
@MainActor
final class MCPServer {
    static let protocolVersion = "2025-06-18"

    private let toolboxes: [any Toolbox]

    /// The server the app runs: the tools that act on the app, and those that look at the world
    /// outside it.
    convenience init(model: AppModel) {
        self.init(toolboxes: [TalkativeTools(model: model), WorldTools()])
    }

    init(toolboxes: [any Toolbox]) {
        self.toolboxes = toolboxes
    }

    var tools: [MCPTool] { toolboxes.flatMap(\.definitions) }

    /// The `tools/call` result for one call: the outcome as text and structured JSON, or an error
    /// the model can read. A tool that fails says so; it never returns a made-up result.
    func callTool(_ name: String, arguments: JSONValue) async -> JSONValue {
        do {
            guard let toolbox = toolboxes.first(where: { $0.definitions.contains { $0.name == name } }) else {
                throw ToolError(message: "Unknown tool: \(name)")
            }
            let result = try await toolbox.call(name, arguments: arguments)
            return [
                "content": [["type": "text", "text": .string(result.jsonText)]],
                "structuredContent": result,
                "isError": false,
            ]
        } catch {
            let message = (error as? ToolError)?.message ?? error.localizedDescription
            return ["content": [["type": "text", "text": .string(message)]], "isError": true]
        }
    }

    /// Handles one JSON-RPC message. Returns nil for notifications, which get no reply.
    func handle(_ message: Data) async -> Data? {
        guard let request = try? JSONDecoder().decode(JSONValue.self, from: message) else {
            return encode(failure(id: .null, code: -32700, message: "Parse error"))
        }
        return await handle(request).map(encode)
    }

    func handle(_ request: JSONValue) async -> JSONValue? {
        guard request["jsonrpc"] == "2.0", let method = request["method"]?.stringValue else {
            return failure(id: request["id"] ?? .null, code: -32600, message: "Invalid request")
        }
        // Notifications carry no id and are never answered.
        guard let id = request["id"] else { return nil }
        let params = request["params"] ?? [:]

        switch method {
        case "initialize":
            return success(id: id, [
                "protocolVersion": .string(Self.protocolVersion),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "talkative", "title": "Talkative", "version": .string(Self.appVersion)],
            ])

        case "ping":
            return success(id: id, [:])

        case "tools/list":
            return success(id: id, [
                "tools": .array(tools.map {
                    ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema]
                })
            ])

        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return failure(id: id, code: -32602, message: "Missing tool name")
            }
            guard tools.contains(where: { $0.name == name }) else {
                return failure(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            return success(id: id, await callTool(name, arguments: params["arguments"] ?? [:]))

        default:
            return failure(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private func success(id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func failure(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    private func encode(_ value: JSONValue) -> Data {
        Data(value.jsonText.utf8)
    }
}
