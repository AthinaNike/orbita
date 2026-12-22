import Foundation
import MLXLMCommon
import Testing

@testable import OsaurusCore

struct ChatTemplateParametersTests {
    private let kwargs: [String: OsaurusCore.JSONValue] = [
        "template": .object(["name": .string("string"), "optional": .null]),
        "examples": .array([.object(["input": .string("Ada"), "output": .null]), .null]),
        "strict": .bool(false), "threshold": .number(0), "label": .string("extract")
    ]

    private func chat(_ kwargs: [String: OsaurusCore.JSONValue]) throws -> ChatCompletionRequest {
        let data = try JSONSerialization.data(withJSONObject: [
            "model": "extractor", "messages": [["role": "user", "content": "Ada"]],
            "chat_template_kwargs": kwargs.mapValues(\.anyValue)
        ])
        return try JSONDecoder().decode(ChatCompletionRequest.self, from: data)
    }

    @Test func dictionarySurvivesChatCopiesEncodingAndResponsesCompatibility() throws {
        let original = try chat(kwargs)
        #expect(original.chat_template_kwargs == kwargs)
        #expect(original.withModel("renamed").chat_template_kwargs == kwargs)
        #expect(original.withContext(messages: [], tools: nil, toolChoice: nil).chat_template_kwargs == kwargs)
        let encoded = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(ChatCompletionRequest.self, from: encoded).chat_template_kwargs == kwargs)
        let typed = ResponsesInferenceRequest(chatCompletion: original)
        #expect(typed.generation.templateKwargs == kwargs)
        #expect(typed.chatCompletionsCompatibilityRequest().chat_template_kwargs == kwargs)
    }

    @Test func responsesExtensionsRetainZerosAndTemplateValues() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "model": "extractor", "input": "Ada", "temperature": 0, "top_p": 0,
            "top_k": 0, "min_p": 0, "enable_thinking": false,
            "reasoning": ["effort": "low"], "chat_template_kwargs": kwargs.mapValues(\.anyValue)
        ])
        let wire = try JSONDecoder().decode(OpenResponsesRequest.self, from: data)
        let request = try wire.toResponsesInferenceRequest()
        #expect(request.generation.temperature == 0)
        #expect(request.generation.topP == 0)
        #expect(request.generation.topK == 0)
        #expect(request.generation.minP == 0)
        #expect(request.generation.enableThinking == false)
        #expect(request.generation.reasoningEffort == "low")
        #expect(request.generation.templateKwargs == kwargs)
        #expect(wire.toChatCompletionRequest().chat_template_kwargs == kwargs)
        #expect(wire.toChatCompletionRequest().top_k == 0)
    }

    @Test func absentVariablesStayAbsent() throws {
        let wire = try JSONDecoder().decode(OpenResponsesRequest.self,
            from: Data(#"{"model":"extractor","input":"Ada"}"#.utf8))
        let generation = try wire.toResponsesInferenceRequest().generation
        #expect(generation.templateKwargs == nil)
        #expect(generation.temperature == nil && generation.topP == nil && generation.topK == nil)
        #expect(generation.enableThinking == nil && generation.reasoningEffort == nil)
    }

    @Test func recursiveContextPreservesNullAndExplicitFalse() throws {
        let context = kwargs.mapValues(\.templateContextValue)
        let template = try #require(context["template"] as? [String: any Sendable])
        #expect(template["optional"] is NSNull)
        let examples = try #require(context["examples"] as? [any Sendable])
        #expect(examples[1] is NSNull)
        #expect(context["strict"] as? Bool == false)
        #expect(context["threshold"] as? Int == 0)
        #expect(OsaurusCore.JSONValue.number(2).templateContextValue as? Int == 2)
        #expect(OsaurusCore.JSONValue.number(2.5).templateContextValue as? Double == 2.5)
        #expect(OsaurusCore.JSONValue.number(Double.greatestFiniteMagnitude).templateContextValue as? Double
            == Double.greatestFiniteMagnitude)
    }

    @Test(arguments: ["messages", "tools", "add_generation_prompt"])
    func structuralKeysCannotReplaceCanonicalRequestInputs(key: String) throws {
        #expect(throws: ChatTemplateParameters.InvalidParameter.self) {
            try ChatTemplateParameters.validate([key: .string("replacement")])
        }
        #expect(throws: ChatTemplateParameters.InvalidParameter.self) { try chat([key: .null]) }
    }

    @Test func compatibleRemoteWiresPreserveArbitraryVariablesAndSampling() async throws {
        let service = RemoteProviderService(provider: RemoteProvider(
            name: "fixture", host: "localhost", providerProtocol: .http, port: 8000,
            basePath: "/v1", authType: .none, providerType: .openaiLegacy),
            models: ["extractor"], resolvedHeaders: [:])
        let request = await service.buildChatRequest(messages: [ChatMessage(role: "user", content: "Ada")],
            parameters: GenerationParameters(temperature: 0, maxTokens: 16, topPOverride: 0.9,
                topKOverride: 0, minPOverride: 0, templateKwargs: kwargs), model: "extractor", stream: true,
            tools: nil, toolChoice: nil)
        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(wire["top_k"] as? Int == 0)
        #expect(wire["min_p"] as? Double == 0)
        let rendered = try #require(wire["chat_template_kwargs"] as? [String: Any])
        #expect((rendered["template"] as? [String: Any])?["optional"] is NSNull)
        let responses = try request.toOpenResponsesRequest()
        #expect(responses.chat_template_kwargs == kwargs)
        #expect(responses.top_k == 0 && responses.min_p == 0)
        #expect(throws: RemoteProviderServiceError.self) { try request.toCodexOpenResponsesRequest() }
    }

}
