import Foundation
import Testing

@testable import OsaurusCore

/// Actual ChatSession Stop and save behavior, without a model or GPU producer.
/// The same begin/finish presentation seam is used by native generate and edit.
@Suite(.serialized)
@MainActor
struct ChatSessionImageCancellationTests {
    private func sessionWithAssistant(_ text: String) -> (ChatSession, ChatTurn) {
        let session = ChatSession()
        let turn = ChatTurn(role: .assistant, content: text)
        session.turns = [ChatTurn(role: .user, content: "Make a teapot."), turn]
        session.isStreaming = true
        return (session, turn)
    }

    @Test
    func stopPreservesPartialTextAssistantContent() async throws {
        try await ChatHistoryTestStorage.run {
            let (session, turn) = sessionWithAssistant("A partial text answer.")

            session.stop()

            #expect(turn.content == "A partial text answer.")
        }
    }

}
