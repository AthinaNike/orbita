//
//  OllamaLocalContextTests.swift
//  osaurusTests
//
//  Models running in Ollama on this Mac: prior reasoning reaches the wire in
//  the field Ollama reads, the context comes from `/api/ps`, the window stays
//  within the Mac's memory, and long files are read in parts with notes.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Ollama on this Mac")
struct OllamaLocalContextTests {
    private static func provider(host: String = "localhost", port: Int? = 11434) -> RemoteProvider {
        RemoteProvider(
            name: "Ollama", host: host, providerProtocol: .http, port: port, basePath: "/v1",
            authType: .none, providerType: .openaiLegacy)
    }

    private static func step(_ id: String, reasoning: String?, text: String? = nil) -> ChatMessage {
        ChatMessage(
            role: "assistant", content: text,
            tool_calls: [
                ToolCall(id: id, type: "function", function: ToolCallFunction(name: "file_read", arguments: "{}"))
            ],
            tool_call_id: nil, reasoning_content: reasoning)
    }

    private static func result(_ id: String, _ text: String) -> ChatMessage {
        ChatMessage(role: "tool", content: text, tool_calls: nil, tool_call_id: id)
    }

    // MARK: - Reasoning replay

    private static func wireMessages(host: String, port: Int) async throws -> [[String: Any]] {
        let service = RemoteProviderService(
            provider: provider(host: host, port: port), models: ["qwen3.5:9b"], resolvedHeaders: [:])
        let request = await service.buildChatRequest(
            messages: [
                ChatMessage(role: "user", content: "first"),
                ChatMessage(
                    role: "assistant", content: "old answer", tool_calls: nil, tool_call_id: nil,
                    reasoning_content: "old reasoning"),
                ChatMessage(role: "user", content: "second"),
                step("c1", reasoning: "I must open the file"),
                result("c1", "data"),
            ],
            parameters: GenerationParameters(temperature: 0.2, maxTokens: 64),
            model: "qwen3.5:9b", stream: false, tools: nil, toolChoice: nil)
        let body = try #require(try await service.buildURLRequest(for: request).httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(json["messages"] as? [[String: Any]])
    }

    @Test func currentStepsKeepTheirReasoningInTheFieldOllamaReads() async throws {
        let messages = try await Self.wireMessages(host: "localhost", port: 11434)
        #expect(messages[3]["reasoning"] as? String == "I must open the file")
        #expect(messages[1]["reasoning"] == nil)
        #expect(messages.allSatisfy { $0["reasoning_content"] == nil })
    }

    @Test func otherServersStillGetNoReasoning() async throws {
        let messages = try await Self.wireMessages(host: "dc01", port: 8000)
        #expect(messages.allSatisfy { $0["reasoning"] == nil && $0["reasoning_content"] == nil })
    }

    // MARK: - Context

