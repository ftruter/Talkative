import Foundation
import Testing
@testable import Talkative

@Suite("xAI client")
struct XAIClientTests {
    @Test("Requests go to the Responses endpoint with a bearer key")
    func headers() {
        let request = XAIClient(apiKey: "test-key").makeRequest(system: "s", input: [], tools: [])
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/responses")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("The body leads with the system prompt, is stateless, and declares tools in the flat shape")
    @MainActor
    func body() throws {
        let input: [JSONValue] = [["role": "user", "content": "Hello"]]
        let request = XAIClient(apiKey: "k").makeRequest(
            system: "Be brief.", input: input, tools: TalkativeTools.definitions)
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))

        #expect(body["model"] == "grok-4.7")
        #expect(body["input"] == [["role": "system", "content": "Be brief."], ["role": "user", "content": "Hello"]])
        #expect(body["reasoning"] == ["effort": "low"])
        #expect(body["store"] == false)
        #expect(body["include"] == ["reasoning.encrypted_content"])
        #expect(body["previous_response_id"] == nil)

        let tools = try #require(body["tools"]?.arrayValue)
        #expect(tools.count == 6)
        #expect(tools.first?["type"] == "function")
        #expect(tools.first?["name"] == "get_average_noise_level")
        #expect(tools.first?["parameters"]?["type"] == "object")
        // The nested Chat Completions shape is rejected by this endpoint.
        #expect(tools.first?["function"] == nil)
    }

    @Test("A successful response is returned whole")
    func success() async throws {
        let api = StubAPI([grok([grokText("Hi")])])
        let response = try await api.xAIClient.send(system: "", input: [], tools: [])
        #expect(response["status"] == "completed")
        #expect(response["output"] == [grokText("Hi")])
    }

    @Test("Busy responses are retried", arguments: [429, 500, 503])
    func retries(status: Int) async throws {
        let api = StubAPI([(status, ["error": "busy"]), grok([grokText("Hi")])])
        _ = try await api.xAIClient.send(system: "", input: [], tools: [])
        #expect(api.requests.count == 2)
    }

    @Test("The error message is found in any of the usual body shapes", arguments: [
        (["error": ["message": "Bad thing"]], "Bad thing"),
        (["error": "Bad thing"], "Bad thing"),
        (["message": "Bad thing"], "Bad thing"),
        (["unexpected": true], "HTTP 400"),
    ] as [(JSONValue, String)])
    func errorShapes(body: JSONValue, message: String) async {
        let api = StubAPI([(400, body)])
        await #expect(throws: XAIError.api(status: 400, message: message)) {
            try await api.xAIClient.send(system: "", input: [], tools: [])
        }
        #expect(api.requests.count == 1)
    }

    @Test("A 200 without output is an invalid response")
    func invalidResponse() async {
        let api = StubAPI([(200, ["id": "resp_1"])])
        await #expect(throws: XAIError.invalidResponse) {
            try await api.xAIClient.send(system: "", input: [], tools: [])
        }
    }

    @Test("Errors read as sentences for the conversation view")
    func descriptions() {
        #expect(XAIError.missingKey.localizedDescription.contains("API keys in the controls"))
        #expect(XAIError.api(status: 401, message: "x").localizedDescription.contains("rejected"))
        #expect(XAIError.api(status: 400, message: "Bad thing").localizedDescription == "xAI reported an error: Bad thing")
    }
}

@Suite("xAI conversation")
@MainActor
struct XAIConversationTests {
    let model = AppModel()

    private func conversation(_ api: StubAPI, transcript: [TranscriptTurn] = []) -> XAIConversation {
        XAIConversation(client: api.xAIClient, tools: model.mcp, transcript: transcript)
    }

