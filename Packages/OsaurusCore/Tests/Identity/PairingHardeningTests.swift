//
//  PairingHardeningTests.swift
//  OsaurusCoreTests
//
//  Covers the pairing and relay hardening work: per-IP rate limiting, HPKE
//  key envelopes, the multi-agent audience validator, and route-level agent
//  scoping.
//

import CryptoKit
import Foundation
import Testing

@testable import OsaurusCore

// MARK: - PairingRateLimiter

struct PairingRateLimiterTests {
    @Test func allowsBurstThenBlocks() {
        let ip = "test-\(UUID().uuidString)"
        var allowed = 0
        for _ in 0 ..< 20 where PairingRateLimiter.shared.allow(ip: ip) {
            allowed += 1
        }
        // The exact cap is an implementation detail; what matters is that a
        // burst is bounded and further attempts are rejected.
        #expect(allowed > 0)
        #expect(allowed < 20)
        #expect(!PairingRateLimiter.shared.allow(ip: ip))
    }

    @Test func penaltyBlocksImmediately() {
        let ip = "test-\(UUID().uuidString)"
        #expect(PairingRateLimiter.shared.allow(ip: ip))
        PairingRateLimiter.shared.penalize(ip: ip)
        #expect(!PairingRateLimiter.shared.allow(ip: ip))
    }

    @Test func limitsAreIndependentPerIP() {
        let blocked = "test-\(UUID().uuidString)"
        let fresh = "test-\(UUID().uuidString)"
        PairingRateLimiter.shared.penalize(ip: blocked)
        #expect(!PairingRateLimiter.shared.allow(ip: blocked))
        #expect(PairingRateLimiter.shared.allow(ip: fresh))
    }
}

// MARK: - PairingKeyEnvelope (HPKE)

struct PairingKeyEnvelopeTests {

}

// MARK: - Multi-Agent Audience Validator

struct MultiAgentValidatorTests {
    /// Production shape: the server validator is built with EVERY agent's
    /// address, so a key minted by `/pair-invite` for agent 1 must validate even
    /// though the validator wasn't built "for" agent 1 specifically.
    @Test func pairedAgentKey_validatesAgainstMultiAgentValidator() throws {
        let agent0 = try AgentKey.deriveAddress(masterKey: TestKeys.alicePrivateKey, index: 0)
        let agent1 = try AgentKey.deriveAddress(masterKey: TestKeys.alicePrivateKey, index: 1)
        let agent1Key = AgentKey.derive(masterKey: TestKeys.alicePrivateKey, index: 1)

        let validator = APIKeyValidator(
            agentAddresses: [agent0, agent1],
            masterAddress: TestKeys.aliceAddress,
            effectiveWhitelist: [
                TestKeys.aliceAddress.lowercased(), agent0.lowercased(), agent1.lowercased(),
            ],
            revocationSnapshot: RevocationSnapshot(revokedKeys: [], counterThresholds: [:]),
            hasKeys: true
        )

        let token = try TokenBuilder.build(
            privateKey: agent1Key,
            iss: agent1,
            aud: agent1
        )

        let result = validator.validate(rawKey: token)
        guard case .valid(let issuer, let audience, _) = result else {
            Issue.record("Agent-scoped paired key should validate, got \(result)")
            return
        }
        #expect(issuer.lowercased() == agent1.lowercased())
        #expect(audience.lowercased() == agent1.lowercased())
        #expect(!validator.isMasterScoped(audience: audience))
        #expect(validator.isMasterScoped(audience: TestKeys.aliceAddress))
    }

    @Test func unknownAgentAudience_stillRejected() throws {
        let agent0 = try AgentKey.deriveAddress(masterKey: TestKeys.alicePrivateKey, index: 0)
        let agent9 = try AgentKey.deriveAddress(masterKey: TestKeys.alicePrivateKey, index: 9)
        let agent9Key = AgentKey.derive(masterKey: TestKeys.alicePrivateKey, index: 9)

        let validator = APIKeyValidator(
            agentAddresses: [agent0],
            masterAddress: TestKeys.aliceAddress,
            effectiveWhitelist: [TestKeys.aliceAddress.lowercased(), agent9.lowercased()],
            revocationSnapshot: RevocationSnapshot(revokedKeys: [], counterThresholds: [:]),
            hasKeys: true
        )

        let token = try TokenBuilder.build(privateKey: agent9Key, iss: agent9, aud: agent9)
        guard case .invalid(let reason) = validator.validate(rawKey: token) else {
            Issue.record("Audience outside the accepted set must be rejected")
            return
        }
        #expect(reason.contains("Audience"))
    }
}

// MARK: - Route-Level Agent Scoping

struct AgentScopeRejectionTests {
    /// All cases in one test: `AgentIdentityRegistry` is a process-global
    /// singleton, so the scenarios run sequentially against one snapshot.
    /// The HTTP-server test lease serializes this against the server tests
    /// (including the `/agents/{address}/run` E2E) that read the same
    /// registry, so a parallel suite can't swap the snapshot mid-assertion.
    @Test func scopeEnforcement() async {
        let lease = await HTTPServerTestLock.shared.acquire()
        defer { Task { await lease.release() } }

        let agentA = UUID()
        let agentB = UUID()
        let addrA = "0xaaaa000000000000000000000000000000000001"
        let addrB = "0xbbbb000000000000000000000000000000000002"
        AgentIdentityRegistry.shared.update(
            addresses: [addrA, addrB],
            indices: [0, 1],
            addressByAgentId: [agentA: addrA, agentB: addrB]
        )

        // Reverse lookup (address → agent UUID) is what lets
        // `/agents/{address}/run` accept the crypto address a paired peer
        // knows; it must round-trip case-insensitively and fail closed on a
        // mapping it has never seen.
        #expect(AgentIdentityRegistry.shared.agentId(forAddress: addrA) == agentA)
        #expect(AgentIdentityRegistry.shared.agentId(forAddress: addrA.uppercased()) == agentA)
        #expect(AgentIdentityRegistry.shared.agentId(forAddress: addrB) == agentB)
        #expect(
            AgentIdentityRegistry.shared.agentId(
                forAddress: "0xcccc000000000000000000000000000000000003"
            ) == nil
        )

        // No recorded audience (loopback / public route): unrestricted.
        #expect(
            HTTPHandler.agentScopeRejection(
                forAgentId: agentA,
                authedAudience: nil,
                authedScopeIsMaster: false
            ) == nil
        )

        // Master-scoped key: unrestricted.
        #expect(
            HTTPHandler.agentScopeRejection(
                forAgentId: agentA,
                authedAudience: "0xmaster",
                authedScopeIsMaster: true
            ) == nil
        )

        // Agent-scoped key reaching its own agent: allowed.
        #expect(
            HTTPHandler.agentScopeRejection(
                forAgentId: agentA,
                authedAudience: addrA,
                authedScopeIsMaster: false
            ) == nil
        )

        // Agent-scoped key reaching a DIFFERENT agent: rejected.
        let cross = HTTPHandler.agentScopeRejection(
            forAgentId: agentB,
            authedAudience: addrA,
            authedScopeIsMaster: false
        )
        #expect(cross?.code == "agent_scope_denied")

        // Unknown agent mapping: fail closed.
        let unknown = HTTPHandler.agentScopeRejection(
            forAgentId: UUID(),
            authedAudience: addrA,
            authedScopeIsMaster: false
        )
        #expect(unknown?.code == "agent_scope_denied")
    }
}

// MARK: - Relay Stream UTF-8 Chunking

struct RelayStreamChunkingTests {

}
