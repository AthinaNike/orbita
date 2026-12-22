//
//  ModelPickerItem.swift
//  osaurus
//
//  Rich model picker item with metadata and source information.
//

import Foundation

enum ModelChatEndpointCapability: String, Codable, Sendable {
    case supported
    case unsupported
    case unknown
}

/// Represents a model in the model picker with rich metadata
struct ModelPickerItem: Identifiable, Hashable {
    /// The source/provider of the model
    enum Source: Hashable {
        case foundation
        case remote(providerName: String, providerId: UUID)

        var displayName: String {
            switch self {
            case .foundation:
                return "Foundation"
            case .remote(let providerName, _):
                return providerName
            }
        }

        /// Stable identifier unique per source instance (safe for row IDs).
        var uniqueKey: String {
            switch self {
            case .foundation: return "foundation"
            case .remote(_, let providerId): return "remote-\(providerId.uuidString)"
            }
        }

        var sortOrder: Int {
            switch self {
            case .foundation:
                return 0
            case .remote:
                return 4
            }
        }

    }

    /// Full model identifier (used for selection)
    let id: String

    /// Short display name for the model
    let displayName: String

    /// Source/provider of the model
    let source: Source

    /// Whether this is a Vision Language Model
    let isVLM: Bool

    /// Provider-scoped chat endpoint support. OpenAI's `/v1/models` listing
    /// exposes only ids, so those rows remain explicitly unknown instead of a
    /// successful listing being misrepresented as a chat capability claim.
    let chatEndpointCapability: ModelChatEndpointCapability

    /// Description of the model (optional)
    let description: String?

    /// Context window in tokens, from the provider's own listing or the
    /// ChatGPT/Codex catalog's `context_window`. Also read by
    /// `AgentToolLoop.providerContextWindow` to resolve the runtime/chat
    /// budget for remote models; `nil` when the source has no window.
    let contextLength: Int?

    /// Whether the provider's catalog says the model can call tools. Nil when
    /// the catalog does not say.
    let supportsToolCalling: Bool?

    /// Catalog-driven reasoning-effort capabilities for remote models: the
    /// live ChatGPT/Codex catalog contract, or the documented official
    /// OpenAI GPT-5.6 API-key contract. Nil for models without a dynamic
    /// effort surface (they keep the static profile fallback).
    let reasoningCapabilities: ModelReasoningCapabilities?

    /// Provider-neutral media metadata for image/video rows.
    let mediaModel: MediaModelInfo?

    init(
        id: String,
        displayName: String,
        source: Source,
        isVLM: Bool = false,
        chatEndpointCapability: ModelChatEndpointCapability = .supported,
        description: String? = nil,
        contextLength: Int? = nil,
        supportsToolCalling: Bool? = nil,
        reasoningCapabilities: ModelReasoningCapabilities? = nil,
        mediaModel: MediaModelInfo? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.source = source
        self.isVLM = isVLM
        self.chatEndpointCapability = chatEndpointCapability
        self.description = description
        self.contextLength = contextLength
        self.supportsToolCalling = supportsToolCalling
        self.reasoningCapabilities = reasoningCapabilities
        self.mediaModel = mediaModel
    }

    /// Check if model matches search query using fuzzy matching.
    func matches(searchQuery: String) -> Bool {
        guard !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return [displayName, id, source.displayName].contains { SearchService.matches(query: searchQuery, in: $0) }
    }

    /// Cross-provider key under which this model is stored in the favourites
    /// list — the source's unique key plus the id, so the same id offered by two
    /// providers is bookmarked independently.
    var favoriteKey: String {
        FavoriteModelsStore.key(sourceKey: source.uniqueKey, modelId: id)
    }
}

// MARK: - Factory Methods

extension ModelPickerItem {
    /// Create a Foundation model picker item
    static func foundation() -> ModelPickerItem {
        return ModelPickerItem(
            id: "foundation",
            displayName: "Foundation",
            source: .foundation,
            description: "Apple's built-in on-device model"
        )
    }

