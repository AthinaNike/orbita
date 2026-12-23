//
//  AgentScopePolicyTests.swift
//  OsaurusCoreTests
//
//  Route-level confinement of agent-scoped access keys (default deny), task
//  ownership for `/tasks/{id}`, and the `/pair-invite` hardening helpers
//  (request-body redaction, relay-aware rate-limit key).
//

import Foundation
import NIOHTTP1
import Testing

@testable import OsaurusCore

// MARK: - Route allowlist

@Suite("Agent-scoped key route policy")
struct AgentScopePolicyTests {
    private let agentAudience = "0x00000000000000000000000000000000cafebabe"
    private let taskId = UUID().uuidString

    private func rejection(
        _ method: HTTPMethod, _ path: String,
        audience: String? = "0x00000000000000000000000000000000cafebabe",
        master: Bool = false
    ) -> (code: String, message: String)? {
        HTTPHandler.agentScopedRouteRejection(
            method: method, path: path, authedAudience: audience, authedScopeIsMaster: master
        )
    }

    /// Every route that runs this Mac's models for the caller, plus server
    /// administration and the owner's own feeds.
    private let closed: [(HTTPMethod, String)] = [
        (.POST, "/chat/completions"),
        (.POST, "/chat"),
        (.POST, "/generate"),
        (.POST, "/messages"),
        (.POST, "/responses"),
        (.POST, "/embeddings"),
        (.POST, "/embed"),
        (.POST, "/audio/transcriptions"),
        (.POST, "/images/generations"),
        (.POST, "/videos/quote"),
        (.POST, "/videos/generations"),
        (.GET, "/admin/config/export"),
        (.POST, "/admin/config/agents"),
        (.POST, "/admin/import/plan"),
        (.POST, "/admin/import/apply"),
        (.GET, "/attention"),
    ]

    @Test func inferenceAndOwnerRoutesAreClosedToAgentScopedKeys() {
        for (method, path) in closed {
            #expect(rejection(method, path)?.code == "agent_scope_denied", "\(method) \(path) must be closed")
        }
    }

    /// The gate leaves these to their handlers, which scope them to the key.
    @Test func agentRoutesReachTheirHandlers() {
        let open: [(HTTPMethod, String)] = [
            (.GET, "/models"),
            (.GET, "/tags"),
            (.GET, "/agents"),
            (.GET, "/agents/\(agentAudience)"),
            (.POST, "/agents/\(agentAudience)/run"),
            (.GET, "/tasks/\(taskId)"),
            (.POST, "/memory/ingest"),
            (.POST, "/mcp/call"),
            (.GET, "/health"),
        ]
        for (method, path) in open {
            #expect(rejection(method, path) == nil, "\(method) \(path) must reach its handler")
        }
    }

    @Test func masterKeysAndKeylessCallersAreUnrestricted() {
        for (method, path) in closed {
            #expect(rejection(method, path, audience: "0xmaster", master: true) == nil, "master key: \(method) \(path)")
            #expect(rejection(method, path, audience: nil) == nil, "keyless caller: \(method) \(path)")
        }
    }

    /// `X-Osaurus-Agent-Id` naming a *different* agent than the key's audience
    /// is refused for every agent-scoped key; absent, malformed, Default-agent,
    /// or same-agent headers pass through to the handlers' existing logic.
    @Test func crossAgentHeaderIsRefusedForAgentScopedKeys() {
        let mine = UUID()
        let theirs = UUID()
        let myAddress = "0x000000000000000000000000000000000000D00D"
        let directory: [UUID: String] = [mine: myAddress, theirs: "0x000000000000000000000000000000000000beef"]

        func check(_ header: String?, audience: String? = myAddress.lowercased(), master: Bool = false) -> String? {
            HTTPHandler.agentHeaderScopeRejection(
                headerValue: header, authedAudience: audience, authedScopeIsMaster: master,
                resolveAddress: { directory[$0] }
            )?.code
        }

        #expect(check(theirs.uuidString) == "agent_scope_denied")
        #expect(check(" \(theirs.uuidString.lowercased()) ") == "agent_scope_denied")
        #expect(check(UUID().uuidString) == "agent_scope_denied")  // unknown agent
        #expect(check(mine.uuidString) == nil)
        #expect(check(nil) == nil)
        #expect(check("") == nil)
        #expect(check("not-a-uuid") == nil)
        #expect(check(Agent.defaultId.uuidString) == nil)
        #expect(check(theirs.uuidString, audience: "0xmaster", master: true) == nil)
        #expect(check(theirs.uuidString, audience: nil) == nil)
    }

