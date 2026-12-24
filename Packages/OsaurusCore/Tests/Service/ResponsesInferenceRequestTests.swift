import Foundation
import Testing

@testable import OsaurusCore

struct ResponsesInferenceRequestTests {
    private func legacy() -> ChatCompletionRequest {
        ChatCompletionRequest(
            model: "model",
            messages: [],
            temperature: nil,
            max_tokens: nil,
            stream: true,
            top_p: nil,
            frequency_penalty: nil,
            presence_penalty: nil,
            stop: nil,
            n: nil,
            tools: nil,
            tool_choice: nil
        )
    }

    @Test func omittedGenerationControlsStayOmitted() {
        let request = ResponsesInferenceRequest(chatCompletion: legacy())
        #expect(request.generation.temperature == nil)
        #expect(request.generation.maxOutputTokens == nil)
        #expect(request.generation.topP == nil)
        #expect(request.generation.topK == nil)
        #expect(request.generation.minP == nil)
        #expect(request.generation.frequencyPenalty == nil)
        #expect(request.generation.presencePenalty == nil)
        #expect(request.generation.stop == nil)
        #expect(request.generation.seed == nil)
        #expect(request.generation.outputFormat == nil)
        #expect(request.generation.enableThinking == nil)
        #expect(request.generation.reasoningEffort == nil)
    }

    @Test(arguments: [false, true])
    func legacyOutputTokenAliasPreservesExistingPrecedence(_ bothPresent: Bool) throws {
        var request = try JSONDecoder().decode(
            ChatCompletionRequest.self,
            from:
                Data(#"{"model":"model","messages":[],"max_completion_tokens":4096}"#.utf8)
        )
        if bothPresent {
            request = try JSONDecoder().decode(
                ChatCompletionRequest.self,
                from:
                    Data(#"{"model":"model","messages":[],"max_tokens":2048,"max_completion_tokens":4096}"#.utf8)
            )
        }
        #expect(
            ResponsesInferenceRequest(chatCompletion: request).generation.maxOutputTokens == request.resolvedMaxTokens
        )
        #expect(
            ResponsesInferenceRequest(chatCompletion: request).generation.maxOutputTokens == (bothPresent ? 2048 : 4096)
        )
    }

}
