//
//  BrainSource.swift
//  osaurus
//
//  Lightweight value type for the Configure AI onboarding step's brain choice.
//  Selecting a brain is a payment-free event: it records the source and
//  advances onboarding.
//

import Foundation

// MARK: - Brain source

/// Where the agents' "brain" comes from, chosen on the Configure AI step so
/// the chosen path can pin its model after onboarding finishes.
enum BrainSource: Equatable {
    /// A connected provider: LM Studio or Ollama on this Mac, or a
    /// bring-your-own-key account (OpenAI, Anthropic, xAI, Venice, …).
    case providerKey(ProviderPreset)
    /// The user's own signed-in Claude Code CLI. It stores no credential (the
    /// CLI owns the session), creates no `RemoteProvider`, and runs as a local
    /// subprocess even though the model itself is remote.
    case claudeCode
}