    @Test func runningContextIsReadFromPs() {
        let data = Data(#"{"models":[{"name":"qwen3.5:9b","context_length":262144},{"name":"old:1b"}]}"#.utf8)
        #expect(OllamaModelCatalog.decodeRunningContexts(data) == ["qwen3.5:9b": 262_144])
        #expect(OllamaModelCatalog.decodeRunningContexts(Data("oops".utf8)).isEmpty)

        let id = UUID()
        OllamaModelCatalog.recordRunningContexts(providerId: id, ["Qwen3.5:9b": 32_768, "llama:latest": 8_192])
        #expect(OllamaModelCatalog.runningContext(providerId: id, model: "qwen3.5:9b") == 32_768)
        #expect(OllamaModelCatalog.runningContext(providerId: id, model: "llama") == 8_192)
        OllamaModelCatalog.remove(providerId: id)
        #expect(OllamaModelCatalog.runningContext(providerId: id, model: "qwen3.5:9b") == nil)
    }

    @Test func onlyOllamaOnThisMacCountsAsLocal() {
        let local = Self.provider()
        let lan = Self.provider(host: "192.168.1.20")
        #expect(OllamaModelCatalog.localModel(forPrefixedModelId: "ollama/qwen3.5:9b", providers: [local])?.model == "qwen3.5:9b")
        #expect(OllamaModelCatalog.localModel(forPrefixedModelId: "ollama/qwen3.5:9b", providers: [lan]) == nil)
        #expect(OllamaModelCatalog.localModel(forPrefixedModelId: "openai/gpt-4o", providers: [local]) == nil)
        #expect(!OllamaModelCatalog.isLocalOllama(Self.provider(port: 1234).renamed("LM Studio")))
    }

    @Test func memoryLimitAppliesOnlyWhereItWasMeasured() {
        let gb: UInt64 = 1_073_741_824
        #expect(OllamaModelCatalog.memoryContextLimit(physicalMemory: 16 * gb) == 24_000)
        #expect(OllamaModelCatalog.memoryContextLimit(physicalMemory: 32 * gb) == nil)
    }

    @Test func aCapTheUserSetReplacesTheMemoryLimit() {
        let window = AgentLoopBudget.ContextWindowResolution(tokens: 262_144, source: .providerMetadata)
        let limited = AgentLoopBudget.applyingLocalMemoryLimit(window, limit: 24_000, globalCap: nil, agentCap: nil)
        #expect(limited == .init(tokens: 24_000, source: .localMemory))
        #expect(AgentLoopBudget.applyingLocalMemoryLimit(window, limit: 24_000, globalCap: 64_000, agentCap: nil) == window)
        #expect(AgentLoopBudget.applyingLocalMemoryLimit(window, limit: 24_000, globalCap: nil, agentCap: 8_000) == window)
        let small = AgentLoopBudget.ContextWindowResolution(tokens: 4_096, source: .providerMetadata)
        #expect(AgentLoopBudget.applyingLocalMemoryLimit(small, limit: 24_000, globalCap: nil, agentCap: nil) == small)
        #expect(AgentLoopBudget.readBlockChars(window: 24_000) == 12_000)
        #expect(AgentLoopBudget.readBlockChars(window: 262_144) == ToolOutputCaps.fileReadMax)
    }

    // MARK: - Reading in parts

    @Test func longFileComesInPartsUntilTheEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-parts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lines = (1...900).map { "riga \($0) con un po' di testo per la prova" }
        try lines.joined(separator: "\n").write(
            to: root.appendingPathComponent("lungo.txt"), atomically: true, encoding: .utf8)

        let tool = FileReadTool(rootPath: root, localBlockCharsOverride: 12_000)
        var start = 1
        var parts = 0
        var lastLine = 0
        while parts < 10 {
            let output = try await tool.execute(
                argumentsJSON: #"{"path":"lungo.txt","start_line":\#(start),"max_chars":60000}"#)
            let payload = try #require(ToolEnvelope.successPayload(output) as? [String: Any])
            parts += 1
            #expect((payload["text"] as? String ?? "").count <= 12_500)
            #expect(payload["part_note"] != nil)
            #expect(payload["paging_warning"] == nil)
            lastLine = payload["end_line"] as? Int ?? 0
            guard let next = payload["next_start_line"] as? Int else { break }
            start = next
        }
        #expect(parts > 1 && parts < 10)
        #expect(lastLine == 900)
    }

    @Test func droppedPartsLeaveTheirNotes() {
        let body = #"{"part_note":"x","text":""# + String(repeating: "a", count: 12_000) + #""}"#
        var messages = [ChatMessage(role: "user", content: "riassumi")]
        for n in 1...8 {
            messages.append(Self.step("c\(n)", reasoning: nil, text: "Nota \(n)"))
            messages.append(Self.result("c\(n)", body))
        }
        let manager = AgentLoopBudget.makeBudgetManager(
            contextWindow: 24_000, systemPromptChars: 4_000, toolTokens: 1_500, maxResponseTokens: nil)
        let watermark = CompactionWatermark()
        var sent: [ChatMessage] = []
        // Grow step by step, as the agent loop does.
        for end in stride(from: 3, through: messages.count, by: 2) {
            let trimmed = manager.trimMessagesReportingOverflow(Array(messages[..<end]), watermark: watermark)
            #expect(!trimmed.overBudget)
            sent = trimmed.messages
        }
        #expect(watermark.droppedCount > 0)
        let text = sent.compactMap(\.content).joined(separator: "\n")
        for n in 1...8 { #expect(text.contains("Nota \(n)")) }
        #expect(sent.filter { $0.role == "tool" }.count >= 3)
    }

    @Test func partsMayGoOnPastTheOrdinaryReadLimit() {
        let state = AgentTaskState()
        func read(_ step: Int) {
            let envelope = ToolEnvelope.success(
                tool: "file_read",
                result: [
                    "kind": "file", "path": "big.pptx", "text": "x", "truncated": true, "part_note": "x",
                    "next_start_line": step * 100 + 1, "next_end_line": 5_000,
                ])
            state.record(name: "file_read", argsJSON: #"{"path":"big.pptx","start_line":\#(step)}"#, result: envelope)
        }
        for step in 1...5 { read(step) }
        #expect(state.nextStepBias()?.contains("key points") == true)
        for step in 6...9 { read(step) }
        #expect(state.nextStepBias()?.contains("Stop re-reading") == true)
    }

    @Test func metalOutOfMemoryFromOllamaIsExplained() {
        let error = RemoteProviderServiceError.requestFailed(
            "HTTP 500: mlx runner failed: panic: mlx: [METAL] Command buffer execution failed: Insufficient Memory")
        let outcome = ChatRunOutcome.classify(error: error)
        #expect(outcome?.kind == .memoryExhausted)
        #expect(outcome?.explanation == L("Ask for a smaller part of the file or start a new chat. A smaller model, or closing other apps, also helps."))
    }
}

extension RemoteProvider {
    fileprivate func renamed(_ name: String) -> RemoteProvider {
        var copy = self
        copy.name = name
        return copy
    }
}
