//
//  ChannelDestinationsSectionTests.swift
//  OsaurusCoreTests
//
//  An outbound-mode edit rewrites the destinations section of the prompt.
//

import Foundation
import Testing
@testable import OsaurusCore

private let agentA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!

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

@Suite("Channel destinations section")
struct ChannelDestinationsSectionTests {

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
