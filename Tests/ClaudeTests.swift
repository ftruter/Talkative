import Foundation
import Testing
@testable import Talkative

@Suite("Claude client")
@MainActor
struct ClaudeClientTests {
    @Test("Requests carry the key, API version and fallback beta, and go to the Messages endpoint")
    func headers() {
        let request = ClaudeClient(apiKey: "test-key").makeRequest(system: "s", messages: [], tools: [])
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("The body names the model, effort, fallbacks and tools, and no sampling or thinking overrides")
    @MainActor
    func body() throws {
        let messages: [JSONValue] = [["role": "user", "content": "Hello"]]
        let request = ClaudeClient(apiKey: "k").makeRequest(
            system: "Be brief.", messages: messages, tools: TalkativeTools.definitions)
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))

        #expect(body["model"] == "claude-opus-5-5")
        #expect(body["stream"] == true)
        #expect(body["max_tokens"] == 16000)
        #expect(body["system"] == "Be brief.")
        #expect(body["output_config"] == ["effort": "low"])
        #expect(body["fallbacks"] == "default")
        #expect(body["messages"] == .array(messages))
        // Rejected by this model or API version if sent.
        for key in ["temperature", "top_p", "top_k", "thinking", "tool_choice"] {
            #expect(body[key] == nil, "\(key) must not be sent")
        }
        guard case .array(let tools)? = body["tools"] else {
            Issue.record("tools is not an array")
            return
        }
        #expect(tools.count == 6)
        #expect(tools.first?["name"] == "get_average_noise_level")
        #expect(tools.first?["input_schema"]?["type"] == "object")
        #expect(tools.first?["inputSchema"] == nil)
    }

    @Test("A streamed response is put back together whole, and its text is passed on as it arrives")
    func success() async throws {
        let thinking: JSONValue = ["type": "thinking", "thinking": "Hmm.", "signature": "sig-abc"]
        let call: JSONValue = ["type": "tool_use", "id": "toolu_1", "name": "set_voice_speed", "input": ["speed": 1.5]]
        let content: [JSONValue] = [thinking, text("Hello there."), call, text("Bye")]
        let api = StubAPI([reply(content, stop: "tool_use")])
        var heard: [(text: String, startsBlock: Bool)] = []
        let response = try await api.client.stream(system: "", messages: [], tools: []) { heard.append(($0, $1)) }
        #expect(response["stop_reason"] == "tool_use")
        #expect(response["content"] == .array(content))
        #expect(response["id"] == "msg_1")
        #expect(heard.map(\.text) == ["Hello ", "there.", "B", "ye"])
        #expect(heard.map(\.startsBlock) == [true, false, true, false])
    }

    @Test("An error part-way through a stream is thrown")
    func midStreamError() async {
        var message = ClaudeStreamedMessage()
        #expect(throws: ClaudeError.api(status: 529, type: "overloaded_error", message: "Overloaded")) {
            try message.apply(["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])
        }
    }

    @Test("A stream that stops before the message ends is an invalid response")
    func cutShort() async {
        let events = Array(claudeEvents(reply([text("Hi")]).body).dropLast())
        let transport: LLMTransport.Open = { request in
            (pieces(of: serverSentEvents(events), size: 64),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: ClaudeError.invalidResponse) {
            try await ClaudeClient(apiKey: "k", transport: transport).stream(system: "", messages: [], tools: []) { _, _ in }
        }
    }

    @Test("Overload and rate-limit responses are retried", arguments: [429, 500, 503, 529])
    func retries(status: Int) async throws {
        let api = StubAPI([failure(status, "overloaded_error", "busy"), reply([text("Hi")])])
        let response = try await api.client.stream(system: "", messages: [], tools: []) { _, _ in }
        #expect(response["content"] == [text("Hi")])
        #expect(api.requests.count == 2)
    }

    @Test("Retries stop after the configured attempts")
    func retriesRunOut() async {
        let busy = failure(529, "overloaded_error", "Overloaded")
        let api = StubAPI([busy, busy, busy, reply([text("too late")])])
        await #expect(throws: ClaudeError.api(status: 529, type: "overloaded_error", message: "Overloaded")) {
            try await api.client.stream(system: "", messages: [], tools: []) { _, _ in }
        }
        #expect(api.requests.count == 3)
    }

    @Test("Request errors are not retried and carry the API's message", arguments: [400, 401, 403, 404])
    func clientErrors(status: Int) async {
        let api = StubAPI([failure(status, "invalid_request_error", "bad request"), reply([text("Hi")])])
        await #expect(throws: ClaudeError.api(status: status, type: "invalid_request_error", message: "bad request")) {
            try await api.client.stream(system: "", messages: [], tools: []) { _, _ in }
        }
        #expect(api.requests.count == 1)
    }

    @Test("A 200 that is not a message is an invalid response")
    func invalidResponse() async {
        let api = StubAPI([(200, ["unexpected": true])])
        await #expect(throws: ClaudeError.invalidResponse) {
            try await api.client.stream(system: "", messages: [], tools: []) { _, _ in }
        }
    }

    @Test("Errors read as sentences for the conversation view")
    func descriptions() {
        #expect(ClaudeError.missingKey.localizedDescription.contains(".secrets.json"))
        #expect(ClaudeError.api(status: 401, type: nil, message: "x").localizedDescription.contains("rejected"))
        #expect(ClaudeError.api(status: 400, type: nil, message: "Bad thing").localizedDescription
            == "Claude could not reply: Bad thing")
    }
}

