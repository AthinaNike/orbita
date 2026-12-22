//
//  LegacyInboundDispatchCarryOverTests.swift
//  osaurusTests
//
//  Builds without events route inbound channel messages from the
//  `inboundDispatch` block of the platform config files. Saving a config on
//  this build must leave that block exactly as it was.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
struct LegacyInboundDispatchCarryOverTests {
    private static let block = AgentChannelInboundDispatchConfiguration(
        enabled: true, targetAgentId: UUID(), requireMention: false)

    private static func blockJSON() throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(block))
    }

    private static func rawObject(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func n8nConnectionSavesKeepStableRouting() async throws {
        try await withIsolatedStores { _ in
            let connection = AgentChannelConnection(
                id: "n8n-main", name: "n8n", kind: .n8n, supportedActions: [.diagnostics],
                spaceAllowlist: [AgentChannelN8nConfiguration.spaceId],
                n8n: AgentChannelN8nConfiguration())
            let other = AgentChannelConnection(
                id: "n8n-other", name: "n8n 2", kind: .n8n, supportedActions: [.diagnostics],
                spaceAllowlist: [AgentChannelN8nConfiguration.spaceId],
                n8n: AgentChannelN8nConfiguration())
            let url = AgentChannelConfigurationStore.configurationFileURL()
            try AgentChannelConfigurationStore.save(AgentChannelConfiguration(connections: [connection, other]))

            var object = try Self.rawObject(at: url)
            var connections = try #require(object["connections"] as? [[String: Any]])
            let index = try #require(connections.firstIndex { $0["id"] as? String == "n8n-main" })
            var n8n = try #require(connections[index]["n8n"] as? [String: Any])
            n8n[LegacyInboundDispatchCarryOver.key] = try Self.blockJSON()
            connections[index]["n8n"] = n8n
            object["connections"] = connections
            try JSONSerialization.data(withJSONObject: object).write(to: url)

            var configuration = AgentChannelConfigurationStore.load()
            configuration.connections = configuration.connections.map { conn in
                var renamed = conn
                renamed.name += " (edited)"
                return renamed
            }
            try AgentChannelConfigurationStore.save(configuration)

            let saved = try #require(try Self.rawObject(at: url)["connections"] as? [[String: Any]])
            let savedMain = try #require(saved.first { $0["id"] as? String == "n8n-main" })
            let savedOther = try #require(saved.first { $0["id"] as? String == "n8n-other" })
            let mainBlock = (savedMain["n8n"] as? [String: Any])?[LegacyInboundDispatchCarryOver.key]
            #expect((mainBlock as? NSDictionary) == (try Self.blockJSON() as? NSDictionary))
            #expect((savedOther["n8n"] as? [String: Any])?[LegacyInboundDispatchCarryOver.key] == nil)
            #expect(AgentChannelConfigurationStore.load().connections.allSatisfy { $0.name.hasSuffix("(edited)") })
        }
    }

    private func withIsolatedStores(_ body: @escaping @Sendable (URL) async throws -> Void) async throws {
        try await AgentChannelConfigurationTestLock.shared.run {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("osaurus-inbound-carry-over-\(UUID().uuidString)", isDirectory: true)
            let previous = AgentChannelConfigurationStore.overrideDirectory
            AgentChannelConfigurationStore.overrideDirectory = root.appendingPathComponent("agent-channels")
            defer {
                AgentChannelConfigurationStore.overrideDirectory = previous
                try? FileManager.default.removeItem(at: root)
            }
            try await body(root)
        }
    }
}
