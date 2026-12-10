//
//  SearchProviderManager.swift
//  osaurus
//
//  MainActor owner of the native search-provider stack: configuration
//  (ranked providers + per-category routing), custom definitions, Keychain
//  writes, and test/status state for the Search settings tab. The cascade
//  itself runs in `SearchEngine`; the manager hands it immutable snapshots.
//

import Foundation
import Combine

@MainActor
public final class SearchProviderManager: ObservableObject {
    public static let shared = SearchProviderManager()

    public enum ProviderTestStatus: Equatable {
        case testing
        case ok(hitCount: Int, elapsed: TimeInterval)
        case failed(String)
    }

    /// Snapshot of the most recent full-cascade search this session — from a
    /// live tool call or the Try-it playground. The Search tab's hub panel
    /// uses it to show real health ("last search succeeded via …") instead of
    /// claiming search works based purely on configuration. In-memory only:
    /// per-session freshness is exactly what a health signal wants.
    public struct LastSearchOutcome: Equatable {
        public let date: Date
        public let ok: Bool
        /// Winning provider id (nil when every attempt failed).
        public let providerId: String?
        public let hitCount: Int
    }

    @Published public private(set) var configuration: SearchProviderConfiguration
    @Published public private(set) var customDefinitions: [SearchProviderDefinition]
    /// Per-provider result of the most recent pinned test run.
    @Published public private(set) var testStatus: [String: ProviderTestStatus] = [:]
    /// Providers whose declared secrets are all present in Keychain.
    /// Cached so schema composition doesn't hit Keychain per request.
    @Published public private(set) var configuredProviderIds: Set<String> = []
    /// Most recent full-cascade outcome this session (nil until one runs).
    @Published public private(set) var lastOutcome: LastSearchOutcome?

    private let engine: SearchEngine

    init(engine: SearchEngine = .shared) {
        self.engine = engine
        self.configuration = SearchProviderConfigurationStore.load()
        self.customDefinitions = SearchProviderDefinitionStore.loadCustom()
        migratePluginKeysIfNeeded()
        refreshConfiguredProviderIds()
    }

    // MARK: - Definitions

    /// Every known definition: bundled catalog + user-created customs.
    public var definitions: [SearchProviderDefinition] {
        SearchProviderCatalog.bundled + customDefinitions
    }

    public func definition(id: String) -> SearchProviderDefinition? {
        definitions.first { $0.id == id }
    }

