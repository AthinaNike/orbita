//
//  DeclaredReasoningEffortTests.swift
//  osaurus
//
//  Qwen3.8's `reasoning_effort` chat-template kwarg accepts ONLY
//  low/medium/xhigh — the template `raise_exception`s on anything else, and
//  the adapter used to forward the app's generic ladder (`high`, `max`)
//  verbatim, hard-failing the prompt render. These tests pin the stamped
//  jang_config contract, the snapping policy, the template-derived fallback
//  for raw HF bundles, and the dispatch behavior end to end.
//

import Foundation
import MLXLMCommon
import Testing

@testable import OsaurusCore

@Suite(.serialized)
struct DeclaredReasoningEffortTests {

    @Test("a live effort selection wins over an older saved toggle during recovery")
    func liveEffortWinsOverSavedToggle() async {
        let controls = await ChatTurnGenerationControls.captureForSend(
            modelId: "proof/Qwen3.8-reasoning-cold-send",
            activeModelOptions: ["reasoningEffort": .string("low")],
            storedExplicitOptions: ["disableThinking": .bool(true)],
            resolveCapability: { _ in Issue.record("A live choice must not trigger cold recovery") }
        )
        #expect(controls.reasoningEffort == "low")
        #expect(controls.enableThinking == nil)
    }

    private func withOverride<T>(
        _ declaration: DeclaredReasoningEffort.Declaration?,
        forModelId targetId: String,
        _ body: () throws -> T
    ) rethrows -> T {
        DeclaredReasoningEffort.testDeclarationOverride = { modelId in
            modelId == targetId ? declaration : nil
        }
        defer { DeclaredReasoningEffort.testDeclarationOverride = nil }
        return try body()
    }

    private static let fixedNativeFixture = Data(#"""
        {
          "capabilities": {"supports_reasoning_toggle": false, "reasoning_efforts": []},
          "chat": {"reasoning": {
            "supported": true, "default_mode": "think", "modes": ["think"],
            "template_flag": "reasoning_effort",
            "mode_kwargs": {"think": {"reasoning_effort": "high"}}
          }}
        }
        """#.utf8)

    // MARK: - jang_config parsing

    // MARK: - Snapping

    // MARK: - Template-derived fallback (raw HF bundles)

    // MARK: - UI capability bridge

    // MARK: - Dispatch (MLXBatchAdapter.additionalContext)

    private static let qwen38Id = "JANGQ-AI/Qwen3.8-27B-MXFP8"

    private func dispatchContext(
        effort: String? = nil,
        preserveThinking: Bool? = nil,
        declaration: DeclaredReasoningEffort.Declaration?
    ) -> [String: any Sendable] {
        var options: [String: ModelOptionValue] = [:]
        if let effort { options["reasoningEffort"] = .string(effort) }
        if let preserveThinking { options["preserveThinking"] = .bool(preserveThinking) }
        let generation = GenerationParameters(
            temperature: nil, maxTokens: 256, modelOptions: options)
        return withOverride(declaration, forModelId: Self.qwen38Id) {
            MLXBatchAdapter.additionalContext(
                for: generation, modelName: Self.qwen38Id)
        }
    }

    private static let stampedDeclaration = DeclaredReasoningEffort.Declaration(
        control: .levels(["low", "medium", "xhigh"], defaultLevel: "xhigh"),
        preserveThinking: .init(defaultOn: true)
    )

    @Test("dispatch snaps `high` onto the declared set instead of hard-failing the render")
    func adapterSnapsQwenEffort() {
        let context = dispatchContext(effort: "high", declaration: Self.stampedDeclaration)
        #expect(context["reasoning_effort"] as? String == "xhigh")
        #expect(context["enable_thinking"] as? Bool == true)
    }

    @Test("undeclared bundles keep legacy verbatim forwarding")
    func adapterKeepsLegacyForwardingWithoutDeclaration() {
        let context = dispatchContext(effort: "high", declaration: nil)
        #expect(context["reasoning_effort"] as? String == "high")
        #expect(context["enable_thinking"] as? Bool == true)
    }

    @Test("an unknown explicit effort is forwarded so the template's own raise surfaces")
    func adapterForwardsUnknownEffortVerbatim() {
        let context = dispatchContext(effort: "banana", declaration: Self.stampedDeclaration)
        #expect(context["reasoning_effort"] as? String == "banana")
    }

    @Test("the direct rail still wins over any declared level set")
    func adapterDirectRailStillWins() {
        let context = dispatchContext(effort: "none", declaration: Self.stampedDeclaration)
        #expect(context["enable_thinking"] as? Bool == false)
        #expect(context["reasoning_effort"] == nil)
    }

    @Test("preserve_thinking is sent only when the bundle declares the kwarg")
    func adapterGatesPreserveThinkingOnDeclaration() {
        let declaredOff = dispatchContext(
            effort: "medium", preserveThinking: false, declaration: Self.stampedDeclaration)
        #expect(declaredOff["preserve_thinking"] as? Bool == false)
        #expect(declaredOff["reasoning_effort"] as? String == "medium")

        let undeclared = dispatchContext(effort: "medium", preserveThinking: false, declaration: nil)
        #expect(undeclared["preserve_thinking"] == nil)
    }
}

// MARK: - Declared reasoning modes (Nemotron 3.5: on / medium / off)

extension DeclaredReasoningEffortTests {
    private static let nativeThinkingModeFixture = Data(#"""
        {"chat": {"reasoning": {
          "supported": true, "template_flag": "reasoning_effort",
          "modes": ["think", "no_think"], "default_mode": "think",
          "mode_kwargs": {"think": {"reasoning_effort": "high"},
                          "no_think": {"reasoning_effort": "low"}},
          "supported_reasoning_efforts": ["low", "high"],
          "reasoning_effort_transport": "chat_template_kwarg"
        }}}
        """#.utf8)

    private static let nemotronJang = """
        {"capabilities": {"family": "nemotron_h", "reasoning_parser": "deepseek_r1",
          "reasoning_modes": {"on": {"enable_thinking": true},
                              "medium": {"enable_thinking": true, "medium_effort": true},
                              "off": {"enable_thinking": false}}},
         "chat": {"thinking": {"supported": true, "template_flag": "enable_thinking", "default": true}}}
        """

    // MARK: - Background calls turn reasoning off through the declared rail

    @Test("background thinking-off keeps a profile toggle first (Qwen disableThinking)")
    func backgroundThinkingOffPrefersToggle() {
        let model = "qwen3.5-35b-a3b-4bit"
        let toggle = ModelProfileRegistry.thinkingStoredOption(for: model, enabled: false)
        #expect(toggle != nil)
        let off = ModelProfileRegistry.thinkingOffStoredOption(for: model)
        #expect(off?.id == toggle?.id)
        #expect(off?.value == toggle?.value)
    }

}
