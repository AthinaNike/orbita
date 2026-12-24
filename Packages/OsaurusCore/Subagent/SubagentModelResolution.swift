//
//  SubagentModelResolution.swift
//  OsaurusCore — Subagent framework
//
//  The one model-resolution path the chat-driven subagent kinds (spawn,
//  computer_use) share. Each kind previously repeated the same
//  two steps inline: look up the per-agent model override, then fall back to
//  the kind's default model source. This folds that into one precedence
//  (`pickModel`) + one availability gate (`availableOverride`) + one
//  `resolve`, so the kinds can never drift on precedence or fail-closed
//  override availability.
//
//  Image is deliberately NOT a client: it owns its own model system
//  (`imageGenerationModelId` / `imageEditModelId`, `effectiveImageModel`, the
//  gen/edit split + readiness) and sets
//  `SubagentCapability.supportsModelOverride = false`. Every kind that DOES set
//  `supportsModelOverride = true` resolves through here.
//

import Foundation

/// The shared model-resolution layer for chat-driven subagent kinds.
enum SubagentModelResolution {
    /// Pure model precedence: the eval seam (forced run model) wins, then an
    /// AVAILABLE per-agent override, then the kind's default model source.
    /// Empty / whitespace-only entries are treated as absent so a blank stored
    /// value transparently inherits. No dependencies, so the precedence is
    /// unit-testable on its own.
    static func pickModel(
        evalModel: String?,
        availableOverride: String?,
        defaultModel: String?
    ) -> String? {
        trimmedNonEmpty(evalModel)
            ?? trimmedNonEmpty(availableOverride)
            ?? trimmedNonEmpty(defaultModel)
    }

    /// Trim a model id and treat empty / whitespace-only as absent (`nil`), so a
    /// blank stored value transparently inherits at every precedence slot.
    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    /// The stored override id IF it is still usable, else `nil`. A caller with
    /// a non-empty configured override must treat nil as unavailable rather
    /// than silently running the kind default: that would execute an
    /// unconfigured model. The id is
    /// checked against `ModelPickerItemCache`, which mirrors connected
    /// providers. A cold cache can't disprove availability, so the id is
    /// trusted rather than silently dropped.
    @MainActor
    static func availableOverride(_ id: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(id) else { return nil }
        if let remote = RemoteProviderManager.shared.connectedSpawnModelTarget(
            forStoredId: trimmed
        ) {
            return remote.id
        }
        // A canonical spawn-only remote id must always be backed by a live
        // connected provider/service. Do not let a cold picker cache turn a
        // disconnected or removed UUID target into a trusted opaque model id.
        if SpawnRemoteModelIdentity.parse(trimmed) != nil { return nil }
        guard ModelPickerItemCache.shared.isLoaded else { return trimmed }
        return ModelPickerItemCache.shared.items.contains { $0.id == trimmed } ? trimmed : nil
    }

    /// Live resolution for a chat-driven kind.
    ///
    /// - Eval seam: when `evalModel` is set the run model is forced and the
    ///   residency decision is the passthrough `(isLocal: false, plan: .none)` —
    ///   the uniform eval-bypasses-residency invariant, so a deterministic lane
    ///   never depends on live GPU residency.
    /// - Otherwise: resolves the launching agent's `settings`, reads the
    ///   per-agent `effectiveSubagentModel` override, requires it to pass
    ///   `availableOverride` when configured, otherwise uses `defaultModel()`,
    ///   then runs the
    ///   shared `SubagentResidency.resolve` (reject-before-evict).
    ///
    /// `agentId` is the launching agent whose override map + settings are read
    /// (spawn/computer_use pass `scope.agentId`). `defaultModel` is the kind's
    /// default model source, evaluated on the main actor only when no override
    /// is configured. An unavailable configured override fails closed, with
    /// `assignedUnavailableMessage(id)` when given so the error names the model.
    ///
    /// The delegated dispatcher carries the resolved model into the child so
    /// execution uses the same model admission priced.
    static func resolve(
        capabilityId: String,
        agentId: UUID?,
        evalModel: String?,
        unavailableMessage: String,
        assignedUnavailableMessage: (@Sendable (String) -> String)? = nil,
        honorConfiguredOverride: Bool = true,
        defaultModel: @escaping @Sendable @MainActor () -> String?
    ) async throws -> String {
        // Eval seam: force the model.
        if let forced = trimmedNonEmpty(evalModel) {
            return forced
        }

        let config = SubagentConfigurationStore.snapshot()
        let isDefault = agentId == Agent.defaultId
        let model: String? = try await MainActor.run {
            if honorConfiguredOverride {
                let settings = agentId.flatMap { AgentManager.shared.agent(for: $0)?.settings }
                let configuredOverride = SubagentToolVisibility.effectiveSubagentModel(
                    capabilityId: capabilityId,
                    isDefault: isDefault,
                    config: config,
                    settings: settings
                )
                if let configuredOverride = trimmedNonEmpty(configuredOverride) {
                    guard let available = availableOverride(configuredOverride) else {
                        throw SubagentError.unavailable(
                            assignedUnavailableMessage?(configuredOverride) ?? unavailableMessage
                        )
                    }
                    return available
                }
            }
            return pickModel(
                evalModel: nil,
                availableOverride: nil,
                defaultModel: defaultModel()
            )
        }
        guard let model, !model.isEmpty else {
            throw SubagentError.unavailable(unavailableMessage)
        }

        return model
    }

}