@Suite("Claude conversation")
@MainActor
struct ClaudeConversationTests {
    let model = AppModel()

    private func conversation(_ api: StubAPI) -> ClaudeConversation {
        ClaudeConversation(client: api.client, tools: model.mcp)
    }

    @Test("A plain reply returns its text and records both turns")
    func plainReply() async throws {
        let api = StubAPI([reply([text("Hello there.")])])
        let conversation = conversation(api)
        #expect(try await conversation.reply(to: "Hi") == "Hello there.")
        #expect(conversation.history == [
            ["role": "user", "content": "Hi"],
            ["role": "assistant", "content": [text("Hello there.")]],
        ])
        #expect(api.bodies.first?["system"] == .string(ClaudeConversation.system))
    }

    @Test("Later turns send the earlier ones")
    func multipleTurns() async throws {
        let api = StubAPI([reply([text("One.")]), reply([text("Two.")])])
        let conversation = conversation(api)
        _ = try await conversation.reply(to: "first")
        _ = try await conversation.reply(to: "second")
        guard case .array(let sent)? = api.bodies.last?["messages"] else {
            Issue.record("messages is not an array")
            return
        }
        #expect(sent.count == 3)
        #expect(sent.last == ["role": "user", "content": "second"])
    }

    @Test("A tool call runs, its result goes back, and the assistant turn is echoed unchanged")
    func toolCall() async throws {
        let thinking: JSONValue = ["type": "thinking", "thinking": "", "signature": "sig-abc"]
        let call: JSONValue = [
            "type": "tool_use", "id": "toolu_1", "name": "set_voice_speed", "input": ["speed": 1.5],
        ]
        let api = StubAPI([
            reply([thinking, text("One moment."), call], stop: "tool_use"),
            reply([text("I'm speaking faster now.")]),
        ])
        let conversation = conversation(api)

        // What is said before the tool call has been heard by the time the call arrives, so it
        // is part of the reply.
        var heard = ""
        #expect(try await conversation.reply(to: "Speed up") { heard += $0 } == "One moment. I'm speaking faster now.")
        #expect(heard == "One moment. I'm speaking faster now.")
        #expect(model.speed == 1.5)

        guard case .array(let sent)? = api.bodies.last?["messages"] else {
            Issue.record("messages is not an array")
            return
        }
        #expect(sent.count == 3)
        // Thinking blocks must come back exactly as received.
        #expect(sent[1] == ["role": "assistant", "content": [thinking, text("One moment."), call]])
        #expect(sent[2] == ["role": "user", "content": [[
            "type": "tool_result", "tool_use_id": "toolu_1", "content": #"{"speed":1.5}"#, "is_error": false,
        ]]])
    }

    @Test("If the final turn is silent, the reply is what was said before the tool call")
    func silentFinalTurn() async throws {
        let api = StubAPI([
            reply([text("Setting that now."),
                   ["type": "tool_use", "id": "toolu_1", "name": "set_voice_speed", "input": ["speed": 1.2]]],
                  stop: "tool_use"),
            reply([]),
        ])
        #expect(try await conversation(api).reply(to: "Speed up") == "Setting that now.")
    }

    @Test("Several tool calls in one turn are answered together, in one message")
    func parallelToolCalls() async throws {
        let api = StubAPI([
            reply([
                ["type": "tool_use", "id": "toolu_1", "name": "select_provider",
                 "input": ["kind": "voice", "provider": "xAI"]],
                ["type": "tool_use", "id": "toolu_2", "name": "set_voice_speed", "input": ["speed": 0.8]],
            ], stop: "tool_use"),
            reply([text("Done.")]),
        ])
        _ = try await conversation(api).reply(to: "Change things")
        #expect(model.voiceProvider == .xAI)
        #expect(abs(model.speed - 0.8) < 1e-9)
        guard case .array(let results)? = api.bodies.last?["messages"]?.arrayValue?.last?["content"] else {
            Issue.record("tool results missing")
            return
        }
        #expect(results.map { $0["tool_use_id"] } == ["toolu_1", "toolu_2"])
    }

    @Test("A failing tool is reported to Claude as an error result, not thrown")
    func toolError() async throws {
        let api = StubAPI([
            reply([["type": "tool_use", "id": "toolu_1", "name": "set_voice_speed", "input": ["speed": 9]]],
                  stop: "tool_use"),
            reply([text("I can't go that fast.")]),
        ])
        #expect(try await conversation(api).reply(to: "Faster!") == "I can't go that fast.")
        let result = api.bodies.last?["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first
        #expect(result?["is_error"] == true)
        #expect(result?["content"]?.stringValue?.contains("between") == true)
        #expect(model.speed == 1.0)
    }

    @Test("After a fallback model takes over mid-reply, the first model's thinking and tool calls are not sent back")
    func fallbackHandover() async throws {
        let thinking: JSONValue = ["type": "thinking", "thinking": "", "signature": "sig-abc"]
        let handover: JSONValue = ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]]
        let api = StubAPI([reply([thinking, text("The first half"), handover, thinking, text("and the second.")])])
        let conversation = conversation(api)
        #expect(try await conversation.reply(to: "Hi") == "The first half and the second.")
        #expect(conversation.history.last == [
            "role": "assistant", "content": [text("The first half"), handover, thinking, text("and the second.")],
        ])
        #expect(ClaudeConversation.echoable([thinking, text("Hi")]) == [thinking, text("Hi")])
    }

    @Test("A refusal is an error and leaves the history as it was")
    func refusal() async {
        let api = StubAPI([(200, [
            "content": [], "stop_reason": "refusal",
            "stop_details": ["type": "refusal", "category": "cyber"],
        ])])
        let conversation = conversation(api)
        await #expect(throws: ClaudeError.refused(category: "cyber")) {
            try await conversation.reply(to: "Something declined")
        }
        #expect(conversation.history.isEmpty)
    }

    @Test("A failure part-way through a tool turn rolls the whole turn back")
    func rollback() async throws {
        let api = StubAPI([
            reply([text("Earlier reply.")]),
            reply([["type": "tool_use", "id": "toolu_1", "name": "list_voices", "input": [:]]], stop: "tool_use"),
            failure(400, "invalid_request_error", "nope"),
        ])
        let conversation = conversation(api)
        _ = try await conversation.reply(to: "first")
        await #expect(throws: ClaudeError.self) {
            try await conversation.reply(to: "second")
        }
        #expect(conversation.history.count == 2)
    }

    @Test("Endless tool calls are cut off")
    func toolLoopLimit() async {
        let call = reply([["type": "tool_use", "id": "toolu_1", "name": "list_voices", "input": [:]]], stop: "tool_use")
        let api = StubAPI(Array(repeating: call, count: ClaudeConversation.maxToolRounds + 2))
        let conversation = conversation(api)
        await #expect(throws: ClaudeError.tooManyToolRounds) {
            try await conversation.reply(to: "loop")
        }
        #expect(api.requests.count == ClaudeConversation.maxToolRounds)
        #expect(conversation.history.isEmpty)
    }
}

