//
//  OnboardingBrainPin.swift
//  osaurus
//
//  Pins agents' default model to the brain chosen on the Configure AI
//  screen: in the onboarding window at finish, and in the chat's Choose a
//  Brain sheet.
//

import Foundation

@MainActor
enum OnboardingBrainPin {
    /// Pin the given agents' default model to the brain source the user
    /// committed to (a provider, local or not, or Claude Code).
    static func pin(_ state: ConfigureAIState, forAgents targets: [UUID]) {
        switch state.selectedBrainSource {
        case .providerKey:
            // The provider auto-connects, but its catalog populates async; poll
            // (bounded) for its first chat-capable model, then pin it.
            if let providerId = state.providerModelPinTarget {
                Task { @MainActor in
                    await pinModelWhenAvailable(forAgents: targets, attempts: 20) {
                        RemoteProviderManager.shared.firstChatCapableModelId(forProviderId: providerId)
                    }
                }
            }
        case .claudeCode:
            // Claude Code is a harness runtime, not a model: the agents run
            // their chats in it, and their own model setting stays untouched.
            let runtime = HarnessRuntimeStore.shared.ensureClaudeCodeRuntime()
            for agentId in targets {
                var claude = AgentManager.shared.effectiveClaudeCodeConfig(for: agentId)
                claude.model = ClaudeCodeModel.sonnet.rawValue
                AgentManager.shared.updateClaudeCodeConfig(claude, for: agentId)
                AgentManager.shared.updateRuntime(.harness(runtime.id), for: agentId)
            }
        case nil:
            break
        }
    }

    /// Poll (bounded) for a model id via `lookup`, pinning it as every
    /// `agentIds` default the moment one resolves. Polls every 500ms up to
    /// `attempts` times, then gives up quietly so it never hangs (the user
    /// can still pick in chat).
    private static func pinModelWhenAvailable(
        forAgents agentIds: [UUID],
        attempts: Int,
        lookup: () -> String?
    ) async {
        for _ in 0 ..< attempts {
            if let model = lookup() {
                for agentId in agentIds {
                    AgentManager.shared.updateDefaultModel(for: agentId, model: model)
                }
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}
