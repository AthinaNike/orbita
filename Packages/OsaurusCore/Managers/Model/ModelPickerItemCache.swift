//
//  ModelPickerItemCache.swift
//  osaurus
//
//  Global cache for model picker items shared across all views.
//

import Foundation

@MainActor
final class ModelPickerItemCache: ObservableObject {
    static let shared = ModelPickerItemCache()

    /// The latest known set of picker items.
    ///
    /// Invariant: `items` is monotonic-ish — it always reflects the result of the
    /// last completed rebuild and is never transiently emptied while a rebuild is
    /// in flight. Concurrent rebuild requests are coalesced through a single
    /// in-flight Task so that the "last writer wins" race that previously caused
    /// remote-provider models to disappear at launch can no longer occur.
    @Published private(set) var items: [ModelPickerItem] = [] {
        didSet { chatModelCandidates = items.chatModelCandidates }
    }
    /// The first rebuild has completed.
    @Published private(set) var isLoaded = false

    private let loadItems: @MainActor () async -> [ModelPickerItem]

    /// Stored projection of `items.chatModelCandidates`, recomputed once per
    /// rebuild. The filter runs `isLikelyChatCapable` string matching over
    /// every item, and the subagent model pickers read the candidate list in
    /// their view bodies — per-render recomputation there multiplies that
    /// scan by every graph update while the picker is on screen.
    private(set) var chatModelCandidates: [ModelPickerItem] = []

    /// Whether a connected provider offers a text-to-image model. A synchronous
    /// read off the already-warmed picker cache, used by the subagent gate to
    /// decide whether the `image` tool is injected at all (no image model ->
    /// no tool, so the model is never told it can make images it can't).
    var hasReadyImageGenerationModel: Bool {
        items.contains(where: \.isImageGenerationDelegateCandidate)
    }

    /// Whether a connected provider offers an image-EDIT model. Gates the edit
    /// affordance specifically (the tool's `source_paths` schema, the
    /// edit guidance, and the post-generation edit nudge); generation stays
    /// available via `hasReadyImageGenerationModel` even when this is false.
    var hasReadyImageEditModel: Bool {
        items.contains(where: \.isImageEditDelegateCandidate)
    }

    /// Whether any ready image model (generation or edit) is available — the
    /// coarse gate for whether the `image` tool is injected at all. Both
    /// `image`-surfacing paths read this instead of re-OR'ing the two flags.
    var hasReadyImageModel: Bool {
        hasReadyImageGenerationModel || hasReadyImageEditModel
    }

    var hasReadyVideoGenerationModel: Bool {
        items.contains(where: \.isVideoGenerationDelegateCandidate)
    }

    private var observersRegistered = false

    /// The currently running rebuild Task, if any. All callers join this task
    /// rather than each spawning their own concurrent build that could race to
    /// assign `items` last.
    private var rebuildTask: Task<[ModelPickerItem], Never>?

    /// Set to `true` while a rebuild is in flight to indicate that another
    /// rebuild should run as soon as the current one completes. This coalesces
    /// bursts of `.remoteProviderModelsChanged`
    /// notifications into at most one extra rebuild.
    private var pendingRebuild: Bool = false

    private convenience init() {
        self.init(observeChanges: true, loadItems: Self.computeItems)
    }

    private init(
        observeChanges: Bool,
        loadItems: @escaping @MainActor () async -> [ModelPickerItem]
    ) {
        self.loadItems = loadItems
        if observeChanges { registerObservers() }
    }

