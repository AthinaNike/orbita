//
//  SubagentAdmissionTests.swift
//  OsaurusCoreTests — Subagent framework
//
//  Unit coverage of the process-wide admission gate that serializes local
//  subagent runs (the parallel-batch handoff race fix) while letting remote
//  runs fan out. Uses a private instance with a fast poll so the tests are
//  deterministic and quick; one session-level test proves two exclusive runs
//  never overlap end to end through `SubagentSession.run`.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("SubagentAdmission")
struct SubagentAdmissionTests {

    private func makeGate() -> SubagentAdmission {
        SubagentAdmission(pollNanoseconds: 2_000_000)  // 2 ms poll for tests
    }

    // MARK: - Plan → class mapping

}

// MARK: - Session-level serialization

private actor AdmissionAuthorityProbe {
    private var validations = 0
    private var revoked = false
    private var runs = 0

    func validate() throws {
        validations += 1
        if revoked {
            throw SubagentError.denied(
                "authority revoked while waiting for admission"
            )
        }
    }

    func revoke() {
        revoked = true
    }

    func recordRun() {
        runs += 1
    }

    func snapshot() -> (validations: Int, runs: Int) {
        (validations, runs)
    }
}

private final class AdmissionAuthorityKind: SubagentKind, @unchecked Sendable {
    let capability = SubagentCapability(
        id: "admission-authority-test",
        toolNames: ["admission-authority-test"],
        gate: .delegation
    )
    let probe: AdmissionAuthorityProbe

    init(probe: AdmissionAuthorityProbe) {
        self.probe = probe
    }

    func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel {
        ResolvedModel(
            name: "admission-authority-local",
            id: "admission-authority-local",
            isLocal: true
        )
    }

    func permission(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel
    ) async -> SubagentDecision {
        .allow
    }

    func validateExecutionAuthority(
        _ scope: SubagentScope,
        resolved: ResolvedModel
    ) async throws {
        try await probe.validate()
    }

    func admissionClass(
        _ resolved: ResolvedModel
    ) -> SubagentAdmissionClass {
        .localExclusive
    }

    func run(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel,
        feed: SubagentFeed,
        interrupt: InterruptToken
    ) async throws -> SubagentResult {
        await probe.recordRun()
        return SubagentResult(payload: ["summary": "unexpected run"])
    }
}

private final class DirectResidencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: ResidencyPlan = .none
    private var refreshes = 0
    private var refreshStarted = false
    private var runs = 0
    private var handoffPlans: [ResidencyPlan] = []

    func setPlan(_ value: ResidencyPlan) {
        lock.lock()
        plan = value
        lock.unlock()
    }

    func currentPlan() -> ResidencyPlan {
        lock.lock()
        defer { lock.unlock() }
        return plan
    }

    func refresh() -> ResidencyPlan {
        lock.lock()
        defer { lock.unlock() }
        refreshes += 1
        return plan
    }

    func markRefreshStarted() {
        lock.lock()
        refreshStarted = true
        lock.unlock()
    }

    func recordHandoff(_ value: ResidencyPlan) {
        lock.lock()
        handoffPlans.append(value)
        lock.unlock()
    }

    func recordRun() {
        lock.lock()
        runs += 1
        lock.unlock()
    }

    func snapshot() -> (
        refreshes: Int,
        refreshStarted: Bool,
        runs: Int,
        handoffPlans: [ResidencyPlan]
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (refreshes, refreshStarted, runs, handoffPlans)
    }
}

private struct DirectResidencyProbeHandoff: SubagentHandoff {
    let probe: DirectResidencyProbe
    let plan: ResidencyPlan

    func around(
        scope: SubagentScope,
        resolved: ResolvedModel,
        feed: SubagentFeed,
        run body: () async throws -> SubagentResult
    ) async throws -> SubagentResult {
        probe.recordHandoff(plan)
        return try await body()
    }
}

