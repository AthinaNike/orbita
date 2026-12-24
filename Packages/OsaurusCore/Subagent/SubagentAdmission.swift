//
//  SubagentAdmission.swift
//  OsaurusCore — Subagent framework
//
//  Process-wide limit on how many subagents one launcher runs at once. The
//  recursion guard in `SubagentSession` covers only one task tree; parallel
//  tool calls reach the host concurrently and share this counter. Over the
//  launcher's limit, a run waits for a slot.
//

import Foundation

public actor SubagentAdmission {
    public static let shared = SubagentAdmission()

    /// How long a blocked run waits for a slot before returning the typed
    /// busy envelope.
    public static let defaultWaitTimeoutSeconds: TimeInterval = 300

    private var activeByLauncher: [UUID: Int] = [:]

    /// Test seam: poll interval for blocked waiters.
    private let pollNanoseconds: UInt64

    public init(pollNanoseconds: UInt64 = 100_000_000) {
        self.pollNanoseconds = pollNanoseconds
    }

    /// Outcome of an admission attempt.
    public enum Outcome: Sendable, Equatable {
        case admitted
        /// Wait budget elapsed while the launcher's other runs held every slot.
        case timedOut(activeDescription: String)
        /// The waiting task itself was cancelled.
        case cancelled
    }

    /// Take one of `launcher`'s `capacity` slots, waiting (bounded) while they
    /// are all in use. `onWait` fires once, only if the run actually has to
    /// queue (feed "waiting" row). Every `.admitted` return MUST be paired
    /// with exactly one `release(_:)`.
    public func admit(
        _ launcher: UUID,
        capacity: Int,
        timeoutSeconds: TimeInterval = SubagentAdmission.defaultWaitTimeoutSeconds,
        onWait: (@Sendable (_ activeDescription: String) -> Void)? = nil,
        cancellationRequested: (@Sendable () -> Bool)? = nil
    ) async -> Outcome {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var signaledWait = false
        while activeCount(launcher) >= max(1, capacity) {
            if !signaledWait {
                signaledWait = true
                onWait?(activeDescription(launcher))
            }
            if Task.isCancelled || cancellationRequested?() == true { return .cancelled }
            if Date() >= deadline { return .timedOut(activeDescription: activeDescription(launcher)) }
            // Suspending releases the actor so concurrent release()/admit()
            // proceed.
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
        activeByLauncher[launcher, default: 0] += 1
        return .admitted
    }

    /// Release a previously admitted run.
    public func release(_ launcher: UUID) {
        let remaining = activeCount(launcher) - 1
        activeByLauncher[launcher] = remaining > 0 ? remaining : nil
    }

    /// Runs `launcher` has in flight.
    public func activeCount(_ launcher: UUID) -> Int { activeByLauncher[launcher] ?? 0 }

    private func activeDescription(_ launcher: UUID) -> String {
        let active = activeCount(launcher)
        return "\(active) subagent\(active == 1 ? "" : "s") (the Max subagents at once limit)"
    }
}
