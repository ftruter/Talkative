import Foundation

/// A tool as MCP describes it: a name, a description for the model, and a JSON Schema for its arguments.
struct MCPTool: Sendable {
    var name: String
    var description: String
    var inputSchema: JSONValue
}

/// A tool call that could not be carried out. The message is shown to the model so it can correct itself.
struct ToolError: Error, Equatable {
    var message: String
}

/// A set of tools the MCP server offers. Each toolbox owns the names it defines.
@MainActor
protocol Toolbox {
    var definitions: [MCPTool] { get }
    /// Runs the named tool and returns its structured result, or throws a `ToolError` that the
    /// model can read. Anything else thrown is reported by its description.
    func call(_ name: String, arguments: JSONValue) async throws -> JSONValue
}

/// The tools that read and change the app itself, listed first under "MCP tools" in README.md.
@MainActor
struct TalkativeTools: Toolbox {
    let model: AppModel

    var definitions: [MCPTool] { Self.definitions }

    static let definitions: [MCPTool] = [
        MCPTool(
            name: "get_average_noise_level",
            description: """
                Average background noise level picked up by the microphone, in dBFS (0 is full scale; \
                more negative is quieter). Averages over the most recent `seconds` of the conversation; \
                if the conversation is shorter, over all of it.
                """,
            inputSchema: secondsSchema),
        MCPTool(
            name: "get_average_signal_to_noise",
            description: """
                Average signal-to-noise ratio of the microphone input, in dB: how far speech stands \
                above the background. Averages over the most recent `seconds` of the conversation; \
                if the conversation is shorter, over all of it.
                """,
            inputSchema: secondsSchema),
        MCPTool(
            name: "select_provider",
            description: "Switch the voice (text-to-speech) provider or the LLM provider.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "kind": [
                        "type": "string", "enum": ["voice", "llm"],
                        "description": "Which provider to change.",
                    ],
                    "provider": [
                        "type": "string",
                        "description": .string(
                            "The new provider. Voice: \(names(VoiceProvider.allCases.map(\.name))). "
                                + "LLM: \(names(LLMProvider.usable.map(\.name)))."),
                    ],
                ],
                "required": ["kind", "provider"],
                "additionalProperties": false,
            ]),
        MCPTool(
            name: "select_voice",
            description: "Switch to a different text-to-speech voice from the current voice provider, "
                + "by name. A voice that is not available is reported with the ones that are.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "voice": ["type": "string", "description": "The voice's name or id."]
                ],
                "required": ["voice"],
                "additionalProperties": false,
            ]),
        MCPTool(
            name: "list_voices",
            description: "List the text-to-speech voices available from the current voice provider, "
                + "and which one is selected. For when the user asks what voices there are; it "
                + "does not change the voice.",
            inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]),
        MCPTool(
            name: "set_voice_speed",
            description: "Change how fast the voice speaks. 1.0 is normal speed.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "speed": [
                        "type": "number",
                        "minimum": .number(AppModel.speedRange.lowerBound),
                        "maximum": .number(AppModel.speedRange.upperBound),
                        "description": "Speed multiplier.",
                    ]
                ],
                "required": ["speed"],
                "additionalProperties": false,
            ]),
    ]

    /// Runs a tool and returns its structured result.
    func call(_ name: String, arguments: JSONValue) throws -> JSONValue {
        switch name {
        case "get_average_noise_level":
            let summary = try levels(arguments)
            return [
                "noise_level_dbfs": .number(rounded(summary.noiseDBFS)),
                "seconds_averaged": .number(rounded(summary.seconds)),
            ]

        case "get_average_signal_to_noise":
            let summary = try levels(arguments)
            guard let signal = summary.signalDBFS, let ratio = summary.signalToNoiseDB else {
                throw ToolError(message: "No speech stood out from the background in that period, "
                    + "so there is no signal to compare with the noise.")
            }
            return [
                "signal_to_noise_db": .number(rounded(ratio)),
                "signal_level_dbfs": .number(rounded(signal)),
                "noise_level_dbfs": .number(rounded(summary.noiseDBFS)),
                "seconds_averaged": .number(rounded(summary.seconds)),
            ]

        case "select_provider":
            let kind = try string("kind", in: arguments)
            let wanted = try string("provider", in: arguments)
            switch kind {
            case "voice":
                let provider = try match(wanted, in: VoiceProvider.allCases, names: { [$0.name, $0.rawValue] })
                model.voiceProvider = provider
                return ["voice_provider": .string(provider.name), "voice": .string(model.voice.name)]
            case "llm":
                let provider = try match(wanted, in: model.llmProviders, names: { [$0.name, $0.rawValue] })
                model.llmProvider = provider
                return ["llm_provider": .string(provider.name)]
            default:
                throw ToolError(message: "`kind` must be \"voice\" or \"llm\".")
            }

        case "select_voice":
            let wanted = try string("voice", in: arguments)
            let voice = try match(wanted, in: model.voices, names: { [$0.name, $0.id] })
            model.voice = voice
            return ["voice": .string(voice.name), "voice_provider": .string(model.voiceProvider.name)]

        case "list_voices":
            return [
                "voice_provider": .string(model.voiceProvider.name),
                "selected": .string(model.voice.name),
                "voices": .array(model.voices.map {
                    ["id": .string($0.id), "name": .string($0.name)]
                }),
            ]

        case "set_voice_speed":
            guard let speed = arguments["speed"]?.numberValue else {
                throw ToolError(message: "`speed` must be a number.")
            }
            let range = AppModel.speedRange
            guard range.contains(speed) else {
                throw ToolError(message: "`speed` must be between \(range.lowerBound) and \(range.upperBound).")
            }
            model.speed = (speed / AppModel.speedStep).rounded() * AppModel.speedStep
            return ["speed": .number(rounded(model.speed))]

        default:
            throw ToolError(message: "Unknown tool: \(name)")
        }
    }

    // MARK: - Helpers

    private static let secondsSchema: JSONValue = [
        "type": "object",
        "properties": [
            "seconds": [
                "type": "integer", "minimum": 1, "maximum": .number(LevelHistory.maxSeconds),
                "description": "How many of the most recent seconds to average over.",
            ]
        ],
        "required": ["seconds"],
        "additionalProperties": false,
    ]

    private static func names(_ values: [String]) -> String {
        values.formatted(.list(type: .or).locale(Locale(identifier: "en_US")))
    }

    private func levels(_ arguments: JSONValue) throws -> LevelHistory.Summary {
        guard let seconds = arguments["seconds"]?.numberValue, seconds >= 1 else {
            throw ToolError(message: "`seconds` must be a number of at least 1.")
        }
        guard seconds <= LevelHistory.maxSeconds else {
            throw ToolError(message: "`seconds` can be at most \(Int(LevelHistory.maxSeconds)).")
        }
        guard let summary = model.audio.history.summary(overLast: seconds) else {
            throw ToolError(message: "No microphone audio has been captured yet.")
        }
        return summary
    }

    private func string(_ key: String, in arguments: JSONValue) throws -> String {
        guard let value = arguments[key]?.stringValue, !value.isEmpty else {
            throw ToolError(message: "`\(key)` must be a non-empty string.")
        }
        return value
    }

    /// Finds the option whose name or id equals `wanted`, ignoring case, spaces and punctuation.
    private func match<Option>(
        _ wanted: String, in options: [Option], names: (Option) -> [String]
    ) throws -> Option {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        if let found = options.first(where: { names($0).map(key).contains(key(wanted)) }) {
            return found
        }
        let available = Self.names(options.compactMap { names($0).first })
        throw ToolError(message: "\"\(wanted)\" is not available. Choose \(available).")
    }

    private func rounded(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}
