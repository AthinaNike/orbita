//
//  OnboardingBrain.swift
//  osaurus
//
//  Where the first-run chat runs, read from app state. One value drives the
//  opening's variant, whether personal-data asks are offered, the disclosure
//  on a provider, and the label under each reply.
//

import Foundation

public enum OnboardingBrainState: Sendable, Equatable {
    /// A model on this Mac answers: Ollama, LM Studio, or Apple's.
    case local
    /// A provider or harness the person connected. Carries the name the
    /// label shows.
    case provider(String)
    /// No brain committed.
    case none

    /// The brain a picker item stands for. A provider on this Mac (Ollama,
    /// LM Studio) is local: nothing leaves the machine.
    @MainActor
    static func resolve(_ source: ModelPickerItem.Source?) -> OnboardingBrainState {
        switch source {
        case .local, .foundation: return .local
        case .remote(let name, let providerId):
            let host = RemoteProviderManager.shared.configuration.providers.first { $0.id == providerId }?.host
            return host.map { IMAPConnectionConfig.isLoopback($0) } == true ? .local : .provider(name)
        case .imageGeneration, nil: return .none
        }
    }

    /// A model can answer in this chat.
    public var canAnswer: Bool { self != .none }

    /// The provider a personal-data ask sends data to, said before the
    /// macOS dialog. Nil on this Mac.
    public var disclosedProvider: String? {
        if case .provider(let name) = self { return name }
        return nil
    }

    /// The label for a reply generated now.
    public func runLocation(offline: Bool) -> ChatRunLocation? {
        switch self {
        case .local: return offline ? .thisMacOffline : .thisMac
        case .provider(let name): return .provider(name)
        case .none: return nil
        }
    }
}

extension ChatRunLocation {
    /// "On this Mac · 42 tok/s", "Ollama", "On this Mac, offline".
    public func label(tokensPerSecond: Double?) -> String {
        switch self {
        case .thisMac:
            guard let rate = tokensPerSecond, rate > 0 else { return L("On this Mac") }
            return String(format: L("On this Mac · %d tok/s"), Int(rate.rounded()))
        case .thisMacOffline:
            return L("On this Mac, offline")
        case .provider(let name):
            return name
        }
    }
}
