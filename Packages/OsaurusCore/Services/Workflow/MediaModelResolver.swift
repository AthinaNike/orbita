//
//  MediaModelResolver.swift
//  osaurus
//
//  Which model of the connected providers a media step runs on. A step names
//  a family, an exact id, or nothing (the person's default image model).
//  Setup, the run, and the Architect's `media_models` action all resolve
//  through here, so "Setup says ready" and "the run found a model" never
//  disagree.
//

import Foundation

/// One model a media step could run on.
struct MediaModelCandidate: Equatable, Sendable, Identifiable {
    /// `MediaModelInfo.id`.
    var id: String
    var displayName: String
    var ready: Bool
    var media: MediaModelInfo

    var target: MediaModelTarget { media.target }

    func supports(_ action: MediaAction) -> Bool {
        guard ready else { return false }
        switch action {
        case .generate: return media.kind == .image
        case .edit: return media.kind == .image && media.constraints.supportsImageEdit
        case .upscale: return media.kind == .image && media.constraints.supportsUpscale
        case .video: return media.kind.isVideo
        }
    }

    /// What the step's fields can be for this model, for the editor and the
    /// Architect.
    var constraintsSummary: [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        let c = media.constraints
        if let s = c.defaultSteps { out["default_steps"] = .number(Double(s)) }
        if let s = c.maxSteps { out["max_steps"] = .number(Double(s)) }
        if let d = c.dimensionDivisor { out["dimension_multiple"] = .number(Double(d)) }
        if !c.durations.isEmpty { out["durations"] = .array(c.durations.map(JSONValue.string)) }
        if !c.resolutions.isEmpty { out["resolutions"] = .array(c.resolutions.map(JSONValue.string)) }
        if !c.aspectRatios.isEmpty { out["aspect_ratios"] = .array(c.aspectRatios.map(JSONValue.string)) }
        if !c.backgrounds.isEmpty { out["backgrounds"] = .array(c.backgrounds.map(JSONValue.string)) }
        if let v = c.defaultBackground { out["default_background"] = .string(v) }
        if !c.tasks.isEmpty { out["tasks"] = .array(c.tasks.map(JSONValue.string)) }
        if !c.thinkingLevels.isEmpty { out["thinking_levels"] = .array(c.thinkingLevels.map(JSONValue.string)) }
        if let v = c.defaultThinkingLevel { out["default_thinking_level"] = .string(v) }
        if c.supportsImageEdit { out["supports_edit"] = .bool(true) }
        if c.supportsUpscale { out["supports_upscale"] = .bool(true) }
        if let maxSources = c.maxSourceImages { out["max_sources"] = .number(Double(maxSources)) }
        if c.audioConfigurable { out["audio"] = .bool(true) }
        if let limit = c.promptCharacterLimit { out["prompt_character_limit"] = .number(Double(limit)) }
        if let price = media.pricing?.minimumUSD { out["minimum_usd"] = .number(price) }
        return out
    }
}

enum MediaModelResolver {

    enum Failure: Error, Equatable, LocalizedError {
        /// Nothing here can do this action at all.
        case noneConnected(MediaAction)
        /// The named family or id is not here (or cannot do the action).
        case notFound(MediaAction, String)

        var errorDescription: String? {
            switch self {
            case .noneConnected(let action):
                return L("No connected provider can \(MediaModelResolver.verb(action)). Connect one in Model Defaults → Images & Video.")
            case .notFound(let action, let name):
                return L("\(name) is not connected or cannot \(MediaModelResolver.verb(action)). Connect its provider, or pick another model for this step.")
            }
        }
    }

    static func verb(_ action: MediaAction) -> String {
        switch action {
        case .generate: return L("make images")
        case .edit: return L("edit images")
        case .upscale: return L("upscale images")
        case .video: return L("make videos")
        }
    }

    /// Candidates from the model picker's items.
    static func candidates(from items: [ModelPickerItem]) -> [MediaModelCandidate] {
        items.compactMap(\.mediaModel).map {
            MediaModelCandidate(id: $0.id, displayName: $0.displayName, ready: $0.isAvailable, media: $0)
        }
    }

    @MainActor
    static func liveCandidates() -> [MediaModelCandidate] {
        candidates(from: ModelPickerItemCache.shared.items)
    }

    /// The live candidates once the model cache has loaded. Until its first
    /// build finishes the cache is empty, which reads as "no model".
    @MainActor
    static func loadedLiveCandidates() async -> [MediaModelCandidate] {
        if !ModelPickerItemCache.shared.isLoaded { await ModelPickerItemCache.shared.prewarmModelCache() }
        return liveCandidates()
    }

    /// "Nano Banana 3" and "nano-banana-3" are the same family.
    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func matches(_ candidate: MediaModelCandidate, id: String) -> Bool {
        let wanted = id.lowercased()
        return candidate.id.lowercased() == wanted
            || candidate.target.modelID.lowercased() == wanted
            || candidate.displayName.lowercased() == wanted
    }

    static func matches(_ candidate: MediaModelCandidate, family: String) -> Bool {
        let wanted = normalized(family)
        guard !wanted.isEmpty else { return false }
        return normalized(candidate.target.modelID).contains(wanted) || normalized(candidate.displayName).contains(wanted)
    }

    /// The model for `selector` doing `action`. `preferred` is the
    /// person's configured default for the action (a picker id), used when
    /// the selector names nothing.
    static func resolve(
        _ selector: MediaModelSelector, action: MediaAction, candidates: [MediaModelCandidate],
        preferred: String? = nil
    ) -> Result<MediaModelCandidate, Failure> {
        let pool = candidates.filter { $0.supports(action) }

        if let id = selector.id {
            if let hit = pool.first(where: { matches($0, id: id) }) { return .success(hit) }
            return .failure(.notFound(action, id))
        }
        if let family = selector.family {
            if let hit = pool.first(where: { matches($0, family: family) }) { return .success(hit) }
            return .failure(.notFound(action, family))
        }
        if let preferred, let hit = pool.first(where: { matches($0, id: preferred) }) { return .success(hit) }
        if let first = pool.first { return .success(first) }
        return .failure(.noneConnected(action))
    }

    /// Why a workflow's media requirement cannot run here, or nil.
    static func blockReason(_ requirement: MediaModelRequirement, candidates: [MediaModelCandidate]) -> String? {
        switch resolve(requirement.model, action: requirement.action, candidates: candidates) {
        case .success: return nil
        case .failure(let failure): return failure.localizedDescription
        }
    }

    /// The person's configured default model for an action, as a picker id.
    static func configuredDefault(for action: MediaAction) -> String? {
        let config = SubagentConfigurationStore.snapshot()
        switch action {
        case .generate:
            guard let target = config.defaultImageGenerationTarget else { return nil }
            switch target.backend {
            case .remoteProvider(let id): return "provider:\(id.uuidString):\(target.modelID)"
            }
        case .edit: return config.defaultImageEditModelId
        case .upscale, .video: return nil
        }
    }

    /// The requirement a step's `image` or `video` tool stands for when it
    /// has no model to run on: any model that can do it.
    static func requirement(forTool name: String) -> MediaModelRequirement? {
        switch name {
        case "image": return MediaModelRequirement(action: .generate, model: MediaModelSelector())
        case "video": return MediaModelRequirement(action: .video, model: MediaModelSelector())
        default: return nil
        }
    }
}

extension MediaAction {
    /// What a person calls the model for this action.
    var modelTitle: String {
        switch self {
        case .generate: return L("Image model")
        case .edit: return L("Image editing model")
        case .upscale: return L("Upscaling model")
        case .video: return L("Video model")
        }
    }
}
