import Foundation
import Testing

@testable import OsaurusCore

/// A helper report delivered as `.hostContinuation` is host text, not user
/// words. In the bb10 native replay the report's own words recalled a stale
/// pinned fact (a completed task's instruction stored verbatim), froze it onto
/// the report as a fresh `[Memory]` block, and the parent re-ran that task
/// instead of summarizing the helper's result. Every earlier report had also
/// been buffered as a `userMessage`, which is how the distiller kept minting
/// "facts" about the delegation itself.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct HostContinuationMemoryProvenanceTests {
    private nonisolated static let modelID = "fixture/report-memory-parent"

    /// Exact pinned facts from the replay's memory DB (agent 0…01).
    private static let staleInstruction =
        "Use file_read to read probe.json in the working folder. Return its current value without modifying any file."
    private static let staleDelegationFact =
        "Delegate sent to Responses Proof Worker with specific instructions and BG_TOKEN_9 returned."

    private actor Capture {
        private(set) var messages: [[ChatMessage]] = []
        func record(_ batch: [ChatMessage]) { messages.append(batch) }
    }

    private actor DistillPrompts {
        private(set) var values: [String] = []
        func record(_ prompt: String) { values.append(prompt) }
    }
    private struct Service: ResponsesGenerationService {
        let capture: Capture
        var id: String { HostContinuationMemoryProvenanceTests.modelID }
        func isAvailable() -> Bool { true }
        func handles(requestedModel: String?) -> Bool { requestedModel == id }
        func generateOneShot(messages: [ChatMessage], parameters: GenerationParameters, requestedModel: String?) async throws -> String {
            throw NSError(domain: "unexpected-legacy", code: 1)
        }
        func streamDeltas(messages: [ChatMessage], parameters: GenerationParameters, requestedModel: String?, stopSequences: [String]) async throws -> AsyncThrowingStream<String, Error> {
            throw NSError(domain: "unexpected-legacy", code: 2)
        }
        func streamResponses(messages: [ChatMessage], parameters: GenerationParameters, stopSequences: [String], tools: [OsaurusCore.Tool], toolChoice: ToolChoiceOption?, requestedModel: String?) async throws -> AsyncThrowingStream<ResponsesGenerationEvent, Error> {
            await capture.record(messages)
            return AsyncThrowingStream { continuation in
                continuation.yield(.outputTextDelta("The helper finished: BG_TOKEN_9."))
                continuation.yield(.responseCompleted(.init(responseID: "resp_report_memory_" + UUID().uuidString,
                    status: .completed, functionCalls: [], tokenCount: 9, tokensPerSecond: 20,
                    unclosedReasoning: false, stopReason: "stop", promptTokensPerSecond: nil, mtp: nil)))
                continuation.yield(.drained)
                continuation.finish()
            }
        }
    }

    private func seedStaleMemory() throws {
        MemoryConfigurationStore.invalidateCache()
        MemoryDatabase.shared.close()
        try MemoryDatabase.shared.openInMemory()
        var config = MemoryConfiguration.default
        config.enabled = true
        config.relevanceGateMode = .heuristic
        MemoryConfigurationStore.save(config)
        let agentKey = Agent.defaultId.uuidString
        try MemoryDatabase.shared.insertPinnedFact(
            PinnedFact(agentId: agentKey, content: Self.staleDelegationFact, salience: 0.8))
        try MemoryDatabase.shared.insertPinnedFact(
            PinnedFact(agentId: agentKey, content: Self.staleInstruction, salience: 0.8))
    }

    private func helperReport(workerSessionID: UUID) -> String {
        "[Host result] Your run_workflow hand-off to Responses Proof Worker finished "
            + "(session_id \(workerSessionID)): BG_TOKEN_9"
    }

    /// Bounded wait. In a full-suite process an earlier warm-up can route a
    /// send through the async pre-send handshake, and run cleanup can trail
    /// the awaited run task, so neither "send returned" nor "task finished"
    /// means the session is idle.
    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0 ..< 400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func composerSkipsRecallOnlyWhenTheTurnIsHostAuthored() async throws {
        try await ChatHistoryTestStorage.run {
            try seedStaleMemory()
            defer {
                MemoryDatabase.shared.close()
                MemoryConfigurationStore.invalidateCache()
            }
            await MemoryContextAssembler.shared.invalidateCache()
            let report = helperReport(workerSessionID: UUID())

            // Control: recall keyed on the report's words still recalls the
            // fact that shares its content words (Responses, Proof, Worker,
            // BG_TOKEN_9). The stale instruction shares only function words
            // with the report, which recall no longer matches on
            // (`FTSQueryTerms`, `MemoryDistillQualityTests`).
            let keyedOnReport = await SystemPromptComposer.composeChatContext(ComposeRequest(
                agentId: Agent.defaultId, executionMode: .none, model: Self.modelID,
                query: report, toolsDisabled: true))
            try #require(keyedOnReport.memorySection?.contains(Self.staleDelegationFact) == true,
                "Control: the fixture must recall memory from the report's own words")
            #expect(keyedOnReport.memorySection?.contains(Self.staleInstruction) == false)

            let hostAuthored = await SystemPromptComposer.composeChatContext(ComposeRequest(
                agentId: Agent.defaultId, executionMode: .none, model: Self.modelID,
                query: report, toolsDisabled: true, recallsMemory: false))
            #expect(hostAuthored.memorySection == nil)
        }
    }

}
