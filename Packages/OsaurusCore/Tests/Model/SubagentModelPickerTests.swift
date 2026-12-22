//
//  SubagentModelPickerTests.swift
//  osaurusTests
//
//  Ensures agent-delegation settings only select compatible models.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct SubagentModelPickerTests {

    @Test("subagentChatModelCandidate matches a stored chat id, else nil")
    func chatCandidateLookup() {
        let provider = UUID()
        let items: [ModelPickerItem] = [
            .fromRemoteModel(modelId: "local-chat", providerName: "Ollama", providerId: provider),
            ModelPickerItem(
                id: "flux", displayName: "Flux", source: .remote(providerName: "Venice", providerId: provider),
                mediaModel: MediaModelInfo(
                    target: MediaModelTarget(backend: .remoteProvider(provider), modelID: "flux"), displayName: "Flux",
                    providerName: "Venice", kind: .image, constraints: MediaModelConstraints(), offline: false)),
        ]

        #expect(items.subagentChatModelCandidate(id: "local-chat")?.id == "local-chat")
        // An image model is not a chat candidate, so the lookup misses.
        #expect(items.subagentChatModelCandidate(id: "flux") == nil)
        #expect(items.subagentChatModelCandidate(id: "   ") == nil)
        #expect(items.subagentChatModelCandidate(id: nil) == nil)
        #expect(items.subagentChatModelCandidate(id: "missing") == nil)
    }

}
