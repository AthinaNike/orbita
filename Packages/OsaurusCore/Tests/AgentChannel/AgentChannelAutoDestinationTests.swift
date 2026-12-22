//
//  AgentChannelAutoDestinationTests.swift
//  OsaurusCoreTests
//
//  Zero-config proactive destinations: derivation correctness from the
//  native channel setup (writable rooms × answering agents), stored-binding
//  precedence, the confirm-only invariant, disappearance when write access
//  or an allowlist entry is removed, stable automatic ids, prompt-section
//  visibility, and end-to-end publish + queued-approval refusal through
//  `AgentChannelPublishService` using an automatic binding id.
//

import Foundation
import Testing
@testable import OsaurusCore

private let agentA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
private let agentB = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!

/// `defaultAgent` is an event for any room; each route is an event that
/// runs `agent` in `room` (nil = any room).
private func makeSource(
    connectionId: String = "discord",
    displayName: String = "Discord",
    hasCredential: Bool = true,
    writeEnabled: Bool = true,
    writableRoomIds: [String] = ["room-1"],
    dispatchEnabled: Bool = true,
    defaultAgent: UUID? = agentA,
    routes: [(room: String?, agent: UUID)] = []
) -> AgentChannelAutoDestinationSource {
    var agents: [(UUID, [String])] = defaultAgent.map { [($0, [])] } ?? []
    agents += routes.map { ($0.agent, $0.room.map { [$0] } ?? []) }
    return AgentChannelAutoDestinationSource(
        connectionId: connectionId,
        displayName: displayName,
        hasCredential: hasCredential,
        writeEnabled: writeEnabled,
        writableRoomIds: writableRoomIds,
        listeners: dispatchEnabled
            ? EventTestFixtures.listeners(agents: agents, kind: .discord, connectionId: connectionId)
            : ChannelEventListeners()
    )
}

private func makeStoredBinding(
    id: String = "custom-room",
    agentId: UUID = agentA,
    connectionId: String = "discord",
    roomId: String = "room-1",
    outboundMode: AgentChannelBindingOutboundMode = .off,
    enabled: Bool = true
) -> AgentChannelBinding {
    AgentChannelBinding(
        id: id,
        agentId: agentId,
        connectionId: connectionId,
        roomId: roomId,
        label: "Custom",
        allowedSources: AgentChannelBindingRunSource.allCases,
        outboundMode: outboundMode,
        enabled: enabled
    )
}

@Suite("AgentChannelAutoDestinationResolver")
struct AgentChannelAutoDestinationResolverTests {

    /// Warm-up staleness pin: an outbound-mode edit rewrites the
    /// destinations section BYTES (it is a dynamic section, invisible to the
    /// static-prefix hash), so the warm-up fingerprint — which folds the
    /// full rendered prompt — must change with it. If the two renders below
    /// ever become byte-identical, mode edits would silently stop
    /// invalidating warmed prefixes and every send after such an edit would
    /// cold-re-prefill against a stale warm claim.
    @Test
    func outboundModeEditRewritesDestinationsSectionBytes() {
        let confirmSection = SystemPromptComposer.channelDestinationsSection(
            bindings: [makeStoredBinding(outboundMode: .confirm)],
            source: .chat
        )
        let autonomousSection = SystemPromptComposer.channelDestinationsSection(
            bindings: [makeStoredBinding(outboundMode: .autonomous)],
            source: .chat
        )
        #expect(confirmSection != nil)
        #expect(autonomousSection != nil)
        #expect(confirmSection != autonomousSection)
        // Identical inputs stay byte-identical — the invalidation signal
        // must never fire for a no-op recompose.
        let repeated = SystemPromptComposer.channelDestinationsSection(
            bindings: [makeStoredBinding(outboundMode: .confirm)],
            source: .chat
        )
        #expect(repeated == confirmSection)
    }
}

// MARK: - End-to-end publish with automatic ids

