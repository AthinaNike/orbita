//
//  ModelPickerItemCacheTests.swift
//  osaurusTests
//
//  Regression tests for the launch-time race that caused remote-provider
//  models to disappear from the model picker until the user disconnected
//  and reconnected the provider.
//
//  The cache is a process-wide singleton driven by NotificationCenter, so
//  these tests mostly verify invariants of the serialized rebuild path:
//
//  1. Concurrent callers of `buildModelPickerItems()` are coalesced and all
//     return the same final list.
//  2. `items` is never transiently emptied while a rebuild is in flight
//     (the bug previously was caused by `invalidateCache()` running inside
//     the notification observer).
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct ModelPickerItemCacheTests {

    /// These ordering tests need a fixed catalog, not an in-progress scan of
    /// this Mac's model folders or fixtures being changed by another suite.
    private var stableItems: [ModelPickerItem] {
        [ModelPickerItem(id: "fixture/stable-chat-model", displayName: "Stable Chat", source: .ollamaFixture)]
    }

    // MARK: - Provider-scoped reasoning enrichment

    private static func providerEntry(
        name: String,
        type: RemoteProviderType,
        host: String,
        models: [String]
    ) -> RemoteProviderManager.CachedProviderModels {
        RemoteProviderManager.CachedProviderModels(
            providerId: UUID(),
            providerName: name,
            providerType: type,
            host: host,
            models: models
        )
    }

    /// GPT-6 effort ranges differ per model on the official route: Astra and
    /// 6.1 Sol start at `low`; 6 Sol, Terra and Luna also accept `none`.
    @Test func officialOpenAIGPT6EffortTableIsPerModel() {
        let withNone = ["none", "low", "medium", "high", "xhigh", "max"]
        let lowFloored = ["low", "medium", "high", "xhigh", "max"]
        let cases: [(String, [String])] = [
            ("gpt-6-astra", lowFloored),
            ("openai/gpt-6.1-sol", lowFloored),
            ("gpt-6-sol", withNone),
            ("gpt-6.1-terra", withNone),
            ("gpt-6-luna-2026-10-01", withNone),
            ("gpt-6.2-unknown", lowFloored),
        ]
        for (modelId, levels) in cases {
            let capabilities = ModelPickerItem.officialOpenAIReasoningCapabilities(forModelId: modelId)
            #expect(capabilities?.levels.map(\.id) == levels, "\(modelId)")
            #expect(capabilities?.defaultLevelId == "medium", "\(modelId)")
        }
        #expect(ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-6.1-terra"))
        #expect(ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-5.6-sol"))
        #expect(!ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-6-astra"))
        #expect(ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-5.5"))
        #expect(ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-5.1"))
        #expect(!ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "o3"))
        #expect(!ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: "gpt-5-mini"))
    }

    /// A catalog refetch that changes metadata while model ids stay identical
    /// must still produce different items (so `ChatView.applyPickerItems`
    /// re-normalizes options) and an updated capability map.
    /// Longest matching prefix wins so dated snapshots resolve to their
    /// family's window, and an id outside the known families falls back to
    /// nil (never a guessed number) so resolution defers to the configured
    /// fallback instead of asserting a wrong window.
    @Test func officialOpenAIContextWindow_resolvesByLongestPrefixMatch() {
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-6-astra") == 922_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-6.1-terra") == 922_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-5.6-luna") == 1_050_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-5.5-2026-01-01") == 1_050_000)
        // "gpt-5.2" must not fall through to the shorter "gpt-5" entry.
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-5.2") == 400_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-5") == 400_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-4.1") == 1_047_576)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-4o-mini") == 128_000)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "gpt-3.5-turbo-0125") == 16_385)
        // Provider-prefixed id: only the bare slug is matched.
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "openai/gpt-4.1") == 1_047_576)
        #expect(ModelPickerItem.officialOpenAIContextWindow(forModelId: "davinci-002") == nil)
    }

}
