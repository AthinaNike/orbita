//
//  SubagentConfigurationTests.swift
//  osaurusTests
//
//  Covers the persisted settings contract used by cloud-to-local text
//  delegation and agent-triggered native image jobs.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Agent delegation configuration")
struct SubagentConfigurationTests {

    @Test("budget normalization clamps invalid values")
    func budgetNormalizationClampsInvalidValues() {
        let raw = SubagentBudgets(
            maxDelegateTokens: -10,
            maxDelegateTurns: 0,
            maxElapsedSeconds: 0,
            maxParallelSpawns: 0
        )

        #expect(raw.normalized.maxDelegateTokens == 256)
        #expect(raw.normalized.maxDelegateTurns == 1)
        #expect(raw.normalized.maxElapsedSeconds == 15)
        #expect(raw.normalized.maxParallelSpawns == 1)
    }

    @Test("budget normalization caps runaway values")
    func budgetNormalizationCapsRunawayValues() {
        let raw = SubagentBudgets(
            maxDelegateTokens: 1_000_000,
            maxDelegateTurns: 1_000,
            maxElapsedSeconds: 100_000,
            maxParallelSpawns: 100
        )

        #expect(raw.normalized.maxDelegateTokens == 65_536)
        #expect(raw.normalized.maxDelegateTurns == 100)
        #expect(raw.normalized.maxElapsedSeconds == 3_600)
        #expect(raw.normalized.maxParallelSpawns == 32)
    }

    @Test("legacy budgets without maxParallelSpawns decode to the bounded default")
    func legacyBudgetsDecodeParallelDefault() throws {
        let decoded = try JSONDecoder().decode(
            SubagentBudgets.self,
            from: Data(
                """
                {
                  "maxDelegateTokens": 1024,
                  "maxDelegateTurns": 1,
                  "maxToolCalls": 2,
                  "maxElapsedSeconds": 60
                }
                """.utf8
            )
        )
        #expect(decoded.maxDelegateTokens == 1024)
        #expect(decoded.maxParallelSpawns == 3)
    }

    @Test("legacy per-field permission keys migrate into the keyed map")
    func legacyPermissionKeysMigrate() throws {
        // Pre-map schema: top-level `spawn` / `image` keys. They must migrate to
        // the keyed map (and a single invalid raw value falls back to `.ask`
        // without nuking the rest — the BUG D lenience contract).
        let data = Data(
            """
            { "spawn": "always_allow", "image": "deny", "bogus": "nope" }
            """.utf8
        )

        let decoded = try JSONDecoder().decode(SubagentPermissionDefaults.self, from: data)

        #expect(decoded.policy(for: "spawn") == .alwaysAllow)
        #expect(decoded.policy(for: "image") == .deny)
        // Unknown kinds default to the safe `.ask`.
        #expect(decoded.policy(for: "applescript") == .ask)
    }

    @Test("a new kind's permission round-trips with no struct field")
    func newKindPermissionRoundTrips() throws {
        // The whole point of the keyed map: a future permissioned kind stores its
        // policy under its own id with no schema change here.
        let defaults = SubagentPermissionDefaults(
            policies: ["spawn": .deny, "applescript": .alwaysAllow]
        )

        let data = try JSONEncoder().encode(defaults)
        let decoded = try JSONDecoder().decode(SubagentPermissionDefaults.self, from: data)

        #expect(decoded == defaults)
        #expect(decoded.policy(for: "applescript") == .alwaysAllow)
        #expect(decoded.policy(for: "spawn") == .deny)
        #expect(decoded.policy(for: "image") == .ask)
    }

    @Test("normalization preserves stable spawnable agent IDs")
    func normalizationPreservesSpawnableIDs() {
        let researcherID = UUID(uuidString: "20000000-0000-4000-8000-000000000001")!
        let coderID = UUID(uuidString: "20000000-0000-4000-8000-000000000002")!
        var config = SubagentConfiguration()
        config.spawnableAgentIDs = [researcherID, coderID, researcherID]

        #expect(config.normalized.spawnableAgentIDs == [researcherID, coderID])
        #expect(config.normalized.anyAgentSpawnable)
        #expect(config.normalized.isAgentSpawnable(researcherID))
        #expect(!config.normalized.isAgentSpawnable(UUID()))
    }

    @Test("subagent model overrides round-trip and drop blank entries")
    func modelOverridesRoundTripAndNormalize() throws {
        // `init` normalizes: it trims values and drops blank entries so a cleared
        // picker (empty string) round-trips as "no override", not an empty id.
        let config = SubagentConfiguration(
            subagentModelOverrides: [
                "spawn": "spawn-model",
                "computer_use": "  reducer-model  ",
                "image": "   ",
            ]
        )
        #expect(config.subagentModelOverrides["spawn"] == "spawn-model")
        #expect(config.subagentModelOverrides["computer_use"] == "reducer-model")
        #expect(config.subagentModelOverrides["image"] == nil)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(SubagentConfiguration.self, from: data)
        #expect(decoded.subagentModelOverrides["spawn"] == "spawn-model")
        #expect(decoded.subagentModelOverrides["computer_use"] == "reducer-model")
        #expect(decoded.subagentModelOverrides["image"] == nil)
    }

    // MARK: - Workspace agents: auto-join, tombstones, prune, per-workspace switch

    /// `WorkspaceAgentRef` keeps only real 42-char `0x…` addresses; pad a
    /// short label into one so fixtures stay readable.
    private static func ref(_ workspace: String, _ label: String) -> WorkspaceAgentRef {
        let hex = label.lowercased().filter(\.isHexDigit)
        let address = "0x" + String(repeating: "0", count: max(0, 40 - hex.count)) + hex
        return WorkspaceAgentRef(workspaceId: workspace, agentAddress: address)
    }

}