private final class DirectResidencyKind:
    SubagentKind, SubagentPostAdmissionResidencyPlanning, @unchecked Sendable
{
    let capability = SubagentCapability(
        id: "direct-residency-test",
        toolNames: ["direct-residency-test"],
        gate: .delegation
    )
    let probe: DirectResidencyProbe
    let refreshDelayNanoseconds: UInt64

    init(
        probe: DirectResidencyProbe,
        refreshDelayNanoseconds: UInt64 = 0
    ) {
        self.probe = probe
        self.refreshDelayNanoseconds = refreshDelayNanoseconds
    }

    func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel {
        ResolvedModel(
            name: "direct-residency-local",
            id: "direct-residency-local",
            isLocal: true
        )
    }

    func permission(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel
    ) async -> SubagentDecision {
        .allow
    }

    func admissionClass(
        _ resolved: ResolvedModel
    ) -> SubagentAdmissionClass {
        SubagentResidency.admissionClass(
            isLocal: resolved.isLocal,
            plan: probe.currentPlan()
        )
    }

    func refreshedResidencyPlanAfterAdmission(
        for resolved: ResolvedModel
    ) async throws -> ResidencyPlan {
        probe.markRefreshStarted()
        if refreshDelayNanoseconds > 0 {
            try? await Task.sleep(
                nanoseconds: refreshDelayNanoseconds
            )
        }
        return probe.refresh()
    }

    func makeHandoff() -> SubagentHandoff {
        DirectResidencyProbeHandoff(
            probe: probe,
            plan: probe.currentPlan()
        )
    }

    func run(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel,
        feed: SubagentFeed,
        interrupt: InterruptToken
    ) async throws -> SubagentResult {
        probe.recordRun()
        return SubagentResult(
            payload: ["summary": "ran with refreshed residency"]
        )
    }
}

@Suite("SubagentSession admission")
struct SubagentSessionAdmissionTests {