    /// Create a remote provider model picker item. `contextLength` is the
    /// window the provider's `/models` endpoint advertised (e.g. vLLM's
    /// `max_model_len`), when known; it feeds the same provider-metadata
    /// resolution step router models use, ahead of the 128k fallback.
    static func fromRemoteModel(
        modelId: String,
        providerName: String,
        providerId: UUID,
        contextLength: Int? = nil,
        reasoningCapabilities: ModelReasoningCapabilities? = nil,
        displayName catalogDisplayName: String? = nil,
        description: String? = nil
    ) -> ModelPickerItem {
        ModelPickerItem(
            id: modelId,
            displayName: catalogDisplayName ?? displayName(fromModelId: modelId),
            source: .remote(providerName: providerName, providerId: providerId),
            description: description,
            contextLength: contextLength,
            reasoningCapabilities: reasoningCapabilities
        )
    }

    static func fromMediaModel(_ model: MediaModelInfo, providerId: UUID) -> ModelPickerItem {
        let details = [
            model.privacy,
            model.pricing?.minimumUSD.map { "From \(USDPriceText.format($0))" },
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
        return ModelPickerItem(
            id: model.id,
            displayName: model.displayName,
            source: .remote(providerName: model.providerName, providerId: providerId),
            description: details.isEmpty ? nil : details,
            mediaModel: model
        )
    }

    /// Create a ChatGPT/Codex remote model picker item enriched with the
    /// live catalog's display name and per-model reasoning capabilities.
    /// `metadata` is nil for fallback (pre-catalog) slugs, which then behave
    /// exactly like plain remote items.
    static func fromCodexRemoteModel(
        modelId: String,
        providerName: String,
        providerId: UUID,
        metadata: CodexModelMetadata?
    ) -> ModelPickerItem {
        let catalogDisplayName = metadata?.displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelPickerItem(
            id: modelId,
            displayName: (catalogDisplayName?.isEmpty == false ? catalogDisplayName : nil)
                ?? displayName(fromModelId: modelId),
            source: .remote(providerName: providerName, providerId: providerId),
            isVLM: metadata?.supportsImageInput ?? true,
            contextLength: metadata?.contextWindow,
            reasoningCapabilities: metadata.flatMap(ModelReasoningCapabilities.init(codex:))
        )
    }

    /// Create a picker item for the official `api.openai.com` API-key route.
    /// GPT-5.6 models attach the documented public reasoning profile
    /// (`none` … `max`, never Codex-only `ultra`); every other id keeps the
    /// plain `/v1/models` id/display behavior and the generic static
    /// profile fallback. Context length comes from `officialOpenAIContextWindow`
    /// since `/v1/models` never reports one (see that table's doc comment).
    static func fromOfficialOpenAIModel(
        modelId: String,
        providerName: String,
        providerId: UUID
    ) -> ModelPickerItem {
        ModelPickerItem(
            id: modelId,
            displayName: displayName(fromModelId: modelId),
            source: .remote(providerName: providerName, providerId: providerId),
            chatEndpointCapability: .unknown,
            description:
                "Chat compatibility is unknown because OpenAI /v1/models does not publish endpoint capabilities.",
            contextLength: officialOpenAIContextWindow(forModelId: modelId),
            reasoningCapabilities: officialOpenAIReasoningCapabilities(forModelId: modelId)
        )
    }

    /// Documented public-API reasoning contract for the official host, keyed
    /// by model family. Nil for families without a documented profile (they
    /// fall through to the static `ModelProfile` registry).
    static func officialOpenAIReasoningCapabilities(forModelId modelId: String) -> ModelReasoningCapabilities? {
        if isPublicGPT6ModelId(modelId) {
            let bare = (modelId.split(separator: "/").last.map(String.init) ?? modelId).lowercased()
            let acceptsNone = officialOpenAIGPT6NoneModels.contains { bare.hasPrefix($0) }
            return acceptsNone ? .officialOpenAIGPT6WithNone : .officialOpenAIGPT6Astra
        }
        if isPublicGPT56ModelId(modelId) { return .officialOpenAIGPT56 }
        return nil
    }

    /// GPT-6 models whose effort range starts at `none` (verified live). Every
    /// other GPT-6 slug (`gpt-6-astra`, `gpt-6.1-sol`, unknown snapshots)
    /// gets the `low`-floored profile, which never sends a value the model
    /// rejects.
    private static let officialOpenAIGPT6NoneModels = ["gpt-6.1-terra", "gpt-6-luna", "gpt-6-sol"]

    /// Whether the official API accepts `none` as a real effort for the
    /// model, so it must reach the wire instead of being stripped. Families
    /// without a documented profile (GPT-5.1 … 5.5) answer from the static
    /// profile that offers them `none`; dropping it would fall back to the
    /// API default (`medium` on GPT-5.5) and keep reasoning on.
    static func officialOpenAIAcceptsNoneEffort(modelId: String) -> Bool {
        if let capabilities = officialOpenAIReasoningCapabilities(forModelId: modelId) {
            return capabilities.levels.contains { $0.id == "none" }
        }
        guard let profile = ModelProfileRegistry.profile(for: modelId),
            let option = profile.options.first(where: { $0.id == "reasoningEffort" }),
            case .segmented(let segments) = option.kind
        else { return false }
        return segments.contains { $0.id == "none" }
    }

    /// Context window (tokens) for known `api.openai.com` model families,
    /// keyed by the documented slug prefix (longest match wins so dated
    /// snapshots like `gpt-5.5-2026-01-01` still resolve). OpenAI's `/v1/models`
    /// endpoint never reports a context window — confirmed against the live
    /// API, which returns only `id`/`object`/`created`/`owned_by` — so this is
    /// the only source for the official API-key route. Values are from
    /// `developers.openai.com/api/docs/models/<slug>`; update when OpenAI ships
    /// a new family. Scoped to the official host only — never applied to
    /// OpenAI-compatible proxies, whose `id` values aren't OpenAI's to trust.
    /// GPT-6 uses the documented maximum *input* (922,000): its 1.05M window
    /// includes output, and prompts budgeted against the full window are
    /// rejected before compaction kicks in.
    private static let officialOpenAIContextWindows: [(prefix: String, tokens: Int)] = [
        ("gpt-6", 922_000),
        ("gpt-5.6", 1_050_000),
        ("gpt-5.5", 1_050_000),
        ("gpt-5.4", 1_050_000),
        ("gpt-5.2", 400_000),
        ("gpt-5", 400_000),
        ("gpt-4.1", 1_047_576),
        ("gpt-4o", 128_000),
        ("o4-mini", 200_000),
        ("o3", 200_000),
        ("gpt-3.5-turbo", 16_385),
    ]

    static func officialOpenAIContextWindow(forModelId modelId: String) -> Int? {
        let bare = (modelId.split(separator: "/").last.map(String.init) ?? modelId).lowercased()
        return officialOpenAIContextWindows
            .filter { bare.hasPrefix($0.prefix) }
            .max { $0.prefix.count < $1.prefix.count }?
            .tokens
    }

    /// Whether a (possibly provider-prefixed) id names a GPT-5.6 model
    /// covered by the documented public API reasoning contract.
    static func isPublicGPT56ModelId(_ id: String) -> Bool {
        let bare = id.split(separator: "/").last.map(String.init) ?? id
        return bare.lowercased().hasPrefix("gpt-5.6")
    }

    /// Whether a (possibly provider-prefixed) id names a GPT-6 model
    /// (`gpt-6-astra` and any dated snapshot of it) covered by the documented
    /// public API reasoning contract.
    static func isPublicGPT6ModelId(_ id: String) -> Bool {
        let bare = (id.split(separator: "/").last.map(String.init) ?? id).lowercased()
        guard bare.hasPrefix("gpt-6") else { return false }
        let rest = bare.dropFirst("gpt-6".count)
        return rest.isEmpty || rest.hasPrefix("-") || rest.hasPrefix(".")
    }

    /// Short display name from a (possibly provider-prefixed) model id: the
    /// segment after the last "/", e.g. "osaurus/<upstream>/model-b" -> "model-b".
    private static func displayName(fromModelId id: String) -> String {
        guard let slashIndex = id.lastIndex(of: "/") else { return id }
        return String(id[id.index(after: slashIndex)...])
    }
}

// MARK: - Default-selection capability heuristic

extension ModelPickerItem {
    /// Whether answers are computed on this Mac: Apple's model, or a server
    /// here (Ollama, LM Studio).
    var runsOnThisMac: Bool {
        source == .foundation || RemoteProviderManager.runsOnThisMac(pickerModelId: id)
    }

