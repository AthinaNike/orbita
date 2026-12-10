//
//  SearchSourceClassificationTests.swift
//  OsaurusCoreTests
//
//  ORBITA has no Router-hosted (premium) search; what is left of the old
//  backend suite: which setups count as the user's own providers, how a
//  cascade winner is classified, and which URLs stay on the local pipeline.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Search source classification")
struct SearchSourceClassificationTests {

    // MARK: - User provider setup

    @Test func premiumDefault_freeOnlySetupHasNoActiveUserProviders() {
        let config = SearchProviderConfiguration.makeDefault()
        let active = SearchProviderManager.hasActiveUserProviderSetup(
            configuration: config,
            customDefinitions: [],
            definitionFor: { SearchProviderCatalog.definition(id: $0) },
            hasSecrets: { _ in false }
        )
        #expect(!active)
    }

    @Test func premiumDefault_configuredAPIProviderCountsAsUserSetup() {
        var config = SearchProviderConfiguration.makeDefault()
        config.providers.insert(SearchProvider(definitionId: "tavily"), at: 0)
        let active = SearchProviderManager.hasActiveUserProviderSetup(
            configuration: config,
            customDefinitions: [],
            definitionFor: { SearchProviderCatalog.definition(id: $0) },
            hasSecrets: { $0.id == "tavily" }
        )
        #expect(active)
    }

    @Test func premiumDefault_unconfiguredAPIProviderDoesNotCount() {
        var config = SearchProviderConfiguration.makeDefault()
        config.providers.insert(SearchProvider(definitionId: "tavily"), at: 0)
        let active = SearchProviderManager.hasActiveUserProviderSetup(
            configuration: config,
            customDefinitions: [],
            definitionFor: { SearchProviderCatalog.definition(id: $0) },
            hasSecrets: { _ in false }
        )
        #expect(!active)
    }

    @Test func premiumDefault_disabledAPIProviderDoesNotCount() {
        var config = SearchProviderConfiguration.makeDefault()
        config.providers.insert(SearchProvider(definitionId: "tavily", enabled: false), at: 0)
        let active = SearchProviderManager.hasActiveUserProviderSetup(
            configuration: config,
            customDefinitions: [],
            definitionFor: { SearchProviderCatalog.definition(id: $0) },
            hasSecrets: { _ in true }
        )
        #expect(!active)
    }

    @Test func premiumDefault_customDefinitionCountsEvenWhenKeyless() {
        let custom = SearchProviderDefinition(
            id: "my_searx",
            name: "My SearXNG",
            endpoints: [:]
        )
        var config = SearchProviderConfiguration.makeDefault()
        config.providers.insert(SearchProvider(definitionId: "my_searx"), at: 0)
        let active = SearchProviderManager.hasActiveUserProviderSetup(
            configuration: config,
            customDefinitions: [custom],
            definitionFor: { id in
                id == "my_searx" ? custom : SearchProviderCatalog.definition(id: id)
            },
            hasSecrets: { _ in false }
        )
        #expect(active)
    }

    // MARK: - Source classification

    @Test func sourceClassification_distinguishesCustomAndFree() {
        let custom = SearchProviderDefinition(id: "my_searx", name: "My SearXNG")
        func classify(_ id: String?) -> WebSearchSource {
            SearchProviderManager.classifySource(
                providerId: id,
                customDefinitionIds: ["my_searx"],
                definitionFor: { lookup in
                    lookup == "my_searx" ? custom : SearchProviderCatalog.definition(id: lookup)
                }
            )
        }
        // Keyed bundled providers are the user's own API setup.
        #expect(classify("tavily") == .custom)
        // Custom definitions are custom even when keyless.
        #expect(classify("my_searx") == .custom)
        // Bundled keyless scrapers are the free tier.
        #expect(classify("brave_html") == .free)
        #expect(classify("ddg") == .free)
        #expect(classify(nil) == .free)
        #expect(classify("unknown_id") == .free)
    }

    // MARK: - Structured-data URL gate

    @Test func structuredDataURLsStayLocal() {
        #expect(SearchAndExtractTool.looksLikeStructuredData("https://x.example/data.csv"))
        #expect(SearchAndExtractTool.looksLikeStructuredData("https://x.example/api/rows.json"))
        #expect(SearchAndExtractTool.looksLikeStructuredData("https://x.example/t.tsv"))
        #expect(!SearchAndExtractTool.looksLikeStructuredData("https://x.example/article"))
        #expect(!SearchAndExtractTool.looksLikeStructuredData("https://x.example/post.html"))
    }
}
