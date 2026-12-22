import Foundation
import Testing

@testable import OsaurusCore

struct OsaurusRouterProviderTests {
    @Test func routerAndPeerOsaurusUseDifferentChatEndpoints() {
        #expect(RemoteProviderType.osaurus.chatEndpoint == "/run")
        #expect(RemoteProviderType.osaurusRouter.chatEndpoint == "/v1/chat/completions")
    }

    @Test func routerMinimalOpenAIChunk_yieldsVisibleContent() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"choices":[{"delta":{"content":"hello"}}]}"#.utf8),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .continue = outcome else {
            Issue.record("Expected stream parser to continue, got \(outcome)")
            return
        }
        #expect(yielded == ["hello"])
    }

    @Test func routerUsageOnlyChunk_isIgnoredWithoutParseWarning() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}"#.utf8),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .continue = outcome else {
            Issue.record("Expected usage-only chunk to continue, got \(outcome)")
            return
        }
        #expect(yielded.isEmpty)
    }

    @Test func routerErrorEvent_finishesWithErrorInsteadOfEmptySuccess() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"error":{"code":"PROVIDER_ERROR","message":"provider failed upstream"}}"#.utf8),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .finishWithError(let error) = outcome else {
            Issue.record("Expected router error event to finish with error, got \(outcome)")
            return
        }
        #expect(error.localizedDescription.contains("provider failed upstream"))
        #expect(yielded.isEmpty)
    }

    @Test func routerFullChatCompletionBody_yieldsVisibleContentAndFinishes() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {"id":"chatcmpl_1","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"hello from full body"},"finish_reason":"stop"}]}
                """.utf8
            ),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .finishNormal = outcome else {
            Issue.record("Expected full router body to finish normally, got \(outcome)")
            return
        }
        #expect(yielded == ["hello from full body"])
    }

    @Test func routerOneShotChatCompletion_preservesOpenAICompatibleToolCalls() throws {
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
            providerType: .osaurusRouter
        )

        #expect(content == nil)
        let call = try #require(toolCalls?.first)
        #expect(call.id == "call_1")
        #expect(call.function.name == "sandbox_write_file")
        #expect(call.function.arguments == #"{"path":"tetris.html","content":"<html></html>"}"#)
    }

    /// A stream that carries only sentinels (a reasoning model that never emits
    /// visible content) collects to empty rather than leaking sentinel text.
    @Test func routerOneShotStream_sentinelOnlyCollectsEmpty() async throws {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        continuation.yield(StreamingReasoningHint.encode("only thinking, no answer"))
        continuation.yield(StreamingToolHint.encode("noop"))
        continuation.finish()

        let result = try await RemoteProviderService.collectVisibleText(from: stream)
        #expect(result.isEmpty)
    }

    @Test func routerFullChatCompletionBodyWithToolCall_finishesWithInvocation() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let outcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {
                  "id":"chatcmpl_1",
                  "object":"chat.completion",
                  "choices":[{
                    "index":0,
                    "message":{
                      "role":"assistant",
                      "content":null,
                      "tool_calls":[{
                        "index":0,
                        "id":"call_1",
                        "type":"function",
                        "function":{"name":"sandbox_write_file","arguments":"{\\\"path\\\":\\\"tetris.html\\\",\\\"content\\\":\\\"<html></html>\\\"}"}
                      }]
                    },
                    "finish_reason":"tool_calls"
                  }]
                }
                """.utf8
            ),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .finishWithToolCall(let invocations) = outcome, let invocation = invocations.first
        else {
            Issue.record("Expected full router body tool call, got \(outcome)")
            return
        }
        #expect(invocations.count == 1)
        #expect(invocation.toolName == "sandbox_write_file")
        #expect(invocation.toolCallId == "call_1")
        #expect(invocation.jsonArguments == #"{"path":"tetris.html","content":"<html></html>"}"#)
        #expect(yielded.contains { StreamingToolHint.decode($0) == "sandbox_write_file" })
    }

    @Test func routerRawJSONLine_isTreatedAsEventPayload() {
        var eventData = ""

        RemoteProviderService.processSSELine(
            Data(#"{"choices":[{"message":{"role":"assistant","content":"raw"}}]}"#.utf8),
            providerType: .osaurusRouter,
            into: &eventData
        )

        #expect(eventData == #"{"choices":[{"message":{"role":"assistant","content":"raw"}}]}"#)
    }

    @Test func routerToolCallDeltas_accumulateAndFinishWithInvocation() {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        var yielded: [String] = []

        let firstOutcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(
                """
                {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"get_weather","arguments":""}}]}}]}
                """.utf8
            ),
            providerType: .osaurusRouter,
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
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )
        guard case .continue = argsOutcome else {
            Issue.record("Expected args delta to continue, got \(argsOutcome)")
            return
        }

        let finishOutcome = RemoteProviderService.handleStreamEvent(
            jsonData: Data(#"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#.utf8),
            providerType: .osaurusRouter,
            state: &state,
            yield: { yielded.append($0) }
        )

        guard case .finishWithToolCall(let invocations) = finishOutcome,
            let invocation = invocations.first
        else {
            Issue.record("Expected tool-call finish, got \(finishOutcome)")
            return
        }
        #expect(invocations.count == 1)
        #expect(invocation.toolName == "get_weather")
        #expect(invocation.toolCallId == "call_1")
        #expect(invocation.jsonArguments == #"{"city":"Irvine"}"#)
        #expect(yielded.contains { StreamingToolHint.decode($0) == "get_weather" })
    }

    private func routerDiagnosticsState() -> RemoteProviderService.StreamingState {
        var state = RemoteProviderService.StreamingState(stopSequences: [], trackContent: false)
        state.routerDiagnostics = RemoteProviderService.RouterStreamDiagnostics(
            model: "osaurus/minimax-m3",
            messageRoles: ["system", "user"],
            toolNames: ["sandbox_write_file"],
            toolChoice: "auto",
            idempotencyKeySuffix: "attempt-1",
            requestBodyBytes: 512
        )
        return state
    }

    private func routerDiagnosticsAfterProcessing(
        _ payloads: [String]
    ) -> RemoteProviderService.RouterStreamDiagnostics {
        var state = routerDiagnosticsState()
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        _ = stream

        for payload in payloads {
            let shouldFinish = RemoteProviderService.processEventPayload(
                payload,
                state: &state,
                providerType: .osaurusRouter,
                tools: [],
                continuation: continuation
            )
            if shouldFinish { break }
        }
        continuation.finish()
        return state.routerDiagnostics!
    }
}