    /// Heuristic used only for default-selection: is this item plausibly a
    /// chat-capable model?
    ///
    /// Remote providers expose `/v1/models` as a flat list of IDs with no
    /// capability metadata, so an embedding or reranker model is
    /// indistinguishable by type from a chat model. When such a model happens
    /// to be first in the list, the Chat tab previously auto-selected it and
    /// every message failed with an opaque HTTP 500. This check lets the
    /// default-selection step skip obvious non-chat IDs while remaining
    /// conservative: if a chat model has an unusual name that trips the
    /// heuristic, the array helper below falls back to the first item so the
    /// picker is never left empty when models exist.
    var isLikelyChatCapable: Bool {
        if mediaModel != nil { return false }
        if chatEndpointCapability == .unsupported { return false }
        switch source {
        case .foundation:
            // Foundation is Apple's on-device chat model.
            return true
        case .remote:
            return !Self.isLikelyEmbeddingOrRerankerID(id)
        }
    }

    /// Whether a stored or requested id names this media row.
    func matchesMediaModel(_ modelId: String) -> Bool {
        id == modelId || mediaModel?.target.modelID == modelId
    }

    var isImageGenerationDelegateCandidate: Bool {
        mediaModel?.kind == .image && mediaModel?.isAvailable == true
    }

