//
//  AgentDispatchTargetTests.swift
//  osaurusTests
//
//  `AgentDispatchTarget` / `WorkspaceAgentRef`: the durable identity a
//  trigger stores for "who runs this", its legacy-UUID decode path, and the
//  resolver that turns caller identifiers (uuid, address, name, key) into a
//  target — including the `localOnly` scope the HTTP API relies on.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct AgentDispatchTargetTests {

    private static let sharedAddress = "0xAAAA000000000000000000000000000000000001"
    private static let otherSharedAddress = "0xBBBB000000000000000000000000000000000002"
    private static let ref = WorkspaceAgentRef(workspaceId: "ws-1", agentAddress: sharedAddress)

    // MARK: - WorkspaceAgentRef

    // MARK: - Codable

    @Test func target_decodesBareUUIDAsLocal() throws {
        let id = UUID()
        let data = Data("\"\(id.uuidString)\"".utf8)
        let decoded = try JSONDecoder().decode(AgentDispatchTarget.self, from: data)
        #expect(decoded == .local(id))
    }

    @Test func target_taggedFormRoundTrips() throws {
        for target in [AgentDispatchTarget.local(UUID()), .workspace(Self.ref)] {
            let data = try JSONEncoder().encode(target)
            let decoded = try JSONDecoder().decode(AgentDispatchTarget.self, from: data)
            #expect(decoded == target)
        }
        let json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AgentDispatchTarget.workspace(Self.ref))
        ) as? [String: Any]
        #expect(json?["kind"] as? String == "workspace")
        #expect((json?["workspace"] as? [String: Any])?["agent_address"] as? String == Self.ref.agentAddress)
    }

    @Test func watcher_decodesLegacyAgentIdAndRoundTripsWorkspaceTarget() throws {
        let id = UUID()
        let legacy = """
            {"id":"\(UUID().uuidString)","name":"n","instructions":"i","agentId":"\(id.uuidString)",
             "watchPath":"/tmp","recursive":false,"isEnabled":true,"createdAt":0,"updatedAt":0}
            """
        let watcher = try JSONDecoder().decode(Watcher.self, from: Data(legacy.utf8))
        #expect(watcher.target == .local(id))

        var shared = watcher
        shared.target = .workspace(Self.ref)
        let decoded = try JSONDecoder().decode(Watcher.self, from: JSONEncoder().encode(shared))
        #expect(decoded.target == .workspace(Self.ref))
        #expect(decoded.agentId == nil)
    }

    @Test func channelRoute_decodesLegacyAgentIdAndRoundTripsWorkspaceTarget() throws {
        let id = UUID()
        let legacy = """
            {"id":"\(UUID().uuidString)","roomId":"C1","agentId":"\(id.uuidString)","nameAliases":["sales"]}
            """
        let route = try JSONDecoder().decode(AgentChannelDispatchRoute.self, from: Data(legacy.utf8))
        #expect(route.target == .local(id))
        #expect(route.agentId == id)

        var shared = route
        shared.target = .workspace(Self.ref)
        let decoded = try JSONDecoder().decode(AgentChannelDispatchRoute.self, from: JSONEncoder().encode(shared))
        #expect(decoded.target == .workspace(Self.ref))
        #expect(decoded.agentId == nil)

        let config = AgentChannelInboundDispatchConfiguration(
            enabled: true, target: .workspace(Self.ref), routes: [shared]
        )
        let decodedConfig = try JSONDecoder().decode(
            AgentChannelInboundDispatchConfiguration.self, from: JSONEncoder().encode(config)
        )
        #expect(decodedConfig.target == .workspace(Self.ref))
        #expect(decodedConfig.targetAgentId == nil)
        #expect(decodedConfig.referencedTargets.contains(.workspace(Self.ref)))
    }

    // MARK: - Resolver

    private static func localAgent(name: String, address: String? = nil) -> Agent {
        var agent = Agent(name: name, description: "", systemPrompt: "")
        agent.agentAddress = address
        return agent
    }

}
