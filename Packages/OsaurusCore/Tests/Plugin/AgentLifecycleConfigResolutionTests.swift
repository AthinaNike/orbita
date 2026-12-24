//
//  AgentLifecycleConfigResolutionTests.swift
//  OsaurusCoreTests
//
//  Regression coverage for two lifecycle/config behaviours:
//
//  1. Deleting an agent sweeps the values its plugins saved.
//
//  2. Config default resolution: tool payload injection merged
//     `Agent.defaultId` values as global defaults, but `config_get`,
//     initial config delivery, and required-secret checks read only the
//     exact agent namespace — a key saved once on the Plugins tab was
//     "configured" for injection but invisible to `config_get`. All
//     paths now share `ToolSecretsKeychain.resolvedSecret` (exact agent
//     first, then default-agent fallback).
//

import Foundation
import Testing

@testable import OsaurusCore

// MARK: - Deletion

@MainActor
@Suite(.serialized)
struct AgentDeletionSecretSweepTests {
    /// Deleting an agent leaves none of its plugin values in the keychain.
    @Test
    func deleteSweepsTheAgentsPluginSecrets() async throws {
        try await ChatHistoryTestStorage.run {
            let pluginId = "com.test.teardown.\(UUID().uuidString)"
            let agent = Agent(
                name: "Teardown-\(UUID().uuidString.prefix(6))",
                systemPrompt: "Test identity",
                agentAddress: "test-teardown-\(UUID().uuidString)",
                autonomousExec: AutonomousExecConfig(enabled: false)
            )
            AgentManager.shared.add(agent)
            ToolSecretsKeychain.saveSecret("tok-123", id: "bot_token", for: pluginId, agentId: agent.id)

            let result = await AgentManager.shared.delete(id: agent.id)
            #expect(result.deleted)
            #expect(ToolSecretsKeychain.getSecret(id: "bot_token", for: pluginId, agentId: agent.id) == nil)
        }
    }
}

// MARK: - Config default resolution policy

/// Pins `ToolSecretsKeychain.resolvedSecret` — THE single resolution
/// policy (exact agent, then `Agent.defaultId` fallback) shared by
/// `config_get`, initial config delivery, and required-secret checks.
/// Uses a synthetic "defaults" write under `Agent.defaultId` and cleans
/// it up, since that UUID is shared process state.
struct ToolSecretsResolutionPolicyTests {

    @Test func exactAgentValueWins() {
        let pluginId = "com.test.resolve.\(UUID().uuidString)"
        let agent = UUID()
        defer {
            ToolSecretsKeychain.deleteAllSecrets(for: pluginId, agentId: agent)
            ToolSecretsKeychain.deleteAllSecrets(for: pluginId, agentId: Agent.defaultId)
        }

        ToolSecretsKeychain.saveSecret("global", id: "api_key", for: pluginId, agentId: Agent.defaultId)
        ToolSecretsKeychain.saveSecret("mine", id: "api_key", for: pluginId, agentId: agent)

        #expect(ToolSecretsKeychain.resolvedSecret(id: "api_key", for: pluginId, agentId: agent) == "mine")
    }

    @Test func fallsBackToDefaultAgentNamespace() {
        let pluginId = "com.test.resolve.\(UUID().uuidString)"
        let agent = UUID()
        defer {
            ToolSecretsKeychain.deleteAllSecrets(for: pluginId, agentId: Agent.defaultId)
        }

        ToolSecretsKeychain.saveSecret("global", id: "api_key", for: pluginId, agentId: Agent.defaultId)

        #expect(ToolSecretsKeychain.resolvedSecret(id: "api_key", for: pluginId, agentId: agent) == "global")
    }

    @Test func missingEverywhereResolvesNil() {
        let pluginId = "com.test.resolve.\(UUID().uuidString)"
        let agent = UUID()
        #expect(ToolSecretsKeychain.resolvedSecret(id: "api_key", for: pluginId, agentId: agent) == nil)
    }

    /// Required-secret checks must agree with what tool payload injection
    /// delivers: a key shared by all agents counts as configured for every
    /// agent.
    @Test func requiredSecretChecksHonorSharedKeys() {
        CredentialStore._withIsolatedStoreForTesting {
            let pluginId = "com.test.resolve.required.\(UUID().uuidString)"
            let agent = UUID()
            let specs = [
                PluginManifest.SecretSpec(id: "bot_token", label: "Bot Token"),
                PluginManifest.SecretSpec(id: "optional_key", label: "Optional", required: false),
            ]

            #expect(
                PluginCredentials.missingRequired(specs: specs, pluginId: pluginId, agentId: agent).map(\.id)
                    == ["bot_token"])

            PluginCredentials.save("tok", pluginId: pluginId, specId: "bot_token", agentId: nil)

            #expect(PluginCredentials.missingRequired(specs: specs, pluginId: pluginId, agentId: agent).isEmpty)
        }
    }

    /// `config_get` (via the host context, inside a TLS scope bound to a
    /// real agent) must resolve through the same policy — the Telegram
    /// `bot_token` saved as a global default is readable from plugin code.
    @Test func configGetResolvesDefaultAgentFallback() throws {
        let pluginId = "com.test.resolve.configget.\(UUID().uuidString)"
        let agent = UUID()
        defer {
            ToolSecretsKeychain.deleteAllSecrets(for: pluginId, agentId: agent)
            ToolSecretsKeychain.deleteAllSecrets(for: pluginId, agentId: Agent.defaultId)
        }

        ToolSecretsKeychain.saveSecret("tok-global", id: "bot_token", for: pluginId, agentId: Agent.defaultId)
        ToolSecretsKeychain.saveSecret("mine", id: "other_key", for: pluginId, agentId: agent)

        let ctx = try PluginHostContext(pluginId: pluginId)
        defer { ctx.teardown() }

        let (fallback, exact): (String?, String?) = PluginHostContext.withTLSScope(
            pluginId: pluginId, agentId: agent
        ) {
            (ctx.configGet(key: "bot_token"), ctx.configGet(key: "other_key"))
        }
        #expect(fallback == "tok-global", "config_get must fall back to the default-agent namespace")
        #expect(exact == "mine", "exact-agent values keep winning")

        // Anonymous context (no bound agent) still refuses to read anything.
        let anonymous = ctx.configGet(key: "bot_token")
        #expect(anonymous == nil, "no agent context must not leak the default namespace")
    }

    /// The Default agent reads a declared secret from the keys shared by
    /// all agents, never from an agent's private value.
    @Test func configGetForDefaultAgentUsesSharedKeys() throws {
        try CredentialStore._withIsolatedStoreForTesting {
            let pluginId = "com.test.resolve.default.\(UUID().uuidString)"
            PluginCredentials.registerDeclaredSecrets(pluginId: pluginId, ids: ["api_key"])
            defer { PluginCredentials.registerDeclaredSecrets(pluginId: pluginId, ids: []) }
            PluginCredentials.save("shared-value", pluginId: pluginId, specId: "api_key", agentId: nil)
            PluginCredentials.save("private-value", pluginId: pluginId, specId: "api_key", agentId: UUID())

            let ctx = try PluginHostContext(pluginId: pluginId)
            defer { ctx.teardown() }
            let (declared, undeclared): (String?, String?) = PluginHostContext.withTLSScope(
                pluginId: pluginId, agentId: Agent.defaultId
            ) {
                (ctx.configGet(key: "api_key"), ctx.configGet(key: "tunnel_url"))
            }
            #expect(declared == "shared-value")
            #expect(undeclared == nil)
        }
    }
}
