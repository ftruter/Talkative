import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Why Apple's model did not produce a reply. Descriptions are written for the conversation view.
enum SiriError: Error, Equatable, LocalizedError {
    /// The device or its system software has no Apple model for apps to use.
    case unsupported
    /// A model exists but cannot be used right now; the text says why.
    case unavailable(String)
    case declined
    case rateLimited
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            "Siri is not available on this device or this version of its software. Switch the LLM provider to Claude or xAI."
        case .unavailable(let reason):
            reason
        case .declined:
            "Siri declined to answer that."
        case .rateLimited:
            "Siri has reached its usage limit for now. Try again later."
        case .failed(let message):
            "Siri could not reply: \(message)"
        }
    }
}

/// The "Siri" LLM provider: Apple's on-device language model, through the FoundationModels
/// framework. No API key is involved and nothing leaves the device.
///
/// Apple's larger Private Cloud Compute model is deliberately not used: without the
/// `com.apple.developer.private-cloud-compute` entitlement, which Apple grants on request,
/// touching it stops the app with a fatal error.
enum Siri {
    /// False where Siri can never reply: on Apple TV and Apple Watch, on systems before
    /// version 26, and on devices too old for Apple Intelligence. Apple Intelligence being
    /// turned off, or its model still downloading, does not count; the user can change those.
    static let canWork: Bool = {
        #if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            return SystemLanguageModel.default.availability != .unavailable(.deviceNotEligible)
        }
        #endif
        return false
    }()

    /// A conversation with Apple's model, or an error saying why this device cannot have one.
    @MainActor
    static func conversation(tools: MCPServer, transcript: [TranscriptTurn]) throws -> any LLMConversation {
        #if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            return try SiriConversation(tools: tools, transcript: transcript)
        }
        #endif
        // Apple has no on-device model on Apple TV or Apple Watch, or on systems before version 26.
        throw SiriError.unsupported
    }
}

#if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)

/// A conversation with Apple's on-device model that can call the app's tools.
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@MainActor
final class SiriConversation: LLMConversation {
    /// Much shorter than the other providers' prompt: given that one, the on-device model stops
    /// calling tools and claims to have made changes it has not made. Each sentence is here
    /// because trials against the model showed it helps; see `SiriLanguage` for what it cannot fix.
    static let system = """
        You are Siri, the voice in the Talkative app. Your replies are read aloud, so answer in one \
        or two plain spoken sentences with no markdown or lists, in the language the user speaks. \
        Answer ordinary questions directly. When the user asks, in any language, for a different \
        voice, provider or speaking speed, or about noise levels, call the matching tool first and \
        then say what it returned; never say you have done something without calling it. Earlier \
        replies may be from another assistant whose tool calls you cannot see; do not copy them. \
        An earlier user message may end with a bracketed app note naming the assistant that \
        answered it. Unless the note names Siri, that answer came from that other assistant and \
        not from you. Never say or write such a note. For the date or time, where the user is, \
        the weather or the news, call the matching tool and say only what it returned; if it \
        failed, say you could not find out, and never guess.
        """

    private let tools: [SiriTool]
    private let queue = SiriToolQueue()
    /// What has been said, kept apart from the session so a failed session can be replaced.
    private(set) var turns: [TranscriptTurn]
    private var session: LanguageModelSession?

    /// - Parameter transcript: what was said before this provider joined the conversation.
    init(tools server: MCPServer, transcript: [TranscriptTurn] = []) throws {
        tools = try server.tools.map { [queue] tool in
            try SiriTool(tool) { arguments in
                await queue.run(SiriToolQueue.Call(name: tool.name, arguments: arguments)) {
                    await server.callTool(tool.name, arguments: arguments)
                }
            }
        }
        turns = transcript
        session = try Self.makeSession(tools: tools, turns: turns)
        queue.latestBatch = { [weak self] in self?.latestToolCalls() }
    }

    /// The tool calls of the model's most recent turn, in the order it issued them.
    private func latestToolCalls() -> SiriToolQueue.Batch? {
        guard let entries = session?.transcript else { return nil }
        for entry in entries.reversed() {
            guard case .toolCalls(let calls) = entry else { continue }
            return SiriToolQueue.Batch(id: calls.id, calls: calls.map {
                SiriToolQueue.Call(name: $0.toolName, arguments: SiriTool.json($0.arguments))
            })
        }
        return nil
    }

