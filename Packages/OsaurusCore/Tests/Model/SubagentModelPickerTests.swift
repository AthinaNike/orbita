//
//  SubagentModelPickerTests.swift
//  osaurusTests
//
//  Ensures agent-delegation settings only select compatible downloaded models.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct SubagentModelPickerTests {

    @Test("subagentChatModelCandidate matches a stored chat id, else nil")
    func chatCandidateLookup() {
        let items: [ModelPickerItem] = [
            ModelPickerItem(id: "local-chat", displayName: "Local Chat", source: .local),
            imageModel(id: "flux", textToImage: true),
        ]

        #expect(items.subagentChatModelCandidate(id: "local-chat")?.id == "local-chat")
        // An image model is not a chat candidate, so the lookup misses.
        #expect(items.subagentChatModelCandidate(id: "flux") == nil)
        #expect(items.subagentChatModelCandidate(id: "   ") == nil)
        #expect(items.subagentChatModelCandidate(id: nil) == nil)
        #expect(items.subagentChatModelCandidate(id: "missing") == nil)
    }

    private func imageModel(
        id: String,
        ready: Bool = true,
        textToImage: Bool = false,
        imageEdit: Bool = false
    ) -> ModelPickerItem {
        ModelPickerItem(
            id: id,
            displayName: id,
            source: .imageGeneration,
            imageCapabilities: ImageModelCapabilities(
                textToImage: textToImage,
                imageEdit: imageEdit,
                negativePrompt: textToImage || imageEdit
            ),
            imageReady: ready
        )
    }
}
