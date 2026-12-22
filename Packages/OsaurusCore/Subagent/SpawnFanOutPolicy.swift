//
//  SpawnFanOutPolicy.swift
//  OsaurusCore — Subagent framework
//
//  The per-launcher limit on subagents running at once. Several `run_workflow`
//  agent steps in one model message run in parallel up to this number.
//

import Foundation

enum SpawnFanOutPolicy {
    /// Deterministic eval seam. Production never binds this value; scripted
    /// wave evaluations pin the ceiling so a developer machine's persisted
    /// limits cannot change the contract under test.
    @TaskLocal
    static var limitOverrideForTests: Int?

    @MainActor
    static func effectiveMaxParallel(scope: SubagentScope) -> Int {
        limitOverrideForTests ?? effectiveBudgets(scope: scope).maxParallelSpawns
    }

    @MainActor
    static func effectiveBudgets(scope: SubagentScope) -> SubagentBudgets {
        SubagentToolVisibility.effectiveBudgets(
            isDefault: scope.agentId == Agent.defaultId,
            config: SubagentConfigurationStore.snapshot(),
            settings: AgentManager.shared.agent(for: scope.agentId)?.settings
        ).normalized
    }
}
