//
//  ChatWindowStateIdentityTests.swift
//  osaurusTests
//
//  Pins `ChatWindowState.effectiveChatIdentity` — the identity that heads the
//  chat thread / empty state. The bug it fixes: a Mode 2 (remote agent)
//  conversation used to render the LOCAL agent's name ("Osaurus") and avatar in
//  the message thread. The identity must switch to the remote agent's name +
//  fetched mascot when a discovered/relay agent is selected, and fall back to
//  the local active agent otherwise.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct ChatWindowStateIdentityTests {

    private func makeCustomAgent(name: String, avatar: String?) -> Agent {
        Agent(
            name: "\(name)-\(UUID().uuidString.prefix(6))",
            systemPrompt: "identity",
            agentAddress: "test-identity-\(UUID().uuidString)",
            autonomousExec: AutonomousExecConfig(enabled: false),
            avatar: avatar
        )
    }

    // MARK: - Local (Mode 0)

    @Test("local agent → identity uses local name + avatar, isRemote false")
    func localIdentity_usesActiveAgent() async throws {
        try await ChatHistoryTestStorage.run {
            let custom = makeCustomAgent(name: "LocalCoder", avatar: "blue")
            AgentManager.shared.add(custom)

            let window = ChatWindowState(windowId: UUID(), agentId: custom.id)
            let identity = window.effectiveChatIdentity

            #expect(identity.isRemote == false)
            #expect(identity.name == custom.name)
            #expect(identity.mascotId == "blue")

            _ = await AgentManager.shared.delete(id: custom.id)
        }
    }

    // MARK: - Remote (Mode 2)

}