    /// If the turn fails, the conversation is left as it was before.
    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        let reply: String
        do {
            reply = try await respond(to: text, in: try currentSession(), onText: onText)
        } catch where Self.isContextOverflow(error) && !turns.isEmpty {
            // Apple's models have a small context window. Start again without the earlier turns
            // rather than fail; the user still sees them on screen.
            turns = []
            session = nil
            reply = try await respond(to: text, in: try currentSession(), onText: onText)
        }
        turns += [TranscriptTurn(speaker: .user, text: text), TranscriptTurn(speaker: .assistant, text: reply)]
        return reply
    }

    private func respond(
        to text: String, in session: LanguageModelSession, onText: (String) -> Void
    ) async throws -> String {
        do {
            let callsBefore = queue.finished
            // Each snapshot is the reply so far; pass on what it adds. Once a tool has run the
            // reply is held back until it is whole, in case it needs translating.
            var heard = ""
            var passedOn = 0
            for try await snapshot in session.streamResponse(to: text) {
                let content = snapshot.content
                guard content.count > heard.count, content.hasPrefix(heard) else { continue }
                heard = content
                if queue.finished == callsBefore {
                    onText(String(content.dropFirst(passedOn)))
                    passedOn = content.count
                }
            }
            let reply = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            // Once a tool has run the model tends to answer in English whatever the user spoke,
            // and no wording of the prompt cures it. Without tools it keeps to the user's language.
            if queue.finished > callsBefore, passedOn == 0,
               let wanted = SiriLanguage.mismatch(request: text, reply: reply),
               let translated = await Self.translate(reply, into: wanted) {
                onText(translated)
                return translated
            }
            if heard.count > passedOn { onText(String(heard.dropFirst(passedOn))) }
            return reply
        } catch {
            // The session may hold half a turn. Drop it; the next message builds a fresh one.
            self.session = nil
            if Self.isContextOverflow(error) { throw error }
            throw Self.describe(error)
        }
    }

    private func currentSession() throws -> LanguageModelSession {
        if let session { return session }
        let fresh = try Self.makeSession(tools: tools, turns: turns)
        session = fresh
        return fresh
    }

    /// The reply reworded in another language by a separate session, so the request for it stays
    /// out of the conversation. Nil if the model does not produce one.
    private static func translate(_ reply: String, into language: String) async -> String? {
        let session = LanguageModelSession(
            model: .default,
            instructions: "Translate the text you are given into \(language). Reply with the translation only.")
        guard let translated = try? await session.respond(to: reply).content
            .trimmingCharacters(in: .whitespacesAndNewlines), !translated.isEmpty else { return nil }
        return translated
    }

    // MARK: Building sessions

    private static func makeSession(tools: [SiriTool], turns: [TranscriptTurn]) throws -> LanguageModelSession {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return LanguageModelSession(model: model, tools: tools, transcript: transcript(tools: tools, turns: turns))
        case .unavailable(.appleIntelligenceNotEnabled):
            throw SiriError.unavailable("Siri needs Apple Intelligence, which is turned off. Turn it on in Settings.")
        case .unavailable(.modelNotReady):
            throw SiriError.unavailable("Siri's model is still being downloaded. Try again in a while.")
        case .unavailable:
            throw SiriError.unsupported
        }
    }

    /// The instructions, tool definitions and earlier turns, in the form a session starts from.
    ///
    /// Earlier turns go into the instructions as text, not in as prompts and responses: they
    /// carry no tool calls, and a model shown replies like "I've set the speed" with no call
    /// behind them answers the next request the same way, changing nothing.
    static func transcript(tools: [SiriTool], turns: [TranscriptTurn]) -> Transcript {
        Transcript(entries: [
            .instructions(Transcript.Instructions(
                segments: [.text(Transcript.TextSegment(content: instructions(after: turns)))],
                toolDefinitions: tools.map {
                    Transcript.ToolDefinition(name: $0.name, description: $0.description, parameters: $0.parameters)
                }))
        ])
    }

    /// The system prompt, followed by what has been said so far.
    static func instructions(after turns: [TranscriptTurn]) -> String {
        guard !turns.isEmpty else { return system }
        let said = turns.map { turn in
            switch turn.speaker {
            case .user: "User: " + turn.text
            case .assistant: "Assistant: " + turn.text
            }
        }
        return system + """


            The conversation so far is below, for context only. The tool calls made during it \
            are not shown, and the settings may have changed since, so call a tool for every \
            new request.

            """ + said.joined(separator: "\n")
    }

    // MARK: Errors

    // Systems from version 27 on report failures as `LanguageModelError`. Version 26 has only
    // the `GenerationError` it replaced.

    private static func isContextOverflow(_ error: any Error) -> Bool {
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, *) {
            if case LanguageModelError.contextSizeExceeded = error { return true }
        } else if case LanguageModelSession.GenerationError.exceededContextWindowSize = error {
            return true
        }
        return false
    }

    private static func describe(_ error: any Error) -> SiriError {
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, *) {
            if let error = error as? LanguageModelError {
                switch error {
                case .guardrailViolation, .refusal: return .declined
                case .rateLimited: return .rateLimited
                default: break
                }
            }
        } else if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: return .declined
            case .rateLimited: return .rateLimited
            default: break
            }
        }
        return .failed(error.localizedDescription)
    }
}

