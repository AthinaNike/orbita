import Foundation
import Testing

@testable import OsaurusCore

struct CompactionDeadlineTests {
    private enum ProbeError: Error, Equatable { case upstream }

    private func uncancellableSleep(_ seconds: Double) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.resume() }
        }
    }

    @Test func anAnswerInsideTheLimitIsReturned() async throws {
        let value = try await CompactionDeadline.run(seconds: 10) {
            try await Task.sleep(for: .milliseconds(50))
            return "summary"
        }
        #expect(value == "summary")
    }

    @Test func aSlowRequestExpiresWithItsLimit() async throws {
        await #expect(throws: CompactionDeadline.Expired(seconds: 0.05)) {
            try await CompactionDeadline.run(seconds: 0.05) {
                try await Task.sleep(for: .seconds(2))
                return "not reached"
            }
        }
    }

    @Test func immediateCallerCancellationCannotBeLostBeforeContinuationInstall() async throws {
        for _ in 0 ..< 100 {
            let task = Task {
                try await CompactionDeadline.run(seconds: 10) {
                    try await Task.sleep(for: .seconds(10))
                    return 1
                }
            }
            task.cancel()
            do {
                _ = try await task.value
                Issue.record("cancelled compaction returned a value")
            } catch is CancellationError {
                // Expected; no ten-second parked continuation.
            }
        }
    }

    @Test func upstreamErrorIsPreserved() async throws {
        await #expect(throws: ProbeError.upstream) {
            try await CompactionDeadline.run(seconds: 3) { () -> String in
                throw ProbeError.upstream
            }
        }
    }

    /// Work that ignores cancellation is left to finish on its own: the caller
    /// has its answer when the limit passes.
    @Test func noncooperativeWorkDoesNotHoldTheTimedOutCaller() async throws {
        actor Probe {
            var drained = false
            func finish() { drained = true }
        }
        let probe = Probe()
        do {
            _ = try await CompactionDeadline.run(seconds: 0.05) {
                await uncancellableSleep(1)
                await probe.finish()
                return 1
            }
            Issue.record("the request should exceed its limit")
        } catch is CompactionDeadline.Expired {
            #expect(await probe.drained == false)
        }
        await uncancellableSleep(1.5)
        #expect(await probe.drained)
    }

    @Test func completedOperationDoesNotReceiveLateTimerCancellation() async throws {
        let answer = try await CompactionDeadline.run(seconds: 0.1) { "done" }
        #expect(answer == "done")
        try await Task.sleep(for: .milliseconds(150))
        #expect(!Task.isCancelled)
    }

    @Test(arguments: [0.0, -1.0, Double.nan, Double.infinity])
    func aLimitThatIsNotAPositiveNumberExpiresAtOnce(_ seconds: Double) async throws {
        await #expect(throws: CompactionDeadline.Expired(seconds: 0)) {
            try await CompactionDeadline.run(seconds: seconds) {
                try await Task.sleep(for: .seconds(2))
                return "late result"
            }
        }
    }
}