    @Test("A plain reply returns its text and keeps every output item, reasoning included")
    func plainReply() async throws {
        let api = StubAPI([grok([grokReasoning, grokText("Hello there.")])])
        let conversation = conversation(api)
        #expect(try await conversation.reply(to: "Hi") == "Hello there.")
        #expect(conversation.history == [
            ["role": "user", "content": "Hi"], grokReasoning, grokText("Hello there."),
        ])
    }

    @Test("A tool call runs and its result follows the unchanged output items")
    func toolCall() async throws {
        let call = grokCall("call_1", "set_voice_speed", #"{"speed":1.5}"#)
        let api = StubAPI([grok([grokReasoning, call]), grok([grokText("Faster now.")])])
        #expect(try await conversation(api).reply(to: "Speed up") == "Faster now.")
        #expect(model.speed == 1.5)

        let sent = try #require(api.bodies.last?["input"]?.arrayValue)
        #expect(sent == [
            ["role": "system", "content": .string(XAIConversation.system)],
            ["role": "user", "content": "Speed up"],
            grokReasoning,
            call,
            ["type": "function_call_output", "call_id": "call_1", "output": #"{"speed":1.5}"#],
        ])
    }

    @Test("Several tool calls in one response are each answered")
    func parallelToolCalls() async throws {
        let api = StubAPI([
            grok([grokCall("call_1", "select_provider", #"{"kind":"voice","provider":"xAI"}"#),
                  grokCall("call_2", "set_voice_speed", #"{"speed":0.8}"#)]),
            grok([grokText("Done.")]),
        ])
        _ = try await conversation(api).reply(to: "Change things")
        #expect(model.voiceProvider == .xAI)
        #expect(abs(model.speed - 0.8) < 1e-9)
        let outputs = try #require(api.bodies.last?["input"]?.arrayValue).filter { $0["type"] == "function_call_output" }
        #expect(outputs.map { $0["call_id"] } == ["call_1", "call_2"])
    }

    @Test("A failing tool, or unreadable arguments, is reported back as an error and not thrown",
          arguments: [#"{"speed":9}"#, "not json"])
    func toolError(arguments: String) async throws {
        let api = StubAPI([grok([grokCall("call_1", "set_voice_speed", arguments)]), grok([grokText("Can't do that.")])])
        #expect(try await conversation(api).reply(to: "Faster!") == "Can't do that.")
        let output = api.bodies.last?["input"]?.arrayValue?.last?["output"]?.stringValue
        #expect(output?.hasPrefix("Error: ") == true)
        #expect(model.speed == 1.0)
    }

    @Test("Text beside a tool call is a working note; it is spoken only if the final turn is silent")
    func workingNotes() async throws {
        let call = grokCall("call_1", "list_voices", "{}")
        var api = StubAPI([grok([grokText("Checking."), call]), grok([grokText("You have eight voices.")])])
        #expect(try await conversation(api).reply(to: "Voices?") == "You have eight voices.")
        api = StubAPI([grok([grokText("Checking."), call]), grok([])])
        #expect(try await conversation(api).reply(to: "Voices?") == "Checking.")
    }

    @Test("An incomplete response with no text is an error and rolls the turn back")
    func incomplete() async {
        let api = StubAPI([grok([grokReasoning], status: "incomplete")])
        let conversation = conversation(api)
        await #expect(throws: XAIError.incomplete) {
            try await conversation.reply(to: "Hi")
        }
        #expect(conversation.history.isEmpty)
    }

    @Test("A failure part-way through a tool turn rolls the whole turn back")
    func rollback() async throws {
        let api = StubAPI([
            grok([grokText("Earlier reply.")]),
            grok([grokCall("call_1", "list_voices", "{}")]),
            (400, ["error": "nope"]),
        ])
        let conversation = conversation(api)
        _ = try await conversation.reply(to: "first")
        await #expect(throws: XAIError.self) {
            try await conversation.reply(to: "second")
        }
        #expect(conversation.history.count == 2)
    }

    @Test("Endless tool calls are cut off")
    func toolLoopLimit() async {
        let api = StubAPI(Array(repeating: grok([grokCall("call_1", "list_voices", "{}")]),
                                count: XAIConversation.maxToolRounds + 2))
        await #expect(throws: XAIError.tooManyToolRounds) {
            try await conversation(api).reply(to: "loop")
        }
        #expect(api.requests.count == XAIConversation.maxToolRounds)
    }

    @Test("An earlier transcript is sent ahead of the new message")
    func transcript() async throws {
        let api = StubAPI([grok([grokText("Teal.")])])
        let earlier = [TranscriptTurn(speaker: .user, text: "I like teal."), TranscriptTurn(speaker: .assistant, text: "Noted.")]
        _ = try await conversation(api, transcript: earlier).reply(to: "What colour?")
        #expect(api.bodies.last?["input"]?.arrayValue?.dropFirst().map { $0["content"] } == ["I like teal.", "Noted.", "What colour?"])
    }
}

@Suite("Switching LLM provider")
@MainActor
struct ProviderSwitchTests {
    @Test("Transcripts alternate, skip notices, join neighbours, and drop unanswered messages")
    func turns() {
        let messages = [
            Message(role: .assistant, text: "stray"),
            Message(role: .user, text: "one"),
            Message(role: .notice, text: "error"),
            Message(role: .user, text: "two"),
            Message(role: .assistant, text: "reply", author: "Claude"),
            Message(role: .user, text: "unanswered"),
        ]
        #expect(TranscriptTurn.turns(from: messages) == [
            TranscriptTurn(speaker: .user, text: "one\ntwo\n\n" + TranscriptTurn.authorNote(["Claude"])),
            TranscriptTurn(speaker: .assistant, text: "reply"),
        ])
        #expect(TranscriptTurn.turns(from: []).isEmpty)
    }

    @Test("Each reply's author is noted on the user turn it answered, never on the reply")
    func authors() {
        let turns = TranscriptTurn.turns(from: [
            Message(role: .user, text: "first"),
            Message(role: .assistant, text: "from Claude", author: "Claude"),
            Message(role: .user, text: "second"),
            Message(role: .assistant, text: "from Grok", author: "xAI"),
            Message(role: .assistant, text: "and Siri", author: "Siri"),
            Message(role: .user, text: "third"),
            Message(role: .assistant, text: "from nobody"),
        ])
        #expect(turns.map(\.text) == [
            "first\n\n[App note, not said by the user: Claude answered this.]",
            "from Claude",
            "second\n\n[App note, not said by the user: xAI and Siri answered this.]",
            "from Grok\nand Siri",
            "third",
            "from nobody",
        ])
    }

    @Test("xAI replies join the conversation under its name")
    func xAIReply() async {
        let model = AppModel()
        model.llmProvider = .xAI
        model.xAIClient = StubAPI([grok([grokText("Hello.")])]).xAIClient
        await model.send("Hi")
        #expect(model.messages.last?.text == "Hello.")
        #expect(model.messages.last?.author == "xAI")
    }

    @Test("A provider that joins mid-conversation is sent what was said before")
    func carriesConversationAcross() async throws {
        let model = AppModel()
        let claude = StubAPI([reply([text("Noted, teal.")])])
        let xAI = StubAPI([grok([grokText("Teal.")])])
        model.claudeClient = claude.client
        model.xAIClient = xAI.xAIClient

        await model.send("My favourite colour is teal.")
        model.llmProvider = .xAI
        await model.send("What is my favourite colour?")

        #expect(model.messages.map(\.author) == [nil, "Claude", nil, "xAI"])
        let sent = try #require(xAI.bodies.first?["input"]?.arrayValue)
        #expect(sent.dropFirst() == [
            ["role": "user", "content": .string("My favourite colour is teal.\n\n" + TranscriptTurn.authorNote(["Claude"]))],
            ["role": "assistant", "content": "Noted, teal."],
            ["role": "user", "content": "What is my favourite colour?"],
        ])
    }

    @Test("Switching back hands the first provider the turns it missed")
    func switchingBack() async throws {
        let model = AppModel()
        let claude = StubAPI([reply([text("One.")]), reply([text("Three.")])])
        model.claudeClient = claude.client
        model.xAIClient = StubAPI([grok([grokText("Two.")])]).xAIClient

        await model.send("first")
        model.llmProvider = .xAI
        await model.send("second")
        model.llmProvider = .claude
        await model.send("third")

        let sent = try #require(claude.bodies.last?["messages"]?.arrayValue)
        #expect(sent.map { $0["content"] } == [
            .string("first\n\n" + TranscriptTurn.authorNote(["Claude"])), "One.",
            .string("second\n\n" + TranscriptTurn.authorNote(["xAI"])), "Two.",
            "third",
        ])
        #expect(sent.map { $0["role"] } == ["user", "assistant", "user", "assistant", "user"])
    }

    @Test("Each provider gets a prompt naming it, and the name author notes use for it")
    func prompts() {
        #expect(ClaudeConversation.system.contains("You are Claude"))
        #expect(XAIConversation.system.contains("You are Grok"))
        // Grok's replies are shown under its provider's name, which is what author notes use.
        #expect(ClaudeConversation.system.contains("Claude means you"))
        #expect(XAIConversation.system.contains("xAI means you"))
    }
}