    @Test func rejectionShapeMatchesPerAgentCheck() {
        let perAgent = HTTPHandler.agentScopeRejection(
            forAgentId: UUID(), authedAudience: agentAudience, authedScopeIsMaster: false
        )
        let perRoute = rejection(.GET, "/admin/config/export")
        #expect(perAgent?.code == perRoute?.code)
        #expect(perRoute?.message.contains("/admin/config/export") == true)
    }
}

// MARK: - Task ownership

@Suite("Dispatch task ownership")
struct DispatchTaskOwnershipTests {
    @Test func ownerMayActForeignKeyMayNot() {
        let registry = HTTPHandler.DispatchTaskOwnership(capacity: 8)
        let task = UUID()
        registry.record(taskId: task, audience: "0xAAAA", keyNonce: "key-a")

        #expect(registry.rejection(taskId: task, authedAudience: "0xaaaa", authedScopeIsMaster: false, keyNonce: "key-a") == nil)
        #expect(
            registry.rejection(taskId: task, authedAudience: "0xbbbb", authedScopeIsMaster: false, keyNonce: "key-a")?.code
                == "agent_scope_denied"
        )
        // A task nobody recorded (created by loopback or a master key) is
        // off-limits to every agent-scoped key.
        #expect(
            registry.rejection(taskId: UUID(), authedAudience: "0xaaaa", authedScopeIsMaster: false, keyNonce: "key-a")?.code
                == "agent_scope_denied"
        )
    }

    @Test func sameAgentDifferentCredentialIsDeniedAndOwnerSurvivesRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("owners.json")
        let task = UUID()
        let registry = HTTPHandler.DispatchTaskOwnership(fileURL: file)
        registry.record(taskId: task, audience: "0xaaaa", keyNonce: "caller-a")
        let restored = HTTPHandler.DispatchTaskOwnership(fileURL: file)
        #expect(
            restored.rejection(taskId: task, authedAudience: "0xaaaa", authedScopeIsMaster: false, keyNonce: "caller-a")
                == nil
        )
        #expect(
            restored.rejection(taskId: task, authedAudience: "0xaaaa", authedScopeIsMaster: false, keyNonce: "caller-b")
                != nil
        )
        #expect(restored.rejection(taskId: task, authedAudience: "0xaaaa", authedScopeIsMaster: false) != nil)
    }

    @Test func masterAndKeylessCallersAreUnrestricted() {
        let registry = HTTPHandler.DispatchTaskOwnership(capacity: 8)
        let task = UUID()
        registry.record(taskId: task, audience: "0xaaaa", keyNonce: "key-a")
        #expect(registry.rejection(taskId: task, authedAudience: "0xmaster", authedScopeIsMaster: true, keyNonce: "key-a") == nil)
        #expect(registry.rejection(taskId: task, authedAudience: nil, authedScopeIsMaster: false, keyNonce: "key-a") == nil)
        #expect(registry.rejection(taskId: UUID(), authedAudience: nil, authedScopeIsMaster: false, keyNonce: "key-a") == nil)
    }

    @Test func boundedFIFOEvictsOldest() {
        let registry = HTTPHandler.DispatchTaskOwnership(capacity: 3)
        let ids = (0 ..< 5).map { _ in UUID() }
        for id in ids { registry.record(taskId: id, audience: "0xaaaa", keyNonce: "key-a") }
        #expect(registry.owner(of: ids[0]) == nil)
        #expect(registry.owner(of: ids[1]) == nil)
        #expect(registry.owner(of: ids[2]) == "0xaaaa")
        #expect(registry.owner(of: ids[4]) == "0xaaaa")
    }

    @Test func reRecordingDoesNotDuplicateOrderEntries() {
        let registry = HTTPHandler.DispatchTaskOwnership(capacity: 2)
        let a = UUID()
        let b = UUID()
        registry.record(taskId: a, audience: "0x1", keyNonce: "key-a")
        registry.record(taskId: a, audience: "0x2", keyNonce: "key-a")  // re-stamp, same slot
        registry.record(taskId: b, audience: "0x3", keyNonce: "key-a")
        #expect(registry.owner(of: a) == "0x2")
        #expect(registry.owner(of: b) == "0x3")
    }
}

// MARK: - /pair-invite hardening helpers

@Suite("Pair-invite hardening")
struct PairInviteHardeningTests {

    @Test func insightsRedactorCatchesAttestationAndWalletSignatureValues() {
        let body =
            #"{"team_redeem":{"attestation":"eyJhIjoxfQ.c2ln","wallet_signature":"0xabcdef","agent_address":"0xabc"}}"#
        let redacted = InsightsService.redactCredentials(body)
        #expect(!redacted.contains("eyJhIjoxfQ.c2ln"))
        #expect(!redacted.contains("0xabcdef"))
        #expect(redacted.contains(#""attestation":"<redacted>""#))
        #expect(redacted.contains(#""wallet_signature":"<redacted>""#))
        #expect(redacted.contains("0xabc"))
    }

}