    var isImageEditDelegateCandidate: Bool {
        mediaModel?.kind == .image
            && mediaModel?.isAvailable == true
            && mediaModel?.constraints.supportsImageEdit == true
    }

    var isVideoGenerationDelegateCandidate: Bool {
        mediaModel?.kind.isVideo == true && mediaModel?.isAvailable == true
    }

    var isMediaGeneration: Bool {
        mediaModel != nil
    }

    /// Ranking used only when Chat needs an automatic fallback selection.
    var defaultChatSelectionRank: Int {
        if mediaModel != nil { return 40 }
        switch source {
        case .foundation:
            return 10
        case .remote:
            return isLikelyChatCapable ? 15 : 30
        }
    }

    /// Token- and prefix-based classifier that returns `true` when the model
    /// ID almost certainly belongs to an embedding or reranker family.
    ///
    /// Matching is word-boundary so "embedded" in a chat model's description
    /// would not trigger (though only the ID is inspected). A provider prefix
    /// like `"provider-name/model-id"` is stripped before matching.
    static func isLikelyEmbeddingOrRerankerID(_ id: String) -> Bool {
        // Strip any `"provider/"` prefix added by `fromRemoteModel`.
        let tail = id.split(separator: "/").last.map(String.init) ?? id
        let lower = tail.lowercased()

        // Whole-token match on non-alphanumerics so we catch, e.g.,
        // `text-embedding-ada-002`, `nomic-embed-text`, `bge-reranker-v2-m3`
        // without misfiring on substrings like `embedded` or `rerankable`.
        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for token in tokens {
            switch token {
            case "embedding", "embeddings", "embed",
                "reranker", "rerank",
                "colbert":
                return true
            default:
                break
            }
        }

        // Family prefixes whose IDs don't always literally contain the word
        // "embed" (e.g. `bge-small-en-v1.5`). Kept deliberately short to avoid
        // false positives on ambiguous families like `e5-mistral-*-instruct`.
        for prefix in ["bge-", "nomic-embed-"] where lower.hasPrefix(prefix) {
            return true
        }
        return false
    }
}

// MARK: - Tabs

/// A horizontal tab in the model picker: "Local" (Foundation) followed by one
/// tab per connected provider.
struct ModelPickerTab: Identifiable, Equatable {
    /// Stable key: "local" or "remote-<providerId>".
    let key: String

