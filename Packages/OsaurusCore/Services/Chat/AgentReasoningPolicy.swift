//
//  AgentReasoningPolicy.swift
//  osaurus
//
//  Preserves the model bundle/template reasoning contract on every surface.
//  Only explicit user or API choices may override omitted thinking controls.
//

import Foundation

enum AgentReasoningPolicy {
    /// Project explicit request reasoning onto runtime options. Shared with the chat
    /// readout so saved agent defaults and template kwargs display what dispatch uses.
    /// Omitted controls do not manufacture model defaults.
    static func applyingExplicitReasoning(
        _ generation: ResponsesGenerationOptions,
        to options: [String: ModelOptionValue],
        modelID: String
    ) -> [String: ModelOptionValue] {
        var options = options
        let enabled = generation.enableThinking
            ?? generation.templateKwargs?["enable_thinking"]?.boolValue
            ?? generation.templateKwargs?["thinking"]?.boolValue
        let effort = (generation.reasoningEffort
            ?? generation.templateKwargs?["reasoning_effort"]?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if Hy3ReasoningProfile.matches(modelId: modelID) {
            if let effort, !effort.isEmpty {
                options["reasoningEffort"] = .string(Hy3ReasoningProfile.normalizedEffort(effort))
            } else if options["reasoningEffort"] == nil, let enabled {
                options["reasoningEffort"] = .string(enabled ? "high" : "no_think")
            }
            options.removeValue(forKey: "disableThinking")
        } else {
            if let enabled { options["disableThinking"] = .bool(!enabled) }
            if let effort, !effort.isEmpty { options["reasoningEffort"] = .string(effort) }
        }
        return options
    }

    /// Return the thinking override an agent/tool request should add, or nil
    /// when the caller/model contract must remain untouched.
    ///
    /// Explicit wire and model-option choices win. Otherwise leave the control
    /// omitted, including for agent/tool requests and template-only defaults.
    static func defaultEnableThinking(
        explicitEnableThinking: Bool?,
        explicitReasoningEffort: String?,
        modelOptions: [String: ModelOptionValue]
    ) -> Bool? {
        if let explicitEnableThinking {
            return explicitEnableThinking
        }
        if let disableThinking = modelOptions["disableThinking"]?.boolValue {
            return !disableThinking
        }
        if let explicitReasoningEffort,
            !explicitReasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return nil
        }
        if let optionEffort = modelOptions["reasoningEffort"]?.stringValue,
            !optionEffort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return nil
        }
        // Tool availability is not a user choice about reasoning. The backend
        // resolves omitted controls.
        return nil
    }

    /// Presentation follows explicit choices. With none, the provider applies its own default.
    static func effectiveEnableThinkingForPresentation(
        modelOptions: [String: ModelOptionValue]
    ) -> Bool {
        defaultEnableThinking(
            explicitEnableThinking: nil,
            explicitReasoningEffort: nil,
            modelOptions: modelOptions
        ) ?? false
    }
}