    private func registerObservers() {
        guard !observersRegistered else { return }
        observersRegistered = true
        for name: Notification.Name in [
            .remoteProviderModelsChanged,
            .remoteProviderStatusChanged,
            // The `foundation` entry is gated on live Apple Intelligence
            // availability, which `AppConfiguration` re-probes on activation.
            .foundationModelAvailabilityChanged,
        ] {
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    // Note: do NOT call `invalidateCache()` here. Blanking
                    // `items` mid-rebuild created a window where readers
                    // (e.g. ChatView.init) could observe an empty list. The
                    // serialized rebuild below atomically replaces `items`
                    // when finished and coalesces concurrent requests.
                    await self?.buildModelPickerItems()
                }
            }
        }
    }

    /// Rebuilds the picker items, coalescing concurrent callers. Returns the
    /// latest items computed by the rebuild that this call awaited.
    @discardableResult
    func buildModelPickerItems() async -> [ModelPickerItem] {
        if let existing = rebuildTask {
            // A rebuild is already running — request another pass after it
            // finishes (so we pick up state that changed since it started),
            // then await the same task to avoid a parallel build that could
            // race on assigning `items`.
            pendingRebuild = true
            return await existing.value
        }

        let task = Task<[ModelPickerItem], Never> { @MainActor [weak self] in
            guard let self else { return [] }
            var latest: [ModelPickerItem] = []
            repeat {
                self.pendingRebuild = false
                self.items = await self.loadItems()
                self.isLoaded = true
                latest = self.items
            } while self.pendingRebuild
            self.rebuildTask = nil
            return latest
        }
        rebuildTask = task
        return await task.value
    }

    /// The items as they stand, for a reader that doesn't need a rebuild of
    /// its own: every change (models, providers, the cloud catalog) already
    /// rebuilds them as it happens. Waits only for a rebuild under way, or
    /// for a first one. A full rebuild runs to seconds with cloud providers
    /// connected, which the phone's picker waited out on every open.
    func currentItems() async -> [ModelPickerItem] {
        if let rebuildTask { return await rebuildTask.value }
        if isLoaded { return items }
        return await buildModelPickerItems()
    }

    /// Kick off a rebuild without awaiting it. Safe to call at app launch for a
    /// fast first paint — when no remote providers are connected yet this
    /// naturally produces only Foundation, and a subsequent
    /// notification-driven rebuild adds remote models when they arrive.
    func prewarm() {
        Task { await buildModelPickerItems() }
    }

    /// Await a rebuild. Used by AppDelegate after auto-connecting remote
    /// providers to ensure the cache reflects connected providers even if
    /// notifications were missed for any reason.
    func prewarmModelCache() async {
        await buildModelPickerItems()
    }

    /// Hard reset of the cache. This DOES blank `items` and is intended only
    /// for explicit invalidation paths (e.g. completing onboarding) where the
    /// caller will immediately trigger a rebuild.
    func invalidateCache() {
        isLoaded = false
        items = []
    }

    #if DEBUG
        /// Test seam: inject picker items directly so unit tests can exercise the
        /// image-availability gates (and other readers) without a
        /// connected provider. Returns the previous items so the caller can
        /// restore them and avoid leaking seeded state across the shared
        /// singleton into other suites.
        @discardableResult
        func _setItemsForTesting(_ newItems: [ModelPickerItem]) -> [ModelPickerItem] {
            let previous = items
            items = newItems
            isLoaded = true
            return previous
        }

        static func _makeForTesting(
            observeChanges: Bool = false,
            loadItems: @escaping @MainActor () async -> [ModelPickerItem]
        ) -> ModelPickerItemCache {
            ModelPickerItemCache(observeChanges: observeChanges, loadItems: loadItems)
        }
    #endif

    // MARK: - Private

    /// Computes a fresh list of picker items by combining the foundation model
    /// (if available) with the currently connected providers' models.
    @MainActor
    private static func computeItems() async -> [ModelPickerItem] {
        var options: [ModelPickerItem] = []

        if AppConfiguration.shared.foundationModelAvailable {
            options.append(.foundation())
        }

        let manager = RemoteProviderManager.shared
        let remote = Self.remoteModelItems(
            providers: manager.cachedAvailableModels(),
            codexMetadata: OpenAICodexOAuthService.lastModelDiscoverySummary?.modelMetadata ?? [:],
            remoteContextLength: {
                manager.customProviderContextLength(providerId: $0, unprefixedModelId: $1)
            }
        )
        options.append(contentsOf: remote.items)
        for provider in manager.cachedMediaModels() {
            options.append(
                contentsOf: provider.models.map {
                    .fromMediaModel($0, providerId: provider.providerId)
                }
            )
        }

        // Atomically replace the dynamic reasoning option catalog BEFORE the
        // rebuilt items are published, so the option normalizer/UI never see
        // an item advertising capabilities the catalog can't validate.
        // Full replacement also clears entries for removed/disconnected
        // providers.
        RemoteReasoningCapabilityCatalog.replaceAll(remote.reasoningCapabilities)

        return options
    }

    /// Pure remote-item assembly, split from `computeItems()` so the
    /// provider-scoped enrichment rules are unit-testable without live
    /// provider state:
    /// - ChatGPT/Codex providers use the live catalog's display name and
    ///   per-model reasoning capabilities (keyed by bare slug).
    /// - The official `api.openai.com` Open Responses (API-key) route
    ///   attaches the documented GPT-5.6 public reasoning profile.
    /// - Native Anthropic providers attach the thinking/effort contract,
    ///   context window, and lifecycle the Models API advertised per model.
    /// - Custom OpenAI-compatible providers are never assumed to support
    ///   either contract.
    /// Returns the picker items plus the full-id keyed capability map used to
    /// replace `RemoteReasoningCapabilityCatalog`.
    static func remoteModelItems(
        providers: [RemoteProviderManager.CachedProviderModels],
        codexMetadata: [String: CodexModelMetadata],
        remoteContextLength: (UUID, String) -> Int? = { _, _ in nil },
        anthropicModelInfo: (UUID, String) -> AnthropicModelInfo? = {
            AnthropicModelCatalog.info(providerId: $0, modelId: $1)
        }
    ) -> (
        items: [ModelPickerItem],
        reasoningCapabilities: [String: ModelReasoningCapabilities]
    ) {
        var items: [ModelPickerItem] = []
        var capabilities: [String: ModelReasoningCapabilities] = [:]

        for providerInfo in providers {
            let isCodex = providerInfo.providerType == .openAICodex
            let isOfficialOpenAI =
                providerInfo.providerType == .openResponses
                && providerInfo.host.lowercased() == officialOpenAIHost
            for modelId in providerInfo.models {
                let item: ModelPickerItem
                if isCodex {
                    item = .fromCodexRemoteModel(
                        modelId: modelId,
                        providerName: providerInfo.providerName,
                        providerId: providerInfo.providerId,
                        metadata: codexMetadata[unprefixedModelId(modelId)]
                    )
                } else if isOfficialOpenAI {
                    item = .fromOfficialOpenAIModel(
                        modelId: modelId,
                        providerName: providerInfo.providerName,
                        providerId: providerInfo.providerId
                    )
                } else if providerInfo.providerType == .anthropic {
                    let bareId = unprefixedModelId(modelId)
                    let info = anthropicModelInfo(providerInfo.providerId, bareId)
                    let advertisedInput = info?.max_input_tokens.flatMap { $0 > 0 ? $0 : nil }
                    item = .fromRemoteModel(
                        modelId: modelId,
                        providerName: providerInfo.providerName,
                        providerId: providerInfo.providerId,
                        contextLength: remoteContextLength(providerInfo.providerId, bareId)
                            ?? advertisedInput,
                        reasoningCapabilities: AnthropicReasoningContract.capabilities(
                            from: info?.capabilities
                        ),
                        displayName: info.flatMap { $0.display_name.isEmpty ? nil : $0.display_name },
                        description: info?.isDeprecated == true ? "Deprecated" : nil
                    )
                } else {
                    item = .fromRemoteModel(
                        modelId: modelId,
                        providerName: providerInfo.providerName,
                        providerId: providerInfo.providerId,
                        contextLength: remoteContextLength(
                            providerInfo.providerId,
                            unprefixedModelId(modelId)
                        ),
                        // Gemini text models get their documented thinking
                        // levels on routes that forward the effort intact.
                        reasoningCapabilities: GeminiReasoningContract.routeHonorsContract(
                            providerType: providerInfo.providerType,
                            host: providerInfo.host
                        ) ? GeminiReasoningContract.capabilities(forModelId: modelId) : nil
                    )
                }
                items.append(item)
                if let modelCapabilities = item.reasoningCapabilities {
                    capabilities[modelId] = modelCapabilities
                }
            }
        }

        return (items, capabilities)
    }

    /// The official OpenAI API host; the documented GPT-5.6 public reasoning
    /// contract applies only here, never to custom OpenAI-compatible hosts.
    static let officialOpenAIHost = "api.openai.com"

    /// Strip the provider-name prefix that `cachedAvailableModels()` prepends
    /// (e.g. "openai-chatgpt/gpt-5.6-terra" -> "gpt-5.6-terra") so the id
    /// matches the Codex catalog key, which is the model's unprefixed id.
    nonisolated static func unprefixedModelId(_ prefixedId: String) -> String {
        guard let slashIndex = prefixedId.firstIndex(of: "/") else { return prefixedId }
        return String(prefixedId[prefixedId.index(after: slashIndex)...])
    }
}
