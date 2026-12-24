import XCTest

@testable import OsaurusCore

final class MemoryPressureWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testComposerHasNoSwapWarningOrAcknowledgmentGate() throws {
        let card = try source("Views/Chat/FloatingInputCard.swift")
        for removed in [
            "SwapPressureMonitor", "MemoryWarningState", "MemoryPressureAdvisory",
            "Use Anyway", "memory-warning.", "projectedLoadFeasibility", "memorySendCheckInFlight",
        ] {
            XCTAssertFalse(card.contains(removed), removed)
        }
        XCTAssertTrue(card.contains("commitSend(localText)"))
        XCTAssertTrue(card.contains("SendNowButton(action: dispatchQueuedNow)"))
        XCTAssertTrue(card.contains("configContextErrorBanner"))
    }
}
