import Foundation
import Testing

@testable import OsaurusCore

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct HostContinuationIntentTests {
    private nonisolated static let modelID = "fixture/report-parent"

    private actor Capture {
        struct Entry: Sendable {
            let messages: [ChatMessage]
            let choice: ToolChoiceOption?
            let tools: [OsaurusCore.Tool]
        }
        private(set) var entries: [Entry] = []
        func record(_ entry: Entry) { entries.append(entry) }
    }
    private struct Service: ResponsesGenerationService {
        let capture: Capture
        var calls: [ResponsesFunctionCall] = []
        var id: String { HostContinuationIntentTests.modelID }
        func isAvailable() -> Bool { true }
        func handles(requestedModel: String?) -> Bool { requestedModel == id }
        func generateOneShot(messages: [ChatMessage], parameters: GenerationParameters, requestedModel: String?) async throws -> String {
            throw NSError(domain: "unexpected-legacy", code: 1)
        }
        func streamDeltas(messages: [ChatMessage], parameters: GenerationParameters, requestedModel: String?, stopSequences: [String]) async throws -> AsyncThrowingStream<String, Error> {
            throw NSError(domain: "unexpected-legacy", code: 2)
        }
        func streamResponses(messages: [ChatMessage], parameters: GenerationParameters, stopSequences: [String], tools: [OsaurusCore.Tool], toolChoice: ToolChoiceOption?, requestedModel: String?) async throws -> AsyncThrowingStream<ResponsesGenerationEvent, Error> {
            await capture.record(.init(messages: messages, choice: toolChoice, tools: tools))
            return AsyncThrowingStream { continuation in
                continuation.yield(.outputTextDelta("The helper finished: BG_TOKEN_9."))
                continuation.yield(.responseCompleted(.init(responseID: "resp_report_" + UUID().uuidString,
                    status: .completed, functionCalls: calls, tokenCount: 9, tokensPerSecond: 20,
                    unclosedReasoning: false, stopReason: calls.isEmpty ? "stop" : "tool_calls", promptTokensPerSecond: nil, mtp: nil)))
                continuation.yield(.drained)
                continuation.finish()
            }
        }
    }

    private func isAuto(_ choice: ToolChoiceOption?) -> Bool {
        if case .auto = choice { return true }
        return false
    }
    private func isRequired(_ choice: ToolChoiceOption?) -> Bool {
        if case .required = choice { return true }
        return false
    }

    @Test func hostContinuationHasNoSyntheticUserTextAndKeepsToolsAutomatic() {
        let tool = OsaurusCore.Tool(type: "function", function: .init(name: "run_workflow", description: nil, parameters: nil))
        #expect(ChatTaskIntent.hostContinuation.userText == nil)
        #expect(isAuto(ChatToolChoicePolicy.resolve(tools: [tool], taskIntent: .hostContinuation, attempt: 1)))
        #expect(ChatToolChoicePolicy.resolve(tools: [], taskIntent: .hostContinuation, attempt: 1) == nil)
        #expect(isRequired(ChatToolChoicePolicy.resolve(tools: [tool],
            taskIntent: .init(userText: "Call run_workflow with the task."), attempt: 1)))
    }

    @Test func hostContinuationStillAllowsAnActualModelToolBatch() async throws {
        let capture = Capture()
        let tool = OsaurusCore.Tool(type: "function", function: .init(name: "lookup", description: nil, parameters: nil))
        let call = ResponsesFunctionCall(id: "fc_lookup", callID: "call_lookup", name: "lookup", arguments: "{}")
        let engine = ChatEngine(services: [Service(capture: capture, calls: [call])],
            remoteServicesProvider: { [] })
        var request = ResponsesInferenceRequest(model: Self.modelID,
            input: [.init(role: "user", content: "[Helper report] lookup finished.")])
        request.tools = [tool]
        request.toolChoice = ChatToolChoicePolicy.resolve(tools: [tool], taskIntent: .hostContinuation, attempt: 1)
        let result = try await engine.completeResponse(request: request)
        #expect(result.completion.functionCalls.map(\.callID) == ["call_lookup"])
        #expect(result.completion.dispatchableFunctionCalls.map(\.name) == ["lookup"])
        let entries = await capture.entries
        #expect(entries.count == 1)
        #expect(isAuto(entries.first?.choice))
    }

}