/// Publish-service harness whose configuration is ALWAYS the effective view
/// (stored + derived from mutable sources), mirroring production wiring.
private final class AutoDestinationHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var _sources: [AgentChannelAutoDestinationSource]
    private var _stored: AgentChannelConfiguration
    private var _sendCount = 0

    let store: AgentChannelMessageStore

    init(
        sources: [AgentChannelAutoDestinationSource],
        stored: AgentChannelConfiguration = AgentChannelConfiguration()
    ) throws {
        _sources = sources
        _stored = stored
        store = AgentChannelMessageStore()
        try store.openInMemory()
    }

    var sources: [AgentChannelAutoDestinationSource] {
        get { lock.withLock { _sources } }
        set { lock.withLock { _sources = newValue } }
    }
    var sendCount: Int { lock.withLock { _sendCount } }

    func makeService() -> AgentChannelPublishService {
        AgentChannelPublishService(
            loadConfiguration: { [self] in
                let (sources, stored) = lock.withLock { (_sources, _stored) }
                return AgentChannelAutoDestinationResolver.effectiveConfiguration(
                    stored: stored,
                    sources: sources
                )
            },
            resolveConnection: { id in
                AgentChannelConnection(
                    id: AgentChannelConnection.normalizedId(id),
                    name: "Discord",
                    kind: .customHTTP,
                    enabled: true,
                    supportedActions: AgentChannelAction.allCases,
                    writeRoomAllowlist: ["room-1", "room-2"],
                    writeEnabled: true
                )
            },
            killSwitchSnapshot: { ChannelWriteKillSwitchSnapshot(writeEnabled: true) },
            sender: { [self] _, _ in
                lock.withLock {
                    _sendCount += 1
                    return "provider-msg-\(_sendCount)"
                }
            },
            store: store,
            now: { Date(timeIntervalSince1970: 1_000_000) }
        )
    }
}

@Suite("AgentChannelAutoDestinationPublish")
struct AgentChannelAutoDestinationPublishTests {

    private var autoId: String {
        AgentChannelAutoDestinationResolver.automaticBindingId(
            connectionId: "discord",
            roomId: "room-1",
            agentId: agentA
        )
    }

    private func context(
        source: SessionSource,
        isUnattendedDispatch: Bool
    ) -> AgentChannelPublishContext {
        AgentChannelPublishContext(
            agentId: agentA,
            source: source,
            isExternalSurface: false,
            isUnattendedDispatch: isUnattendedDispatch,
            sessionId: "session-1"
        )
    }

    @Test
    func attendedChatPublishWithAutomaticIdSends() async throws {
        let harness = try AutoDestinationHarness(sources: [makeSource()])
        let service = harness.makeService()
        let outcome = await service.publish(
            AgentChannelPublishRequest(bindingId: autoId, content: "hello", intentKey: "k1"),
            context: context(source: .chat, isUnattendedDispatch: false)
        )
        guard case .sent = outcome else {
            Issue.record("expected sent, got \(outcome)")
            return
        }
        #expect(harness.sendCount == 1)
    }

    @Test
    func unattendedPublishWithAutomaticIdQueuesThenApproves() async throws {
        let harness = try AutoDestinationHarness(sources: [makeSource()])
        let service = harness.makeService()
        let outcome = await service.publish(
            AgentChannelPublishRequest(bindingId: autoId, content: "hello", intentKey: "k1"),
            context: context(source: .schedule, isUnattendedDispatch: true)
        )
        guard case .queuedForApproval(let intentId) = outcome else {
            Issue.record("expected queuedForApproval, got \(outcome)")
            return
        }
        #expect(harness.sendCount == 0)

        let approved = await service.approvePendingIntent(id: intentId)
        guard case .sent = approved else {
            Issue.record("expected sent after approval, got \(approved)")
            return
        }
        #expect(harness.sendCount == 1)
    }

    @Test
    func queuedApprovalRefusedAfterRoomLeavesAllowlist() async throws {
        let harness = try AutoDestinationHarness(sources: [makeSource()])
        let service = harness.makeService()
        let outcome = await service.publish(
            AgentChannelPublishRequest(bindingId: autoId, content: "hello", intentKey: "k1"),
            context: context(source: .schedule, isUnattendedDispatch: true)
        )
        guard case .queuedForApproval(let intentId) = outcome else {
            Issue.record("expected queuedForApproval, got \(outcome)")
            return
        }

        // Operator removes the room from the channel's write allowlist: the
        // derived binding vanishes and the queued approval must refuse.
        harness.sources = [makeSource(writableRoomIds: [])]
        let refused = await service.approvePendingIntent(id: intentId)
        guard case .denied(let code, _, let retryable) = refused else {
            Issue.record("expected denied, got \(refused)")
            return
        }
        #expect(code == "binding_removed")
        #expect(retryable == false)
        #expect(harness.sendCount == 0)
    }

}
