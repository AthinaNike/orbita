import Foundation
import Testing

@testable import OsaurusCore

/// Explicit tool selection must not turn a multimodal request into text-only.
/// These fixtures use inert URLs; mapping them must not fetch remote resources.
@Suite(.serialized)
struct ForcedToolMediaPreservationTests {
    private static let model = "OsaurusAI/gemma-4-E2B-it-8bit"
    private static let firstImage = "https://first.invalid/image.png"
    private static let secondImage = "https://second.invalid/image.jpg"

    private static func choice(named: Bool) -> ToolChoiceOption {
        named
            ? .function(.init(type: "function", function: .init(name: "record_visual")))
            : .required
    }

    /// The production runtime applies only the caller-explicit JSON-mode
    /// transform before mapping; tool choice changes schemas, never messages.
    private static func preparedInput(
        _ messages: [ChatMessage], toolChoice: ToolChoiceOption?, modelName: String?
    ) -> [ChatMessage] {
        let tools = ["record_visual", "other_visual"].map { name in
            Tool(type: "function", function: ToolFunction(name: name, description: "Fixture", parameters: .object([:])))
        }
        let request = ResponsesInferenceRequest(model: modelName ?? "fixture", input: messages,
            tools: tools, toolChoice: toolChoice)
        #expect(request.generation.temperature == nil && request.generation.topP == nil && request.generation.topK == nil)
        let schemas = ModelRuntime.makeTokenizerTools(tools: request.tools, toolChoice: request.toolChoice)
        switch toolChoice {
        case .some(.function(_)): #expect(schemas?.count == 1)
        case .some(.none): #expect(schemas == nil)
        default: #expect(schemas?.count == 2)
        }
        return ModelRuntime.applyJSONMode(request.input, jsonMode: false)
    }

    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private static func richMessage() -> ChatMessage {
        ChatMessage(
            role: "user",
            content: "Compare these.",
            contentParts: [
                .text("Compare these."),
                .imageUrl(url: firstImage, detail: "high"),
                .audioInput(data: "AAAA", format: "wav"),
                .videoUrl(url: "https://video.invalid/clip.mp4"),
                .audioInput(data: "BBBB", format: "mp3"),
            ],
            localAudioSamples: [
                LocalAudioSamples(samples: [0.25, -0.5], sampleRate: 24_000), nil,
            ],
            tool_calls: [ToolCall(
                id: "prior-call", type: "function",
                function: .init(name: "read_visual", arguments: "{\"index\":1}"),
                geminiThoughtSignature: "opaque-test-signature"
            )],
            tool_call_id: "prior-result",
            reasoning_content: "retained reasoning",
            reasoning_item_id: "rs_test",
            reasoning_encrypted: "opaque-test-reasoning",
            responses_output_items: [.object(["type": .string("reasoning"), "id": .string("rs_test")])],
            anthropic_thinking_blocks: [.object(["type": .string("thinking"), "thinking": .string("native thought"),
                "signature": .string("native signature")])]
        )
    }

    @Test(arguments: [false, true])
    func textOnlyAndEmptyContentRemainUnmodified(named: Bool) throws {
        for content in [nil, "", "Finish."] as [String?] {
            let original = ChatMessage(role: "user", content: content, tool_calls: nil, tool_call_id: nil)
            let result = try #require(Self.preparedInput(
                [original], toolChoice: Self.choice(named: named), modelName: Self.model
            ).first)
            #expect(result.content == content)
            #expect(result.contentParts == nil)
        }
    }

    @Test(arguments: [false, true])
    func emptyPartsDoNotAcquireSyntheticTextOnRoundTrip(named: Bool) throws {
        let original = ChatMessage(role: "user", content: nil, contentParts: [])
        let result = try #require(Self.preparedInput(
            [original], toolChoice: Self.choice(named: named), modelName: Self.model
        ).first)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Self.encoded(result))
        #expect(decoded.content == nil)
        #expect(result.imageUrls.isEmpty)
    }

    @Test(arguments: [false, true])
    func noUserDoesNotInventAnAdditionalTurn(named: Bool) throws {
        let messages = [ChatMessage(role: "system", content: "System only.")]
        let result = Self.preparedInput(
            messages, toolChoice: Self.choice(named: named), modelName: Self.model
        )
        #expect(result.count == 1)
        #expect(try Self.encoded(result[0]) == Self.encoded(messages[0]))
    }

}
