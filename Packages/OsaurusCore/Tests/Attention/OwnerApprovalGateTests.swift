//
//  OwnerApprovalGateTests.swift
//  osaurusTests
//
//  The owner-approval park: the run waits on the owner's answer, a timeout
//  denies, "allow for this conversation" leases only that tool in only that
//  conversation, per-call tools never lease, and the caller's stream sees
//  `waiting` then the outcome.
//

import Foundation
import Testing

@testable import OsaurusCore

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var phases: [String] = []
    func append(_ phase: String) { lock.withLock { phases.append(phase) } }
    var all: [String] { lock.withLock { phases } }
}

@MainActor
private func route(
    conversation: String = UUID().uuidString,
    timeout: TimeInterval = 30,
    log: StatusLog = StatusLog()
) -> OwnerApprovalRoute {
    OwnerApprovalRoute(
        agentId: UUID(),
        agentName: "Research Agent",
        agentAddress: "0xab1200000000000000000000000000000000f291",
        caller: Participant(kind: .teammate, handle: "alice", wallet: "0x9c3e0000000000000000000000000000000011aa"),
        workspaceId: nil,
        hostedSessionId: nil,
        conversationKey: conversation,
        timeout: timeout,
        onStatus: { log.append($0.phase) }
    )
}

/// Answers the first pending owner approval for `tool` once it appears.
@MainActor
private func answer(
    _ tool: String, with outcome: AttentionResolution.Outcome, surface: AttentionSurface = .phone
) {
    Task { @MainActor in
        for _ in 0 ..< 200 {
            if let item = AttentionCenter.shared.pending.first(where: {
                $0.kind == .ownerApproval && $0.toolName == tool
            }) {
                AttentionCenter.shared.resolve(id: item.id, with: AttentionResolution(outcome: outcome, surface: surface))
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class GateProbeTool: OsaurusTool, PermissionedTool, @unchecked Sendable {
    let name: String
    let description = "Test-only owner approval probe."
    let parameters: JSONValue? = nil
    let requirements: [String] = []
    let defaultPermissionPolicy: ToolPermissionPolicy
    private(set) var executions = 0

    init(name: String, policy: ToolPermissionPolicy) {
        self.name = name
        self.defaultPermissionPolicy = policy
    }

    func execute(argumentsJSON: String) async throws -> String {
        executions += 1
        return ToolEnvelope.success(tool: name, text: "ran")
    }
}

private final class GateBlanketExemptProbeTool: OsaurusTool, PermissionedTool, BlanketApprovalExemptTool,
    @unchecked Sendable
{
    let name: String
    let description = "Test-only blanket-exempt owner approval probe."
    let parameters: JSONValue? = nil
    let requirements: [String] = []
    let defaultPermissionPolicy: ToolPermissionPolicy = .ask
    let isExemptFromBlanketApproval = true
    private(set) var executions = 0

    init(name: String) { self.name = name }

    func execute(argumentsJSON: String) async throws -> String {
        executions += 1
        return ToolEnvelope.success(tool: name, text: "ran")
    }
}

@Suite("Owner approval gate", .serialized)
@MainActor
struct OwnerApprovalGateTests {
    private let leasesURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("osaurus-leases-\(UUID().uuidString).json")

    init() { OwnerApprovalService.shared.resetForTesting(leasesFileURL: leasesURL) }

    /// The tool as a teammate's run on a shared agent set to Ask Me calls it.
    private func runShared(_ tool: GateProbeTool, route: OwnerApprovalRoute) async throws -> String {
        try await runSharedTool(tool.name, route: route)
    }

    private func runSharedTool(_ name: String, route: OwnerApprovalRoute) async throws -> String {
        try await ChatExecutionContext.$isExternalSurface.withValue(true) {
            try await ChatExecutionContext.$ownerApprovalRoute.withValue(route) {
                try await ToolRegistry.shared.execute(name: name, argumentsJSON: "{}")
            }
        }
    }

    @Test func denyPolicyIsAFloorTheOwnerIsNeverAsked() async throws {
        try await DynamicToolProbeFixture.run { fixture in
            let tool = GateProbeTool(name: "test_owner_gate_deny_\(UUID().uuidString.prefix(8))", policy: .deny)
            try fixture.register(tool)
            let shared = route()
            await #expect(throws: (any Error).self) {
                _ = try await runShared(tool, route: shared)
            }
            #expect(tool.executions == 0)
            #expect(!AttentionCenter.shared.pending.contains { $0.toolName == tool.name })
        }
    }

    @Test func askPolicyParksThenRuns() async throws {
        try await DynamicToolProbeFixture.run { fixture in
            let tool = GateProbeTool(name: "test_owner_gate_ask_\(UUID().uuidString.prefix(8))", policy: .ask)
            try fixture.register(tool)
            answer(tool.name, with: .approved)
            let result = try await runShared(tool, route: route())
            #expect(tool.executions == 1)
            #expect(!ToolEnvelope.isError(result))
        }
    }

    @Test func askPolicyDeniedNeverRuns() async throws {
        try await DynamicToolProbeFixture.run { fixture in
            let tool = GateProbeTool(name: "test_owner_gate_no_\(UUID().uuidString.prefix(8))", policy: .ask)
            try fixture.register(tool)
            answer(tool.name, with: .denied)
            await #expect(throws: (any Error).self) {
                _ = try await runShared(tool, route: route())
            }
            #expect(tool.executions == 0)
        }
    }

    @Test func phoneAndNotificationAnswersMustBeOffered() {
        let item = AttentionItem(
            kind: .ownerApproval, requester: nil, agent: nil, sessionId: nil,
            title: "x", toolName: "file_write", actions: [.approve, .deny, .open])
        let lease = AttentionResolution(outcome: .allowedForConversation, surface: .phone)
        #expect(!AttentionCenter.accepts(lease, for: item))
        #expect(!AttentionCenter.accepts(AttentionResolution(outcome: .replied, surface: .desktop), for: item))
        #expect(!AttentionCenter.accepts(AttentionResolution(outcome: .dismissed, surface: .phone), for: item))
        #expect(AttentionCenter.accepts(AttentionResolution(outcome: .approved, surface: .phone), for: item))
        #expect(AttentionCenter.accepts(AttentionResolution(outcome: .allowedForConversation, surface: .inline), for: item))
        #expect(AttentionCenter.accepts(AttentionResolution(outcome: .abandoned, surface: .system), for: item))
    }

}
