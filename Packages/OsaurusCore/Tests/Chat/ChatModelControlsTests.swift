import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct ChatModelControlsTests {
    private let model = "fixture-org/fixture-model"
    private var key: String { ChatModelControls.key(for: model) }

    private func savedAgent() -> Agent {
        let agent = Agent(name: "Conversation controls", temperature: 0.23, maxTokens: 321,
            generationSettings: .init(topP: 0.81, topK: 17, minP: 0.04,
                repetitionPenalty: 1.1, frequencyPenalty: 0.2, presencePenalty: 0.3,
                seed: 42, stop: ["END"], reasoningEffort: "low",
                templateKwargs: ["extraction_schema": .string("kept")]),
            autonomousExec: .init(enabled: false))
        AgentStore.save(agent)
        AgentManager.shared.refresh()
        return agent
    }

    private func session(for agent: Agent) -> ChatSession {
        let session = ChatSession()
        session.agentId = agent.id
        session.selectedModel = model
        return session
    }

    @Test("reasoning kind replaces aliases and preserves unrelated template and sampling fields")
    func reasoningAliases() {
        let saved = AgentGenerationSettings(topK: 9, enableThinking: true, reasoningEffort: "high",
            templateKwargs: ["enable_thinking": .bool(true), "thinking": .bool(true),
                "reasoning_effort": .string("high"), "custom": .string("kept")])
        let thinking = ChatModelControls(enableThinking: false).applying(to: saved)
        #expect(thinking?.enableThinking == false)
        #expect(thinking?.reasoningEffort == nil)
        #expect(thinking?.templateKwargs == ["custom": .string("kept")])
        #expect(thinking?.topK == 9)
        let effort = ChatModelControls(reasoningEffort: "none").applying(to: saved)
        #expect(effort?.enableThinking == nil && effort?.reasoningEffort == "none")
        #expect(effort?.templateKwargs == ["custom": .string("kept")])
        #expect(saved.enableThinking == true && saved.reasoningEffort == "high")
        #expect(ChatModelControls().applying(to: saved)?.templateKwargs == saved.templateKwargs)
        #expect(ChatModelControls().applying(to: nil) == nil)
    }

    @Test("conversation controls survive JSON and synced history reopen; legacy sessions inherit")
    func persistence() async throws {
        try await ChatHistoryTestStorage.run {
            let values: [String: ChatModelControls] = [key: .init(enableThinking: false),
                "second/model": .init(reasoningEffort: "none")]
            let data = ChatSessionData(selectedModel: model,
                turns: [ChatTurnData(id: UUID(), role: .user, content: "preserved history")], modelControls: values)
            let roundTrip = try JSONDecoder().decode(ChatSessionData.self, from: JSONEncoder().encode(data))
            #expect(roundTrip.modelControls == values)
            let store = LocalConversationStore.shared
            try store.open()
            try store.saveSession(data)
            let loaded = try #require(store.loadSession(id: data.id))
            #expect(loaded.modelControls == values)
            #expect(loaded.turns.first?.content == "preserved history")
            var reset = loaded
            reset.modelControls = nil
            try store.saveSession(reset)
            #expect(store.loadSession(id: data.id)?.modelControls == nil)
            let chat = ChatSession()
            chat.load(from: loaded)
            #expect(chat.modelControls == values)
            chat.reset()
            #expect(chat.modelControls.isEmpty)
            let legacy = ChatSessionData(turns: [])
            let legacyBytes = try JSONEncoder().encode(legacy)
            #expect(try JSONDecoder().decode(ChatSessionData.self, from: legacyBytes).modelControls == nil)
            chat.load(from: legacy)
            #expect(chat.modelControls.isEmpty)
        }
    }

    // MARK: - Save as default

    private let thinkingModel = "OsaurusAI/Qwen3.6-35B-A3B-MXFP8"
    private let effortModel = "o3-mini"

    private func inheritingAgent(_ name: String) -> Agent {
        let agent = Agent(name: name, autonomousExec: .init(enabled: false))
        AgentStore.save(agent)
        AgentManager.shared.refresh()
        return agent
    }

    /// Runs `body` with the per-model option store for `models` emptied, then restores it.
    private func withCleanModelOptions(_ models: [String], _ body: () throws -> Void) rethrows {
        let saved = models.map { ($0, ModelOptionsStore.shared.storedExplicitOptions(for: $0)) }
        for model in models { ModelOptionsStore.shared.saveOptions([:], for: model) }
        defer { for (model, options) in saved { ModelOptionsStore.shared.saveOptions(options ?? [:], for: model) } }
        try body()
    }

    @Test("Make default for the model reaches other agents' new chats; restore removes it")
    func saveToModelDefault() async throws {
        try await ChatHistoryTestStorage.run {
            try withCleanModelOptions([thinkingModel]) {
                let first = inheritingAgent("Inherits A")
                let second = inheritingAgent("Inherits B")
                let target = try ChatReasoningDefault.save(
                    .init(enableThinking: false), model: thinkingModel, agentId: first.id)
                #expect(target == .model)
                #expect(ModelOptionsStore.shared.loadOptions(for: thinkingModel)?["disableThinking"]?.boolValue == true)
                #expect(AgentStore.load(id: first.id)?.generationSettings?.hasReasoningOverride != true)

                let chat = ChatSession()
                chat.agentId = second.id
                chat.selectedModel = thinkingModel
                chat.activeModelOptions = ModelOptionsStore.shared.loadOptions(for: thinkingModel) ?? [:]
                #expect(chat.captureGenerationControls().enableThinking == false)

                ModelOptionsSnapshot.clearReasoningDefault(model: thinkingModel)
                #expect(ModelOptionsStore.shared.storedExplicitOptions(for: thinkingModel) == nil)
                chat.activeModelOptions = ModelOptionsStore.shared.loadOptions(for: thinkingModel) ?? [:]
                #expect(chat.captureGenerationControls().enableThinking == nil)
            }
        }
    }

    @Test("model effort default validates against the model's offered efforts and replaces Thinking")
    func modelEffortDefaultValidation() throws {
        try withCleanModelOptions([effortModel]) {
            ModelOptionsStore.shared.saveOptions(["disableThinking": .bool(true)], for: effortModel)
            try ModelOptionsSnapshot.saveReasoningDefault(model: effortModel, enableThinking: nil, effort: "high")
            let stored = ModelOptionsStore.shared.storedExplicitOptions(for: effortModel)
            #expect(stored?["reasoningEffort"]?.stringValue == "high")
            #expect(stored?["disableThinking"] == nil)
            #expect(throws: ModelOptionsSnapshot.ApplyError.invalidValue) {
                try ModelOptionsSnapshot.saveReasoningDefault(model: effortModel, enableThinking: nil, effort: "xhigh")
            }
            #expect(ModelOptionsStore.shared.storedExplicitOptions(for: effortModel)?["reasoningEffort"]?.stringValue == "high")
        }
    }

    @Test("a saved model Thinking Off never cancels a conversation or agent effort")
    func higherLayerEffortShadowsSavedModelThinking() async throws {
        try await ChatHistoryTestStorage.run {
            try withCleanModelOptions([model]) {
                let stored: [String: ModelOptionValue] = ["disableThinking": .bool(true), "customFlag": .string("kept")]
                ModelOptionsStore.shared.saveOptions(stored, for: model)

                let chat = session(for: inheritingAgent("Conversation effort"))
                chat.activeModelOptions = stored
                #expect(chat.captureGenerationControls().enableThinking == false)
                chat.updateModelControls([key: .init(reasoningEffort: "high")])
                let controls = chat.captureGenerationControls()
                #expect(controls.enableThinking == nil)
                #expect(controls.reasoningEffort == "high")
                #expect(controls.modelOptions == ["customFlag": .string("kept")])
                #expect(controls.storedExplicitOptions == ["customFlag": .string("kept")])

                var request = ResponsesInferenceRequest(model: model, input: [])
                controls.apply(to: &request)
                #expect(request.generation.enableThinking == nil)
                #expect(request.generation.reasoningEffort == "high")
                #expect(request.context.modelOptions?["disableThinking"] == nil)

                let agentChat = session(for: savedAgent())
                agentChat.activeModelOptions = stored
                #expect(agentChat.captureGenerationControls().modelOptions?["disableThinking"] == nil)
                #expect(agentChat.captureGenerationControls().reasoningEffort == "low")
            }
        }
    }

    // MARK: - Model switch translation

    @Test("a model switch carries Off into the new vocabulary and clears what the model lacks")
    func modelSwitchTranslatesSavedReasoning() async throws {
        try await ChatHistoryTestStorage.run {
            let cloudModel = "osaurus/deepseek-v4-1-flash-1017"
            let dsv41 = AgentGenerationReasoningChoices(
                efforts: .init(levels: ["instruct", "low", "medium", "high", "xhigh", "max"].map { .init(id: $0) },
                    defaultLevelId: "high"),
                supportsThinking: false)
            @MainActor func agent(_ name: String, model: String, _ settings: AgentGenerationSettings) -> Agent {
                let agent = Agent(name: name, defaultModel: model, generationSettings: settings,
                    autonomousExec: .init(enabled: false))
                AgentStore.save(agent)
                return agent
            }
            let thinkingOff = agent("ebuyer", model: cloudModel, .init(topK: 17, enableThinking: false))
            let effortNone = agent("browser", model: cloudModel, .init(reasoningEffort: "none"))
            let unsupported = agent("ultra", model: cloudModel, .init(reasoningEffort: "ultra"))
            let elsewhere = agent("local", model: model, .init(enableThinking: false))
            AgentManager.shared.refresh()

            let changed = AgentManager.shared.applyReasoningTranslation(using: dsv41, model: cloudModel)
            #expect(Set(changed) == [thinkingOff.id, effortNone.id, unsupported.id])
            #expect(AgentStore.load(id: thinkingOff.id)?.generationSettings == .init(topK: 17, reasoningEffort: "instruct"))
            #expect(AgentStore.load(id: effortNone.id)?.generationSettings == .init(reasoningEffort: "instruct"))
            #expect(AgentStore.load(id: unsupported.id)?.generationSettings == nil)
            #expect(AgentStore.load(id: elsewhere.id)?.generationSettings == .init(enableThinking: false))
            // Already-translated agents are left alone on the next pass.
            #expect(AgentManager.shared.applyReasoningTranslation(using: dsv41, model: cloudModel).isEmpty)
        }
    }
}

private actor ConversationControlsCaptureEngine: ChatEngineProtocol {
    private(set) var request: ChatCompletionRequest?
    func streamChat(request: ChatCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        self.request = request
        return AsyncThrowingStream { continuation in
            continuation.yield("ok")
            continuation.finish()
        }
    }
    func completeChat(request _: ChatCompletionRequest) async throws -> ChatCompletionResponse {
        throw NSError(domain: "ChatModelControlsTests", code: 1)
    }
}
