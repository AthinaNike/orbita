//
//  ChatModelPickerProviderTests.swift
//  osaurusTests
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct ChatModelPickerProviderTests {
    private let providerA = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private let providerB = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!

    private func remote(_ id: String, providerID: UUID, name: String) -> ModelPickerItem {
        ModelPickerItem(id: id, displayName: id, source: .remote(providerName: name, providerId: providerID))
    }

    private func cloud(_ id: String) -> ModelPickerItem {
        remote(id, providerID: RemoteProviderManager.osaurusRouterProviderId, name: "Osaurus")
    }

    private func encryptedCloud(_ id: String) -> ModelPickerItem {
        ModelPickerItem(
            id: id, displayName: id,
            source: .remote(providerName: "Osaurus", providerId: RemoteProviderManager.osaurusRouterProviderId),
            privacyLevel: .e2ee, supportsEncryptedChat: true, encryptedUpstreamModel: "upstream/\(id)")
    }

    @Test func activeBuiltInsLeadAndConnectionsKeepTheirIncomingOrder() {
        let groups = ChatModelPickerProvider.groups(from: [
            remote("b/model", providerID: providerB, name: "Provider B"),
            cloud("osaurus/model"),
            remote("a/model", providerID: providerA, name: "Provider A"),
            .foundation(),
        ])
        #expect(groups.map(\.title) == ["Local", "Osaurus Cloud", "Provider B", "Provider A"])
        #expect(groups.allSatisfy { $0.isActive })
    }

    @Test func groupingPreservesRouteIDsSourcesAndMetadataAcrossProviders() {
        let first = ModelPickerItem(
            id: "same/model", displayName: "Zeta", source: .remote(providerName: "Same Name", providerId: providerA),
            contextLength: 64_000,
            reasoningCapabilities: ModelReasoningCapabilities(levels: [.init(id: "high")], defaultLevelId: "high")
        )
        let second = remote("same/model", providerID: providerB, name: "Same Name")
        let input = [first, second]
        let groups = ChatModelPickerProvider.groups(from: input)
        let connected = groups.filter { $0.kind == .connected }
        #expect(connected.count == 2)
        #expect(Set(connected.map(\.id)).count == 2)
        #expect(connected.flatMap(\.models) == input)
        #expect(groups.first { $0.isLocal }?.models.isEmpty == true)
    }
}
