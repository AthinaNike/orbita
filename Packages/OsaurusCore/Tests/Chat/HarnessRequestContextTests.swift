import Foundation
import Testing

@testable import OsaurusCore

struct HarnessRequestContextTests {

    @Test(arguments: [false, true])
    func requestCopyPreservesRuntimeOnlyCachePrefix(replaceModel: Bool) throws {
        var original = request()
        let copied = copy(original, replaceModel: replaceModel)
        #expect(copied.cacheStableSystemPrefix == original.cacheStableSystemPrefix)
        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(copied)) as? [String: Any])
        #expect(wire["cacheStableSystemPrefix"] == nil)
        #expect(wire["inferenceContext"] == nil)
    }

    private func request() -> ChatCompletionRequest {
        ChatCompletionRequest(
            model: "model",
            messages: [ChatMessage(role: "user", content: "request")],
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

    private func copy(_ original: ChatCompletionRequest, replaceModel: Bool) -> ChatCompletionRequest {
        if replaceModel {
            return original.withModel("replacement")
        }
        return original.withContext(
            messages: [ChatMessage(role: "user", content: "replacement")],
            tools: nil,
            toolChoice: nil
        )
    }
}
