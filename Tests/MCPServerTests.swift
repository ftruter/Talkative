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
    func initialize() throws {
        let response = try #require(server.handle(request("initialize", params: [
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
    func echoesID(id: JSONValue) throws {
        let response = try #require(server.handle(request("ping", id: id)))
        #expect(response["id"] == id)
        #expect(response["result"] == [:])
    }

    @Test("Notifications get no reply")
    func notification() {
        #expect(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    }

    @Test("tools/list returns every tool with its schema")
    func toolsList() throws {
        let response = try #require(server.handle(request("tools/list")))
        guard case .array(let tools)? = response["result"]?["tools"] else {
            Issue.record("tools is not an array")
            return
        }
        #expect(tools.count == 6)
        for tool in tools {
            #expect(tool["name"]?.stringValue?.isEmpty == false)
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            #expect(tool["inputSchema"]?["type"] == "object")
        }
    }

    @Test("tools/call returns text and structured content, and changes the model")
    func toolsCall() throws {
        let response = try #require(server.handle(request("tools/call", params: [
            "name": "set_voice_speed", "arguments": ["speed": 1.5],
        ])))
        let result = try #require(response["result"])
        #expect(result["isError"] == false)
        #expect(result["structuredContent"] == ["speed": 1.5])
        #expect(result["content"] == [["type": "text", "text": #"{"speed":1.5}"#]])
        #expect(model.speed == 1.5)
    }

    @Test("A tool that fails reports isError with a message, not a protocol error")
    func toolFailure() throws {
        let response = try #require(server.handle(request("tools/call", params: [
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

    @Test("tools/call without arguments works for tools that take none")
    func toolsCallWithoutArguments() throws {
        let response = try #require(server.handle(request("tools/call", params: ["name": "list_voices"])))
        #expect(response["result"]?["isError"] == false)
    }

    @Test("Protocol errors use JSON-RPC error codes", arguments: [
        ("no/such/method", [:], -32601.0),
        ("tools/call", ["name": "make_coffee"], -32602.0),
        ("tools/call", [:], -32602.0),
    ] as [(String, JSONValue, Double)])
    func protocolErrors(method: String, params: JSONValue, code: Double) throws {
        let response = try #require(server.handle(request(method, params: params)))
        #expect(response["result"] == nil)
        #expect(response["error"]?["code"] == .number(code))
    }

    @Test("A message that is not a JSON-RPC 2.0 request is invalid")
    func invalidRequest() throws {
        let response = try #require(server.handle(["id": 1, "method": "ping"]))
        #expect(response["error"]?["code"] == -32600)
    }

    @Test("Raw data in, raw data out")
    func dataRoundTrip() throws {
        let reply = try #require(server.handle(Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8)))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: reply)
        #expect(decoded == ["jsonrpc": "2.0", "id": 7, "result": [:]])
    }

    @Test("Malformed JSON gets a parse error")
    func parseError() throws {
        let reply = try #require(server.handle(Data("{not json".utf8)))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: reply)
        #expect(decoded["error"]?["code"] == -32700)
        #expect(decoded["id"] == .null)
    }

    @Test("A notification sent as data gets no reply")
    func dataNotification() {
        #expect(server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
    }
}