/// One of the app's MCP tools in the form Apple's model calls.
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct SiriTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    private let run: @MainActor @Sendable (JSONValue) async -> JSONValue

    init(_ tool: MCPTool, run: @escaping @MainActor @Sendable (JSONValue) async -> JSONValue) throws {
        name = tool.name
        description = tool.description
        parameters = try Self.schema(named: tool.name, from: tool.inputSchema)
        self.run = run
    }

    /// Failures come back as text so the model can tell the user, as with the other providers.
    @concurrent
    func call(arguments: GeneratedContent) async throws -> String {
        let outcome = await run(Self.json(arguments))
        let text = (outcome["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        return outcome["isError"] == true ? "Error: " + text : text
    }

    static func json(_ arguments: GeneratedContent) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.jsonString.utf8))) ?? [:]
    }

    /// Converts a tool's JSON Schema. Covers what the app's tools use: an object of string,
    /// number, integer and boolean properties, with enums and numeric ranges.
    static func schema(named name: String, from json: JSONValue) throws -> GenerationSchema {
        var required: Set<String> = []
        for item in json["required"]?.arrayValue ?? [] {
            if let key = item.stringValue { required.insert(key) }
        }
        var properties: [DynamicGenerationSchema.Property] = []
        if case .object(let declared)? = json["properties"] {
            for (key, value) in declared.sorted(by: { $0.key < $1.key }) {
                properties.append(DynamicGenerationSchema.Property(
                    name: key,
                    description: value["description"]?.stringValue,
                    schema: propertySchema(named: "\(name)_\(key)", from: value),
                    isOptional: !required.contains(key)))
            }
        }
        let root = DynamicGenerationSchema(name: name, properties: properties)
        return try GenerationSchema(root: root, dependencies: [])
    }

    private static func propertySchema(named name: String, from json: JSONValue) -> DynamicGenerationSchema {
        let low = json["minimum"]?.numberValue
        let high = json["maximum"]?.numberValue
        switch json["type"]?.stringValue {
        case "integer":
            var guides: [GenerationGuide<Int>] = []
            if let low { guides.append(.minimum(Int(low))) }
            if let high { guides.append(.maximum(Int(high))) }
            return DynamicGenerationSchema(type: Int.self, guides: guides)
        case "number":
            // No range guides: with them the on-device model rounds 1.5 to 1. The tool checks
            // the range itself and its description states it.
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        default:
            var choices: [String] = []
            for item in json["enum"]?.arrayValue ?? [] {
                if let choice = item.stringValue { choices.append(choice) }
            }
            return choices.isEmpty
                ? DynamicGenerationSchema(type: String.self)
                : DynamicGenerationSchema(name: name, anyOf: choices)
        }
    }
}

#endif

/// Runs the tool calls of one model turn one at a time, in the order the model issued them.
///
/// Apple's framework starts every call of a turn at once and in no particular order, so "switch
/// the provider, then pick one of its voices" could pick the voice first and fail.
@MainActor
final class SiriToolQueue {
    struct Call: Equatable {
        var name: String
        var arguments: JSONValue
    }

    /// The tool calls of one model turn, in the order the model issued them.
    struct Batch {
        var id: String
        var calls: [Call]
    }

    private enum Progress { case expected, started, finished }

    /// The model's most recent batch of tool calls. Set by the conversation.
    var latestBatch: () -> Batch? = { nil }
    /// How long a call waits for the ones issued before it. They normally start within
    /// milliseconds; one that the framework never starts must not hold up the rest for ever.
    var patience: Duration = .seconds(1)

    /// How many calls have run, in every turn so far.
    private(set) var finished = 0

    private var batch: Batch?
    private var progress: [Progress] = []

    /// Runs `body` once every call issued before `call` in the same turn has finished.
    /// A call that is not part of the latest batch runs straight away.
    func run<Result>(_ call: Call, _ body: () async -> Result) async -> Result {
        if let latest = latestBatch(), latest.id != batch?.id {
            batch = latest
            progress = Array(repeating: .expected, count: latest.calls.count)
        }
        // Identical calls in one turn are told apart by taking their places in order.
        guard let batch, let place = batch.calls.indices.first(where: {
            progress[$0] == .expected && batch.calls[$0] == call
        }) else {
            let result = await body()
            finished += 1
            return result
        }
        progress[place] = .started

        let deadline = ContinuousClock.now + patience
        while self.batch?.id == batch.id, progress[..<place].contains(where: { $0 != .finished }),
              ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let result = await body()
        finished += 1
        if self.batch?.id == batch.id { progress[place] = .finished }
        return result
    }
}

/// Tells which language a piece of text is in, to catch replies in the wrong one.
enum SiriLanguage {
    /// The English name of the language `request` is in, if `reply` is in a different one.
    /// Nil when they match or when either is too short or mixed to be sure of.
    static func mismatch(request: String, reply: String) -> String? {
        guard let wanted = language(of: request), let used = language(of: reply), wanted != used else {
            return nil
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: wanted.rawValue)
    }

    /// The language `text` is written in, if that is reasonably certain.
    static func language(of text: String) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let guess = recognizer.languageHypotheses(withMaximum: 1).first, guess.value >= 0.8 else {
            return nil
        }
        return guess.key
    }
}
