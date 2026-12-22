import Foundation
import Testing

@testable import OsaurusCore

@Suite("Model switch continuity warning")
@MainActor
struct ModelSwitchContinuityWarningTests {

    @Test("model-switch advisory remains without the removed RAM or swap warnings")
    func continuityAdvisoryRemainsVisible() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: packageRoot.appendingPathComponent("Views/Chat/FloatingInputCard.swift"),
            encoding: .utf8
        )
        let anchor = try #require(source.range(of: "if !showVoiceOverlay"))
        let tail = String(source[anchor.lowerBound...])
        let end = try #require(tail.range(of: "// Read-only screen-context indicator"))
        let rows = String(tail[..<end.lowerBound])

        #expect(!rows.contains("ramPressureRow"))
        #expect(!rows.contains("swapPressureRow"))
        #expect(rows.contains("modelSwitchContinuityRow"))
        #expect(!rows.contains("if modelSwitchContinuityWarning != nil"))
    }

    @Test("sending dismisses the advisory, which only offers keep-original or new chat")
    func sendDismissesAdvisoryAndDropsContinue() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: packageRoot.appendingPathComponent("Views/Chat/FloatingInputCard.swift"),
            encoding: .utf8
        )
        // Send stays available under the advisory and accepts the new model.
        let canSendStart = try #require(source.range(of: "private var canSend: Bool {"))
        let canSendBody = String(source[canSendStart.upperBound...].prefix(2000))
        #expect(!canSendBody.contains("modelSwitchContinuityWarning"))
        let sendStart = try #require(source.range(of: "private func syncAndSend() {"))
        let sendBody = String(source[sendStart.upperBound...].prefix(600))
        #expect(sendBody.contains("onDismissModelSwitchContinuityWarning?()"))

        #expect(source.contains("\"Keep Using \\(previous)\""))
        #expect(!source.contains("Continue with This Model"))
    }

    private static func localItem(_ id: String) -> ModelPickerItem {
        ModelPickerItem(id: id, displayName: id, source: .ollamaFixture)
    }
}