@Suite("Sending messages")
@MainActor
struct SendTests {
    @Test("Claude's reply joins the conversation under its name")
    func claudeReply() async {
        let model = AppModel()
        model.claudeClient = StubAPI([reply([text("Hello.")])]).client
        await model.send("  Hi  ")
        #expect(model.messages.map(\.role) == [.user, .assistant])
        #expect(model.messages.first?.text == "Hi")
        #expect(model.messages.last?.text == "Hello.")
        #expect(model.messages.last?.author == "Claude")
        #expect(!model.isResponding)
    }

    @Test("A reply joins the conversation with its first words and grows as more arrive")
    func growsAsItArrives() async {
        let model = AppModel()
        let stub = StreamingConversation(pieces: [" Hello", " there.", " How are", " you?\n"], watching: model)
        model.makeSiriConversation = { _, _ in stub }
        model.llmProvider = .siri
        #expect(!model.isAwaitingReply)
        await model.send("Hi")
        #expect(stub.seen == [
            Seen(texts: ["Hi"], awaiting: true),
            Seen(texts: ["Hi", "Hello"], awaiting: false),
            Seen(texts: ["Hi", "Hello there."], awaiting: false),
            Seen(texts: ["Hi", "Hello there. How are"], awaiting: false),
        ])
        #expect(model.messages.map(\.text) == ["Hi", "Hello there. How are you?"])
        #expect(model.messages.map(\.id).count == 2)
    }

    @Test("A reply that fails part-way is taken back and replaced by the notice")
    func failsPartWay() async {
        let model = AppModel()
        model.makeSiriConversation = { _, _ in StreamingConversation(pieces: ["Hello"], failure: SiriError.declined) }
        model.llmProvider = .siri
        await model.send("Hi")
        #expect(model.messages.map(\.role) == [.user, .notice])
    }

    @Test("Blank input is ignored")
    func blank() async {
        let model = AppModel()
        await model.send("   \n")
        #expect(model.messages.isEmpty)
    }

    @Test("An API failure shows as a notice, and the next message still works")
    func failureThenRecovery() async {
        let model = AppModel()
        model.claudeClient = StubAPI([failure(400, "invalid_request_error", "Bad thing"), reply([text("Fine now.")])]).client
        await model.send("one")
        #expect(model.messages.last?.role == .notice)
        #expect(model.messages.last?.text == "Claude could not reply: Bad thing")
        await model.send("two")
        #expect(model.messages.last?.text == "Fine now.")
    }

    @Test("A reply is credited to the provider that was asked, even if a tool switches provider")
    func authorSurvivesProviderSwitch() async {
        let model = AppModel()
        model.claudeClient = StubAPI([
            reply([["type": "tool_use", "id": "toolu_1", "name": "select_provider",
                    "input": ["kind": "llm", "provider": "Siri"]]], stop: "tool_use"),
            reply([text("Switched to Siri.")]),
        ]).client
        await model.send("Use Siri")
        #expect(model.llmProvider == .siri)
        #expect(model.messages.last?.author == "Claude")
    }
}

