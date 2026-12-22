//
//  ModelOptionsSnapshot.swift
//  osaurus
//
//  Saves and clears a model's reasoning default in the same per-model
//  `ModelOptionsStore` the composer's picker uses, which is also what
//  ChatEngine applies to agent runs.
//

import Foundation

enum ModelOptionsSnapshot {
    enum ApplyError: Error {
        case unknownOption
        case invalidValue
    }

    /// Keeps one reasoning choice as this model's default for every chat and
    /// agent that inherits it. Thinking and effort replace each other, as in
    /// the picker. Throws when the model does not offer the choice.
    @MainActor
    static func saveReasoningDefault(model: String, enableThinking: Bool?, effort: String?) throws {
        var updated = ModelProfileRegistry.normalizedOptions(
            for: model,
            persisted: ModelOptionsStore.shared.loadOptions(for: model)
        )
        if let enableThinking {
            guard let stored = ModelProfileRegistry.thinkingStoredOption(for: model, enabled: enableThinking)
            else { throw ApplyError.unknownOption }
            for key in ChatTurnGenerationControls.reasoningOptionKeys { updated.removeValue(forKey: key) }
            updated[stored.id] = stored.value
        } else if let effort {
            var levels = reasoningCapabilities(for: model)?.levels.map(\.id) ?? []
            if let definition = ModelProfileRegistry.options(for: model).first(where: { $0.id == "reasoningEffort" }),
                case .segmented(let segments) = definition.kind
            {
                levels += segments.map(\.id)
            }
            guard !levels.isEmpty else { throw ApplyError.unknownOption }
            guard levels.contains(effort) else { throw ApplyError.invalidValue }
            for key in ChatTurnGenerationControls.reasoningOptionKeys { updated.removeValue(forKey: key) }
            updated["reasoningEffort"] = .string(effort)
        } else {
            throw ApplyError.invalidValue
        }
        ModelOptionsStore.shared.saveOptions(updated, for: model)
        NotificationCenter.default.post(name: .modelOptionsChanged, object: model)
    }

    /// Drops a saved Thinking / effort default so the model's own default applies.
    /// Other saved options for the model are kept.
    @MainActor
    static func clearReasoningDefault(model: String) {
        // Raw payload: normalization can hide catalog choices for other options
        // while a provider is still connecting, and those must survive.
        let stored = ModelOptionsStore.shared.storedExplicitOptions(for: model)
            ?? ModelOptionsStore.shared.loadOptions(for: model) ?? [:]
        let updated = stored.filter { !ChatTurnGenerationControls.reasoningOptionKeys.contains($0.key) }
        guard updated != stored else { return }
        ModelOptionsStore.shared.saveOptions(updated, for: model)
        NotificationCenter.default.post(name: .modelOptionsChanged, object: model)
    }

    /// Picker-item capabilities first (Codex catalog, official GPT ids),
    /// then the registry (local bundles' declared effort), as the composer.
    @MainActor
    private static func reasoningCapabilities(for model: String) -> ModelReasoningCapabilities? {
        if let capabilities = ModelPickerItemCache.shared.items.first(where: { $0.id == model })?
            .reasoningCapabilities, !capabilities.isEmpty
        {
            return capabilities
        }
        guard let declared = ModelProfileRegistry.reasoningCapabilities(for: model), !declared.isEmpty
        else { return nil }
        return declared
    }
}

extension Notification.Name {
    /// A model's stored options changed outside the composer. `object` is
    /// the model id.
    static let modelOptionsChanged = Notification.Name("modelOptionsChanged")
}