    /// Definitions not yet added to the user's provider list, for the
    /// Add Provider gallery (free scrapers are seeded by default and
    /// excluded here).
    public var addableDefinitions: [SearchProviderDefinition] {
        let installed = Set(configuration.providers.map { $0.definitionId })
        return (SearchProviderCatalog.apiProviders + customDefinitions)
            .filter { !installed.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.recommended != rhs.recommended { return lhs.recommended }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    /// The user's providers in rank order, paired with their definitions.
    /// Providers whose definition disappeared (deleted custom) are skipped.
    public var rankedProviders: [(provider: SearchProvider, definition: SearchProviderDefinition)] {
        configuration.providers.compactMap { provider in
            definition(id: provider.definitionId).map { (provider, $0) }
        }
    }

    // MARK: - Mutations

    public func addProvider(definitionId: String, enabled: Bool = true) {
        guard definition(id: definitionId) != nil else { return }
        guard configuration.provider(id: definitionId) == nil else { return }
        // New API providers rank above the free scrapers (which stay the
        // always-available backstop), below existing API providers.
        var providers = configuration.providers
        let firstFreeIndex =
            providers.firstIndex { SearchProviderCatalog.freeProviderIds.contains($0.definitionId) }
            ?? providers.endIndex
        providers.insert(SearchProvider(definitionId: definitionId, enabled: enabled), at: firstFreeIndex)
        configuration.providers = providers
        persist()
    }

    public func removeProvider(definitionId: String) {
        configuration.remove(definitionId: definitionId)
        testStatus[definitionId] = nil
        persist()
    }

    public func setEnabled(_ enabled: Bool, for definitionId: String) {
        configuration.setEnabled(enabled, for: definitionId)
        persist()
    }

    /// Replace the default ranking with `ids` (unknown ids dropped, missing
    /// providers appended in their previous relative order).
    public func setDefaultRanking(_ ids: [String]) {
        var byId: [String: SearchProvider] = [:]
        for p in configuration.providers { byId[p.definitionId] = p }
        var out: [SearchProvider] = []
        var seen = Set<String>()
        for id in ids {
            guard let p = byId[id], seen.insert(id).inserted else { continue }
            out.append(p)
        }
        for p in configuration.providers where seen.insert(p.definitionId).inserted {
            out.append(p)
        }
        configuration.providers = out
        persist()
    }

    public func moveProvider(fromOffsets: IndexSet, toOffset: Int) {
        var providers = configuration.providers
        providers.move(fromOffsets: fromOffsets, toOffset: toOffset)
        configuration.providers = providers
        persist()
    }

    /// Set (or clear with nil/empty) the ranking override for one category.
    public func setRouting(category: String, order: [String]?) {
        if let order, !order.isEmpty {
            configuration.routing[category] = order
        } else {
            configuration.routing.removeValue(forKey: category)
        }
        persist()
    }

    // MARK: - Secrets

    /// Save (or clear, when blank) a secret field. Returns false when the
    /// keychain write failed, so callers can surface that the credential may
    /// not survive relaunch.
    @discardableResult
    public func saveSecret(_ value: String, field: String, for definitionId: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let durable: Bool
        if trimmed.isEmpty {
            durable = SearchProviderKeychain.deleteSecret(field: field, for: definitionId)
        } else {
            durable = SearchProviderKeychain.saveSecret(trimmed, field: field, for: definitionId)
            if !durable, !KeychainQueryHelpers.disablesKeychainForProcess {
                NSLog("SearchProviderManager: failed to save secret to Keychain")
            }
        }
        refreshConfiguredProviderIds()
        return durable
    }

    public func hasSecret(field: String, for definitionId: String) -> Bool {
        let value = SearchProviderKeychain.getSecret(field: field, for: definitionId)
        return value?.isEmpty == false
    }

    // MARK: - Custom definitions

    public func saveCustomDefinition(_ definition: SearchProviderDefinition) throws {
        try SearchProviderDefinitionStore.save(definition)
        customDefinitions = SearchProviderDefinitionStore.loadCustom()
        if configuration.provider(id: definition.id) == nil {
            addProvider(definitionId: definition.id)
        } else {
            refreshConfiguredProviderIds()
        }
    }

    public func deleteCustomDefinition(id: String) {
        SearchProviderDefinitionStore.delete(definitionId: id)
        customDefinitions = SearchProviderDefinitionStore.loadCustom()
        if configuration.provider(id: id) != nil {
            removeProvider(definitionId: id)
        }
    }

    // MARK: - Snapshots / categories

    /// Ranked, enabled provider snapshots for a category (routing override
    /// applied). This is what the engine consumes.
    public func snapshots(for category: String) -> [SearchProviderSnapshot] {
        let byId = Dictionary(
            uniqueKeysWithValues: rankedProviders.map { ($0.provider.definitionId, $0) })
        return configuration.ranking(for: category).compactMap { id -> SearchProviderSnapshot? in
            guard let entry = byId[id], entry.provider.enabled,
                entry.definition.supports(category: category)
            else { return nil }
            return snapshot(definition: entry.definition, enabled: true)
        }
    }

    public func snapshot(for definitionId: String) -> SearchProviderSnapshot? {
        guard let def = definition(id: definitionId) else { return nil }
        let enabled = configuration.provider(id: definitionId)?.enabled ?? false
        return snapshot(definition: def, enabled: enabled)
    }

    private func snapshot(definition: SearchProviderDefinition, enabled: Bool) -> SearchProviderSnapshot {
        SearchProviderSnapshot(
            definition: definition,
            enabled: enabled,
            secrets: definition.resolvedSecrets()
        )
    }

    /// Categories that at least one enabled + configured provider can serve,
    /// in stable display order. Drives the `web_search` schema's category enum.
    public func availableCategories() -> [String] {
        var out: Set<String> = []
        for (provider, def) in rankedProviders where provider.enabled {
            guard def.isKeyless || configuredProviderIds.contains(def.id) else { continue }
            out.formUnion(def.supportedCategories)
        }
        return out.sorted {
            let (a, b) = (SearchCategory.sortIndex($0), SearchCategory.sortIndex($1))
            return a == b ? $0 < $1 : a < b
        }
    }

    /// True when any enabled API-key provider is configured (used for the
    /// NO_RESULTS hint and the settings upsell card).
    public var hasConfiguredAPIProvider: Bool {
        rankedProviders.contains { provider, def in
            provider.enabled && !def.isKeyless && configuredProviderIds.contains(def.id)
        }
    }

    // MARK: - Hosted (premium) search

    /// ORBITA: the Osaurus Router's premium (cloud) search is removed;
    /// every search runs the local provider cascade.
    public var hostedSearchEnabled: Bool { false }

    /// True when the user runs their own search stack: any enabled custom
    /// definition, or any enabled API-key provider with its secrets present.
    /// Premium search then defaults off so their setup keeps winning.
    public var hasActiveUserProviderSetup: Bool {
        Self.hasActiveUserProviderSetup(
            configuration: configuration,
            customDefinitions: customDefinitions,
            definitionFor: { id in definitions.first { $0.id == id } },
            hasSecrets: { $0.hasAllSecrets() }
        )
    }

    /// Pure resolution predicate, injectable for tests (Keychain reads are
    /// behind `hasSecrets`).
    nonisolated static func hasActiveUserProviderSetup(
        configuration: SearchProviderConfiguration,
        customDefinitions: [SearchProviderDefinition],
        definitionFor: (String) -> SearchProviderDefinition?,
        hasSecrets: (SearchProviderDefinition) -> Bool
    ) -> Bool {
        let customIds = Set(customDefinitions.map(\.id))
        return configuration.providers.contains { provider in
            guard provider.enabled, let def = definitionFor(provider.definitionId) else {
                return false
            }
            if customIds.contains(def.id) { return true }
            return !def.isKeyless && hasSecrets(def)
        }
    }

    // MARK: - Search entry points

    /// Full cascade for a request (used by the tools and the Try-it playground).
    public func runSearch(_ request: SearchRequest) async -> SearchEngineOutcome {
        let attribution = InsightsService.ActivityAttribution.current()
        let outcome = await runCascade(request)
        SearchActivityLogger.logSearch(
            request: request,
            outcome: outcome,
            hostedSource: nil,
            hostedFallbackReason: nil,
            pinned: false,
            attribution: attribution,
            hostFor: { self.destinationHost(forProviderId: $0, category: request.category) }
        )
        return outcome
    }

    /// The provider cascade without the activity-log row; callers that wrap
    /// it (hosted-first) log once for the whole operation.
    private func runCascade(_ request: SearchRequest) async -> SearchEngineOutcome {
        let providers = snapshots(for: request.category)
        let outcome = await engine.run(request: request, providers: providers)
        lastOutcome = LastSearchOutcome(
            date: Date(),
            ok: !outcome.hits.isEmpty,
            providerId: outcome.provider,
            hitCount: outcome.hits.count
        )
        return outcome
    }

    /// Where a search for `providerId` is sent, for the activity log.
    func destinationHost(forProviderId providerId: String, category: String) -> String? {
        guard let definition = definition(id: providerId) else { return nil }
        return SearchActivityLogger.host(for: definition, category: category)
    }

    /// Search for the tools: the provider cascade, logged once. (The name is
    /// upstream's; ORBITA has no hosted "premium" attempt in front of it.)
    public func runHostedFirstSearch(
        _ request: SearchRequest,
        idempotencyKey: String,
        extractTextMaxCharacters: Int? = nil
    ) async -> HostedFirstSearchResult {
        let attribution = InsightsService.ActivityAttribution.current()
        let result = await runHostedFirstSearchUnlogged(
            request,
            idempotencyKey: idempotencyKey,
            extractTextMaxCharacters: extractTextMaxCharacters
        )
        SearchActivityLogger.logSearch(
            request: request,
            outcome: result.outcome,
            hostedSource: result.source,
            hostedFallbackReason: result.hostedFallbackReason,
            pinned: false,
            attribution: attribution,
            hostFor: { self.destinationHost(forProviderId: $0, category: request.category) }
        )
        return result
    }

    /// ORBITA: no hosted attempt; this is the local cascade with the
    /// result shape the tools expect.
    private func runHostedFirstSearchUnlogged(
        _ request: SearchRequest,
        idempotencyKey: String,
        extractTextMaxCharacters: Int?
    ) async -> HostedFirstSearchResult {
        let outcome = await runCascade(request)
        return HostedFirstSearchResult(
            outcome: outcome,
            source: classifySource(providerId: outcome.provider),
            billing: nil,
            hostedTextByURL: [:],
            hostedFallbackReason: nil
        )
    }

    /// Classify a cascade winner for the UI's source states: keyless bundled
    /// scrapers are "free"; anything the user brought (API keys or custom
    /// definitions) is "custom".
    func classifySource(providerId: String?) -> WebSearchSource {
        Self.classifySource(
            providerId: providerId,
            customDefinitionIds: Set(customDefinitions.map(\.id)),
            definitionFor: { id in definitions.first { $0.id == id } }
        )
    }

    nonisolated static func classifySource(
        providerId: String?,
        customDefinitionIds: Set<String>,
        definitionFor: (String) -> SearchProviderDefinition?
    ) -> WebSearchSource {
        guard let id = providerId else { return .free }
        if customDefinitionIds.contains(id) { return .custom }
        guard let def = definitionFor(id) else { return .free }
        return def.isKeyless ? .free : .custom
    }

    /// Pinned single-provider run; updates the published `testStatus` so
    /// provider cards can show live verification results.
    @discardableResult
    public func testProvider(
        definitionId: String,
        query: String = "test search"
    ) async -> SearchEngineOutcome? {
        guard let snap = snapshot(for: definitionId) else { return nil }
        testStatus[definitionId] = .testing
        let request = SearchRequest(query: query, category: preferredTestCategory(for: snap.definition))
        let outcome = await engine.runPinned(request: request, provider: snap)
        SearchActivityLogger.logSearch(
            request: request,
            outcome: outcome,
            hostedSource: nil,
            hostedFallbackReason: nil,
            pinned: true,
            attribution: .none,
            hostFor: { self.destinationHost(forProviderId: $0, category: request.category) }
        )
        if let error = outcome.attempts.first(where: { !$0.ok })?.error {
            testStatus[definitionId] = .failed(error)
        } else if outcome.hits.isEmpty {
            testStatus[definitionId] = .failed("No results returned")
        } else {
            testStatus[definitionId] = .ok(hitCount: outcome.hits.count, elapsed: outcome.elapsed)
        }
        return outcome
    }

    private func preferredTestCategory(for definition: SearchProviderDefinition) -> String {
        definition.supports(category: SearchCategory.web)
            ? SearchCategory.web
            : (definition.supportedCategories.first ?? SearchCategory.web)
    }

    // MARK: - Internals

    private func persist() {
        SearchProviderConfigurationStore.save(configuration)
        refreshConfiguredProviderIds()
    }

    func refreshConfiguredProviderIds() {
        // `hasAllSecrets()` does a synchronous Keychain read per declared
        // secret, and securityd can stall for seconds on a cold launch —
        // this used to run inside the singleton's init on the main thread
        // and showed up in hang reports. Probe off-main and publish back;
        // `configuredProviderIds` keeps its last value (empty on first
        // launch) until the probe lands. Nothing schema-visible depends on
        // this probe: the `web_search` tool schema is immutable by design,
        // and execute-time category validation reads the live provider set.
        let definitions = rankedProviders.map(\.definition)
        Task.detached(priority: .userInitiated) { [weak self] in
            var configured = Set<String>()
            for def in definitions where def.hasAllSecrets() {
                configured.insert(def.id)
            }
            await MainActor.run { [weak self] in
                self?.configuredProviderIds = configured
            }
        }
    }

    // MARK: - Plugin key migration

    /// Plugin secret key -> (definition id, secret field) for the retired
    /// osaurus.search plugin.
    static let pluginKeyMap: [String: (definitionId: String, field: String)] = [
        "TAVILY_API_KEY": ("tavily", "api_key"),
        "BRAVE_SEARCH_API_KEY": ("brave_api", "api_key"),
        "SERPER_API_KEY": ("serper", "api_key"),
        "GOOGLE_CSE_API_KEY": ("google_cse", "api_key"),
        "GOOGLE_CSE_CX": ("google_cse", "cx"),
        "KAGI_API_KEY": ("kagi", "api_key"),
        "YOU_API_KEY": ("you", "api_key"),
    ]

    /// One-time copy of API keys the user configured on the osaurus.search
    /// plugin into the native search Keychain + provider list. Skipped when
    /// Keychain access is disabled (tests) so the marker isn't burned before
    /// a real run can migrate.
    private func migratePluginKeysIfNeeded() {
        guard !configuration.pluginKeysMigrated else { return }
        guard !KeychainQueryHelpers.disablesKeychainForProcess else { return }

        var migratedDefinitionIds = Set<String>()
        for (pluginKey, target) in Self.pluginKeyMap {
            guard
                let value = ToolSecretsKeychain.getSecret(
                    id: pluginKey, for: "osaurus.search", agentId: Agent.defaultId),
                !value.isEmpty
            else { continue }
            SearchProviderKeychain.saveSecret(value, field: target.field, for: target.definitionId)
            migratedDefinitionIds.insert(target.definitionId)
        }

        // Only add providers whose full secret set made it across
        // (google_cse needs both the key and the cx).
        for id in migratedDefinitionIds {
            guard let def = SearchProviderCatalog.definition(id: id), def.hasAllSecrets() else { continue }
            if configuration.provider(id: id) == nil {
                var providers = configuration.providers
                let firstFreeIndex =
                    providers.firstIndex {
                        SearchProviderCatalog.freeProviderIds.contains($0.definitionId)
                    } ?? providers.endIndex
                providers.insert(SearchProvider(definitionId: id, enabled: true), at: firstFreeIndex)
                configuration.providers = providers
            }
        }

        configuration.pluginKeysMigrated = true
        // Persist the marker only when there was something to migrate or a
        // config file already exists; otherwise stay lazy (default config is
        // reconstructed identically on every launch).
        let configFileExists = FileManager.default.fileExists(
            atPath: OsaurusPaths.searchProviderConfigFile().path)
        if !migratedDefinitionIds.isEmpty || configFileExists {
            SearchProviderConfigurationStore.save(configuration)
        }
    }
}

// MARK: - Hosted-first search results

/// Which stack served a completed search, for the UI's visual states:
/// premium = Osaurus Router hosted, custom = the user's own API/custom
/// providers, free = the bundled keyless scrapers.
public enum WebSearchSource: String, Sendable, Equatable {
    case premium
    case custom
    case free
}

/// Outcome of a premium-first search run: the winning cascade outcome plus
/// hosted billing metadata (present whenever a hosted attempt was billed,
/// even if the local cascade served the results).
public struct HostedFirstSearchResult: Sendable {
    public var outcome: SearchEngineOutcome
    public var source: WebSearchSource
    public var billing: RouterWebBillingSummary?
    /// Lowercased URL -> hosted-extracted text (query-mode search_and_extract).
    public var hostedTextByURL: [String: String]
    /// Diagnostic token when a hosted attempt was made but the cascade served
    /// the results ("insufficient_funds", "empty", "unavailable", …).
    public var hostedFallbackReason: String?
}
