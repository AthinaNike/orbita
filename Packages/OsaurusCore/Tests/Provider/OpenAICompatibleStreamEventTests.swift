import Foundation
import Testing

@testable import OsaurusCore

struct OpenAICompatibleStreamEventTests {

    @Test func minimalOpenAIChunk_yieldsVisibleContent() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"choices":[{"delta":{"content":"hello"}}]}"#.utf8),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .continue = outcome else {
            Issue.record("Expected stream parser to continue, got \(outcome)")
            return
        }
        #expect(yielded == ["hello"])
    }

    @Test func usageOnlyChunk_isIgnoredWithoutParseWarning() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}"#.utf8),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .continue = outcome else {
            Issue.record("Expected usage-only chunk to continue, got \(outcome)")
            return
        }
        #expect(yielded.isEmpty)
    }

    @Test func fullChatCompletionBody_yieldsVisibleContentAndFinishes() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {"id":"chatcmpl_1","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"hello from full body"},"finish_reason":"stop"}]}
                """.utf8
            ),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .finishNormal = outcome else {
            Issue.record("Expected full router body to finish normally, got \(outcome)")
            return
        }
        #expect(yielded == ["hello from full body"])
    }

    @Test func oneShotChatCompletion_preservesOpenAICompatibleToolCalls() throws {
        let (content, toolCalls) = try RemoteProviderService.parseResponse(
            Data(
                """
                {
                  "id":"chatcmpl_1",
                  "object":"chat.completion",
                  "created":0,
                  "model":"venice/minimax-m3",
                  "choices":[{
                    "index":0,
                    "message":{
                      "role":"assistant",
                      "content":null,
                      "tool_calls":[{
                        "id":"call_1",
                        "type":"function",
                        "function":{"name":"sandbox_write_file","arguments":"{\\\"path\\\":\\\"tetris.html\\\",\\\"content\\\":\\\"<html></html>\\\"}"}
                      }]
                    },
                    "finish_reason":"tool_calls"
                  }],
                  "usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}
                }
                """.utf8
            ),
            providerType: .openaiLegacy
        )

        #expect(content == nil)
        let call = try #require(toolCalls?.first)
        #expect(call.id == "call_1")
        #expect(call.function.name == "sandbox_write_file")
        #expect(call.function.arguments == #"{"path":"tetris.html","content":"<html></html>"}"#)
    }

    /// A stream that carries only sentinels (a reasoning model that never emits
    /// visible content) collects to empty rather than leaking sentinel text.
    @Test func oneShotStream_sentinelOnlyCollectsEmpty() async throws {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        continuation.yield(StreamingReasoningHint.encode("only thinking, no answer"))
        continuation.yield(StreamingToolHint.encode("noop"))
        continuation.finish()

        let result = try await RemoteProviderService.collectVisibleText(from: stream)
        #expect(result.isEmpty)
    }

    @Test func toolCallDeltas_accumulateUntilTheTrailingUsageChunk() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let firstOutcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"get_weather","arguments":""}}]}}]}
                """.utf8
            ),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )
        guard case .continue = firstOutcome else {
            Issue.record("Expected first tool-call delta to continue, got \(firstOutcome)")
            return
        }

        let argsOutcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\\"city\\\":\\\"Irvine\\\"}"}}]}}]}
                """.utf8
            ),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )
        guard case .continue = argsOutcome else {
            Issue.record("Expected args delta to continue, got \(argsOutcome)")
            return
        }

        let finishOutcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#.utf8),
            providerType: .openaiLegacy,
            state: &state,
            yield: { yielded.append($0) }
        )

        // The call dispatches at the stream's end, once the `usage` chunk that
        // follows the finish has been read; until then it stays accumulated.
        guard case .continue = finishOutcome else {
            Issue.record("Expected the finish to wait for the usage chunk, got \(finishOutcome)")
            return
        }
        #expect(state.accumulatedToolCalls.count == 1)
        let call = state.accumulatedToolCalls[0]
        #expect(call?.name == "get_weather")
        #expect(call?.id == "call_1")
        #expect(call?.args == #"{"city":"Irvine"}"#)
        #expect(yielded.contains { StreamingToolHint.decode($0) == "get_weather" })
    }

}
