import Foundation
import Testing
@preconcurrency import MLXLMCommon

@testable import OsaurusCore

struct AgentSpeculationSettingsTests {

    @Test("chat readout projects the same explicit reasoning as the frozen request")
    func reasoningReadout() {
        let model = "allosaurus-v0.1-125b-a6b-jangh2"
        let inherited: [String: ModelOptionValue] = ["reasoningEffort": .string("xhigh"), "unrelated": .bool(true)]
        var controls = ChatTurnGenerationControls.capture(activeModelOptions: inherited)
        #expect(controls.reasoningOptions(for: model) == inherited)
        controls.agentSettings = .init(reasoningEffort: "low")
        #expect(controls.reasoningOptions(for: model)["reasoningEffort"] == .string("low"))
        controls.overrides.reasoningEffort = "medium"
        #expect(controls.reasoningOptions(for: model)["reasoningEffort"] == .string("medium"))
        controls.agentSettings = .init(enableThinking: false, templateKwargs: ["thinking": .bool(true)])
        controls.overrides = .init()
        #expect(controls.reasoningOptions(for: model)["disableThinking"] == .bool(true))
        controls.agentSettings = .init(templateKwargs: ["thinking": .bool(true)])
        #expect(controls.reasoningOptions(for: model)["disableThinking"] == .bool(false))
        controls = .capture(activeModelOptions: [:])
        controls.agentSettings = .init(templateKwargs: ["reasoning_effort": .string(" high ")])
        #expect(controls.reasoningOptions(for: model)["reasoningEffort"] == .string("high"))
        var request = ResponsesInferenceRequest(model: model, input: [])
        controls.apply(to: &request)
        #expect(controls.reasoningOptions(for: model) == AgentReasoningPolicy.applyingExplicitReasoning(
            request.generation, to: request.context.modelOptions ?? [:], modelID: model))
        #expect(inherited["reasoningEffort"] == .string("xhigh"))
    }

}

@MainActor
@Suite(.serialized)
struct AgentSpeculationPersistenceTests {

}
