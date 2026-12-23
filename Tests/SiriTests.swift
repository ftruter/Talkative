import Foundation
import FoundationModels
import Testing
@testable import Talkative

/// Stands in for Apple's model, which tests must not depend on.
@MainActor
private final class StubConversation: LLMConversation {
    var replies: [Result<String, SiriError>]
    private(set) var heard: [String] = []

    init(_ replies: [Result<String, SiriError>]) { self.replies = replies }

    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        heard.append(text)
        return try replies.removeFirst().get()
    }
}

@Suite("Siri in the conversation")
@MainActor
struct SiriSendTests {
    @Test("Siri's reply joins the conversation under its name")
    func siriReply() async {
        let model = AppModel()
        let stub = StubConversation([.success("Hello."), .success("Again.")])
        var built = 0
        model.makeSiriConversation = { _, _ in built += 1; return stub }
        model.llmProvider = .siri
        await model.send("Hi")
        await model.send("Hi again")
        #expect(model.messages.last?.author == "Siri")
        #expect(model.messages.map(\.text) == ["Hi", "Hello.", "Hi again", "Again."])
        #expect(stub.heard == ["Hi", "Hi again"])
        // One conversation serves both messages.
        #expect(built == 1)
    }

    @Test("Siri joining mid-conversation is handed what was said before")
    func handover() async {
        let model = AppModel()
        model.claudeClient = StubAPI([reply([text("Noted, teal.")])]).client
        var received: [TranscriptTurn] = []
        model.makeSiriConversation = { _, transcript in
            received = transcript
            return StubConversation([.success("Teal.")])
        }
        await model.send("My favourite colour is teal.")
        model.llmProvider = .siri
        await model.send("What is my favourite colour?")
        #expect(received == [
            TranscriptTurn(speaker: .user, text: "My favourite colour is teal.\n\n" + TranscriptTurn.authorNote(["Claude"])),
            TranscriptTurn(speaker: .assistant, text: "Noted, teal."),
        ])
        #expect(model.messages.map(\.author) == [nil, "Claude", nil, "Siri"])
    }

    @Test("A device without Apple's model says so, and the next provider still works")
    func unsupported() async {
        let model = AppModel()
        model.makeSiriConversation = { _, _ in throw SiriError.unsupported }
        model.xAIClient = StubAPI([grok([grokText("Hello.")])]).xAIClient
        model.llmProvider = .siri
        await model.send("Hi")
        #expect(model.messages.last?.role == .notice)
        #expect(model.messages.last?.text.contains("Siri is not available") == true)
        model.llmProvider = .xAI
        await model.send("Hi")
        #expect(model.messages.last?.text == "Hello.")
    }

    @Test("A failed reply shows as a notice")
    func failure() async {
        let model = AppModel()
        model.makeSiriConversation = { _, _ in StubConversation([.failure(.declined)]) }
        model.llmProvider = .siri
        await model.send("Hi")
        #expect(model.messages.last?.role == .notice)
        #expect(model.messages.last?.text == "Siri declined to answer that.")
    }

    @Test("Errors read as sentences for the conversation view")
    func descriptions() {
        #expect(SiriError.unavailable("Turn it on.").localizedDescription == "Turn it on.")
        #expect(SiriError.rateLimited.localizedDescription.contains("usage limit"))
        #expect(SiriError.failed("Bad thing").localizedDescription == "Siri could not reply: Bad thing")
    }
}

@Suite("Siri tools")
@MainActor
struct SiriToolTests {
    let model = AppModel()

    @available(macOS 26.0, *)
    private func tool(_ name: String) throws -> SiriTool {
        let server = model.mcp
        let definition = try #require(server.tools.first { $0.name == name })
        return try SiriTool(definition) { await server.callTool(name, arguments: $0) }
    }

    @Test("Every tool's schema converts to the form Apple's models need")
    func schemas() throws {
        guard #available(macOS 26.0, *) else { return }
        for definition in model.mcp.tools {
            let tool = try SiriTool(definition) { _ in .null }
            #expect(tool.name == definition.name)
            #expect(tool.description == definition.description)
        }
    }

