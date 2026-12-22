//
//  SubagentSettingsSection.swift
//  osaurus
//
//  Subagent policy for the built-in main chat (the Orchestrator), on
//  Settings → Agents → Delegation (`DelegationSettingsView`). Custom agents edit the same delegation
//  controls in their Subagents tab; the built-in chat has no
//  AgentDetailView, so its persisted SubagentConfiguration must remain
//  reachable here.
//
//  Vocabulary (matches Claude Code / Cursor / Codex / Gemini CLI): the noun
//  is "subagent", the verb is "delegate". `spawn_*` survive only as tool ids.
//

import SwiftUI

struct SubagentSettingsSection: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var modelPickerCache = ModelPickerItemCache.shared
    @Binding var configuration: SubagentConfiguration

    var body: some View {
        SettingsSection(
            title: "Subagents",
            subtitle:
                "The Orchestrator hands real work to these agents. Each runs as its own chat session with its own prompt, model, tools, and folder (it inherits the Orchestrator's folder when it has none). Media lives on custom agents — add such an agent here so the Orchestrator can delegate to it. Web, files, browser, code, and computer jobs no agent covers go to the Built-in Helpers in Settings → Orchestrator.",
            anchorId: "settings.agents.delegation.mainChat"
        ) {
            readinessChip(mainSpawnReadiness)
        } content: {
            SpawnConfigurationEditor(
                excludedAgentID: nil,
                modelOverride: mainChatSpawnModelOverride,
                spawnableAgentIDs: $configuration.spawnableAgentIDs,
                permissionDefaults: $configuration.permissionDefaults,
                budgets: $configuration.budgets,
                anchorPrefix: "settings.agents.delegation",
                onChange: {},
                layout: .groupRows
            )
        }
    }

    private var mainSpawnReadiness: AgentCapabilityReadiness {
        let configuredAgentIDs = configuration.spawnableAgentIDs
        let configuredCount = configuredAgentIDs.count
        let availability = SpawnDescriptors.resolveForPreview(
            agentIDs: configuredAgentIDs,
            launcherModelOverride:
                configuration.subagentModelOverrides[SubagentCapabilityRegistry.spawn.id]
        )
        let runnableCount = availability.runnableAgentIDs.count
        let checking = availability.agentTargets.contains { $0.state == .checking }

        return AgentCapabilityReadiness.subagent(
            flag: .spawn,
            configured: configuredCount > 0,
            toolsEnabled: true,
            hasResolvedModel: true,
            configuredSpawnTargetCount: configuredCount,
            runnableSpawnTargetCount: runnableCount,
            isCheckingSpawnTargets: checking,
            permission: configuration.permissionDefaults.policy(
                for: SubagentCapabilityRegistry.spawn.id
            )
        )
    }

    private func readinessChip(_ readiness: AgentCapabilityReadiness) -> some View {
        StatusChip(
            readiness.statusMessage ?? L("Off"),
            tone: readinessTone(readiness.state),
            icon: readiness.isCallable ? "checkmark.circle.fill" : "info.circle.fill"
        )
    }

    private func readinessTone(_ state: AgentCapabilityReadinessState) -> StatusChip.Tone {
        switch state {
        case .disabled: return .neutral
        case .active: return .success
        case .paused, .needsSetup: return .warning
        case .unavailable: return .error
        }
    }

    /// Default/main-chat model override for Spawn. The shared editor stores nil
    /// as "Use the agent's model" and trims any explicit local/remote model id.
    private var mainChatSpawnModelOverride: Binding<String?> {
        Binding(
            get: {
                configuration.subagentModelOverrides[
                    SubagentCapabilityRegistry.spawn.id
                ]
            },
            set: { newValue in
                var overrides = configuration.subagentModelOverrides
                let trimmed = newValue?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let trimmed, !trimmed.isEmpty {
                    overrides[SubagentCapabilityRegistry.spawn.id] = trimmed
                } else {
                    overrides.removeValue(forKey: SubagentCapabilityRegistry.spawn.id)
                }
                configuration.subagentModelOverrides = overrides
            }
        )
    }
}
