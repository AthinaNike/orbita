//
//  AgentToolSelection.swift
//  osaurus
//
//  Which tools an agent has on, as its settings show them.
//

import Foundation

enum AgentToolSelection {
    /// Built-in and runtime-managed tools: always loaded, not chosen per
    /// agent.
    @MainActor
    static func isBuiltInTool(_ name: String) -> Bool {
        let registry = ToolRegistry.shared
        return registry.builtInToolNames.contains(name) || registry.runtimeManagedToolNames.contains(name)
    }

    /// Whether the agent has the tool on. Built-ins follow its switches: on
    /// while its Tools switch is, and an Apple app's tools only when that
    /// app is on in its Abilities. A plugin or MCP tool is on unless the
    /// agent's own list leaves it out (no list yet means every tool).
    @MainActor
    static func agentHasTool(_ name: String, agent: Agent) -> Bool {
        if let app = AppleApp.app(forTool: name) {
            return agent.toolsEnabled
                && AgentManager.shared.effectiveCapabilities(for: agent.id).enabledAppleApps.contains(app)
        }
        if isBuiltInTool(name) { return agent.toolsEnabled }
        guard let allowed = AgentManager.shared.effectiveEnabledToolNames(for: agent.id) else { return true }
        return allowed.contains(name)
    }
}