    @Test("A call from the model runs the tool and changes the app")
    func call() async throws {
        guard #available(macOS 26.0, *) else { return }
        let output = try await tool("set_voice_speed").call(arguments: GeneratedContent(json: #"{"speed": 1.5}"#))
        #expect(model.speed == 1.5)
        #expect(output == #"{"speed":1.5}"#)
    }

    @Test("Whole numbers reach integer parameters")
    func integerArguments() async throws {
        guard #available(macOS 26.0, *) else { return }
        let output = try await tool("get_average_noise_level").call(arguments: GeneratedContent(json: #"{"seconds": 60}"#))
        // Nothing has been recorded, which the tool reports; the point is that it ran.
        #expect(output == "Error: No microphone audio has been captured yet.")
    }

    @Test("A failing tool reports back as text and does not throw")
    func failure() async throws {
        guard #available(macOS 26.0, *) else { return }
        let output = try await tool("set_voice_speed").call(arguments: GeneratedContent(json: #"{"speed": 9}"#))
        #expect(output.hasPrefix("Error: "))
        #expect(model.speed == 1.0)
    }

    @Test("A session starts from the instructions and the tool definitions")
    func transcript() throws {
        guard #available(macOS 26.0, *) else { return }
        let tools = try model.mcp.tools.map { try SiriTool($0) { _ in .null } }
        let transcript = SiriConversation.transcript(tools: tools, turns: [])
        #expect(transcript.count == 1)
        guard case .instructions(let instructions) = transcript[0] else {
            Issue.record("unexpected transcript entries")
            return
        }
        #expect(instructions.toolDefinitions.map(\.name) == model.mcp.tools.map(\.name))
        #expect(instructions.segments == [.text(.init(id: instructions.segments[0].id, content: SiriConversation.system))])
    }

    @Test("Earlier turns are told in the instructions, not replayed as replies without tool calls")
    func earlierTurns() throws {
        guard #available(macOS 26.0, *) else { return }
        let turns = [
            TranscriptTurn(speaker: .user, text: "Speak faster."),
            TranscriptTurn(speaker: .assistant, text: "I've set the speed to 1.5."),
        ]
        let transcript = SiriConversation.transcript(tools: [], turns: turns)
        #expect(transcript.count == 1)
        let text = SiriConversation.instructions(after: turns)
        #expect(text.hasPrefix(SiriConversation.system))
        #expect(text.hasSuffix("User: Speak faster.\nAssistant: I've set the speed to 1.5."))
        #expect(SiriConversation.instructions(after: []) == SiriConversation.system)
    }

    @Test("Who answered each earlier turn is told in the instructions too")
    func earlierAuthors() throws {
        guard #available(macOS 26.0, *) else { return }
        let turns = TranscriptTurn.turns(from: [
            Message(role: .user, text: "How tall is Everest?"),
            Message(role: .assistant, text: "About 8,849 metres.", author: "Claude"),
        ])
        let note = TranscriptTurn.authorNote(["Claude"])
        #expect(SiriConversation.instructions(after: turns)
            .hasSuffix("User: How tall is Everest?\n\n\(note)\nAssistant: About 8,849 metres."))
        #expect(SiriConversation.system.contains("bracketed app note"))
    }
}

@Suite("Siri tool order")
@MainActor
struct SiriToolQueueTests {
    private final class Log { var ran: [String] = [] }

    private let provider = SiriToolQueue.Call(name: "select_provider", arguments: ["kind": "voice", "provider": "xAI"])
    private let voice = SiriToolQueue.Call(name: "select_voice", arguments: ["voice": "Leo"])

    @Test("Calls started out of order run in the order the model issued them")
    func order() async {
        let queue = SiriToolQueue()
        queue.latestBatch = { SiriToolQueue.Batch(id: "turn", calls: [provider, voice]) }
        let log = Log()
        // The framework starts a turn's calls together; here the second one arrives first.
        let second = Task { await queue.run(voice) { log.ran.append("voice") } }
        await Task.yield()
        let first = Task { await queue.run(provider) { log.ran.append("provider") } }
        await first.value
        await second.value
        #expect(log.ran == ["provider", "voice"])
        #expect(queue.finished == 2)
    }

    @Test("The same call issued twice in a turn runs twice")
    func duplicates() async {
        let queue = SiriToolQueue()
        queue.latestBatch = { SiriToolQueue.Batch(id: "turn", calls: [voice, voice]) }
        let log = Log()
        let one = Task { await queue.run(voice) { log.ran.append("voice") } }
        let two = Task { await queue.run(voice) { log.ran.append("voice") } }
        await one.value
        await two.value
        #expect(log.ran == ["voice", "voice"])
    }

    @Test("A call does not wait for ever for an earlier one that never starts")
    func missingPredecessor() async {
        let queue = SiriToolQueue()
        queue.patience = .milliseconds(20)
        queue.latestBatch = { SiriToolQueue.Batch(id: "turn", calls: [provider, voice]) }
        let result = await queue.run(voice) { "ran" }
        #expect(result == "ran")
    }

    @Test("A call the model's turn does not list runs straight away")
    func unlisted() async {
        let queue = SiriToolQueue()
        #expect(await queue.run(voice) { "ran" } == "ran")
        queue.latestBatch = { SiriToolQueue.Batch(id: "turn", calls: [provider]) }
        #expect(await queue.run(voice) { "ran" } == "ran")
    }

    @Test("A new turn's calls do not wait for the previous turn's")
    func newTurn() async {
        let queue = SiriToolQueue()
        var batch = SiriToolQueue.Batch(id: "one", calls: [provider, voice])
        queue.latestBatch = { batch }
        queue.patience = .milliseconds(20)
        _ = await queue.run(voice) {}
        batch = SiriToolQueue.Batch(id: "two", calls: [voice])
        queue.patience = .seconds(60)
        #expect(await queue.run(voice) { "ran" } == "ran")
    }
}

@Suite("Siri reply language")
struct SiriLanguageTests {
    @Test("An English reply to a French request is caught")
    func mismatch() {
        #expect(SiriLanguage.mismatch(
            request: "Parle plus lentement, s'il te plaît.", reply: "I've slowed down the voice for you.") == "French")
    }

    @Test("A reply in the user's language is left alone")
    func match() {
        #expect(SiriLanguage.mismatch(
            request: "Sprich bitte etwas langsamer.", reply: "Ich spreche jetzt langsamer.") == nil)
        #expect(SiriLanguage.mismatch(
            request: "Speak a little faster please.", reply: "I've made the voice speak faster.") == nil)
    }

    @Test("Text too short to be sure of is left alone")
    func uncertain() {
        #expect(SiriLanguage.mismatch(request: "OK", reply: "I've slowed down the voice for you.") == nil)
        #expect(SiriLanguage.mismatch(request: "Adam please", reply: "Je suis passé à la voix Adam.") == nil)
    }
}

