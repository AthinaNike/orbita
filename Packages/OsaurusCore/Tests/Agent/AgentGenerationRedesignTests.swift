import Foundation
import Testing
@preconcurrency import MLXLMCommon
@testable import OsaurusCore

struct AgentGenerationRedesignTests {

    @Test("runtime fallback and unknown remote defaults are not fabricated UI examples")
    func unknownAndRuntimeDefaults() {
        let preview = AgentGenerationInheritedValues.resolve(
            modelID: "fixture",
            isLocal: true,
            modelDefaults: .empty,
            runtime: .init(),
            appTopP: nil,
            modelOptions: [:],
            draft: .init()
        )
        #expect(preview[.topK].text == String(GenerateParameters().topK))
        #expect(preview[.topK].source == "Runtime")
        #expect(preview[.maxTokens].customText == nil)
        #expect(preview[.maxTokens].text != "Unlimited")
        #expect(preview[.repetitionPenalty].customText == nil)
        for id in [nil, "remote/provider"] as [String?] {
            let remote = AgentGenerationInheritedValues.resolve(
                modelID: id,
                isLocal: false,
                modelDefaults: .empty,
                runtime: .init(),
                appTopP: nil,
                modelOptions: [:],
                draft: .init()
            )
            #expect(remote[.topK].customText == nil)
            #expect(remote[.topK].source == "")
            #expect(remote[.stop].customText == "[]")
            #expect(remote[.templateKwargs].customText == "{}")
            let explicitApp = AgentGenerationInheritedValues.resolve(modelID: id, isLocal: false,
                modelDefaults: .empty, runtime: .init(), appTopP: 0.72, modelOptions: [:], draft: .init())
            #expect(explicitApp[.topP] == .init(text: "0.72", source: "App", customText: "0.72"))
            #expect(explicitApp[.temperature].customText == nil)
        }
    }

    @Test("chip entry preserves exact strings, duplicates, removal and pending Save input")
    func chipsRoundTrip() throws {
        var draft = AgentGenerationDraft(settings: .init(stop: ["END", "END", " spaced ", "\n\\\""]))
        draft.pendingStopSequence = " pending \n"
        let values = try draft.validated()
        #expect(values.settings?.stop == ["END", "END", " spaced ", "\n\\\"", " pending \n"])
        try draft.commitStopSequence()
        #expect(draft.pendingStopSequence.isEmpty)
        #expect(try draft.validated().settings == values.settings)
        var chips = try draft.stopSequencesIncludingPending()
        chips.remove(at: 1)
        try draft.setStopSequences(chips)
        #expect(try draft.validated().settings?.stop == ["END", " spaced ", "\n\\\"", " pending \n"])
        draft.pendingStopSequence = "unsaved"
        draft.stop.setCustom(false)
        #expect(try draft.validated().settings == nil)
        draft.stop.setCustom(true, inheritedText: "[]")
        #expect(try draft.validated().settings?.stop?.last == "unsaved")
        #expect(draft.overrideCount == 1)
    }

    @Test("inline validation reuses existing save rules and does not report unrelated errors")
    func inlineValidation() throws {
        var draft = AgentGenerationDraft()
        draft.maxTokens = .init("")
        draft.topP = .init("0")
        #expect(draft.validationMessage(for: .maxTokens)?.contains("select Inherit") == true)
        #expect(draft.validationMessage(for: .topP) == nil)
        draft.templateKwargs = .init(#"{"messages":[]}"#)
        #expect(draft.validationMessage(for: .templateKwargs) != nil)
        draft.thinking = "off"
        draft.reasoningEffort = "low"
        #expect(draft.overrideCount == 5)
        draft.stop = .init("broken JSON")
        draft.pendingStopSequence = "keep"
        #expect(throws: (any Error).self) { try draft.commitStopSequence() }
        #expect(draft.pendingStopSequence == "keep")
        #expect(draft.stop.text == "broken JSON")
    }
}