@Suite("Secrets")
struct SecretsTests {
    @Test("Keys are read from the README's file shape")
    func parse() {
        let json = #"{"ApiKeys": {"ElevenLabs": "sk_abc", "xAI": "xai-def", "Anthropic": "sk-ant-ghi"}}"#
        #expect(Secrets(json: Data(json.utf8)) == Secrets(elevenLabs: "sk_abc", xAI: "xai-def", anthropic: "sk-ant-ghi"))
    }

    @Test("Placeholders, blanks and missing keys count as no key")
    func placeholders() {
        let json = #"{"ApiKeys": {"ElevenLabs": "sk_...", "xAI": ""}}"#
        #expect(Secrets(json: Data(json.utf8)) == Secrets())
    }

    @Test("Unreadable data gives no keys", arguments: ["", "not json", "[]", #"{"Other": 1}"#])
    func malformed(json: String) {
        #expect(Secrets(json: Data(json.utf8)) == Secrets())
    }

    @Test("A bundle without a secrets file gives no keys")
    func missingFile() {
        #expect(Secrets.load(from: Bundle(for: BundleMarker.self)) == Secrets())
    }
}

private final class BundleMarker {}

struct Seen: Equatable {
    var texts: [String]
    var awaiting: Bool
}

/// A conversation that hands its reply over in pieces, noting what the model shows before each.
@MainActor
final class StreamingConversation: LLMConversation {
    let pieces: [String]
    let failure: (any Error)?
    weak var model: AppModel?
    private(set) var seen: [Seen] = []

    init(pieces: [String], failure: (any Error)? = nil, watching model: AppModel? = nil) {
        self.pieces = pieces
        self.failure = failure
        self.model = model
    }

    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        for piece in pieces {
            if let model { seen.append(Seen(texts: model.messages.map(\.text), awaiting: model.isAwaitingReply)) }
            onText(piece)
            await Task.yield()
        }
        if let failure { throw failure }
        return pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
