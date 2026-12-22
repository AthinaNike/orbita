//
//  AgentDispatchTargetTests.swift
//  osaurusTests
//
//  `AgentDispatchTarget`: the durable identity a
//  trigger stores for "who runs this", and its legacy-UUID decode path.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct AgentDispatchTargetTests {

    // MARK: - Codable

    @Test func target_decodesBareUUIDAsLocal() throws {
        let id = UUID()
        let data = Data("\"\(id.uuidString)\"".utf8)
        let decoded = try JSONDecoder().decode(AgentDispatchTarget.self, from: data)
        #expect(decoded == .local(id))
    }

    @Test func target_taggedFormRoundTrips() throws {
        let target = AgentDispatchTarget.local(UUID())
        let decoded = try JSONDecoder().decode(AgentDispatchTarget.self, from: JSONEncoder().encode(target))
        #expect(decoded == target)
    }

    @Test func watcher_decodesLegacyAgentId() throws {
        let id = UUID()
        let legacy = """
            {"id":"\(UUID().uuidString)","name":"n","instructions":"i","agentId":"\(id.uuidString)",
             "watchPath":"/tmp","recursive":false,"isEnabled":true,"createdAt":0,"updatedAt":0}
            """
        let watcher = try JSONDecoder().decode(Watcher.self, from: Data(legacy.utf8))
        #expect(watcher.target == .local(id))

        let decoded = try JSONDecoder().decode(Watcher.self, from: JSONEncoder().encode(watcher))
        #expect(decoded.target == .local(id))
    }

    @Test func channelRoute_decodesLegacyAgentId() throws {
        let id = UUID()
        let legacy = """
            {"id":"\(UUID().uuidString)","roomId":"C1","agentId":"\(id.uuidString)","nameAliases":["sales"]}
            """
        let route = try JSONDecoder().decode(AgentChannelDispatchRoute.self, from: Data(legacy.utf8))
        #expect(route.target == .local(id))
        #expect(route.agentId == id)

        let decoded = try JSONDecoder().decode(AgentChannelDispatchRoute.self, from: JSONEncoder().encode(route))
        #expect(decoded.target == .local(id))

        let fallback = UUID()
        let config = AgentChannelInboundDispatchConfiguration(
            enabled: true, target: .local(fallback), routes: [route]
        )
        let decodedConfig = try JSONDecoder().decode(
            AgentChannelInboundDispatchConfiguration.self, from: JSONEncoder().encode(config)
        )
        #expect(decodedConfig.target == .local(fallback))
        #expect(decodedConfig.targetAgentId == fallback)
        #expect(decodedConfig.referencedTargets.contains(.local(id)))
    }
}