    /// Display title: "Local" or the provider name.
    let title: String

    /// Models shown when this tab is active. 
    let models: [ModelPickerItem]

    var id: String { key }

}

// MARK: - Grouping

extension Array where Element == ModelPickerItem {
    /// Default-selection helper used by the Chat tab.
    ///
    /// Returns the first item that appears chat-capable per
    /// `isLikelyChatCapable`. Falls back to the absolute first item when no
    /// item passes the heuristic, so the picker is never left unset while
    /// items exist — a chat model with an unusual name still gets selected,
    /// just not preferentially.
    var firstChatCapable: ModelPickerItem? {
        let ranked = enumerated()
            .filter { $0.element.isLikelyChatCapable }
            .min {
                let lhs = ($0.element.defaultChatSelectionRank, $0.offset)
                let rhs = ($1.element.defaultChatSelectionRank, $1.offset)
                return lhs < rhs
            }
        return ranked?.element ?? first
    }

    var imageGenerationDelegateCandidates: [ModelPickerItem] {
        filter(\.isImageGenerationDelegateCandidate)
    }

    var videoGenerationDelegateCandidates: [ModelPickerItem] {
        filter(\.isVideoGenerationDelegateCandidate)
    }

    var imageEditDelegateCandidates: [ModelPickerItem] {
        filter(\.isImageEditDelegateCandidate)
    }

    /// Chat-capable candidates for the per-agent subagent model picker
    /// (`computer_use` / `spawn` override). Filters via
    /// `isLikelyChatCapable` so embedding / image-only items are excluded.
    var chatModelCandidates: [ModelPickerItem] {
        filter(\.isLikelyChatCapable)
    }

    /// The chat candidate matching a stored subagent override id, or `nil` when
    /// the id is unset/blank or no longer present (drives the picker's stale
    /// "(unavailable)" tag).
    func subagentChatModelCandidate(id: String?) -> ModelPickerItem? {
        guard let id else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return chatModelCandidates.first { $0.id == trimmed }
    }

    /// Group models by source for display in sections
    func groupedBySource() -> [(source: ModelPickerItem.Source, models: [ModelPickerItem])] {
        var groups: [ModelPickerItem.Source: [ModelPickerItem]] = [:]

        for model in self {
            groups[model.source, default: []].append(model)
        }

        // Sort groups by source order, then sort models within each group
        return
            groups
            .sorted { $0.key.sortOrder < $1.key.sortOrder }
            .map { (source: $0.key, models: $0.value.sorted { $0.displayName < $1.displayName }) }
    }

