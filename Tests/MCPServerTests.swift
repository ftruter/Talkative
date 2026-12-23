import Foundation
import Testing
@testable import Talkative

@Suite("MCP server")
@MainActor
struct MCPServerTests {
    let model = AppModel()
    var server: MCPServer { model.mcp }

    private func request(_ method: String, id: JSONValue = 1, params: JSONValue = [:]) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "method": .string(method), "params": params]
    }

    @Test("Initialize reports the protocol version, tool capability and server name")
    func initialize() async throws {
        let response = try #require(await server.handle(request("initialize", params: [
            "protocolVersion": "2025-06-18", "capabilities": [:],
            "clientInfo": ["name": "tests", "version": "1"],
        ])))
        #expect(response["jsonrpc"] == "2.0")
        #expect(response["id"] == 1)
        #expect(response["result"]?["protocolVersion"] == .string(MCPServer.protocolVersion))
        #expect(response["result"]?["capabilities"]?["tools"] != nil)
        #expect(response["result"]?["serverInfo"]?["name"] == "talkative")
    }

    @Test("Responses echo the request id, whether number or string", arguments: [1, "abc"] as [JSONValue])
    func echoesID(id: JSONValue) async throws {
        let response = try #require(await server.handle(request("ping", id: id)))
        #expect(response["id"] == id)
        #expect(response["result"] == [:])
    }

    @Test("Notifications get no reply")
    func notification() async {
        #expect(await server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    }

    @Test("tools/list returns every tool of every toolbox with its schema")
    func toolsList() async throws {
        let response = try #require(await server.handle(request("tools/list")))
        guard case .array(let tools)? = response["result"]?["tools"] else {
            Issue.record("tools is not an array")
            return
        }
        #expect(tools.count == TalkativeTools.definitions.count + WorldTools.definitions.count)
        #expect(tools.count == 10)
        for tool in tools {
            #expect(tool["name"]?.stringValue?.isEmpty == false)
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            #expect(tool["inputSchema"]?["type"] == "object")
        }
    }

    @Test("Each tool name belongs to exactly one toolbox")
    func uniqueToolNames() {
        let names = server.tools.map(\.name)
        #expect(Set(names).count == names.count)
    }

    @Test("tools/call returns text and structured content, and changes the model")
    func toolsCall() async throws {
        let response = try #require(await server.handle(request("tools/call", params: [
            "name": "set_voice_speed", "arguments": ["speed": 1.5],
        ])))
        let result = try #require(response["result"])
        #expect(result["isError"] == false)
        #expect(result["structuredContent"] == ["speed": 1.5])
        #expect(result["content"] == [["type": "text", "text": #"{"speed":1.5}"#]])
        #expect(model.speed == 1.5)
    }

    @Test("A tool that fails reports isError with a message, not a protocol error")
    func toolFailure() async throws {
        let response = try #require(await server.handle(request("tools/call", params: [
            "name": "set_voice_speed", "arguments": ["speed": 9],
        ])))
        #expect(response["error"] == nil)
        #expect(response["result"]?["isError"] == true)
        #expect(response["result"]?["structuredContent"] == nil)
        guard case .array(let content)? = response["result"]?["content"] else {
            Issue.record("content is not an array")
            return
        }
        #expect(content.first?["text"]?.stringValue?.contains("between") == true)
    }

    @Test("A world tool that cannot answer reports isError and no structured content")
    func worldToolFailure() async throws {
        var world = WorldTools()
        world.locate = { throw LocationError.denied }
        let server = MCPServer(toolboxes: [TalkativeTools(model: model), world])
        let response = try #require(await server.handle(request("tools/call", params: ["name": "get_location"])))
        #expect(response["error"] == nil)
        #expect(response["result"]?["isError"] == true)
        #expect(response["result"]?["structuredContent"] == nil)
        let text = response["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
        #expect(text == LocationError.denied.errorDescription)
    }

    @Test("A world tool's result reaches the model as text and structured content")
    func worldToolResult() async throws {
        var world = WorldTools()
        world.now = { Date(timeIntervalSince1970: 0) }
        world.timeZone = TimeZone(identifier: "UTC")!
        let server = MCPServer(toolboxes: [world])
        let response = try #require(await server.handle(request("tools/call", params: ["name": "get_date_time"])))
        #expect(response["result"]?["isError"] == false)
        #expect(response["result"]?["structuredContent"]?["date_time"] == "1970-01-01T00:00:00+00:00")
    }

    @Test("tools/call without arguments works for tools that take none")
    func toolsCallWithoutArguments() async throws {
        let response = try #require(await server.handle(request("tools/call", params: ["name": "list_voices"])))
        #expect(response["result"]?["isError"] == false)
    }

    @Test("Protocol errors use JSON-RPC error codes", arguments: [
        ("no/such/method", [:], -32601.0),
        ("tools/call", ["name": "make_coffee"], -32602.0),
        ("tools/call", [:], -32602.0),
    ] as [(String, JSONValue, Double)])
    func protocolErrors(method: String, params: JSONValue, code: Double) async throws {
        let response = try #require(await server.handle(request(method, params: params)))
        #expect(response["result"] == nil)
        #expect(response["error"]?["code"] == .number(code))
    }

    @Test("A message that is not a JSON-RPC 2.0 request is invalid")
    func invalidRequest() async throws {
        let response = try #require(await server.handle(["id": 1, "method": "ping"]))
        #expect(response["error"]?["code"] == -32600)
    }

    @Test("Raw data in, raw data out")
    func dataRoundTrip() async throws {
        let reply = try #require(await server.handle(Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8)))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: reply)
        #expect(decoded == ["jsonrpc": "2.0", "id": 7, "result": [:]])
    }

    @Test("Malformed JSON gets a parse error")
    func parseError() async throws {
        let reply = try #require(await server.handle(Data("{not json".utf8)))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: reply)
        #expect(decoded["error"]?["code"] == -32700)
        #expect(decoded["id"] == .null)
    }

    @Test("A notification sent as data gets no reply")
    func dataNotification() async {
        #expect(await server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
    }
}
