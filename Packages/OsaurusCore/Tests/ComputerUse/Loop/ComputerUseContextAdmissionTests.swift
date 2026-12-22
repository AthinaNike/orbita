import Foundation
import Testing

@testable import OsaurusCore

@Suite("Computer Use context admission")
struct ComputerUseContextAdmissionTests {
    private let goal = "Open Calculator and add 12 and 30."

    @Test func limitsDefaultToTheResolvedWindow() {
        #expect(RunLimits().contextPositions == nil)
        #expect(RunLimits(contextPositions: 0).contextPositions == 1)
    }

}