    /// Group models into picker tabs: a "Local" tab with Foundation, followed by one tab per remote
    /// provider in source order. Tabs with no models are omitted.
    func groupedByTab() -> [ModelPickerTab] {
        var foundationModels: [ModelPickerItem] = []
        // Keyed by uniqueKey; insertion order preserved separately so provider
        // tabs keep a stable order matching the incoming options array.
        var remoteModels: [String: [ModelPickerItem]] = [:]
        var remoteOrder: [(key: String, title: String)] = []

        for model in self {
            switch model.source {
            case .foundation:
                foundationModels.append(model)
            case .remote(let providerName, _):
                let key = model.source.uniqueKey
                if remoteModels[key] == nil {
                    remoteOrder.append((key: key, title: providerName))
                }
                remoteModels[key, default: []].append(model)
            }
        }

        var tabs: [ModelPickerTab] = []
        tabs.reserveCapacity(remoteOrder.count + 1)

        if !foundationModels.isEmpty {
            tabs.append(
                ModelPickerTab(
                    key: "local",
                    title: "Local",
                    models: foundationModels
                )
            )
        }

        for entry in remoteOrder {
            guard let models = remoteModels[entry.key], !models.isEmpty else { continue }
            tabs.append(
                ModelPickerTab(
                    key: entry.key,
                    title: entry.title,
                    models: models.sorted { $0.displayName < $1.displayName }
                )
            )
        }

        return tabs
    }
}

// MARK: - Mock Data (For Testing Performance)

#if DEBUG
    extension ModelPickerItem {
        /// Generate a large list of mock models for testing scroll performance
        static func generateMockModels(count: Int = 500) -> [ModelPickerItem] {
            var models: [ModelPickerItem] = []

            // foundation model
            models.append(.foundation())

            // remote models (OpenAI-like provider)
            let openAIProviderId = UUID()
            let openAIModels = [
                ("gpt-6-astra", "Most capable GPT-6 model", true),
                ("gpt-6.1-sol", "Near-Astra performance at lower cost", true),
                ("gpt-6.1-terra", "Fast visual reasoning and writing", true),
                ("gpt-6-luna", "Efficient for focused, high-volume tasks", true),
            ]

            for (modelId, desc, isVLM) in openAIModels {
                models.append(
                    ModelPickerItem(
                        id: "openai/\(modelId)",
                        displayName: modelId,
                        source: .remote(providerName: "OpenAI", providerId: openAIProviderId),
                        isVLM: isVLM,
                        description: desc
                    )
                )
            }

            // remote models (Anthropic-like provider)
            let anthropicProviderId = UUID()
            let anthropicModels = [
                ("claude-fable-5-2", "Demanding reasoning and long-horizon agentic work", false),
                ("claude-opus-5-5", "Long-running agentic coding and knowledge work", false),
                ("claude-sonnet-5-5", "Balanced performance and speed", false),
                ("claude-haiku-5-5", "Fast and efficient", false),
            ]

            for (modelId, desc, isVLM) in anthropicModels {
                models.append(
                    ModelPickerItem(
                        id: "anthropic/\(modelId)",
                        displayName: modelId,
                        source: .remote(providerName: "Anthropic", providerId: anthropicProviderId),
                        isVLM: isVLM,
                        description: desc
                    )
                )
            }

            // remote models (OpenRouter - large catalog)
            let openRouterProviderId = UUID()
            let baseRemoteModels = [
                "meta-llama/llama-3.2-90b-vision-instruct",
                "meta-llama/llama-3.1-405b-instruct",
                "meta-llama/llama-3.1-70b-instruct",
                "google/gemini-4-argon",
                "google/gemini-3.8-flash",
                "mistralai/mistral-large-2",
                "mistralai/pixtral-12b",
                "cohere/command-r-plus",
                "perplexity/llama-3.1-sonar-large",
                "x-ai/grok-4.7",
            ]

            // generate many variants
            while models.count < count {
                for baseModel in baseRemoteModels {
                    let variants = ["", "-free", "-preview", "-turbo", "-extended"]
                    for variant in variants {
                        let modelId = baseModel + variant
                        let name = modelId.split(separator: "/").last.map(String.init) ?? modelId
                        let isVLM = modelId.contains("vision") || modelId.contains("pixtral")

                        models.append(
                            ModelPickerItem(
                                id: modelId,
                                displayName: name,
                                source: .remote(providerName: "OpenRouter", providerId: openRouterProviderId),
                                isVLM: isVLM,
                                description: "Available via OpenRouter"
                            )
                        )

                        if models.count >= count { break }
                    }
                    if models.count >= count { break }
                }
            }

            return Array(models.prefix(count))
        }
    }
#endif