    @Test("interrupt during direct residency refresh stops before handoff and run")
    func interruptDuringDirectResidencyRefreshStopsExecution() async {
        let admission = SubagentAdmission(pollNanoseconds: 1_000_000)
        let probe = DirectResidencyProbe()
        let scope = SubagentScope(
            sessionId: "direct-residency-refresh-stop",
            toolCallId:
                "direct-residency-refresh-stop-\(UUID().uuidString)",
            agentId: Agent.defaultId
        )
        let preparation = await SubagentSession.prepare(
            DirectResidencyKind(
                probe: probe,
                refreshDelayNanoseconds: 100_000_000
            ),
            tool: "direct-residency-test",
            scope: scope
        )
        guard case .ready(let prepared) = preparation else {
            Issue.record("Expected direct residency test kind to prepare")
            return
        }

        let interrupt = InterruptToken()
        let task = Task {
            await SubagentSession.runPrepared(
                prepared,
                presentation: SubagentRunPresentation(
                    feed: SubagentFeed(
                        toolCallId: scope.toolCallId,
                        kindId: "direct-residency-test",
                        title: "direct residency"
                    ),
                    interrupt: interrupt,
                    registerWithUI: false
                ),
                admissionController: admission
            )
        }
        let deadline = Date().addingTimeInterval(2)
        while !probe.snapshot().refreshStarted, Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(probe.snapshot().refreshStarted)
        interrupt.interrupt()

        let envelope = await task.value
        let snapshot = probe.snapshot()
        #expect(ToolEnvelope.isError(envelope))
        #expect(
            ToolEnvelope.failureMessage(envelope)
                .localizedCaseInsensitiveContains("stopped")
        )
        #expect(snapshot.runs == 0)
        #expect(snapshot.handoffPlans.isEmpty)
        let counters = await admission.snapshot()
        #expect(counters.exclusive == 0)
        #expect(counters.inPlace == 0)
    }

    /// A kind that reports `.localExclusive` and records run overlap.
    private final class ExclusiveKind: SubagentKind, @unchecked Sendable {
        let capability = SubagentCapability(
            id: "exclusive-scripted",
            toolNames: ["exclusive-scripted"],
            gate: .sandboxExec
        )
        let tracker: OverlapTracker

        init(tracker: OverlapTracker) { self.tracker = tracker }

        func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel {
            ResolvedModel(name: "scripted-local", id: "scripted-local", isLocal: true)
        }
        func permission(_ scope: SubagentScope, _ resolved: ResolvedModel) async -> SubagentDecision {
            .allow
        }
        func admissionClass(_ resolved: ResolvedModel) -> SubagentAdmissionClass {
            .localExclusive
        }
        func run(
            _ scope: SubagentScope,
            _ resolved: ResolvedModel,
            feed: SubagentFeed,
            interrupt: InterruptToken
        ) async throws -> SubagentResult {
            tracker.enter()
            try? await Task.sleep(nanoseconds: 50_000_000)
            tracker.exit()
            return SubagentResult(payload: ["kind": "scripted", "summary": "done"])
        }
    }

    @Test("two concurrent exclusive runs never overlap through the host")
    func exclusiveRunsSerializeThroughSession() async {
        let tracker = OverlapTracker()
        let a = ExclusiveKind(tracker: tracker)
        let b = ExclusiveKind(tracker: tracker)
        async let first = SubagentSession.run(a, tool: "exclusive-scripted")
        async let second = SubagentSession.run(b, tool: "exclusive-scripted")
        let envelopes = await [first, second]
        #expect(envelopes.allSatisfy { ToolEnvelope.isSuccess($0) })
        #expect(tracker.maxConcurrent == 1)
        #expect(tracker.totalRuns == 2)
    }

    /// A kind that reports `.remote` and holds inside `run` until BOTH runs
    /// are in flight (rendezvous), proving remote spawns fan out in parallel.
    /// If remote runs were wrongly serialized, the first would hold its slot
    /// while waiting for a second that can never start — the rendezvous times
    /// out and `maxConcurrent` stays 1.
    private final class RemoteKind: SubagentKind, @unchecked Sendable {
        let capability = SubagentCapability(
            id: "remote-scripted",
            toolNames: ["remote-scripted"],
            gate: .sandboxExec
        )
        let tracker: OverlapTracker

        init(tracker: OverlapTracker) { self.tracker = tracker }

        func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel {
            ResolvedModel(name: "scripted-remote", isLocal: false)
        }
        func permission(_ scope: SubagentScope, _ resolved: ResolvedModel) async -> SubagentDecision {
            .allow
        }
        func admissionClass(_ resolved: ResolvedModel) -> SubagentAdmissionClass {
            .remote
        }
        func run(
            _ scope: SubagentScope,
            _ resolved: ResolvedModel,
            feed: SubagentFeed,
            interrupt: InterruptToken
        ) async throws -> SubagentResult {
            tracker.enter()
            defer { tracker.exit() }
            // Rendezvous on ARRIVALS (monotonic), not the live count — the
            // sibling may already have exited by the time this run polls.
            let deadline = Date().addingTimeInterval(2)
            while tracker.totalRuns < 2, Date() < deadline {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            return SubagentResult(payload: ["kind": "scripted", "summary": "done"])
        }
    }

    @Test("two concurrent remote runs overlap through the host (parallel fan-out)")
    func remoteRunsFanOutThroughSession() async {
        let tracker = OverlapTracker()
        let a = RemoteKind(tracker: tracker)
        let b = RemoteKind(tracker: tracker)
        async let first = SubagentSession.run(a, tool: "remote-scripted")
        async let second = SubagentSession.run(b, tool: "remote-scripted")
        let envelopes = await [first, second]
        #expect(envelopes.allSatisfy { ToolEnvelope.isSuccess($0) })
        #expect(tracker.maxConcurrent == 2)
        #expect(tracker.totalRuns == 2)
    }
}

// MARK: - Test helpers

private final class WaitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

private final class OverlapTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var _maxConcurrent = 0
    private var _totalRuns = 0

    var currentActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return active
    }
    var maxConcurrent: Int {
        lock.lock()
        defer { lock.unlock() }
        return _maxConcurrent
    }
    var totalRuns: Int {
        lock.lock()
        defer { lock.unlock() }
        return _totalRuns
    }

    func enter() {
        lock.lock()
        active += 1
        _maxConcurrent = max(_maxConcurrent, active)
        _totalRuns += 1
        lock.unlock()
    }
    func exit() {
        lock.lock()
        active -= 1
        lock.unlock()
    }
}
